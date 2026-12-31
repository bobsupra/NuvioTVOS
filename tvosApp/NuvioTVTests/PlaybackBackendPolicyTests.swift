import Foundation
import Combine
import CoreGraphics
import CoreMedia
import Metal
import QuartzCore
import UIKit
import XCTest
import AetherEngine
@testable import NuvioTV

private func erasePlaybackTestProfileSettings(_ profileID: String) {
    UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
}

final class PlaybackBackendPolicyTests: XCTestCase {
    func testPlaybackToggleDirectionUsesBackendTransportTruth() {
        XCTAssertEqual(PlaybackToggleDirection(isTransportPlaying: true), .pause)
        XCTAssertEqual(PlaybackToggleDirection(isTransportPlaying: false), .play)
    }

    @MainActor
    func testHybridDiskCacheEligibilitySkipsLiveButAllowsSportsVOD() {
        let vod = PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie.mp4")!)
        let live = PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/channel.ts")!,
            isLiveStream: true
        )
        let sports = PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/event.ts")!,
            isSports: true
        )
        let hls = PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie.m3u8")!)

        XCTAssertTrue(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: true, request: vod))
        XCTAssertFalse(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: true, request: live))
        XCTAssertTrue(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: true, request: sports))
        XCTAssertFalse(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: true, request: hls))
        XCTAssertFalse(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: false, request: vod))
        let isoRequest = PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie.iso")!)
        XCTAssertFalse(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: true, request: isoRequest))
        let tokenRequestWithISOSuffix = PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/stream?token=abc")!,
            filename: "Backup.iso"
        )
        XCTAssertFalse(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: true, request: tokenRequestWithISOSuffix))
    }

    func testDiscImageRoutesToAetherEngineWithoutFallback() {
        let isoAuto = PlaybackBackendPolicy.resolve(.init(
            urlString: "https://example.test/movie.iso",
            engineSetting: .auto,
            requiresMPVAudioControls: false,
            assMode: .off
        ))
        XCTAssertEqual(isoAuto.backend, .aether)
        XCTAssertFalse(isoAuto.allowAutomaticFallback)
        XCTAssertTrue(isoAuto.reason.contains("Disc image (.iso) detected"))

        let isoMpvForced = PlaybackBackendPolicy.resolve(.init(
            urlString: "https://example.test/movie.iso",
            engineSetting: .mpv,
            requiresMPVAudioControls: false,
            assMode: .off
        ))
        XCTAssertEqual(isoMpvForced.backend, .aether)
        XCTAssertFalse(isoMpvForced.allowAutomaticFallback)
        XCTAssertTrue(isoMpvForced.reason.contains("Disc image (.iso) requires AetherEngine"))
        XCTAssertEqual(isoMpvForced.statusMessage, "AetherEngine (MPV lacks disc support)")

        let isoWithFilename = PlaybackBackendPolicy.resolve(.init(
            urlString: "https://example.test/stream?id=123",
            filename: "Movie.1080p.BluRay.ISO",
            engineSetting: .auto,
            requiresMPVAudioControls: false,
            assMode: .off
        ))
        XCTAssertEqual(isoWithFilename.backend, .aether)
        XCTAssertFalse(isoWithFilename.allowAutomaticFallback)

        XCTAssertFalse(PlaybackBackendPolicy.mpvSupportsURL("https://example.test/movie.iso"))
        XCTAssertFalse(PlaybackBackendPolicy.mpvSupportsURL("file:///movies/feature.img"))
        XCTAssertFalse(PlaybackBackendPolicy.mpvSupportsURL("smb://nas/movies/feature.mkv"))
    }

    func testRemoteDiscStartupWatchdogGraceAcceptsCurrentOpenedAetherLoadWithoutBenchmarkToken() {
        let request = PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie.iso")!)
        XCTAssertNil(request.startupBenchmarkToken)
        let progress = AetherStartupLoadCheckpointWitness(
            ownerLoadGeneration: 8,
            engineGenerationFloor: 14,
            progressGeneration: 14,
            checkpoint: .sourceOpened
        )

        XCTAssertTrue(AetherDiscStartupWatchdogGracePolicy.shouldGrantGrace(
            request: request,
            backend: .aether,
            loadGeneration: 8,
            dispatchedLoadGeneration: 8,
            progress: progress,
            graceAlreadyGranted: false
        ), "A current engine startup witness is sufficient even when no benchmark token was supplied")

        let opaqueURLRequest = PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/stream?id=123")!,
            filename: "Movie.BluRay.iso"
        )
        XCTAssertTrue(AetherDiscStartupWatchdogGracePolicy.shouldGrantGrace(
            request: opaqueURLRequest,
            backend: .aether,
            loadGeneration: 8,
            dispatchedLoadGeneration: 8,
            progress: AetherStartupLoadCheckpointWitness(
                ownerLoadGeneration: 8,
                engineGenerationFloor: 14,
                progressGeneration: 15,
                checkpoint: .streamsProbed
            ),
            graceAlreadyGranted: false
        ), "A remote filename hint with an opaque URL remains eligible after sourceOpened")
    }

    func testRemoteDiscStartupWatchdogGraceRequiresCurrentDispatchAndSourceOpenedProgress() {
        let request = PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie.iso")!)
        let currentProgress = AetherStartupLoadCheckpointWitness(
            ownerLoadGeneration: 8,
            engineGenerationFloor: 14,
            progressGeneration: 14,
            checkpoint: .sourceOpened
        )
        let shouldGrant: (PlaybackLoadRequest?, PlayerBackendKind, UInt64, UInt64?, AetherStartupLoadCheckpointWitness?) -> Bool = {
            request, backend, generation, dispatchedGeneration, progress in
            AetherDiscStartupWatchdogGracePolicy.shouldGrantGrace(
                request: request,
                backend: backend,
                loadGeneration: generation,
                dispatchedLoadGeneration: dispatchedGeneration,
                progress: progress,
                graceAlreadyGranted: false
            )
        }

        XCTAssertFalse(shouldGrant(request, .aether, 8, nil, currentProgress), "A coordinator load waiting for dispatch has no grace")
        XCTAssertFalse(shouldGrant(request, .aether, 8, 7, currentProgress), "A dispatch from an older generation has no grace")
        XCTAssertFalse(shouldGrant(request, .aether, 8, 8, nil), "No startup progress cannot claim the checkpoint")
        XCTAssertFalse(shouldGrant(request, .aether, 8, 8, AetherStartupLoadCheckpointWitness(
            ownerLoadGeneration: 8,
            engineGenerationFloor: 14,
            progressGeneration: 14,
            checkpoint: .dispatched
        )), "The dispatched checkpoint alone is not enough")
        XCTAssertFalse(shouldGrant(request, .aether, 8, 8, AetherStartupLoadCheckpointWitness(
            ownerLoadGeneration: 7,
            engineGenerationFloor: 14,
            progressGeneration: 14,
            checkpoint: .sourceOpened
        )), "A stale load owner cannot claim current progress")
        XCTAssertFalse(shouldGrant(request, .aether, 8, 8, AetherStartupLoadCheckpointWitness(
            ownerLoadGeneration: 8,
            engineGenerationFloor: 15,
            progressGeneration: 14,
            checkpoint: .sourceOpened
        )), "Progress below the engine generation floor is stale")
    }

    func testRemoteDiscStartupWatchdogGraceIsLimitedToDispatchedAetherVODDiscHintsOnce() {
        let request = PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie.iso")!)
        let progress = AetherStartupLoadCheckpointWitness(
            ownerLoadGeneration: 8,
            engineGenerationFloor: 14,
            progressGeneration: 14,
            checkpoint: .sourceOpened
        )
        let shouldGrant: (PlaybackLoadRequest?, PlayerBackendKind, Bool) -> Bool = { candidate, backend, graceAlreadyGranted in
            AetherDiscStartupWatchdogGracePolicy.shouldGrantGrace(
                request: candidate,
                backend: backend,
                loadGeneration: 8,
                dispatchedLoadGeneration: 8,
                progress: progress,
                graceAlreadyGranted: graceAlreadyGranted
            )
        }

        XCTAssertFalse(shouldGrant(PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/movie.mkv")!
        ), .aether, false), "An ordinary remote URL keeps the 30-second timeout")
        XCTAssertFalse(shouldGrant(PlaybackLoadRequest(
            videoURL: URL(fileURLWithPath: "/movies/movie.iso")
        ), .aether, false), "A local disc image keeps the 30-second timeout")
        XCTAssertFalse(shouldGrant(PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/movie.iso")!,
            isLiveStream: true
        ), .aether, false), "Live requests keep the 30-second timeout")
        XCTAssertTrue(shouldGrant(PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/movie.iso")!,
            isSports: true
        ), .aether, false), "Sports-only VOD retains the disc startup grace")
        XCTAssertFalse(shouldGrant(request, .mpv, false), "MPV requests keep the 30-second timeout")
        XCTAssertFalse(shouldGrant(request, .aether, true), "One load can receive only one additional window")
    }

    @MainActor
    func testMPVStartupWatchdogGraceTracksCurrentOpeningEntryRatherThanUILoading() {
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        defer { coordinator.stopAll() }

        let remoteVOD = PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie.mp4")!)
        coordinator.load(remoteVOD)
        let firstGeneration = coordinator.loadGeneration
        let witness = coordinator.mpvController.loadfileOpenWitness
        coordinator.mpvController.isPlayerLoading = false

        XCTAssertFalse(coordinator.shouldGrantStartupWatchdogGrace(
            generation: firstGeneration,
            graceAlreadyGranted: false
        ), "A dispatched request waiting for loadfile submission has no grace")

        witness.arm(entryID: nil)
        XCTAssertFalse(coordinator.shouldGrantStartupWatchdogGrace(
            generation: firstGeneration,
            graceAlreadyGranted: false
        ), "A failed or unidentified loadfile submission cannot claim grace")

        witness.arm(entryID: 41)
        XCTAssertTrue(coordinator.shouldGrantStartupWatchdogGrace(
            generation: firstGeneration,
            graceAlreadyGranted: false
        ), "A paused MPV loadfile entry still opening on a remote VOD receives grace")
        XCTAssertFalse(coordinator.shouldGrantStartupWatchdogGrace(
            generation: firstGeneration,
            graceAlreadyGranted: true
        ), "One load can receive only one additional window")

        witness.finishOpening(entryID: 40)
        XCTAssertTrue(coordinator.shouldGrantStartupWatchdogGrace(
            generation: firstGeneration,
            graceAlreadyGranted: false
        ), "A stale terminal event cannot clear the current MPV entry")
        witness.finishOpening(entryID: 41, redirectTo: 45)
        XCTAssertEqual(witness.openingEntryID, 45, "REDIRECT moves the witness to its inserted playlist entry")
        XCTAssertTrue(coordinator.shouldGrantStartupWatchdogGrace(
            generation: firstGeneration,
            graceAlreadyGranted: false
        ), "A redirected entry remains eligible while it is still opening")
        witness.finishOpening(entryID: 41)
        XCTAssertTrue(coordinator.shouldGrantStartupWatchdogGrace(
            generation: firstGeneration,
            graceAlreadyGranted: false
        ), "A stale source-entry terminal event cannot clear its redirect target")
        witness.finishOpening(entryID: 45)
        XCTAssertFalse(coordinator.shouldGrantStartupWatchdogGrace(
            generation: firstGeneration,
            graceAlreadyGranted: false
        ), "FILE_LOADED clears grace for the redirected entry")

        coordinator.load(remoteVOD)
        let replacementGeneration = coordinator.loadGeneration
        witness.reset()
        witness.arm(entryID: 42)
        witness.finishOpening(entryID: 41)
        XCTAssertTrue(coordinator.shouldGrantStartupWatchdogGrace(
            generation: replacementGeneration,
            graceAlreadyGranted: false
        ), "A stale prior-entry terminal event cannot clear a replacement load")

        witness.finishOpening(entryID: 42)
        XCTAssertFalse(coordinator.shouldGrantStartupWatchdogGrace(
            generation: replacementGeneration,
            graceAlreadyGranted: false
        ), "A matching terminal event clears the replacement load")

        for (request, expectedGrace) in [
            (PlaybackLoadRequest(
                videoURL: URL(string: "https://example.test/channel.ts")!,
                isLiveStream: true
            ), false),
            (PlaybackLoadRequest(
                videoURL: URL(string: "https://example.test/event.mp4")!,
                isSports: true
            ), true)
        ] {
            coordinator.load(request)
            let generation = coordinator.loadGeneration
            witness.reset()
            witness.arm(entryID: 43)
            XCTAssertEqual(coordinator.shouldGrantStartupWatchdogGrace(
                generation: generation,
                graceAlreadyGranted: false
            ), expectedGrace, expectedGrace
                ? "Sports-only VOD can use startup grace"
                : "Live requests keep the existing no-grace scope")
        }

        coordinator.load(remoteVOD)
        let stoppingGeneration = coordinator.loadGeneration
        witness.arm(entryID: 44)
        coordinator.stopAll()
        XCTAssertFalse(witness.isOpening, "Destroying MPV clears the open-entry witness")
        XCTAssertFalse(coordinator.shouldGrantStartupWatchdogGrace(
            generation: stoppingGeneration,
            graceAlreadyGranted: false
        ), "A stopped coordinator load cannot receive grace")
    }

    @MainActor
    func testLoopbackStreamSourceURLReceivesStartupWatchdogGraceOnlyWhenOwnedBySession() {
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        defer { coordinator.stopAll() }

        let localStreamURL = URL(string: "http://127.0.0.1:8888/stream/session-1")!
        let unrelatedLoopbackURL = URL(string: "http://127.0.0.1:8888/stream/other-session")!
        let witness = coordinator.mpvController.loadfileOpenWitness

        // Unowned loopback URL keeps the no-grace policy.
        coordinator.load(PlaybackLoadRequest(videoURL: unrelatedLoopbackURL))
        witness.reset()
        witness.arm(entryID: 50)
        XCTAssertFalse(coordinator.shouldGrantStartupWatchdogGrace(
            generation: coordinator.loadGeneration,
            graceAlreadyGranted: false
        ), "Unrelated 127.0.0.1 URLs without local stream ownership must not receive startup grace")

        // Owned local torrent/Usenet loopback URL gets startup grace like remote HTTP.
        coordinator.torrentStreamSourceURL = localStreamURL
        coordinator.load(PlaybackLoadRequest(videoURL: localStreamURL))
        witness.reset()
        witness.arm(entryID: 51)
        XCTAssertTrue(coordinator.shouldGrantStartupWatchdogGrace(
            generation: coordinator.loadGeneration,
            graceAlreadyGranted: false
        ), "Owned local torrent/Usenet loopback stream must receive startup watchdog grace")
        XCTAssertFalse(coordinator.shouldGrantStartupWatchdogGrace(
            generation: coordinator.loadGeneration,
            graceAlreadyGranted: true
        ), "One load can receive only one coordinator grace window")
    }

    @MainActor
    func testAetherStartupWatchdogGraceIsDeniedOncePlayerHasEndedOrErrored() throws {
        let progress = AetherStartupLoadCheckpointWitness(
            ownerLoadGeneration: 4,
            engineGenerationFloor: 9,
            progressGeneration: 9,
            checkpoint: .containerOpened
        )
        XCTAssertTrue(AetherRemoteStartupWatchdogGracePolicy.shouldGrantGrace(
            progress: progress,
            loadGeneration: 4,
            isPlayerEnded: false,
            currentErrorMessage: ""
        ))
        XCTAssertFalse(AetherRemoteStartupWatchdogGracePolicy.shouldGrantGrace(
            progress: progress,
            loadGeneration: 4,
            isPlayerEnded: true,
            currentErrorMessage: ""
        ), "An Aether session that already reached .ended must not be granted startup watchdog grace")
        XCTAssertFalse(AetherRemoteStartupWatchdogGracePolicy.shouldGrantGrace(
            progress: progress,
            loadGeneration: 4,
            isPlayerEnded: false,
            currentErrorMessage: "Source failed"
        ), "An Aether session that already errored must not be granted startup watchdog grace")

        let discRequest = PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie.iso")!)
        XCTAssertFalse(AetherDiscStartupWatchdogGracePolicy.shouldGrantGrace(
            request: discRequest,
            backend: .aether,
            loadGeneration: 4,
            dispatchedLoadGeneration: 4,
            progress: progress,
            graceAlreadyGranted: false,
            isPlayerEnded: true
        ), "Disc grace must also be denied once playback reached .ended")

        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            engineSettingProvider: { "AetherEngine" },
            loadDispatcher: { request, _, generation in
                aether.load(request, generation: generation)
            }
        )
        defer { coordinator.stopAll() }

        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie.mp4")!))
        let generation = coordinator.loadGeneration
        aether.applyPhase(.ended, engineIsBuffering: false)
        XCTAssertFalse(coordinator.shouldGrantStartupWatchdogGrace(
            generation: generation,
            graceAlreadyGranted: false
        ))
        aether.applyPhase(.error("Source failed"), engineIsBuffering: false)
        XCTAssertFalse(coordinator.shouldGrantStartupWatchdogGrace(
            generation: generation,
            graceAlreadyGranted: false
        ))
    }

    func testDebridAndTorrentAcceptISOExtensions() {
        XCTAssertTrue(DebridVideo.isPlayable("Movie.1080p.BluRay.iso"))
        XCTAssertTrue(DebridVideo.isPlayable("Disc.IMG"))
        XCTAssertEqual(TorrentStreamServer.mimeType(for: "disc.iso"), "application/x-iso9660-image")
    }

    @MainActor
    func testAutomaticLiveStartupFallbackHandsOffOnceWithoutResumeSeek() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        var dispatched: [(PlaybackLoadRequest, PlayerBackendKind)] = []
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            engineSettingProvider: { "Auto" },
            loadDispatcher: { request, backend, _ in dispatched.append((request, backend)) }
        )
        defer { coordinator.stopAll() }

        coordinator.load(PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/channel.ts")!,
            resumePositionSeconds: 180,
            isLiveStream: true
        ))
        let initialGeneration = coordinator.loadGeneration

        XCTAssertTrue(coordinator.requestLiveStartupFallback(generation: initialGeneration))
        XCTAssertEqual(coordinator.activeBackend, .mpv)
        XCTAssertEqual(dispatched.map { $0.1 }, [.aether, .mpv])
        XCTAssertNil(dispatched.last?.0.resumePositionSeconds)
        XCTAssertFalse(coordinator.requestLiveStartupFallback(generation: coordinator.loadGeneration))
    }

    @MainActor
    func testLiveStartupFallbackRespectsManualBackendAndStaleGeneration() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            engineSettingProvider: { "AetherEngine" },
            loadDispatcher: { _, _, _ in }
        )
        defer { coordinator.stopAll() }

        coordinator.load(PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/channel.ts")!,
            isLiveStream: true
        ))
        let firstGeneration = coordinator.loadGeneration
        XCTAssertFalse(coordinator.requestLiveStartupFallback(generation: firstGeneration))

        coordinator.load(PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/another-channel.ts")!,
            isSports: true
        ))
        XCTAssertFalse(coordinator.requestLiveStartupFallback(generation: firstGeneration))
        XCTAssertEqual(coordinator.activeBackend, .aether)
    }

    @MainActor
    func testSportsOnlyVODCannotRequestAutomaticLiveStartupFallback() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        var dispatched: [(PlaybackLoadRequest, PlayerBackendKind)] = []
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            engineSettingProvider: { "Auto" },
            loadDispatcher: { request, backend, _ in dispatched.append((request, backend)) }
        )
        defer { coordinator.stopAll() }

        coordinator.load(PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/event.mp4")!,
            isSports: true
        ))
        let generation = coordinator.loadGeneration
        XCTAssertEqual(coordinator.activeBackend, .aether)
        XCTAssertFalse(coordinator.lastRequest?.isLiveStream ?? true)
        XCTAssertFalse(coordinator.requestLiveStartupFallback(generation: generation))
        XCTAssertEqual(dispatched.map { $0.1 }, [.aether])
    }

    func testAetherLifecycleRetriesOneActiveCancellationOnly() {
        XCTAssertTrue(AetherPlaybackLifecyclePolicy.shouldReloadAfterBackground(state: .loading))
        XCTAssertTrue(AetherPlaybackLifecyclePolicy.shouldReloadAfterBackground(state: .seeking))
        XCTAssertTrue(AetherPlaybackLifecyclePolicy.shouldResumeAfterBackground(
            state: .seeking,
            isPlayerPlaying: false,
            isTransportPlaying: true,
            previousIntent: false
        ))
        XCTAssertEqual(
            AetherPlaybackLifecyclePolicy.reloadFailureDisposition(
                isCancellation: true,
                tokenIsCurrent: true,
                applicationIsActive: true,
                activeCancellationRetryCount: 0
            ),
            .retryAfterTaskClears
        )
        XCTAssertEqual(
            AetherPlaybackLifecyclePolicy.reloadFailureDisposition(
                isCancellation: true,
                tokenIsCurrent: true,
                applicationIsActive: true,
                activeCancellationRetryCount: AetherPlaybackLifecyclePolicy.maximumActiveCancellationRetries
            ),
            .report
        )
        XCTAssertEqual(
            AetherPlaybackLifecyclePolicy.reloadFailureDisposition(
                isCancellation: false,
                tokenIsCurrent: true,
                applicationIsActive: true,
                activeCancellationRetryCount: 0
            ),
            .report
        )
        XCTAssertEqual(
            AetherPlaybackLifecyclePolicy.reloadFailureDisposition(
                isCancellation: true,
                tokenIsCurrent: true,
                applicationIsActive: false,
                activeCancellationRetryCount: 0
            ),
            .keepPending
        )
        XCTAssertEqual(
            AetherPlaybackLifecyclePolicy.reloadFailureDisposition(
                isCancellation: false,
                tokenIsCurrent: false,
                applicationIsActive: true,
                activeCancellationRetryCount: 0
            ),
            .ignore
        )
    }

    @MainActor
    func testAetherWillResignActiveDoesNotSuspendPlayback() throws {
        guard let controller = AetherPlaybackController() else {
            throw XCTSkip("AetherPlaybackController unavailable in test environment")
        }
        controller.loadViewIfNeeded()
        var didSuspend = false
        var didWillSuspend = false
        controller.onPlaybackSuspended = { _, _ in didSuspend = true }
        controller.onWillSuspendPlayback = { didWillSuspend = true }

        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)

        XCTAssertFalse(didSuspend, "Control Center or Siri dictation making the app inactive must not suspend playback")
        XCTAssertFalse(didWillSuspend, "willResignActive must not trigger willSuspendPlayback")

        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)

        XCTAssertTrue(didWillSuspend, "Entering background must trigger willSuspendPlayback")
    }

    func testAetherScreensaverAndMediaResetRecoveryPolicy() {
        XCTAssertTrue(AetherPlaybackLifecyclePolicy.isPausedForInactiveTracking(
            state: .paused,
            isPlayerPlaying: false,
            isTransportPlaying: false,
            isEnded: false
        ))
        XCTAssertFalse(AetherPlaybackLifecyclePolicy.isPausedForInactiveTracking(
            state: .playing,
            isPlayerPlaying: true,
            isTransportPlaying: true,
            isEnded: false
        ))
        XCTAssertFalse(AetherPlaybackLifecyclePolicy.isPausedForInactiveTracking(
            state: .paused,
            isPlayerPlaying: false,
            isTransportPlaying: false,
            isEnded: true
        ))

        // Control Center / Siri while playing or brief pause (< 15s) must not trigger reload.
        XCTAssertFalse(AetherPlaybackLifecyclePolicy.shouldReloadOnBecomeActive(
            hasReloadableSession: true,
            needsForegroundReload: false,
            engineNeedsSessionRecovery: false,
            sawMediaServicesReset: false,
            wasPausedAtResign: false,
            inactiveDuration: 300
        ))
        XCTAssertFalse(AetherPlaybackLifecyclePolicy.shouldReloadOnBecomeActive(
            hasReloadableSession: true,
            needsForegroundReload: false,
            engineNeedsSessionRecovery: false,
            sawMediaServicesReset: false,
            wasPausedAtResign: true,
            inactiveDuration: 4
        ))

        // Prolonged paused inactivity (Apple TV Aerial screensaver) or dead/reset engine must reload.
        XCTAssertTrue(AetherPlaybackLifecyclePolicy.shouldReloadOnBecomeActive(
            hasReloadableSession: true,
            needsForegroundReload: false,
            engineNeedsSessionRecovery: false,
            sawMediaServicesReset: false,
            wasPausedAtResign: true,
            inactiveDuration: AetherPlaybackLifecyclePolicy.pausedInactiveReloadThreshold
        ))
        XCTAssertTrue(AetherPlaybackLifecyclePolicy.shouldReloadOnBecomeActive(
            hasReloadableSession: true,
            needsForegroundReload: false,
            engineNeedsSessionRecovery: true,
            sawMediaServicesReset: false,
            wasPausedAtResign: true,
            inactiveDuration: 2
        ))
        XCTAssertTrue(AetherPlaybackLifecyclePolicy.shouldReloadOnBecomeActive(
            hasReloadableSession: true,
            needsForegroundReload: false,
            engineNeedsSessionRecovery: false,
            sawMediaServicesReset: true,
            wasPausedAtResign: false,
            inactiveDuration: 2
        ))
        XCTAssertFalse(AetherPlaybackLifecyclePolicy.shouldReloadOnBecomeActive(
            hasReloadableSession: false,
            needsForegroundReload: true,
            engineNeedsSessionRecovery: true,
            sawMediaServicesReset: true,
            wasPausedAtResign: true,
            inactiveDuration: 300
        ))

        // Transport commands (play / seek) recover torn-down, errored, or reset sessions instead of no-oping.
        XCTAssertTrue(AetherPlaybackLifecyclePolicy.shouldRecoverOnTransportCommand(
            hasReloadableSession: true,
            needsForegroundReload: false,
            engineNeedsSessionRecovery: true,
            sawMediaServicesReset: false,
            engineState: .paused
        ))
        XCTAssertTrue(AetherPlaybackLifecyclePolicy.shouldRecoverOnTransportCommand(
            hasReloadableSession: true,
            needsForegroundReload: false,
            engineNeedsSessionRecovery: false,
            sawMediaServicesReset: false,
            engineState: .idle
        ))
        XCTAssertTrue(AetherPlaybackLifecyclePolicy.shouldRecoverOnTransportCommand(
            hasReloadableSession: true,
            needsForegroundReload: false,
            engineNeedsSessionRecovery: false,
            sawMediaServicesReset: false,
            engineState: .error("Failed")
        ))
        XCTAssertFalse(AetherPlaybackLifecyclePolicy.shouldRecoverOnTransportCommand(
            hasReloadableSession: true,
            needsForegroundReload: false,
            engineNeedsSessionRecovery: false,
            sawMediaServicesReset: false,
            engineState: .paused
        ))
    }

    func testMPVScreensaverAndMediaResetRecoveryPolicy() {
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.isPausedWhenResigningActive(
            hasMPV: true,
            isPlayerPlaying: false,
            mpvIsPaused: true,
            isPlayerEnded: false
        ))
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.isPausedWhenResigningActive(
            hasMPV: true,
            isPlayerPlaying: true,
            mpvIsPaused: false,
            isPlayerEnded: false
        ))

        // Active Control Center / Siri or short paused interruption does not restore.
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.shouldRestoreAfterInactiveResign(
            hasMPV: true,
            isApplicationBackgrounded: false,
            lifecycleRestorePending: false,
            sawMediaServicesReset: false,
            sawInactivePlaybackFailure: false,
            isPlayerEnded: false,
            wasPausedAtResign: false,
            inactiveDuration: 180
        ))
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.shouldRestoreAfterInactiveResign(
            hasMPV: true,
            isApplicationBackgrounded: false,
            lifecycleRestorePending: false,
            sawMediaServicesReset: false,
            sawInactivePlaybackFailure: false,
            isPlayerEnded: false,
            wasPausedAtResign: true,
            inactiveDuration: 3
        ))

        // Paused through tvOS screensaver (>= 15s), media reset, or inactive failure restores cleanly.
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.shouldRestoreAfterInactiveResign(
            hasMPV: true,
            isApplicationBackgrounded: false,
            lifecycleRestorePending: false,
            sawMediaServicesReset: false,
            sawInactivePlaybackFailure: false,
            isPlayerEnded: false,
            wasPausedAtResign: true,
            inactiveDuration: MPVPlaybackLifecyclePolicy.pausedInactiveRestoreThreshold
        ))
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.shouldRestoreAfterInactiveResign(
            hasMPV: true,
            isApplicationBackgrounded: false,
            lifecycleRestorePending: false,
            sawMediaServicesReset: true,
            sawInactivePlaybackFailure: false,
            isPlayerEnded: false,
            wasPausedAtResign: true,
            inactiveDuration: 1
        ))
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.shouldRestoreAfterInactiveResign(
            hasMPV: true,
            isApplicationBackgrounded: false,
            lifecycleRestorePending: false,
            sawMediaServicesReset: false,
            sawInactivePlaybackFailure: true,
            isPlayerEnded: false,
            wasPausedAtResign: true,
            inactiveDuration: 1
        ))

        XCTAssertTrue(MPVPlaybackLifecyclePolicy.shouldReloadStreamInsteadOfSeek(
            sawMediaServicesReset: true,
            hasError: false,
            reachedUnexpectedEOF: false
        ))
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.shouldReloadStreamInsteadOfSeek(
            sawMediaServicesReset: false,
            hasError: true,
            reachedUnexpectedEOF: false
        ))
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.shouldReloadStreamInsteadOfSeek(
            sawMediaServicesReset: false,
            hasError: false,
            reachedUnexpectedEOF: true
        ))
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.shouldReloadStreamInsteadOfSeek(
            sawMediaServicesReset: false,
            hasError: false,
            reachedUnexpectedEOF: false,
            isLiveStream: true
        ))
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.shouldReloadStreamInsteadOfSeek(
            sawMediaServicesReset: false,
            hasError: false,
            reachedUnexpectedEOF: false
        ))
    }

    func testMPVImplausibleEndJumpStillCaughtForFiles() {
        // A film reporting its final-frame time from 20:00 into a 2 h runtime.
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.isImplausibleEndJump(
            positionMs: 7_195_000,
            previousPositionMs: 1_200_000,
            referenceDurationMs: 7_200_000,
            isLiveStream: false
        ))
        // An ordinary 10 s skip near the end is not one.
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.isImplausibleEndJump(
            positionMs: 7_196_000,
            previousPositionMs: 7_186_000,
            referenceDurationMs: 7_200_000,
            isLiveStream: false
        ))
    }

    func testMPVEndJumpTheViewerAskedForIsNotImplausible() {
        func isImplausible(requested: Int64?) -> Bool {
            MPVPlaybackLifecyclePolicy.isImplausibleEndJump(
                positionMs: 7_199_000,
                previousPositionMs: 1_200_000,
                requestedPositionMs: requested,
                referenceDurationMs: 7_200_000,
                isLiveStream: false
            )
        }
        XCTAssertFalse(isImplausible(requested: 7_199_000))
        // An older seek, to somewhere else, does not explain the end.
        XCTAssertTrue(isImplausible(requested: 600_000))
        XCTAssertTrue(isImplausible(requested: nil))
    }

    func testMPVImplausibleEndJumpNeverAppliesToLiveStreams() {
        // A live MPEG-TS channel whose clock wrapped: 194 s -> 95,243 s.
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.isImplausibleEndJump(
            positionMs: 95_243_530,
            previousPositionMs: 194_133,
            referenceDurationMs: 95_243_600,
            isLiveStream: true
        ))
        // The same numbers on a file would still count as a jump.
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.isImplausibleEndJump(
            positionMs: 95_243_530,
            previousPositionMs: 194_133,
            referenceDurationMs: 95_243_600,
            isLiveStream: false
        ))
    }

    func testMPVBufferedBarEndsWhereTheCacheReaches() {
        // 16:01 played, cache up to 16:05: the bar ends at 16:05, not at 32:06.
        XCTAssertEqual(MPVBufferedPosition.endMs(positionMs: 961_000, cacheEndMs: 965_500), 965_500)
        // During a seek mpv has no cache end yet, or still the old one: the playhead.
        XCTAssertEqual(MPVBufferedPosition.endMs(positionMs: 993_000, cacheEndMs: nil), 993_000)
        XCTAssertEqual(MPVBufferedPosition.endMs(positionMs: 993_000, cacheEndMs: 965_500), 993_000)
    }

    func testMPVLifecycleRestoreWaitsForActiveAppAndSettledDisplay() {
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.canIssueRestore(
            pending: true,
            applicationIsActive: false,
            displayIsSafe: true
        ))
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.canIssueRestore(
            pending: true,
            applicationIsActive: true,
            displayIsSafe: false
        ))
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.canIssueRestore(
            pending: true,
            applicationIsActive: true,
            displayIsSafe: true
        ))
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.canIssueRestore(
            pending: false,
            applicationIsActive: true,
            displayIsSafe: true
        ))
    }

    func testMPVLifecycleRestorePlansTargetSeekAndPreservesPauseIntent() {
        let plan = MPVPlaybackLifecyclePolicy.restorePlan(
            targetPositionMs: 80_000,
            currentPositionMs: 130_000,
            watchPartyControlled: false,
            reachedEOF: false,
            shouldResume: false
        )
        XCTAssertEqual(plan.seekTargetMs, 80_000)
        XCTAssertFalse(plan.shouldResume)

        let alreadyAtTarget = MPVPlaybackLifecyclePolicy.restorePlan(
            targetPositionMs: 80_000,
            currentPositionMs: 80_500,
            watchPartyControlled: false,
            reachedEOF: false,
            shouldResume: true
        )
        XCTAssertNil(alreadyAtTarget.seekTargetMs)
        XCTAssertTrue(alreadyAtTarget.shouldResume)

        let watchPartyRestore = MPVPlaybackLifecyclePolicy.restorePlan(
            targetPositionMs: 80_000,
            currentPositionMs: 80_500,
            watchPartyControlled: true,
            reachedEOF: false,
            shouldResume: true
        )
        XCTAssertEqual(watchPartyRestore.seekTargetMs, 80_000)
        XCTAssertFalse(watchPartyRestore.shouldResume)
    }

    func testMPVExplicitTransportInputUpdatesIntentWhileRestoreWaitsForDisplay() {
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.updatingSavedPlayIntent(
            currentIntent: true,
            restoreIsPending: true,
            playWasRequested: false
        ))
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.updatingSavedPlayIntent(
            currentIntent: false,
            restoreIsPending: true,
            playWasRequested: true
        ))
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.updatingSavedPlayIntent(
            currentIntent: true,
            restoreIsPending: false,
            playWasRequested: false
        ))
    }

    func testMPVLateLifecycleRecoveryClearsOnlyItsRestoreFailure() {
        XCTAssertTrue(MPVPlaybackLifecyclePolicy.hasRecovered(
            targetPositionMs: 80_000,
            durationIsAvailable: true,
            currentPositionMs: 84_000,
            reachedEOF: false
        ))
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.hasRecovered(
            targetPositionMs: 80_000,
            durationIsAvailable: true,
            currentPositionMs: 86_000,
            reachedEOF: false
        ))
        XCTAssertFalse(MPVPlaybackLifecyclePolicy.hasRecovered(
            targetPositionMs: 80_000,
            durationIsAvailable: true,
            currentPositionMs: 80_000,
            reachedEOF: true
        ))

        let combinedError = "Decoder warning\n\(MPVPlaybackLifecyclePolicy.restoreFailureMessage)"
        XCTAssertEqual(
            MPVPlaybackLifecyclePolicy.removingRestoreFailure(from: combinedError),
            "Decoder warning"
        )
        XCTAssertNil(MPVPlaybackLifecyclePolicy.removingRestoreFailure(
            from: MPVPlaybackLifecyclePolicy.restoreFailureMessage
        ))
    }

    @MainActor
    func testFailedStartupRetryPublishesErrorWithoutSourceWatchdog() {
        let coordinator = PlaybackSessionCoordinator(aetherControllerFactory: { nil }, engineSettingProvider: { "AetherEngine" }, loadDispatcher: { _, _, _ in XCTFail("Failed startup must not dispatch a load") })
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        model.reloadCurrentStream = { _, _ in XCTFail("Initialization error must not switch sources"); return nil }
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie")!))
        XCTAssertEqual(model.playbackStartupError, coordinator.lastLoadError)
        model.retryPlaybackStartup()
        XCTAssertNotNil(model.playbackStartupError)
        XCTAssertNil(model.loadWatchdogTask)
        XCTAssertEqual(model.status, .error("AetherEngine is unavailable on this device."))
        model.shutdown()
    }

    @MainActor
    func testCoordinatorFallsBackToMPVWhenAetherCannotInitialize() {
        let coordinator = PlaybackSessionCoordinator(aetherControllerFactory: { nil }, engineSettingProvider: { "Auto" }, loadDispatcher: { _, _, _ in })
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "file:///local/movie.mkv")!))

        XCTAssertEqual(coordinator.activeBackend, .mpv)
        XCTAssertNil(coordinator.aetherController)
        XCTAssertTrue(coordinator.lastPolicyReason.contains("Using MPVKit"))
    }

    @MainActor
    func testCoordinatorFallsBackToMPVWhenAetherCannotInitializeOnRemoteHTTPS() {
        let coordinator = PlaybackSessionCoordinator(aetherControllerFactory: { nil }, engineSettingProvider: { "Auto" }, loadDispatcher: { _, _, _ in })
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.com/movie.mkv")!))

        XCTAssertEqual(coordinator.activeBackend, .mpv)
        XCTAssertNil(coordinator.aetherController)
        XCTAssertNil(coordinator.lastLoadError)
    }

    @MainActor
    func testCoordinatorDoesNotConstructAetherForForcedMPV() {
        var constructionCount = 0
        let coordinator = PlaybackSessionCoordinator(aetherControllerFactory: {
            constructionCount += 1
            return nil
        }, engineSettingProvider: { "MPVKit" }, loadDispatcher: { _, _, _ in })
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "file:///local/movie.mkv")!))

        XCTAssertEqual(constructionCount, 0)
        XCTAssertEqual(coordinator.activeBackend, .mpv)
        XCTAssertNil(coordinator.aetherController)
    }

    @MainActor
    func testCoordinatorUsesMPVWhenForcedMPVOnRemoteHTTPS() {
        let coordinator = PlaybackSessionCoordinator(aetherControllerFactory: { AetherPlaybackController() }, engineSettingProvider: { "MPVKit" }, loadDispatcher: { _, _, _ in })
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.com/movie.mkv")!))

        XCTAssertEqual(coordinator.activeBackend, .mpv)
        XCTAssertNil(coordinator.aetherController)
    }

    @MainActor
    func testExplicitAetherFailureIsRecoverable() {

        let coordinator = PlaybackSessionCoordinator(aetherControllerFactory: { nil }, engineSettingProvider: { "AetherEngine" }, loadDispatcher: { _, _, _ in })
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.com/movie.mkv")!))

        XCTAssertEqual(coordinator.activeBackend, .aether)
        XCTAssertEqual(coordinator.lastLoadError, "AetherEngine is unavailable on this device.")
        XCTAssertFalse(coordinator.activeEngine === coordinator.mpvController)
        coordinator.activeEngine.playPlayback()
        XCTAssertFalse(coordinator.activeEngine.isPlayerPlaying)
    }

    @MainActor
    func testRetryReconnectsReplacementAndRejectsOldTerminalCallback() throws {
        let first = try XCTUnwrap(AetherPlaybackController())
        let second = try XCTUnwrap(AetherPlaybackController())
        var creations = 0
        var loaded: [PlayerBackendKind] = []
        let coordinator = PlaybackSessionCoordinator(aetherControllerFactory: {
            creations += 1
            return creations == 1 ? first : second
        }, engineSettingProvider: { "Auto" }, loadDispatcher: { _, backend, _ in loaded.append(backend) })
        var latestHost: AetherPlaybackController?
        coordinator.onAetherControllerChanged = { latestHost = $0 }
        defer { coordinator.stopAll() }
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/movie")!))
        let oldFailure = first.onTerminalError
        coordinator.retryLastLoad()
        XCTAssertTrue(latestHost === second)
        oldFailure?("stale failure")
        XCTAssertEqual(loaded, [.aether, .aether])
        XCTAssertEqual(coordinator.activeBackend, .aether)
    }

    @MainActor
    func testLoadErrorClearAndDelayedAetherCallbackAreGenerationScoped() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { "AetherEngine" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer { coordinator.stopAll() }

        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/first")!))
        let firstGeneration = coordinator.loadGeneration
        let delayedTerminalError = aether.onTerminalError

        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/second")!))
        let currentGeneration = coordinator.loadGeneration
        XCTAssertGreaterThan(currentGeneration, firstGeneration)

        delayedTerminalError?("stale terminal error")
        XCTAssertNil(coordinator.lastLoadError)

        aether.onTerminalError?("current terminal error")
        XCTAssertEqual(coordinator.lastLoadError, "current terminal error")
        XCTAssertEqual(model.status, .error("current terminal error"))
        XCTAssertFalse(coordinator.clearLoadErrorAfterVerifiedRecovery(generation: firstGeneration))
        XCTAssertEqual(coordinator.lastLoadError, "current terminal error")

        XCTAssertTrue(coordinator.clearLoadErrorAfterVerifiedRecovery(generation: currentGeneration))
        XCTAssertNil(coordinator.lastLoadError)
        XCTAssertEqual(model.status, .buffering)
    }

    @MainActor
    func testInitialLoadWatchdogArmsWhenReloadCallbackIsInstalledFirst() {
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        model.reloadCurrentStream = { _, _ in nil }

        model.load(
            url: URL(fileURLWithPath: "/tmp/startup-watchdog.mkv"),
            meta: NuvioMeta(id: "tt1234567", name: "Startup test", type: "movie"),
            subtitle: "",
            resumeFrom: nil
        )

        XCTAssertNotNil(model.loadWatchdogTask)
        model.shutdown()
    }

    @MainActor
    func testUnstartedVODWatchdogRearmsAfterAetherToMPVHandoff() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer { model.shutdown() }
        model.reloadCurrentStream = { _, _ in nil }
        model.load(
            url: URL(fileURLWithPath: "/tmp/vod-handoff-watchdog.mkv"),
            meta: NuvioMeta(id: "tt7654321", name: "Handoff test", type: "movie"),
            subtitle: "",
            resumeFrom: nil
        )
        let oldWatchdog = try XCTUnwrap(model.loadWatchdogTask)
        let initialGeneration = coordinator.loadGeneration

        coordinator.handoffToMPV(reason: "startup test", resumeSeconds: 0)

        let currentWatchdog = try XCTUnwrap(model.loadWatchdogTask)
        XCTAssertGreaterThan(coordinator.loadGeneration, initialGeneration)
        XCTAssertTrue(oldWatchdog.isCancelled)
        XCTAssertFalse(currentWatchdog.isCancelled)
    }

    @MainActor
    func testActionPlaybackDoesNotArmSourceWatchdog() {
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer { model.shutdown() }
        model.reloadCurrentStream = { _, _ in
            XCTFail("Action playback must never request another source")
            return nil
        }
        model.load(
            url: URL(fileURLWithPath: "/tmp/action-confirmation.mp4"),
            meta: NuvioMeta(id: "tt-action-watchdog", name: "Episode", type: "series"),
            subtitle: "S1 · E1",
            resumeFrom: 600,
            isActionPlaybackSession: true
        )

        XCTAssertNil(model.loadWatchdogTask)
        XCTAssertNil(coordinator.playbackCompletionTracker)
    }

    func testVMErrorRecoveryNeedsMultipleAdvancingSamplesAndHalfSecond() {
        var progress = PlayerErrorRecoveryProgress(position: 40, uptime: 100)
        XCTAssertFalse(progress.observe(position: 40, uptime: 100.25))
        XCTAssertFalse(progress.observe(position: 40.25, uptime: 100.25))
        XCTAssertTrue(progress.observe(position: 40.5, uptime: 100.5))

        var singleJump = PlayerErrorRecoveryProgress(position: 40, uptime: 100)
        XCTAssertFalse(singleJump.observe(position: 40.75, uptime: 100.75))
    }

    @MainActor
    func testRetryConstructsAetherOnceAndStopPreventsRestart() {
        var constructionCount = 0
        let coordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: {
                constructionCount += 1
                return nil
            },
            engineSettingProvider: { "AetherEngine" },
            loadDispatcher: { _, _, _ in }
        )
        let request = PlaybackLoadRequest(videoURL: URL(string: "https://example.com/movie.mkv")!)

        coordinator.load(request)
        XCTAssertEqual(constructionCount, 1)
        coordinator.retryLastLoad()
        XCTAssertEqual(constructionCount, 2)
        coordinator.stopAll()
        coordinator.retryLastLoad()
        XCTAssertEqual(constructionCount, 2)
    }

    @MainActor
    func testRetryForForcedMPVNeverConstructsAether() {
        var constructionCount = 0
        let coordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: {
                constructionCount += 1
                return nil
            },
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "file:///local/movie.mkv")!))
        coordinator.retryLastLoad()
        XCTAssertEqual(constructionCount, 0)
        XCTAssertEqual(coordinator.activeBackend, .mpv)
    }

    @MainActor
    func testMPVControllerSupportsScrubThumbnailsAndTrickplay() async {
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let request = PlaybackLoadRequest(
            videoURL: URL(string: "https://example.com/anime.mkv")!,
            canonicalMediaKey: "canon_anime_s1e1"
        )
        coordinator.load(request)
        XCTAssertEqual(coordinator.activeBackend, .mpv)

        let mpvVC = coordinator.mpvController
        XCTAssertTrue(mpvVC.supportsScrubThumbnails)

        final class MockTrickplayProvider: TrickplayProviding, @unchecked Sendable {
            func thumbnail(at seconds: Double) async -> CGImage? {
                let colorSpace = CGColorSpaceCreateDeviceRGB()
                var pixel: UInt32 = 0xFF0000FF
                let context = CGContext(
                    data: &pixel,
                    width: 1,
                    height: 1,
                    bitsPerComponent: 8,
                    bytesPerRow: 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
                return context?.makeImage()
            }
        }

        let provider = MockTrickplayProvider()
        coordinator.setExternalTrickplayProvider(provider)

        let thumb = await mpvVC.cachedScrubThumbnail(atSeconds: 42.0, duration: 1200.0)
        XCTAssertNotNil(thumb, "MPV controller should look up external trickplay thumbnail")

        let viewModel = PlayerViewModel(sessionCoordinator: coordinator)
        XCTAssertEqual(viewModel.activeEngineKind, .mpv)
    }

    @MainActor
    func testAetherControllerSupportsScrubThumbnailsWhenHybridDiskCacheActive() throws {
        guard let aetherVC = AetherPlaybackController() else {
            throw XCTSkip("AetherPlaybackController unavailable in current test environment")
        }
        let localCacheRequest = PlaybackLoadRequest(
            videoURL: URL(string: "http://127.0.0.1:54321/stream/test-session-id")!,
            canonicalMediaKey: "canon_test_movie"
        )
        aetherVC.load(localCacheRequest, generation: 1)
        XCTAssertTrue(
            aetherVC.supportsScrubThumbnails,
            "Aether controller must report supportsScrubThumbnails = true when stream is backed by local hybrid disk cache"
        )
    }

    func testLiveStreamFailoverRetriesCurrentURLOnceBeforeExcludingIt() {
        let url = "https://sports.example/live.m3u8"
        let first = LiveStreamFailoverPolicy.decide(
            isLive: true,
            currentURL: url,
            retriedURLs: [],
            failedURLs: []
        )
        XCTAssertTrue(first.retryCurrent)
        XCTAssertEqual(first.exclusions, [])
        XCTAssertEqual(first.retriedURLs, [url])
        XCTAssertEqual(first.failedURLs, [])

        let second = LiveStreamFailoverPolicy.decide(
            isLive: true,
            currentURL: url,
            retriedURLs: first.retriedURLs,
            failedURLs: first.failedURLs
        )
        XCTAssertFalse(second.retryCurrent)
        XCTAssertEqual(Set(second.exclusions), [url])
        XCTAssertEqual(second.failedURLs, [url])

        // A brief successful start must not erase the one-retry decision. If
        // the same URL fails again in this playback session, it stays excluded.
        let afterBriefStart = LiveStreamFailoverPolicy.decide(
            isLive: true,
            currentURL: url,
            retriedURLs: second.retriedURLs,
            failedURLs: second.failedURLs
        )
        XCTAssertFalse(afterBriefStart.retryCurrent)
        XCTAssertEqual(Set(afterBriefStart.exclusions), [url])
    }

    func testNonLiveFailoverExcludesCurrentURLImmediately() {
        let url = "https://movies.example/title.mkv"
        let decision = LiveStreamFailoverPolicy.decide(
            isLive: false,
            currentURL: url,
            retriedURLs: [],
            failedURLs: []
        )
        XCTAssertFalse(decision.retryCurrent)
        XCTAssertEqual(Set(decision.exclusions), [url])
        XCTAssertEqual(decision.retriedURLs, [])
        XCTAssertEqual(decision.failedURLs, [url])
    }

    func testPlaybackBackendPolicyRoutesHLSToAether() {
        let input = PlaybackBackendPolicy.Input(
            urlString: "https://live.stream.test/master.m3u8",
            engineSetting: .auto,
            requiresMPVAudioControls: false,
            assMode: .off,
            isLiveStream: true
        )
        let result = PlaybackBackendPolicy.resolve(input)
        XCTAssertEqual(result.backend, .aether)
        XCTAssertFalse(result.allowAutomaticFallback)
    }

    func testRemoteHLSCannotBeForcedThroughMPVOnlyFeatures() {
        for setting in [PlayerEngineSetting.auto, .mpv, .aether] {
            let result = PlaybackBackendPolicy.resolve(.init(
                urlString: "https://example.test/hls/channel/index.m3u8?token=abc",
                separateAudioURL: "https://example.test/audio.aac",
                engineSetting: setting,
                requiresMPVAudioControls: true,
                assMode: .scale,
                isAnime: true,
                isLiveStream: true
            ))
            XCTAssertEqual(result.backend, .aether)
            XCTAssertFalse(result.allowAutomaticFallback)
        }
        XCTAssertTrue(PlaybackBackendPolicy.mpvSupportsURL("https://example.test/movie.mp4"))
        XCTAssertTrue(PlaybackBackendPolicy.mpvSupportsURL("https://example.test/channel.ts"))
        for url in ["https://example.test/hls/channel.ts", "https://example.test/m3u/movie.mp4?name=x.m3u8"] {
            XCTAssertTrue(PlaybackBackendPolicy.mpvSupportsURL(url))
            let result = PlaybackBackendPolicy.resolve(.init(
                urlString: url, engineSetting: .mpv,
                requiresMPVAudioControls: false, assMode: .off
            ))
            XCTAssertEqual(result.backend, .mpv)
        }
        XCTAssertFalse(PlaybackBackendPolicy.mpvSupportsURL("https://example.test/CHANNEL.M3U8"))
    }

    @MainActor
    func testRemoteHLSRejectsStartupAndExplicitMPVHandoffs() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        var dispatched: [PlayerBackendKind] = []
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, backend, _ in dispatched.append(backend) }
        )
        defer { coordinator.stopAll() }
        coordinator.load(PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/channel.m3u8")!,
            isLiveStream: true
        ))
        XCTAssertFalse(coordinator.requestLiveStartupFallback(generation: coordinator.loadGeneration))
        coordinator.handoffToMPV(reason: "Audio amplification", resumeSeconds: nil)
        XCTAssertEqual(coordinator.activeBackend, .aether)
        XCTAssertEqual(dispatched, [.aether])
        aether.onTerminalError?("Live reconnect attempts exhausted")
        XCTAssertEqual(coordinator.activeBackend, .aether)
        XCTAssertEqual(coordinator.lastLoadError, "Live reconnect attempts exhausted")
    }

    @MainActor
    func testProxiedHLSOriginPreventsMPVHandoff() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, _, _ in }
        )
        defer { coordinator.stopAll() }
        var request = PlaybackLoadRequest(videoURL: URL(string: "http://127.0.0.1:8080/stream")!)
        request.httpHeaderSourceURL = URL(string: "https://example.test/channel.m3u8")!
        coordinator.load(request)
        aether.onTerminalError?("Playlist unavailable")
        XCTAssertEqual(coordinator.activeBackend, .aether)
        XCTAssertEqual(coordinator.lastLoadError, "Playlist unavailable")
    }

    func testPlaybackBackendPolicyRoutesDirectTSToAether() {
        let input = PlaybackBackendPolicy.Input(
            urlString: "http://live.iptv.test/stream.ts",
            engineSetting: .auto,
            requiresMPVAudioControls: false,
            assMode: .off,
            isLiveStream: true
        )
        let result = PlaybackBackendPolicy.resolve(input)
        XCTAssertEqual(result.backend, .aether)
        XCTAssertTrue(result.allowAutomaticFallback)
    }

    func testPlaybackBackendPolicyRoutesSportsStreamToAether() {
        let input = PlaybackBackendPolicy.Input(
            urlString: "http://streamed.pk/api/live/stream",
            engineSetting: .auto,
            requiresMPVAudioControls: false,
            assMode: .off,
            isSports: true
        )
        let result = PlaybackBackendPolicy.resolve(input)
        XCTAssertEqual(result.backend, .aether)
    }

    func testPlaybackBackendPolicyRoutesSegmentHeadersToAether() {
        let input = PlaybackBackendPolicy.Input(
            urlString: "http://127.0.0.1/stream",
            engineSetting: .auto,
            requiresMPVAudioControls: false,
            assMode: .off,
            httpHeaders: ["Referer": "https://streamed.pk"]
        )
        let result = PlaybackBackendPolicy.resolve(input)
        XCTAssertEqual(result.backend, .aether)
    }

    func testMPVHTTPHeaderOptionsExtractAndEscapeHeaders() {
        let options = MPVHTTPHeaderOptions(headers: [
            "uSeR-aGeNt": "TrailerClient/1.0",
            "ReFeReR": "https://example.test/embed",
            "X-Trailer": "one,two\\three",
            "Empty": ""
        ])

        XCTAssertEqual(options.userAgent, "TrailerClient/1.0")
        XCTAssertEqual(options.referrer, "https://example.test/embed")
        XCTAssertEqual(options.headerFields, "X-Trailer: one\\,two\\three")
    }

    func testMPVHTTPHeaderOptionsResetMissingValues() {
        let options = MPVHTTPHeaderOptions(headers: [
            "Referer": "",
            "User-Agent": "",
            "Authorization": "Bearer token"
        ])

        XCTAssertEqual(options.userAgent, "libmpv")
        XCTAssertEqual(options.referrer, "")
        XCTAssertEqual(options.headerFields, "Authorization: Bearer token")
    }

    func testAISubtitleSettingsMigratesRetiredModelToSupportedDefault() {
        XCTAssertEqual(
            AISubtitleTranslationSettings.normalizedModel("gemini-2.0-flash"),
            AISubtitleTranslationSettings.defaultModel
        )
        XCTAssertEqual(
            AISubtitleTranslationSettings.normalizedModel("gemini-3.5-flash-lite"),
            "gemini-3.5-flash-lite"
        )
        XCTAssertEqual(
            AISubtitleTranslationSettings.normalizedModel("gemma-4-26b-a4b-it"),
            "gemma-4-26b-a4b-it"
        )
        XCTAssertEqual(
            AISubtitleTranslationSettings.normalizedModel("gemma-3-27b-it"),
            AISubtitleTranslationSettings.defaultModel
        )
    }

    func testGeminiTranslatorSendsKeyInHeaderRatherThanURL() async throws {
        GeminiURLProtocolStub.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test-api-key")
            let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
            XCTAssertTrue(components.queryItems?.isEmpty ?? true)
            XCTAssertEqual(request.httpMethod, "POST")
            let requestBody = try XCTUnwrap(GeminiURLProtocolStub.body(from: request))
            let requestJSON = try XCTUnwrap(
                JSONSerialization.jsonObject(with: requestBody) as? [String: Any]
            )
            let generationConfig = try XCTUnwrap(requestJSON["generationConfig"] as? [String: Any])
            let thinkingConfig = try XCTUnwrap(generationConfig["thinkingConfig"] as? [String: Any])
            XCTAssertEqual(thinkingConfig["thinkingLevel"] as? String, "minimal")
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(#"{"candidates":[{"content":{"parts":[{"text":"Hei"}]}}]}"#.utf8))
        }
        defer { GeminiURLProtocolStub.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiURLProtocolStub.self]
        let translated = try await GeminiSubtitleTranslator.translate(
            "Hello",
            to: "Norwegian",
            model: AISubtitleTranslationSettings.defaultModel,
            apiKey: "test-api-key",
            session: URLSession(configuration: configuration)
        )

        XCTAssertEqual(translated, "Hei")
    }

    func testGeminiBatchTranslatorPreservesCueIDs() async throws {
        GeminiURLProtocolStub.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test-api-key")
            let requestBody = try XCTUnwrap(GeminiURLProtocolStub.body(from: request))
            let requestJSON = try XCTUnwrap(
                JSONSerialization.jsonObject(with: requestBody) as? [String: Any]
            )
            let generationConfig = try XCTUnwrap(requestJSON["generationConfig"] as? [String: Any])
            let thinkingConfig = try XCTUnwrap(generationConfig["thinkingConfig"] as? [String: Any])
            XCTAssertEqual(thinkingConfig["thinkingLevel"] as? String, "minimal")
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let payload = #"{"candidates":[{"content":{"parts":[{"text":"[{\"id\":7,\"text\":\"Hei\"},{\"id\":9,\"text\":\"Ha det\"}]"}]}}]}"#
            return (response, Data(payload.utf8))
        }
        defer { GeminiURLProtocolStub.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiURLProtocolStub.self]
        let translated = try await GeminiSubtitleTranslator.translateBatch(
            [
                .init(id: 7, text: "Hello"),
                .init(id: 9, text: "Goodbye"),
            ],
            to: "Norwegian",
            model: AISubtitleTranslationSettings.defaultModel,
            apiKey: "test-api-key",
            session: URLSession(configuration: configuration)
        )

        XCTAssertEqual(translated, [7: "Hei", 9: "Ha det"])
    }

    func testGemma4BatchAvoidsUnsupportedStructuredOutputAndFiltersThoughts() async throws {
        GeminiURLProtocolStub.handler = { request in
            XCTAssertTrue(request.url?.absoluteString.contains("gemma-4-26b-a4b-it:generateContent") == true)
            let requestBody = try XCTUnwrap(GeminiURLProtocolStub.body(from: request))
            let requestJSON = try XCTUnwrap(
                JSONSerialization.jsonObject(with: requestBody) as? [String: Any]
            )
            let generationConfig = try XCTUnwrap(requestJSON["generationConfig"] as? [String: Any])
            XCTAssertNil(generationConfig["responseMimeType"])
            XCTAssertEqual(generationConfig["temperature"] as? Double, 1.0)
            XCTAssertEqual(generationConfig["topP"] as? Double, 0.95)
            XCTAssertEqual(generationConfig["topK"] as? Int, 64)
            let thinkingConfig = try XCTUnwrap(generationConfig["thinkingConfig"] as? [String: Any])
            XCTAssertEqual(thinkingConfig["thinkingLevel"] as? String, "minimal")

            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let payload = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"internal"},{"text":"```json\n[{\"id\":7,\"text\":\"Hei\"}]\n```"}]}}]}"#
            return (response, Data(payload.utf8))
        }
        defer { GeminiURLProtocolStub.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiURLProtocolStub.self]
        let translated = try await GeminiSubtitleTranslator.translateBatch(
            [.init(id: 7, text: "Hello")],
            to: "Norwegian",
            model: "gemma-4-26b-a4b-it",
            apiKey: "test-api-key",
            session: URLSession(configuration: configuration)
        )

        XCTAssertEqual(translated, [7: "Hei"])
    }

    func testOpenRouterBatchTranslatorDisablesReasoningForOptionalModelsAndPreservesCueIDs() async throws {
        GeminiURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-api-key")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-goog-api-key"))
            XCTAssertEqual(request.httpMethod, "POST")
            let requestBody = try XCTUnwrap(GeminiURLProtocolStub.body(from: request))
            let requestJSON = try XCTUnwrap(
                JSONSerialization.jsonObject(with: requestBody) as? [String: Any]
            )
            let reasoning = try XCTUnwrap(requestJSON["reasoning"] as? [String: Any])
            XCTAssertEqual(reasoning["enabled"] as? Bool, false)
            XCTAssertNil(reasoning["effort"])
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let payload = #"{"choices":[{"message":{"content":"```json\n[{\"id\":7,\"text\":\"Hei\"},{\"id\":9,\"text\":\"Ha det\"}]\n```"}}]}"#
            return (response, Data(payload.utf8))
        }
        defer { GeminiURLProtocolStub.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiURLProtocolStub.self]
        XCTAssertEqual(
            OpenRouterSubtitleTranslator.batchOutputTokenLimit(
                for: [.init(id: 7, text: "Hello"), .init(id: 9, text: "Goodbye")]
            ),
            512
        )
        for model in [
            "qwen/qwen3.7-flash",
            "google/gemini-2.5-flash",
            "anthropic/claude-haiku-4.5",
        ] {
            let translated = try await OpenRouterSubtitleTranslator.translateBatch(
                [
                    .init(id: 7, text: "Hello"),
                    .init(id: 9, text: "Goodbye"),
                ],
                to: "Norwegian",
                model: model,
                apiKey: "test-api-key",
                session: URLSession(configuration: configuration)
            )

            XCTAssertEqual(translated, [7: "Hei", 9: "Ha det"])
        }
    }

    func testOpenRouterBatchTranslatorUsesMinimalReasoningForModelsWithMandatoryReasoning() async throws {
        GeminiURLProtocolStub.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-api-key")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-goog-api-key"))
            XCTAssertEqual(request.httpMethod, "POST")
            let requestBody = try XCTUnwrap(GeminiURLProtocolStub.body(from: request))
            let requestJSON = try XCTUnwrap(
                JSONSerialization.jsonObject(with: requestBody) as? [String: Any]
            )
            let reasoning = try XCTUnwrap(requestJSON["reasoning"] as? [String: Any])
            XCTAssertEqual(reasoning["effort"] as? String, "minimal")
            XCTAssertNil(reasoning["enabled"])
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let payload = #"{"choices":[{"message":{"content":"```json\n[{\"id\":7,\"text\":\"Hei\"},{\"id\":9,\"text\":\"Ha det\"}]\n```"}}]}"#
            return (response, Data(payload.utf8))
        }
        defer { GeminiURLProtocolStub.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiURLProtocolStub.self]

        for model in [
            "google/gemini-3.8-flash",
            "google/gemini-3.7-flash",
            "google/gemini-3.5-flash",
            "google/gemini-2.5-pro",
            "google/gemini-4-carbon",
            "google/gemini-omni-1.2-flash",
            "openai/o3-mini",
            "deepseek/deepseek-r1",
        ] {
            let translated = try await OpenRouterSubtitleTranslator.translateBatch(
                [
                    .init(id: 7, text: "Hello"),
                    .init(id: 9, text: "Goodbye"),
                ],
                to: "Norwegian",
                model: model,
                apiKey: "test-api-key",
                session: URLSession(configuration: configuration)
            )

            XCTAssertEqual(translated, [7: "Hei", 9: "Ha det"])
        }
    }

    func testOpenRouterSubtitleTranslatorRetriesWithMinimalReasoningWhenReasoningIsMandatory() async throws {
        var attempts = 0
        GeminiURLProtocolStub.handler = { request in
            attempts += 1
            let requestBody = try XCTUnwrap(GeminiURLProtocolStub.body(from: request))
            let requestJSON = try XCTUnwrap(
                JSONSerialization.jsonObject(with: requestBody) as? [String: Any]
            )
            let reasoning = try XCTUnwrap(requestJSON["reasoning"] as? [String: Any])

            if attempts == 1 {
                XCTAssertEqual(reasoning["enabled"] as? Bool, false)
                XCTAssertNil(reasoning["effort"])
                let response = HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 400,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                let errorPayload = #"{"error":{"message":"Reasoning is mandatory for this endpoint and cannot be disabled."}}"#
                return (response, Data(errorPayload.utf8))
            } else {
                XCTAssertEqual(reasoning["effort"] as? String, "minimal")
                XCTAssertNil(reasoning["enabled"])
                let response = HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                let payload = #"{"choices":[{"message":{"content":"```json\n[{\"id\":12,\"text\":\"Hallo verden\"}]\n```"}}]}"#
                return (response, Data(payload.utf8))
            }
        }
        defer { GeminiURLProtocolStub.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiURLProtocolStub.self]

        let translated = try await OpenRouterSubtitleTranslator.translateBatch(
            [.init(id: 12, text: "Hello world")],
            to: "Norwegian",
            model: "custom-unlisted-reasoning-model",
            apiKey: "test-api-key",
            session: URLSession(configuration: configuration)
        )

        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(translated, [12: "Hallo verden"])
    }

    func testOpenRouterMandatoryReasoningDetection() {
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-3.8-flash"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-3.5-flash-lite"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("gemini-3.0-pro"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-2.5-pro"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-2.5-pro-preview"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-4-carbon"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-omni-1.2-flash"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-pro-latest"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-flash-latest"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("openai/o3-mini"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("deepseek/deepseek-r1"))
        XCTAssertTrue(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("moonshotai/kimi-k2-thinking"))

        XCTAssertFalse(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-2.5-flash"))
        XCTAssertFalse(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-2.5-flash-lite"))
        XCTAssertFalse(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("google/gemini-2.0-flash"))
        XCTAssertFalse(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("qwen/qwen3.7-flash"))
        XCTAssertFalse(OpenRouterSubtitleTranslator.requiresMandatoryReasoning("anthropic/claude-haiku-4.5"))
    }

    func testAISubtitleCachePersistsAndSeparatesTranslationSettings() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-subtitle-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let writer = AISubtitleTranslationCache(directory: directory)
        await writer.store(
            "Hei",
            for: "Hello",
            targetLanguage: "Norwegian",
            model: "Gemini:gemini-3.6-flash",
            stripHearingImpaired: true,
            profileScope: "profile-a"
        )

        let reader = AISubtitleTranslationCache(directory: directory)
        let cached = await reader.translation(
            for: "Hello",
            targetLanguage: "Norwegian",
            model: "Gemini:gemini-3.6-flash",
            stripHearingImpaired: true,
            profileScope: "profile-a"
        )
        let otherLanguage = await reader.translation(
            for: "Hello",
            targetLanguage: "German",
            model: "Gemini:gemini-3.6-flash",
            stripHearingImpaired: true,
            profileScope: "profile-a"
        )
        let otherProfile = await reader.translation(
            for: "Hello",
            targetLanguage: "Norwegian",
            model: "Gemini:gemini-3.6-flash",
            stripHearingImpaired: true,
            profileScope: "profile-b"
        )
        let otherProvider = await reader.translation(
            for: "Hello",
            targetLanguage: "Norwegian",
            model: "OpenRouter:gemini-3.6-flash",
            stripHearingImpaired: true,
            profileScope: "profile-a"
        )

        XCTAssertEqual(cached, "Hei")
        XCTAssertNil(otherLanguage)
        XCTAssertNil(otherProfile)
        XCTAssertNil(otherProvider)
    }

    func testAISubtitleCachePersistsACompletedBatch() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-subtitle-batch-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let writer = AISubtitleTranslationCache(directory: directory)
        await writer.store(
            [
                .init(translatedText: "Hei", source: "Hello"),
                .init(translatedText: "Ha det", source: "Goodbye"),
            ],
            targetLanguage: "Norwegian",
            model: "Gemini:gemini-3.6-flash",
            stripHearingImpaired: true,
            profileScope: "profile-a"
        )

        let reader = AISubtitleTranslationCache(directory: directory)
        let hello = await reader.translation(
            for: "Hello",
            targetLanguage: "Norwegian",
            model: "Gemini:gemini-3.6-flash",
            stripHearingImpaired: true,
            profileScope: "profile-a"
        )
        let goodbye = await reader.translation(
            for: "Goodbye",
            targetLanguage: "Norwegian",
            model: "Gemini:gemini-3.6-flash",
            stripHearingImpaired: true,
            profileScope: "profile-a"
        )

        XCTAssertEqual(hello, "Hei")
        XCTAssertEqual(goodbye, "Ha det")
    }

    @MainActor
    func testAISubtitleCleaningPreservesDialogue() {
        XCTAssertEqual(
            AISubtitleTranslationState.cleaned(
                "[MUSIC] Hello (door closes) ♪",
                stripHearingImpaired: true
            ),
            "Hello"
        )
        XCTAssertEqual(
            AISubtitleTranslationState.cleaned(
                #"{\an8}{\pos(640,480)}{\fnArial}{\c&H00FF00&}Hello {literal} world"#,
                stripHearingImpaired: false
            ),
            "Hello {literal} world"
        )
        XCTAssertEqual(
            AISubtitleTranslationState.cleaned(
                #"Visible {not an override} text {\i1}italic{\i0}."#,
                stripHearingImpaired: false
            ),
            "Visible {not an override} text italic."
        )
        XCTAssertEqual(
            AISubtitleTranslationState.cleaned(
                #"{\fnArial\rAltStyle\fad(100,200)}Styled text"#,
                stripHearingImpaired: false
            ),
            "Styled text"
        )
        XCTAssertEqual(
            AISubtitleTranslationState.cleaned(
                #"Unclosed {\fnArial and {unknown} remain"#,
                stripHearingImpaired: false
            ),
            #"Unclosed {\fnArial and {unknown} remain"#
        )
        XCTAssertEqual(
            AISubtitleTranslationState.cleaned(
                #"Keep {\caution} and {\bold text} visible"#,
                stripHearingImpaired: false
            ),
            #"Keep {\caution} and {\bold text} visible"#
        )
    }

    @MainActor
    func testAISubtitleNormalizedSourceIgnoresCueLayoutChangesAfterSeek() {
        XCTAssertEqual(
            AISubtitleTranslationState.normalizedSource("Welcome,\n  home!"),
            AISubtitleTranslationState.normalizedSource("Welcome, home!")
        )
    }

    func testAISubtitleBatchesRespectCueCountBudgetAndCueOrder() {
        let countLimited = (1...41).map { AISubtitleTranslationItem(id: $0, text: "Hi") }
        let byteLimited = [
            AISubtitleTranslationItem(id: 101, text: String(repeating: "a", count: 5_000)),
            AISubtitleTranslationItem(id: 102, text: String(repeating: "b", count: 5_000)),
            AISubtitleTranslationItem(id: 103, text: "After long cues"),
        ]

        let countBatches = AISubtitleBatching.batches(countLimited)
        let byteBatches = AISubtitleBatching.batches(byteLimited)

        XCTAssertEqual(countBatches.map(\.count), [40, 1])
        XCTAssertEqual(countBatches.flatMap { $0.map(\.id) }, countLimited.map(\.id))
        XCTAssertEqual(byteBatches.map { $0.map(\.id) }, [[101], [102, 103]])
        XCTAssertTrue(AISubtitleBatching.estimatedRequestBytes(for: byteLimited) > AISubtitleBatching.maximumEstimatedRequestBytes)
    }

    func testAISubtitleAdaptiveBufferRefillsAtLowWatermarkAndStopsAtHighWatermark() {
        XCTAssertFalse(
            AISubtitleAdaptiveBuffer.shouldRefill(
                nextUntranslatedStart: 121,
                sourceTime: 100
            )
        )
        XCTAssertTrue(
            AISubtitleAdaptiveBuffer.shouldRefill(
                nextUntranslatedStart: 120,
                sourceTime: 100
            )
        )
        XCTAssertTrue(
            AISubtitleAdaptiveBuffer.shouldRefill(
                nextUntranslatedStart: 95,
                sourceTime: 100
            )
        )
        XCTAssertTrue(
            AISubtitleAdaptiveBuffer.isInsideRefillWindow(
                cueStart: 160,
                sourceTime: 100
            )
        )
        XCTAssertFalse(
            AISubtitleAdaptiveBuffer.isInsideRefillWindow(
                cueStart: 160.01,
                sourceTime: 100
            )
        )
    }

    func testBatchResponseValidationRejectsMissingDuplicateAndMalformedIDs() async {
        let invalidResponses = [
            #"[{"id":7,"text":"Hei"}]"#,
            #"[{"id":7,"text":"Hei"},{"id":7,"text":"Hei igjen"}]"#,
            #"[{"id":99,"text":"Hei"},{"id":9,"text":"Ha det"}]"#,
            "not JSON",
        ]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiURLProtocolStub.self]
        defer { GeminiURLProtocolStub.handler = nil }

        for responseText in invalidResponses {
            GeminiURLProtocolStub.handler = { request in
                let response = HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                let payload: [String: Any] = [
                    "candidates": [["content": ["parts": [["text": responseText]]]]]
                ]
                return (response, try JSONSerialization.data(withJSONObject: payload))
            }

            do {
                _ = try await GeminiSubtitleTranslator.translateBatch(
                    [.init(id: 7, text: "Hello"), .init(id: 9, text: "Goodbye")],
                    to: "Norwegian",
                    model: AISubtitleTranslationSettings.defaultModel,
                    apiKey: "test-api-key",
                    session: URLSession(configuration: configuration)
                )
                XCTFail("Expected invalid batch response to be rejected")
            } catch let error as AISubtitleTranslationError {
                guard case .invalidResponse = error else {
                    return XCTFail("Unexpected translation error: \(error)")
                }
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testRetryPolicyHonorsRetryAfterAndStopsAfterFiveAttempts() {
        let throttled = AISubtitleTranslationError.service(
            statusCode: 429,
            message: "Too many requests",
            retryAfter: 17
        )
        let temporary = AISubtitleTranslationError.service(
            statusCode: 503,
            message: "Service unavailable",
            retryAfter: nil
        )

        XCTAssertEqual(AISubtitleRetryPolicy.retryAfter(from: "17"), 17)
        XCTAssertEqual(AISubtitleRetryPolicy.delay(for: throttled, completedAttempts: 1), 17)
        XCTAssertEqual(
            AISubtitleRetryPolicy.delay(
                for: temporary,
                completedAttempts: 1,
                jitterMultiplier: 1
            ),
            4
        )
        XCTAssertEqual(
            AISubtitleRetryPolicy.delay(
                for: temporary,
                completedAttempts: 1,
                jitterMultiplier: 0.85
            ),
            3.4
        )
        XCTAssertNotNil(AISubtitleRetryPolicy.delay(for: temporary, completedAttempts: 4))
        XCTAssertNil(AISubtitleRetryPolicy.delay(for: temporary, completedAttempts: 5))
    }

    func testTranslatorHonorsRetryAfterAndStopsAfterFiveTemporaryFailures() async {
        let attempts = RequestCounter()
        GeminiURLProtocolStub.handler = { request in
            attempts.increment()
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 503,
                httpVersion: nil,
                headerFields: ["Retry-After": "0"]
            )!
            return (response, Data(#"{"error":{"message":"temporary outage"}}"#.utf8))
        }
        defer { GeminiURLProtocolStub.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiURLProtocolStub.self]
        do {
            _ = try await AISubtitleTranslator.translate(
                "Hello",
                settings: aiSettings(model: "retry-test"),
                session: URLSession(configuration: configuration),
                pacer: AISubtitleRequestPacer(minimumSpacing: 0)
            )
            XCTFail("Expected retry exhaustion")
        } catch let error as AISubtitleTranslationError {
            guard case .service(let statusCode, _, _) = error else {
                return XCTFail("Unexpected translation error: \(error)")
            }
            XCTAssertEqual(statusCode, 503)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(attempts.value, AISubtitleRetryPolicy.maximumAttempts)
    }

    func testRetryPolicyDoesNotRetryQuotaBillingOrDailyLimitErrors() {
        for message in ["quota exhausted", "billing account inactive", "daily limit reached"] {
            let error = AISubtitleTranslationError.service(
                statusCode: 429,
                message: message,
                retryAfter: nil
            )
            XCTAssertFalse(error.isRetryable)
            XCTAssertNil(AISubtitleRetryPolicy.delay(for: error, completedAttempts: 1))
            XCTAssertTrue(error.localizedDescription.contains("Original subtitles will remain visible"))
        }
    }

    func testTemporaryQuotaThrottleWithRetryAfterRemainsRetryable() {
        let error = AISubtitleTranslationError.service(
            statusCode: 429,
            message: "Quota exceeded for requests per minute",
            retryAfter: 12
        )

        XCTAssertTrue(error.isRetryable)
        XCTAssertFalse(error.isPermanentLimitError)
        XCTAssertEqual(AISubtitleRetryPolicy.delay(for: error, completedAttempts: 1), 12)
    }

    func testTranslatorDoesNotRetryPermanentQuotaErrors() async {
        let attempts = RequestCounter()
        GeminiURLProtocolStub.handler = { request in
            attempts.increment()
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 429,
                httpVersion: nil,
                headerFields: [:]
            )!
            return (response, Data(#"{"error":{"message":"daily quota exceeded"}}"#.utf8))
        }
        defer { GeminiURLProtocolStub.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiURLProtocolStub.self]
        do {
            _ = try await AISubtitleTranslator.translate(
                "Hello",
                settings: aiSettings(model: "quota-test"),
                session: URLSession(configuration: configuration),
                pacer: AISubtitleRequestPacer(minimumSpacing: 0)
            )
            XCTFail("Expected quota failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Original subtitles will remain visible"))
        }
        XCTAssertEqual(attempts.value, 1)
    }

    func testOversizedBatchSplitsAtCueBoundariesAndRecovers() async throws {
        let items = (1...4).map { AISubtitleTranslationItem(id: $0, text: "Cue \($0)") }
        let recorder = BatchAttemptRecorder()

        let translations = try await AISubtitleBatchRecovery.translate(items) { batch in
            await recorder.record(batch.map(\.id))
            if batch.count > 1 {
                throw AISubtitleTranslationError.service(
                    statusCode: 413,
                    message: "Request too large",
                    retryAfter: nil
                )
            }
            return Dictionary(uniqueKeysWithValues: batch.map { ($0.id, "T\($0.id)") })
        }

        XCTAssertEqual(translations, [1: "T1", 2: "T2", 3: "T3", 4: "T4"])
        let attempts = await recorder.calls()
        XCTAssertEqual(attempts, [[1, 2, 3, 4], [1, 2], [1], [2], [3, 4], [3], [4]])
    }

    func testMalformedBatchResponseSplittingIsBounded() async {
        let items = (1...8).map { AISubtitleTranslationItem(id: $0, text: "Cue \($0)") }
        let recorder = BatchAttemptRecorder()

        do {
            _ = try await AISubtitleBatchRecovery.translate(items) { batch in
                await recorder.record(batch.map(\.id))
                throw AISubtitleTranslationError.invalidResponse
            }
            XCTFail("Expected malformed responses to exhaust the split budget")
        } catch let error as AISubtitleTranslationError {
            guard case .invalidResponse = error else {
                return XCTFail("Unexpected translation error: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let attempts = await recorder.calls()
        XCTAssertEqual(attempts, [[1, 2, 3, 4, 5, 6, 7, 8], [1, 2, 3, 4], [1, 2]])
    }

    @MainActor
    func testMPVCancellationAndSettingsChangesRejectStaleResults() async throws {
        let pacer = AISubtitleRequestPacer(minimumSpacing: 0)
        let state = MPVSubtitleTranslationState(requestPacer: pacer) { source, _, _ in
            if source == "Old" || source == "Before settings" {
                try await Task.sleep(nanoseconds: 40_000_000)
                return "stale"
            }
            return "fresh"
        }
        let initial = aiSettings(model: "test-model-a")
        let changed = aiSettings(model: "test-model-b")

        state.update(sourceText: "Old", settings: initial)
        state.cancelPendingTranslations()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertNil(state.translatedText)
        XCTAssertEqual(state.sourceText, "Old")

        state.update(sourceText: "Before settings", settings: initial)
        let translated = expectation(description: "Current settings translation is published")
        let observation = state.$translatedText.filter { $0 == "fresh" }.first().sink { _ in
            translated.fulfill()
        }
        defer { observation.cancel(); state.cancelPendingTranslations() }
        state.update(sourceText: "New", settings: changed)
        await fulfillment(of: [translated], timeout: 5)
        XCTAssertEqual(state.sourceText, "New")
        XCTAssertEqual(state.translatedText, "fresh")
    }

    @MainActor
    func testMPVRequestsUseTheSharedProviderModelLimiter() async throws {
        let model = "mpv-limiter-\(UUID().uuidString)"
        let settings = aiSettings(model: model)
        let before = await AISubtitleRequestPacer.shared.acquisitionCount(
            provider: settings.provider.rawValue,
            model: model
        )
        let state = MPVSubtitleTranslationState { _, requestSettings, pacer in
            try await pacer.acquire(
                provider: requestSettings.provider.rawValue,
                model: requestSettings.model
            )
            return "translated"
        }
        XCTAssertTrue(state.requestPacer === AISubtitleRequestPacer.shared)

        state.update(sourceText: "Limiter \(UUID().uuidString)", settings: settings)
        try await Task.sleep(nanoseconds: 500_000_000)

        let after = await AISubtitleRequestPacer.shared.acquisitionCount(
            provider: settings.provider.rawValue,
            model: model
        )
        XCTAssertEqual(after, before + 1)
    }

    @MainActor
    func testMPVReportsFirstSuccessAndFirstLaterFailure() async throws {
        let uniqueModel = "outcome-test-\(UUID().uuidString)"
        let state = MPVSubtitleTranslationState(
            requestPacer: AISubtitleRequestPacer(minimumSpacing: 0)
        ) { source, _, _ in
            if source == "First" { return "Første" }
            throw AISubtitleTranslationError.service(
                statusCode: 429,
                message: "daily quota exceeded",
                retryAfter: nil
            )
        }
        var outcomes: [String] = []
        state.onFirstOutcome = { outcome in
            switch outcome {
            case .success: outcomes.append("success")
            case .failure: outcomes.append("failure")
            }
        }

        state.update(sourceText: "First", settings: aiSettings(model: uniqueModel))
        await waitForWhile { outcomes.count >= 1 }
        state.update(sourceText: "Second", settings: aiSettings(model: uniqueModel))
        await waitForWhile { outcomes.count >= 2 }

        XCTAssertEqual(outcomes, ["success", "failure"])
    }

    @MainActor
    func testMPVEmptySubtitleDoesNotReportMissingAPIKey() {
        let state = MPVSubtitleTranslationState()
        var outcomeCount = 0
        state.onFirstOutcome = { _ in outcomeCount += 1 }
        let settings = AISubtitleTranslationSettings(
            isEnabled: true,
            provider: .gemini,
            apiKey: "",
            model: "empty-cue-test",
            targetLanguage: "Norwegian",
            autoSelect: true,
            stripHearingImpaired: true
        )

        state.update(sourceText: "", settings: settings)

        XCTAssertEqual(outcomeCount, 0)
        XCTAssertFalse(state.shouldDisplayOverlay)
    }

    @MainActor
    func testAISubtitleOutcomeToastIsSuppressedForTrailersAndLiveStreams() {
        XCTAssertFalse(
            PlayerViewModel.shouldShowAISubtitleOutcome(
                subtitle: PlaybackMarkers.trailerSubtitle,
                isLiveStream: false
            )
        )
        XCTAssertFalse(
            PlayerViewModel.shouldShowAISubtitleOutcome(
                subtitle: "Live channel",
                isLiveStream: true
            )
        )
        XCTAssertTrue(
            PlayerViewModel.shouldShowAISubtitleOutcome(
                subtitle: "Episode 1",
                isLiveStream: false
            )
        )
    }

    @MainActor
    func testTrailerPlaybackNeverEntersWatchTrackingEvenWithMovieMetadata() {
        XCTAssertFalse(
            PlayerViewModel.shouldTrackPlayback(
                subtitle: "Movie",
                isTrailerSession: true
            )
        )
        XCTAssertFalse(
            PlayerViewModel.shouldTrackPlayback(
                subtitle: PlaybackMarkers.trailerSubtitle,
                isTrailerSession: false
            )
        )
        XCTAssertTrue(
            PlayerViewModel.shouldTrackPlayback(
                subtitle: "Movie",
                isTrailerSession: false
            )
        )
    }

    private func aiSettings(model: String) -> AISubtitleTranslationSettings {
        AISubtitleTranslationSettings(
            isEnabled: true,
            provider: .gemini,
            apiKey: "test-api-key",
            model: model,
            targetLanguage: "Norwegian",
            autoSelect: true,
            stripHearingImpaired: true
        )
    }

    func testAutoSelectsAetherWithFallback() {
        let result = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "file:///local/movie.mkv",
                separateAudioURL: nil,
                streamName: nil,
                streamDescription: nil,
                filename: nil,
                engineSetting: .auto,
                requiresMPVAudioControls: false,
                assMode: .strip
            )
        )
        XCTAssertEqual(result.backend, .aether)
        XCTAssertTrue(result.allowAutomaticFallback)
    }

    func testAutoSelectsAetherWithMPVFallbackForRemoteHTTPS() {
        let result = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "https://cdn.example/movie.mkv",
                separateAudioURL: nil,
                streamName: nil,
                streamDescription: nil,
                filename: nil,
                engineSetting: .auto,
                requiresMPVAudioControls: false,
                assMode: .strip
            )
        )
        XCTAssertEqual(result.backend, .aether)
        XCTAssertTrue(result.allowAutomaticFallback)
    }

    func testForcedMPV() {
        let result = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "file:///local/movie.mkv",
                separateAudioURL: nil,
                streamName: nil,
                streamDescription: nil,
                filename: nil,
                engineSetting: .mpv,
                requiresMPVAudioControls: false,
                assMode: .strip
            )
        )
        XCTAssertEqual(result.backend, .mpv)
        XCTAssertFalse(result.allowAutomaticFallback)
    }

    func testForcedMPVOnRemoteHTTPSRoutesToMPV() {
        let result = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "https://cdn.example/movie.mkv",
                separateAudioURL: nil,
                streamName: nil,
                streamDescription: nil,
                filename: nil,
                engineSetting: .mpv,
                requiresMPVAudioControls: false,
                assMode: .strip
            )
        )
        XCTAssertEqual(result.backend, .mpv)
        XCTAssertFalse(result.allowAutomaticFallback)
        XCTAssertNil(result.statusMessage)
    }

    func testForcedAetherDisablesOrdinaryFallback() {
        let result = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "https://cdn.example/movie.mkv",
                separateAudioURL: nil,
                streamName: nil,
                streamDescription: nil,
                filename: nil,
                engineSetting: .aether,
                requiresMPVAudioControls: false,
                assMode: .strip
            )
        )
        XCTAssertEqual(result.backend, .aether)
        XCTAssertFalse(result.allowAutomaticFallback)
    }

    func testSeparateAudioURLForcesMPV() {
        let result = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "https://cdn.example/video.mp4",
                separateAudioURL: "https://cdn.example/audio.m4a",
                streamName: nil,
                streamDescription: nil,
                filename: nil,
                engineSetting: .auto,
                requiresMPVAudioControls: false,
                assMode: .strip
            )
        )
        XCTAssertEqual(result.backend, .mpv)
        XCTAssertFalse(result.allowAutomaticFallback)
    }

    func testAudioControlsForceMPVOnLocalFiles() {
        let result = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "file:///local/movie.mkv",
                separateAudioURL: nil,
                streamName: nil,
                streamDescription: nil,
                filename: nil,
                engineSetting: .auto,
                requiresMPVAudioControls: true,
                assMode: .strip
            )
        )
        XCTAssertEqual(result.backend, .mpv)
    }

    func testAudioControlsOnRemoteHTTPSUsesMPV() {
        let result = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "https://cdn.example/movie.mkv",
                separateAudioURL: nil,
                streamName: nil,
                streamDescription: nil,
                filename: nil,
                engineSetting: .auto,
                requiresMPVAudioControls: true,
                assMode: .strip
            )
        )
        XCTAssertEqual(result.backend, .mpv)
    }

    func testAetherCapabilitiesIncludeAudioDelayAndHTTPS() {
        XCTAssertTrue(PlaybackEngineCapabilities.aether.supportsAudioDelay)
        XCTAssertFalse(PlaybackEngineCapabilities.aether.supportsAudioAmplification)
        XCTAssertTrue(PlaybackEngineCapabilities.aether.supportsDirectHTTPS)
        XCTAssertTrue(PlaybackEngineCapabilities.mpv.supportsDirectHTTPS)
    }

    func testAutoEngineSelectsAetherForNormalMoviesAndShows() {
        let movieResult = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "https://cdn.example/The.Batman.2022.2160p.mkv",
                separateAudioURL: nil,
                streamName: "The Batman",
                streamDescription: "2022 4K HDR",
                filename: "The.Batman.2022.2160p.mkv",
                engineSetting: .auto,
                requiresMPVAudioControls: false,
                assMode: .off,
                isAnime: false
            )
        )
        XCTAssertEqual(movieResult.backend, .aether)
        XCTAssertTrue(movieResult.allowAutomaticFallback)

        let showResult = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "https://cdn.example/Breaking.Bad.S01E01.1080p.mkv",
                separateAudioURL: nil,
                streamName: "Breaking Bad S01E01",
                streamDescription: "Pilot",
                filename: "Breaking.Bad.S01E01.1080p.mkv",
                engineSetting: .auto,
                requiresMPVAudioControls: false,
                assMode: .off,
                isAnime: false
            )
        )
        XCTAssertEqual(showResult.backend, .aether)
        XCTAssertTrue(showResult.allowAutomaticFallback)
    }

    func testAnimeMetadataAndASSScaleKeepAetherPrimaryInAuto() {
        for (url, assMode) in [
            ("https://cdn.example/stream/12345.mkv", PlaybackASSMode.off),
            ("https://cdn.example/anime/stream/12345.mkv", PlaybackASSMode.scale)
        ] {
            let result = PlaybackBackendPolicy.resolve(
                .init(
                    urlString: url,
                    separateAudioURL: nil,
                    streamName: "Jujutsu Kaisen",
                    streamDescription: "Episode 1",
                    filename: "Jujutsu.Kaisen.E01.mkv",
                    engineSetting: .auto,
                    requiresMPVAudioControls: false,
                    assMode: assMode,
                    isAnime: true
                )
            )
            XCTAssertEqual(result.backend, .aether)
            XCTAssertTrue(result.allowAutomaticFallback)
        }
    }

    func testAnimeReleaseGroupsKeepAetherPrimaryInAuto() {
        let subsPleaseResult = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "https://cdn.example/stream/play",
                separateAudioURL: nil,
                streamName: "[SubsPlease] Frieren - 01 (1080p) [ABCD1234].mkv",
                streamDescription: nil,
                filename: "[SubsPlease] Frieren - 01.mkv",
                engineSetting: .auto,
                requiresMPVAudioControls: false,
                assMode: .off,
                isAnime: false
            )
        )
        XCTAssertEqual(subsPleaseResult.backend, .aether)
        XCTAssertTrue(subsPleaseResult.allowAutomaticFallback)

        let eraiRawsResult = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "https://cdn.example/stream/play",
                separateAudioURL: nil,
                streamName: "[Erai-raws] Demon Slayer - 01 [1080p].mkv",
                streamDescription: nil,
                filename: "[Erai-raws] Demon Slayer - 01.mkv",
                engineSetting: .auto,
                requiresMPVAudioControls: false,
                assMode: .off,
                isAnime: false
            )
        )
        XCTAssertEqual(eraiRawsResult.backend, .aether)
        XCTAssertTrue(eraiRawsResult.allowAutomaticFallback)
    }

    func testAnimeURLRespectsForcedEngineAndFallbackFlags() {
        let url = "https://cdn.example/anime/stream/12345.mkv"
        for (setting, expectedBackend) in [(PlayerEngineSetting.aether, PlayerBackendKind.aether), (.mpv, .mpv)] {
            let result = PlaybackBackendPolicy.resolve(
                .init(
                    urlString: url,
                    engineSetting: setting,
                    requiresMPVAudioControls: false,
                    assMode: .scale,
                    isAnime: true
                )
            )
            XCTAssertEqual(result.backend, expectedBackend)
            XCTAssertFalse(result.allowAutomaticFallback)
        }
    }

    func testNuvioMetaAnimeDetection() {
        let kitsuMeta = NuvioMeta(
            id: "kitsu:1234",
            name: "Anime Show",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "series",
            year: 2023,
            genres: ["Action", "Fantasy"],
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            language: nil,
            released: nil,
            status: nil,
            videos: nil,
            trailerYtIds: nil,
            externalRatings: nil
        )
        XCTAssertTrue(kitsuMeta.isAnime)

        let animeTypeMeta = NuvioMeta(
            id: "tt9999999",
            name: "Anime Movie",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt9999999",
            tmdbId: nil,
            type: "anime",
            year: 2023,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            language: nil,
            released: nil,
            status: nil,
            videos: nil,
            trailerYtIds: nil,
            externalRatings: nil
        )
        XCTAssertTrue(animeTypeMeta.isAnime)

        let movieMeta = NuvioMeta(
            id: "tt1877830",
            name: "The Batman",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt1877830",
            tmdbId: 414906,
            type: "movie",
            year: 2022,
            genres: ["Action", "Crime", "Drama"],
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: "USA",
            language: "en",
            released: nil,
            status: nil,
            videos: nil,
            trailerYtIds: nil,
            externalRatings: nil
        )
        XCTAssertFalse(movieMeta.isAnime)
    }

    @MainActor
    func testAetherTerminalErrorOnRemoteHTTPSHandoffsToMPV() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        var loadedBackends: [PlayerBackendKind] = []
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, backend, _ in loadedBackends.append(backend) }
        )
        defer { coordinator.stopAll() }
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/stream.mkv")!))
        XCTAssertEqual(coordinator.activeBackend, .aether)

        aether.onTerminalError?("HTTP 403 Forbidden")

        XCTAssertEqual(coordinator.activeBackend, .mpv)
        XCTAssertNil(coordinator.lastLoadError)
    }

    func testPlaybackASSModeMapping() {
        XCTAssertEqual(PlaybackASSMode.fromSettings("Off"), .off)
        XCTAssertEqual(PlaybackASSMode.fromSettings("off"), .off)
        XCTAssertEqual(PlaybackASSMode.fromSettings("Native"), .off)
        XCTAssertEqual(PlaybackASSMode.fromSettings("Authored"), .off)
        XCTAssertEqual(PlaybackASSMode.fromSettings("Disabled"), .off)
        XCTAssertEqual(PlaybackASSMode.fromSettings(nil), .off)
        XCTAssertEqual(PlaybackASSMode.fromSettings("Strip"), .strip)
        XCTAssertEqual(PlaybackASSMode.fromSettings("strip"), .strip)
        XCTAssertEqual(PlaybackASSMode.fromSettings("Scale"), .scale)
        XCTAssertEqual(PlaybackASSMode.fromSettings("scale"), .scale)
        XCTAssertEqual(PlaybackASSMode.fromSettings("Force"), .force)
        XCTAssertEqual(PlaybackASSMode.fromSettings("force"), .force)
    }

    func testIsRemoteHTTPLocalLoopback() {
        XCTAssertFalse(PlaybackBackendPolicy.isRemoteHTTP("http://127.0.0.1:8080/stream.mkv"))
        XCTAssertFalse(PlaybackBackendPolicy.isRemoteHTTP("http://localhost:8080/stream.mkv"))
        XCTAssertTrue(PlaybackBackendPolicy.isRemoteHTTP("https://cdn.example.com/stream.mkv"))
        XCTAssertTrue(PlaybackBackendPolicy.isRemoteHTTP("http://cdn.example.com/stream.mkv"))
        XCTAssertFalse(PlaybackBackendPolicy.isRemoteHTTP("file:///local/stream.mkv"))
    }

    func testForcedMPVOnLocalLoopbackUsesMPV() {
        let result = PlaybackBackendPolicy.resolve(
            .init(
                urlString: "http://127.0.0.1:8080/stream.mkv",
                separateAudioURL: nil,
                streamName: nil,
                streamDescription: nil,
                filename: nil,
                engineSetting: .mpv,
                requiresMPVAudioControls: false,
                assMode: .off
            )
        )
        XCTAssertEqual(result.backend, .mpv)
        XCTAssertFalse(result.allowAutomaticFallback)
    }

    func testSettingsMigration() {
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "Auto"), .auto)
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "AVPlayer"), .auto)
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "MPVKit"), .mpv)
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "mpv"), .mpv)
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "AetherEngine"), .aether)
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "KSPlayer"), .auto)
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "ksplayer"), .auto)
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "ks"), .auto)
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "unknown"), .auto)
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "AVPlayer").settingsRawValue, "Auto")
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "AetherEngine").settingsRawValue, "AetherEngine")
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "MPVKit").settingsRawValue, "MPVKit")
        XCTAssertEqual(PlayerEngineSetting.migrated(from: "KSPlayer").settingsRawValue, "Auto")
    }

    func testMPVFallbackConfigurationPreservesSessionState() throws {
        let videoURL = try XCTUnwrap(URL(string: "https://cdn.example/movie.mkv"))
        let subtitle = NuvioSubtitle(
            url: "https://cdn.example/en.srt",
            language: "eng",
            label: "English"
        )
        let request = PlaybackLoadRequest(
            videoURL: videoURL,
            resumePositionSeconds: 123.456,
            externalSubtitles: [subtitle],
            autoplay: false,
            playbackRate: 1.5,
            subtitleDelaySeconds: -0.25,
            audioDelaySeconds: 0.175,
            audioGainDB: 4
        )

        let configuration = MPVLoadConfiguration(request: request)

        XCTAssertEqual(configuration.resumePositionMs, 123_456)
        XCTAssertEqual(configuration.externalSubtitles, [subtitle])
        XCTAssertEqual(configuration.playbackRate, 1.5)
        XCTAssertEqual(configuration.subtitleDelaySeconds, -0.25)
        XCTAssertEqual(configuration.audioDelaySeconds, 0.175)
        XCTAssertEqual(configuration.audioGainDB, 4)
        XCTAssertFalse(configuration.autoplay)
    }

    func testCacheSegmentMapping() {
        XCTAssertEqual(PlaybackCacheProfile.conservative.aetherForwardBufferSegments, 4)
        XCTAssertEqual(PlaybackCacheProfile.medium.aetherForwardBufferSegments, 10)
        XCTAssertTrue([4, 10, 18, 25].contains(PlaybackCacheProfile.auto.aetherForwardBufferSegments))
        XCTAssertEqual(PlaybackCacheProfile.large.aetherForwardBufferSegments, 18)
        XCTAssertEqual(PlaybackCacheProfile.max.aetherForwardBufferSegments, 25)
        XCTAssertEqual(PlaybackCacheProfile.ultra.aetherForwardBufferSegments, 25)
    }

    func testDynamicAutoBufferScaling() {
        let fourGB: UInt64 = 4 * 1024 * 1024 * 1024
        let threeGB: UInt64 = 3 * 1024 * 1024 * 1024
        let twoGB: UInt64 = 2 * 1024 * 1024 * 1024

        let mb1900: size_t = 1900 * 1024 * 1024
        let mb1500: size_t = 1500 * 1024 * 1024
        let mb1100: size_t = 1100 * 1024 * 1024
        let mb900: size_t = 900 * 1024 * 1024
        let mb500: size_t = 500 * 1024 * 1024
        let mb300: size_t = 300 * 1024 * 1024
        let mb100: size_t = 100 * 1024 * 1024

        // High-RAM tier (Apple TV 4K Gen 3 with 4GB RAM + >=350MB headroom) -> 256MiB / 25 segments
        XCTAssertEqual(
            PlaybackCacheSettings.resolveAuto(physicalMemoryBytes: fourGB, availableMemoryBytes: mb1500),
            PlaybackCacheSettings(forwardBuffer: "256MiB", backBuffer: "64MiB")
        )
        XCTAssertEqual(
            PlaybackCacheProfile.resolveAutoSegments(physicalMemoryBytes: fourGB, availableMemoryBytes: mb1500),
            25
        )
        XCTAssertEqual(
            PlaybackCacheSettings.resolveAuto(physicalMemoryBytes: fourGB, availableMemoryBytes: mb1100),
            PlaybackCacheSettings(forwardBuffer: "256MiB", backBuffer: "64MiB")
        )
        XCTAssertEqual(
            PlaybackCacheProfile.resolveAutoSegments(physicalMemoryBytes: fourGB, availableMemoryBytes: mb1100),
            25
        )
        XCTAssertEqual(
            PlaybackCacheSettings.resolveAuto(physicalMemoryBytes: fourGB, availableMemoryBytes: mb900),
            PlaybackCacheSettings(forwardBuffer: "256MiB", backBuffer: "64MiB")
        )
        XCTAssertEqual(
            PlaybackCacheProfile.resolveAutoSegments(physicalMemoryBytes: fourGB, availableMemoryBytes: mb900),
            25
        )
        XCTAssertEqual(
            PlaybackCacheSettings.resolveAuto(physicalMemoryBytes: fourGB, availableMemoryBytes: mb500),
            PlaybackCacheSettings(forwardBuffer: "256MiB", backBuffer: "64MiB")
        )
        XCTAssertEqual(
            PlaybackCacheProfile.resolveAutoSegments(physicalMemoryBytes: fourGB, availableMemoryBytes: mb500),
            25
        )

        // Mid-RAM tier (Apple TV 4K Gen 1/2 with 3GB RAM + >=250MB headroom) -> 256MiB / 25 segments
        XCTAssertEqual(
            PlaybackCacheSettings.resolveAuto(physicalMemoryBytes: threeGB, availableMemoryBytes: mb1900),
            PlaybackCacheSettings(forwardBuffer: "256MiB", backBuffer: "64MiB")
        )
        XCTAssertEqual(
            PlaybackCacheProfile.resolveAutoSegments(physicalMemoryBytes: threeGB, availableMemoryBytes: mb1900),
            25
        )
        XCTAssertEqual(
            PlaybackCacheSettings.resolveAuto(physicalMemoryBytes: threeGB, availableMemoryBytes: mb500),
            PlaybackCacheSettings(forwardBuffer: "256MiB", backBuffer: "64MiB")
        )
        XCTAssertEqual(
            PlaybackCacheProfile.resolveAutoSegments(physicalMemoryBytes: threeGB, availableMemoryBytes: mb500),
            25
        )

        // Constrained memory tier (>=180MB headroom) -> 128MiB / 10 segments
        XCTAssertEqual(
            PlaybackCacheSettings.resolveAuto(physicalMemoryBytes: twoGB, availableMemoryBytes: mb300),
            PlaybackCacheSettings(forwardBuffer: "128MiB", backBuffer: "32MiB")
        )
        XCTAssertEqual(
            PlaybackCacheProfile.resolveAutoSegments(physicalMemoryBytes: twoGB, availableMemoryBytes: mb300),
            10
        )

        // Low memory / emergency tier (<180MB headroom) -> 64MiB / 4 segments
        XCTAssertEqual(
            PlaybackCacheSettings.resolveAuto(physicalMemoryBytes: twoGB, availableMemoryBytes: mb100),
            PlaybackCacheSettings(forwardBuffer: "64MiB", backBuffer: "16MiB")
        )
        XCTAssertEqual(
            PlaybackCacheProfile.resolveAutoSegments(physicalMemoryBytes: twoGB, availableMemoryBytes: mb100),
            4
        )
    }

    @MainActor
    func testAetherExternalSubtitleIdentityKeepsOrderWhenOneIsRejected() {
        let english = NuvioSubtitle(
            url: "https://cdn.example/en.srt", language: "en", label: "English"
        )
        let norwegian = NuvioSubtitle(
            url: "https://cdn.example/no.srt", language: "no", label: "Norsk"
        )

        let accepted = AetherExternalSubtitleIdentity.accepted(
            [NuvioSubtitle(url: "", language: "", label: nil), english, norwegian]
        )

        XCTAssertEqual(accepted.map(\.subtitle.url), [english.url, norwegian.url])
        XCTAssertEqual(accepted.map(\.url.absoluteString), [english.url, norwegian.url])
    }

    @MainActor
    func testAutomaticSubtitlePreferenceKeepsBackendSelectedPreferredTrack() {
        let full = SubtitleTrack(
            id: "2",
            name: "ENG (Full)",
            language: "eng",
            isSelected: true
        )

        XCTAssertTrue(
            PlayerViewModel.shouldPreserveBackendSubtitleSelection(
                full,
                preferredLanguages: ["English"]
            )
        )
        XCTAssertFalse(
            PlayerViewModel.shouldPreserveBackendSubtitleSelection(
                SubtitleTrack(id: "off", name: "Off", language: "", isSelected: true),
                preferredLanguages: ["English"]
            )
        )
    }

    @MainActor
    func testAutomaticSubtitlePreferenceDoesNotPreserveForcedTrackWhenDisabled() {
        let forced = SubtitleTrack(
            id: "3", name: "English (Forced)", language: "eng", isSelected: true
        )
        XCTAssertFalse(PlayerViewModel.shouldPreserveBackendSubtitleSelection(
            forced, preferredLanguages: ["English"], allowForcedSubtitles: false
        ))
        XCTAssertTrue(PlayerViewModel.shouldPreserveBackendSubtitleSelection(
            forced, preferredLanguages: ["English"], allowForcedSubtitles: true
        ))
        XCTAssertTrue(PlayerViewModel.shouldPreserveBackendSubtitleSelection(
            SubtitleTrack(id: "4", name: "English Full", language: "eng", isSelected: true),
            preferredLanguages: ["English"], allowForcedSubtitles: false
        ))
        XCTAssertFalse(PlayerViewModel.shouldPreserveBackendSubtitleSelection(
            forced, preferredLanguages: ["Spanish"], allowForcedSubtitles: true
        ))
        XCTAssertFalse(PlayerViewModel.shouldPreserveBackendSubtitleSelection(
            SubtitleTrack(id: "4", name: "English Full", language: "eng", isSelected: true),
            preferredLanguages: ["English"], requireForcedSubtitle: true
        ))
        XCTAssertTrue(PlayerViewModel.shouldPreserveBackendSubtitleSelection(
            SubtitleTrack(id: "5", name: "English", language: "eng", isSelected: true, isForced: true),
            preferredLanguages: ["English"], requireForcedSubtitle: true
        ))
    }

    @MainActor
    func testPreferredFullSubtitleOutranksForcedAndHasNoForcedOnlyFallback() {
        let forced = SubtitleTrack(
            id: "1", name: "English Forced", language: "eng", isSelected: true, isForced: true
        )
        let full = SubtitleTrack(
            id: "2", name: "English Full", language: "eng", isSelected: false
        )

        XCTAssertFalse(PlayerViewModel.shouldPreserveBackendSubtitleSelection(
            forced, preferredLanguages: ["English"], allowForcedSubtitles: false
        ))
        XCTAssertEqual(
            PlayerViewModel.matchingPreferredFullSubtitle(in: [forced, full], language: "English")?.id,
            "2"
        )
        XCTAssertNil(PlayerViewModel.matchingPreferredFullSubtitle(in: [forced], language: "English"))
    }

    @MainActor
    func testAddonSubtitleOfAHigherRankedLanguageReplacesAnAutomaticChoice() {
        let languages = ["Czech", "English"]
        let fileEnglish = SubtitleTrack(id: "2", name: "English", language: "eng", isSelected: true)
        let fileCzech = SubtitleTrack(id: "3", name: "Czech", language: "cze", isSelected: true)
        let english = NuvioSubtitle(url: "https://example.test/en.srt", language: "eng", label: "English")
        let czech = NuvioSubtitle(url: "https://example.test/cs.srt", language: "cze", label: "Czech")
        let czechToo = NuvioSubtitle(url: "https://example.test/cs-2.srt", language: "ces", label: "Czech")
        let forcedCzech = NuvioSubtitle(url: "https://example.test/cs-forced.srt", language: "cze", label: "Czech Forced")
        let addonEnglish = SubtitleTrack(
            id: "4", name: "English", language: "eng", isSelected: true, externalFilename: english.url
        )

        XCTAssertEqual(PlayerViewModel.preferredSubtitleRank(of: fileEnglish, in: languages), 1)
        XCTAssertEqual(PlayerViewModel.preferredSubtitleRank(of: czech, in: languages), 0)
        XCTAssertNil(PlayerViewModel.preferredSubtitleRank(of: forcedCzech, in: languages))
        XCTAssertNil(PlayerViewModel.preferredSubtitleRank(
            of: SubtitleTrack(id: "off", name: "Off", language: "", isSelected: true), in: languages
        ))

        // The file's English, picked at load, gives way to Czech from an add-on; so does an
        // add-on's English that came first.
        for selected in [fileEnglish, addonEnglish] {
            XCTAssertEqual(PlayerViewModel.betterRankedAddonSubtitle(
                selected: selected, available: [english, czech, czechToo], onTheirWay: [], preferredLanguages: languages
            )?.url, czech.url)
        }
        // Nothing preferred selected: the best one there is.
        XCTAssertEqual(PlayerViewModel.betterRankedAddonSubtitle(
            selected: nil, available: [english], onTheirWay: [], preferredLanguages: languages
        )?.url, english.url)
        // Czech stays; English, a forced Czech or a Czech already on its way don't replace anything.
        XCTAssertNil(PlayerViewModel.betterRankedAddonSubtitle(
            selected: fileCzech, available: [english, czech], onTheirWay: [], preferredLanguages: languages
        ))
        XCTAssertNil(PlayerViewModel.betterRankedAddonSubtitle(
            selected: fileEnglish, available: [english, forcedCzech], onTheirWay: [], preferredLanguages: languages
        ))
        XCTAssertNil(PlayerViewModel.betterRankedAddonSubtitle(
            selected: fileEnglish, available: [czech, czechToo], onTheirWay: [czechToo], preferredLanguages: languages
        ))
    }

    @MainActor
    func testLateAddonCzechReplacesTheFilesEnglishButNotAManualChoice() throws {
        let savedSubtitleLanguages = ProfileSettings.current.string(forKey: SettingsKey.subtitleLanguages)
        let savedSmartMatching = ProfileSettings.current.object(forKey: SettingsKey.smartSubtitleMatching)
        let savedForcedSubtitles = ProfileSettings.current.object(forKey: SettingsKey.forcedSubtitles)
        addTeardownBlock {
            if let savedSubtitleLanguages {
                ProfileSettings.current.set(savedSubtitleLanguages, forKey: SettingsKey.subtitleLanguages)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.subtitleLanguages)
            }
            if let savedSmartMatching {
                ProfileSettings.current.set(savedSmartMatching, forKey: SettingsKey.smartSubtitleMatching)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.smartSubtitleMatching)
            }
            if let savedForcedSubtitles {
                ProfileSettings.current.set(savedForcedSubtitles, forKey: SettingsKey.forcedSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.forcedSubtitles)
            }
        }
        ProfileSettings.current.set(SubtitleLanguagePreferences.encode(["Czech", "English"]), forKey: SettingsKey.subtitleLanguages)
        ProfileSettings.current.set(true, forKey: SettingsKey.smartSubtitleMatching)
        ProfileSettings.current.set(true, forKey: SettingsKey.forcedSubtitles)

        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/late-addon-subtitles.mkv")!))
        model.activeMeta = NuvioMeta(id: "tt-late-addon-subtitles", name: "Late add-on subtitles", type: "series")
        model.audioTracks = [AudioTrack(id: "1", name: "Japanese", language: "jpn", isSelected: true)]
        let fileEnglish = SubtitleTrack(id: "2", name: "English", language: "eng", isSelected: true)
        model.subtitles = [SubtitleTrack(id: "off", name: "Off", language: "", isSelected: false), fileEnglish]

        let english = NuvioSubtitle(url: "https://example.test/late-en.srt", language: "eng", label: "English")
        model.mergeExternalSubtitles([english])
        XCTAssertFalse(model.hasSelectedExternalSubtitle, "an add-on's English leaves the file's English")

        let czech = NuvioSubtitle(url: "https://example.test/late-cs.srt", language: "cze", label: "Czech")
        model.mergeExternalSubtitles([czech])
        XCTAssertTrue(model.isExternalSubtitleSelected(czech), "Czech, ranked first, replaces the file's English")
        XCTAssertTrue(model.pendingExternalSubtitles.contains { $0.url == czech.url })

        model.selectSubtitle(fileEnglish)
        let laterCzech = NuvioSubtitle(url: "https://example.test/late-cs-2.srt", language: "cze", label: "Czech")
        model.mergeExternalSubtitles([laterCzech])
        XCTAssertFalse(model.isExternalSubtitleSelected(laterCzech), "a manual choice stays")
    }

    @MainActor
    func testAutomaticSubtitlePolicyFollowsPreferredAudioLanguage() {
        let englishAudio = AudioTrack(id: "1", name: "English", language: "eng", isSelected: true)
        let japaneseAudio = AudioTrack(id: "2", name: "Japanese", language: "jpn", isSelected: true)

        XCTAssertEqual(
            PlayerViewModel.automaticSubtitlePolicy(
                selectedAudio: englishAudio,
                preferredAudioLanguage: "English",
                preferredSubtitleLanguages: ["Spanish"],
                allowForcedSubtitles: true
            ),
            .preferredLanguages(["Spanish"])
        )
        XCTAssertEqual(
            PlayerViewModel.automaticSubtitlePolicy(
                selectedAudio: englishAudio,
                preferredAudioLanguage: "English",
                preferredSubtitleLanguages: ["Spanish"],
                allowForcedSubtitles: false
            ),
            .preferredLanguages(["Spanish"])
        )
        XCTAssertEqual(
            PlayerViewModel.automaticSubtitlePolicy(
                selectedAudio: englishAudio,
                preferredAudioLanguage: "English",
                preferredSubtitleLanguages: ["English", "Arabic"],
                allowForcedSubtitles: true
            ),
            .forced(language: "English")
        )
        XCTAssertEqual(
            PlayerViewModel.automaticSubtitlePolicy(
                selectedAudio: englishAudio,
                preferredAudioLanguage: "English",
                preferredSubtitleLanguages: ["English", "Arabic"],
                allowForcedSubtitles: false
            ),
            .preferredLanguages(["English", "Arabic"])
        )
        XCTAssertEqual(
            PlayerViewModel.automaticSubtitlePolicy(
                selectedAudio: englishAudio,
                preferredAudioLanguage: "English",
                preferredSubtitleLanguages: ["Dutch", "English"],
                allowForcedSubtitles: true
            ),
            .preferredLanguages(["Dutch", "English"])
        )
        XCTAssertTrue(MPVPlayerViewController.isLavfiFilterSupported("dialoguenhance"))
        XCTAssertTrue(MPVPlayerViewController.isLavfiFilterSupported("acompressor"))
        XCTAssertTrue(MPVPlayerViewController.isLavfiFilterSupported("alimiter"))
        XCTAssertTrue(MPVPlayerViewController.isLavfiFilterSupported("pan"))
        XCTAssertFalse(MPVPlayerViewController.isLavfiFilterSupported("dynaudnorm"))
        let enhanceFilter = MPVPlayerViewController.audioFilterString(dialogue: .enhance, reduceLoud: true)
        XCTAssertTrue(enhanceFilter.contains("dialoguenhance"))
        XCTAssertTrue(enhanceFilter.contains("acompressor"))
        XCTAssertEqual(
            MPVPlayerViewController.audioFilterString(dialogue: .boost, reduceLoud: false) { _ in false },
            ""
        )
        XCTAssertEqual(
            PlayerViewModel.automaticSubtitlePolicy(
                selectedAudio: englishAudio,
                preferredAudioLanguage: "English",
                preferredSubtitleLanguages: [],
                allowForcedSubtitles: true
            ),
            .forced(language: "English")
        )
        XCTAssertEqual(
            PlayerViewModel.automaticSubtitlePolicy(
                selectedAudio: englishAudio,
                preferredAudioLanguage: "English",
                preferredSubtitleLanguages: [],
                allowForcedSubtitles: false
            ),
            .off
        )
        XCTAssertEqual(
            PlayerViewModel.automaticSubtitlePolicy(
                selectedAudio: japaneseAudio,
                preferredAudioLanguage: "English",
                preferredSubtitleLanguages: ["Spanish"],
                allowForcedSubtitles: true
            ),
            .preferredLanguages(["Spanish"])
        )
    }

    @MainActor
    func testPersistedAudioSwitchReappliesAutomaticSubtitlePolicyAndKeepsManualSubtitle() throws {
        let savedSubtitleLanguages = ProfileSettings.current.string(forKey: SettingsKey.subtitleLanguages)
        let savedAudioLanguage = ProfileSettings.current.string(forKey: SettingsKey.audioLanguage)
        let savedSmartMatching = ProfileSettings.current.object(forKey: SettingsKey.smartSubtitleMatching)
        let savedForcedSubtitles = ProfileSettings.current.object(forKey: SettingsKey.forcedSubtitles)
        let savedShowAudioLanguages = ProfileSettings.current.string(forKey: SettingsKey.showAudioLanguages)
        addTeardownBlock {
            if let savedSubtitleLanguages {
                ProfileSettings.current.set(savedSubtitleLanguages, forKey: SettingsKey.subtitleLanguages)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.subtitleLanguages)
            }
            if let savedAudioLanguage {
                ProfileSettings.current.set(savedAudioLanguage, forKey: SettingsKey.audioLanguage)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.audioLanguage)
            }
            if let savedSmartMatching {
                ProfileSettings.current.set(savedSmartMatching, forKey: SettingsKey.smartSubtitleMatching)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.smartSubtitleMatching)
            }
            if let savedForcedSubtitles {
                ProfileSettings.current.set(savedForcedSubtitles, forKey: SettingsKey.forcedSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.forcedSubtitles)
            }
            if let savedShowAudioLanguages {
                ProfileSettings.current.set(savedShowAudioLanguages, forKey: SettingsKey.showAudioLanguages)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.showAudioLanguages)
            }
        }

        ProfileSettings.current.set(SubtitleLanguagePreferences.encode(["English"]), forKey: SettingsKey.subtitleLanguages)
        ProfileSettings.current.set("English", forKey: SettingsKey.audioLanguage)
        ProfileSettings.current.set(true, forKey: SettingsKey.smartSubtitleMatching)
        ProfileSettings.current.set(true, forKey: SettingsKey.forcedSubtitles)

        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }

        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/audio-switch.mkv")!))
        let meta = NuvioMeta(id: "tt-subtitle-audio-switch", name: "Audio switch", type: "movie")
        model.activeMeta = meta
        let englishAudio = AudioTrack(id: "1", name: "English", language: "eng", isSelected: true)
        let japaneseAudio = AudioTrack(id: "2", name: "Japanese", language: "jpn", isSelected: false)
        model.audioTracks = [englishAudio, japaneseAudio]
        model.subtitles = [
            SubtitleTrack(id: "off", name: "Off", language: "", isSelected: false),
            SubtitleTrack(id: "3", name: "English Forced", language: "eng", isSelected: true, isForced: true),
            SubtitleTrack(id: "4", name: "Japanese Forced", language: "jpn", isSelected: false, isForced: true),
            SubtitleTrack(id: "5", name: "English Full", language: "eng", isSelected: false)
        ]
        model.didApplySubtitlePreference = true

        model.selectAudio(japaneseAudio)

        XCTAssertEqual(ShowAudioLanguageStore.getLanguage(for: meta.id), "Japanese")
        // Preferred subtitle language is English; foreign Japanese audio automatically receives full English subtitles.
        XCTAssertEqual(model.subtitles.first(where: { $0.isSelected })?.id, "5")

        let manualFullSubtitle = model.subtitles.first(where: { $0.id == "5" })!
        model.selectSubtitle(manualFullSubtitle)
        model.selectAudio(englishAudio)

        XCTAssertEqual(model.subtitles.first(where: { $0.isSelected })?.id, "5")
    }

    @MainActor
    func testForcedSubtitleMatchingUsesBackendMetadataAndExternalTitleFallback() {
        let full = SubtitleTrack(id: "1", name: "English Full", language: "eng", isSelected: false)
        let forcedByMetadata = SubtitleTrack(
            id: "2", name: "English", language: "eng", isSelected: false, isForced: true
        )
        let forcedByExternalTitle = SubtitleTrack(
            id: "3", name: "English (Forced)", language: "eng", isSelected: false
        )

        XCTAssertTrue(PlayerViewModel.isForcedSubtitle(forcedByMetadata))
        XCTAssertTrue(PlayerViewModel.isForcedSubtitle(forcedByExternalTitle))
        XCTAssertEqual(
            PlayerViewModel.matchingForcedSubtitle(in: [full, forcedByMetadata], language: "English")?.id,
            "2"
        )
        XCTAssertEqual(
            PlayerViewModel.matchingForcedSubtitle(in: [full, forcedByExternalTitle], language: "English")?.id,
            "3"
        )
    }

    @MainActor
    func testForcedSubtitleLabelsMatchWholeWords() {
        for label in ["English (Forced)", "FORCED", "Español - Forzado", "Español [Forzados]"] {
            XCTAssertTrue(PlayerViewModel.isForcedSubtitleLabel(label), label)
        }
        for label in ["English Full", "Unforced", "Reinforced", "Forcedly", "", "ForzadosExtra"] {
            XCTAssertFalse(PlayerViewModel.isForcedSubtitleLabel(label), label)
        }
        XCTAssertFalse(PlayerViewModel.isForcedSubtitleLabel(nil))
    }

    @MainActor
    func testPreferredSubtitleFormatPicksSRTAheadOfPGSAndRespectsLanguageAndForcedPolicies() throws {
        let savedSubtitleLanguages = ProfileSettings.current.string(forKey: SettingsKey.subtitleLanguages)
        let savedAudioLanguage = ProfileSettings.current.string(forKey: SettingsKey.audioLanguage)
        let savedSmartMatching = ProfileSettings.current.object(forKey: SettingsKey.smartSubtitleMatching)
        let savedForcedSubtitles = ProfileSettings.current.object(forKey: SettingsKey.forcedSubtitles)
        let savedPreferExternal = ProfileSettings.current.object(forKey: SettingsKey.preferExternalSubtitles)
        let savedFormat = ProfileSettings.current.string(forKey: SettingsKey.preferredSubtitleFormat)
        addTeardownBlock {
            if let savedSubtitleLanguages {
                ProfileSettings.current.set(savedSubtitleLanguages, forKey: SettingsKey.subtitleLanguages)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.subtitleLanguages)
            }
            if let savedAudioLanguage {
                ProfileSettings.current.set(savedAudioLanguage, forKey: SettingsKey.audioLanguage)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.audioLanguage)
            }
            if let savedSmartMatching {
                ProfileSettings.current.set(savedSmartMatching, forKey: SettingsKey.smartSubtitleMatching)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.smartSubtitleMatching)
            }
            if let savedForcedSubtitles {
                ProfileSettings.current.set(savedForcedSubtitles, forKey: SettingsKey.forcedSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.forcedSubtitles)
            }
            if let savedPreferExternal {
                ProfileSettings.current.set(savedPreferExternal, forKey: SettingsKey.preferExternalSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.preferExternalSubtitles)
            }
            if let savedFormat {
                ProfileSettings.current.set(savedFormat, forKey: SettingsKey.preferredSubtitleFormat)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.preferredSubtitleFormat)
            }
        }

        ProfileSettings.current.set(SubtitleLanguagePreferences.encode(["English"]), forKey: SettingsKey.subtitleLanguages)
        ProfileSettings.current.set("Japanese", forKey: SettingsKey.audioLanguage)
        ProfileSettings.current.set(true, forKey: SettingsKey.smartSubtitleMatching)
        ProfileSettings.current.set(false, forKey: SettingsKey.forcedSubtitles)
        ProfileSettings.current.set(false, forKey: SettingsKey.preferExternalSubtitles)
        ProfileSettings.current.set(SubtitleFormatPreference.srt.rawValue, forKey: SettingsKey.preferredSubtitleFormat)

        let pgsTrack = SubtitleTrack(id: "2", name: "English", language: "eng", isSelected: false, codec: "hdmv_pgs_subtitle")
        let srtTrack = SubtitleTrack(id: "3", name: "English", language: "eng", isSelected: false, codec: "subrip")
        let assTrack = SubtitleTrack(id: "4", name: "English", language: "eng", isSelected: false, codec: "ass")

        // Format classifier coverage
        XCTAssertTrue(SubtitleFormatPreference.srt.matches(srtTrack))
        XCTAssertFalse(SubtitleFormatPreference.srt.matches(pgsTrack))
        XCTAssertTrue(SubtitleFormatPreference.text.matches(srtTrack))
        XCTAssertTrue(SubtitleFormatPreference.text.matches(assTrack))
        XCTAssertFalse(SubtitleFormatPreference.text.matches(pgsTrack))
        XCTAssertTrue(SubtitleFormatPreference.pgs.matches(pgsTrack))

        // SRT is picked ahead of PGS even if backend auto-selected PGS first (exercising syncTracks + PlaybackTrackInfo.detail -> SubtitleTrack.codec).
        let coordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil },
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/format-srt-over-pgs.mkv")!))
        coordinator.mpvController.audioTracks = [
            PlaybackTrackInfo(index: 0, id: 1, type: "audio", title: "Japanese", lang: "jpn", selected: true, externalFilename: "")
        ]
        coordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 0, id: 2, type: "sub", title: "English", lang: "eng", selected: true, externalFilename: "", detail: "hdmv_pgs_subtitle"),
            PlaybackTrackInfo(index: 1, id: 3, type: "sub", title: "English", lang: "eng", selected: false, externalFilename: "", detail: "subrip")
        ]
        model.syncTracks()
        XCTAssertEqual(model.subtitles.first(where: { $0.isSelected })?.id, "3")

        // Falls back normally when SRT is unavailable.
        let fallbackCoordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil },
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let fallbackModel = PlayerViewModel(sessionCoordinator: fallbackCoordinator)
        defer {
            fallbackModel.shutdown()
            fallbackCoordinator.stopAll()
        }
        fallbackCoordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/format-fallback.mkv")!))
        fallbackCoordinator.mpvController.audioTracks = [
            PlaybackTrackInfo(index: 0, id: 1, type: "audio", title: "Japanese", lang: "jpn", selected: true, externalFilename: "")
        ]
        fallbackCoordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 0, id: 2, type: "sub", title: "English", lang: "eng", selected: false, externalFilename: "", detail: "hdmv_pgs_subtitle")
        ]
        fallbackModel.syncTracks()
        XCTAssertEqual(fallbackModel.subtitles.first(where: { $0.isSelected })?.id, "2")

        // Respects language priority over format preference (Czech PGS beats English SRT).
        ProfileSettings.current.set(SubtitleLanguagePreferences.encode(["Czech", "English"]), forKey: SettingsKey.subtitleLanguages)
        let langPriorityCoordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil },
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let langPriorityModel = PlayerViewModel(sessionCoordinator: langPriorityCoordinator)
        defer {
            langPriorityModel.shutdown()
            langPriorityCoordinator.stopAll()
        }
        langPriorityCoordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/format-lang-priority.mkv")!))
        langPriorityCoordinator.mpvController.audioTracks = [
            PlaybackTrackInfo(index: 0, id: 1, type: "audio", title: "Japanese", lang: "jpn", selected: true, externalFilename: "")
        ]
        langPriorityCoordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 0, id: 3, type: "sub", title: "English", lang: "eng", selected: false, externalFilename: "", detail: "subrip"),
            PlaybackTrackInfo(index: 1, id: 5, type: "sub", title: "Czech", lang: "cze", selected: false, externalFilename: "", detail: "pgssub")
        ]
        langPriorityModel.syncTracks()
        XCTAssertEqual(langPriorityModel.subtitles.first(where: { $0.isSelected })?.id, "5")

        // Respects forced-subtitle policy (forced SRT beats forced PGS; never picks full SRT).
        ProfileSettings.current.set(SubtitleLanguagePreferences.encode(["English"]), forKey: SettingsKey.subtitleLanguages)
        ProfileSettings.current.set("English", forKey: SettingsKey.audioLanguage)
        ProfileSettings.current.set(true, forKey: SettingsKey.forcedSubtitles)
        let forcedCoordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil },
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let forcedModel = PlayerViewModel(sessionCoordinator: forcedCoordinator)
        defer {
            forcedModel.shutdown()
            forcedCoordinator.stopAll()
        }
        forcedCoordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/format-forced.mkv")!))
        forcedCoordinator.mpvController.audioTracks = [
            PlaybackTrackInfo(index: 0, id: 1, type: "audio", title: "English", lang: "eng", selected: true, externalFilename: "")
        ]
        forcedCoordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 0, id: 3, type: "sub", title: "English", lang: "eng", selected: false, externalFilename: "", isForced: false, detail: "subrip"),
            PlaybackTrackInfo(index: 1, id: 6, type: "sub", title: "English Forced", lang: "eng", selected: false, externalFilename: "", isForced: true, detail: "hdmv_pgs_subtitle"),
            PlaybackTrackInfo(index: 2, id: 7, type: "sub", title: "English Forced", lang: "eng", selected: false, externalFilename: "", isForced: true, detail: "subrip")
        ]
        forcedModel.syncTracks()
        XCTAssertEqual(forcedModel.subtitles.first(where: { $0.isSelected })?.id, "7")

        // Preloading external subtitles also honors preferred format.
        let extVTT = NuvioSubtitle(url: "https://example.test/en.vtt", language: "eng", label: "English")
        let extSRT = NuvioSubtitle(url: "https://example.test/en.srt", language: "eng", label: "English")
        XCTAssertEqual(
            PlayerViewModel.smartMatchedSubtitles(in: [extVTT, extSRT], preferredFormat: .srt).map(\.url),
            [extSRT.url]
        )
    }

    @MainActor
    func testForcedSubtitlePolicyAppliesWithUntaggedAudioAndEarlyExternalSubtitles() throws {
        let savedSubtitleLanguages = ProfileSettings.current.string(forKey: SettingsKey.subtitleLanguages)
        let savedAudioLanguage = ProfileSettings.current.string(forKey: SettingsKey.audioLanguage)
        let savedSmartMatching = ProfileSettings.current.object(forKey: SettingsKey.smartSubtitleMatching)
        let savedForcedSubtitles = ProfileSettings.current.object(forKey: SettingsKey.forcedSubtitles)
        let savedPreferExternal = ProfileSettings.current.object(forKey: SettingsKey.preferExternalSubtitles)
        addTeardownBlock {
            if let savedSubtitleLanguages {
                ProfileSettings.current.set(savedSubtitleLanguages, forKey: SettingsKey.subtitleLanguages)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.subtitleLanguages)
            }
            if let savedAudioLanguage {
                ProfileSettings.current.set(savedAudioLanguage, forKey: SettingsKey.audioLanguage)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.audioLanguage)
            }
            if let savedSmartMatching {
                ProfileSettings.current.set(savedSmartMatching, forKey: SettingsKey.smartSubtitleMatching)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.smartSubtitleMatching)
            }
            if let savedForcedSubtitles {
                ProfileSettings.current.set(savedForcedSubtitles, forKey: SettingsKey.forcedSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.forcedSubtitles)
            }
            if let savedPreferExternal {
                ProfileSettings.current.set(savedPreferExternal, forKey: SettingsKey.preferExternalSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.preferExternalSubtitles)
            }
        }

        // 1. Untagged ("und") audio track uses content metadata language so preferred-language films get forced subs instead of full.
        let untaggedAudio = AudioTrack(id: "1", name: "AAC 5.1", language: "und", isSelected: true)
        XCTAssertEqual(
            PlayerViewModel.automaticSubtitlePolicy(
                selectedAudio: untaggedAudio,
                preferredAudioLanguage: "English",
                preferredSubtitleLanguages: ["English"],
                allowForcedSubtitles: true,
                contentLanguage: "en"
            ),
            .forced(language: "English")
        )
        // Foreign content language still receives full subtitles when audio is untagged.
        XCTAssertEqual(
            PlayerViewModel.automaticSubtitlePolicy(
                selectedAudio: untaggedAudio,
                preferredAudioLanguage: "English",
                preferredSubtitleLanguages: ["English"],
                allowForcedSubtitles: true,
                contentLanguage: "ja"
            ),
            .preferredLanguages(["English"])
        )

        // 2. Even if an add-on full subtitle queued before audioTracks with Original audio, once English audio + forced subtitle arrive, forced wins over full.
        ProfileSettings.current.set(SubtitleLanguagePreferences.encode(["English"]), forKey: SettingsKey.subtitleLanguages)
        ProfileSettings.current.set("Original", forKey: SettingsKey.audioLanguage)
        ProfileSettings.current.set(true, forKey: SettingsKey.smartSubtitleMatching)
        ProfileSettings.current.set(true, forKey: SettingsKey.forcedSubtitles)
        ProfileSettings.current.set(false, forKey: SettingsKey.preferExternalSubtitles)

        let coordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil },
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/forced-early-ext.mkv")!))
        model.activeMeta = NuvioMeta(id: "tt-forced-early-ext", name: "English Movie", type: "movie")

        let fullAddon = NuvioSubtitle(url: "https://example.test/en-full.srt", language: "eng", label: "English")
        model.mergeExternalSubtitles([fullAddon])

        coordinator.mpvController.audioTracks = [
            PlaybackTrackInfo(index: 0, id: 1, type: "audio", title: "English", lang: "eng", selected: true, externalFilename: "")
        ]
        coordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 0, id: 2, type: "sub", title: "English", lang: "eng", selected: true, externalFilename: "", isForced: false),
            PlaybackTrackInfo(index: 1, id: 3, type: "sub", title: "English Forced", lang: "eng", selected: false, externalFilename: "", isForced: true)
        ]
        model.syncTracks()

        XCTAssertEqual(model.subtitles.first(where: { $0.isSelected })?.id, "3")
        XCTAssertFalse(model.isExternalSubtitleSelected(fullAddon))

        // 3. If no forced track exists while an early external full subtitle is still pending (or off already appears selected mid-load), forced policy clears pending external selection, locks preference, and keeps subtitles off instead of falling back to full.
        let noForcedCoordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil },
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let noForcedModel = PlayerViewModel(sessionCoordinator: noForcedCoordinator)
        defer {
            noForcedModel.shutdown()
            noForcedCoordinator.stopAll()
        }
        noForcedCoordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/forced-no-forced-track.mkv")!))
        noForcedModel.activeMeta = NuvioMeta(id: "tt-forced-no-track", name: "English Movie", type: "movie")
        noForcedModel.mergeExternalSubtitles([fullAddon])

        noForcedCoordinator.mpvController.audioTracks = [
            PlaybackTrackInfo(index: 0, id: 1, type: "audio", title: "English", lang: "eng", selected: true, externalFilename: "")
        ]
        noForcedModel.syncTracks()
        XCTAssertFalse(noForcedModel.didApplySubtitlePreference)

        noForcedCoordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 0, id: 2, type: "sub", title: "English", lang: "eng", selected: false, externalFilename: "", isForced: false)
        ]
        noForcedModel.syncTracks()

        XCTAssertTrue(noForcedModel.didApplySubtitlePreference)
        XCTAssertEqual(noForcedModel.subtitles.first(where: { $0.isSelected })?.id, "off")
        XCTAssertFalse(noForcedModel.hasSelectedExternalSubtitle)
    }

    @MainActor
    func testAetherOverlayStatePublishesClockIndependently() {
        let state = AetherSubtitleOverlayState()
        state.updateSourceTime(12.5)

        XCTAssertEqual(state.sourceTime, 12.5)
    }

    @MainActor
    func testAetherDisplaySizeAppliesAnamorphicPixelAspectRatio() {
        let size = AetherPlaybackController.displayVideoSize(
            codedWidth: 720,
            codedHeight: 576,
            pixelAspectRatio: 64.0 / 45.0
        )

        XCTAssertEqual(size.width, 1024, accuracy: 0.001)
        XCTAssertEqual(size.height, 576, accuracy: 0.001)
    }

    @MainActor
    private func makeASSFrameTestRenderer(
        dialogueFontScale: Double? = nil,
        includesPositionedSign: Bool = false
    ) -> (renderer: LibassSubtitleRenderer, builder: ASSScriptBuilder) {
        let renderer = LibassSubtitleRenderer(
            fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            dialogueFontScale: dialogueFontScale)
        let header = """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 1920
        PlayResY: 1080

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1
        Style: AltStyle,Arial,24,&H00FFFF00,&H000000FF,&H00000000,&H00000000,1,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1
        """
        let builder = ASSScriptBuilder(header: header)
        let events: [(String, Double, Double)] = includesPositionedSign
            ? [
                ("0,0,Default,,0,0,0,,Ordinary dialogue", 1, 2),
                ("0,0,Default,,0,0,0,,{\\an7\\pos(960,200)}Positioned sign", 3, 5)
            ]
            : [
                ("0,0,Default,,0,0,0,,Same line", 1, 2),
                ("1,0,AltStyle,,0,0,0,,Same line", 3, 5)
            ]
        for (rawEventText, start, end) in events {
            XCTAssertTrue(builder.add(rawEventText: rawEventText, start: start, end: end))
        }
        renderer.setCanvasSize(CGSize(width: 1920, height: 1080), scale: 1)
        renderer.loadTrack(content: builder.script())
        let loadedExpectation = expectation(description: "track loaded")
        renderer.loadFrame(offset: 0) { _ in
            loadedExpectation.fulfill()
        }
        wait(for: [loadedExpectation], timeout: 2.0)
        return (renderer, builder)
    }

    @MainActor
    func testASSDialogueFontScaleGrowsDialogueButPreservesPositionedSign() throws {
        let (ordinaryRenderer, ordinaryBuilder) = makeASSFrameTestRenderer(includesPositionedSign: true)
        let (scaledRenderer, scaledBuilder) = makeASSFrameTestRenderer(
            dialogueFontScale: 2,
            includesPositionedSign: true
        )

        let ordinaryDialogue = try XCTUnwrap(renderedASSnapshot(
            ordinaryRenderer, builder: ordinaryBuilder, at: 1.5
        ).image?.imageRect)
        let scaledDialogue = try XCTUnwrap(renderedASSnapshot(
            scaledRenderer, builder: scaledBuilder, at: 1.5
        ).image?.imageRect)
        XCTAssertGreaterThan(scaledDialogue.width, ordinaryDialogue.width)
        XCTAssertGreaterThan(scaledDialogue.height, ordinaryDialogue.height)

        let ordinarySign = try XCTUnwrap(renderedASSnapshot(
            ordinaryRenderer, builder: ordinaryBuilder, at: 3.5
        ).image?.imageRect)
        let scaledSign = try XCTUnwrap(renderedASSnapshot(
            scaledRenderer, builder: scaledBuilder, at: 3.5
        ).image?.imageRect)
        XCTAssertEqual(scaledSign.origin.x, ordinarySign.origin.x, accuracy: 1)
        XCTAssertEqual(scaledSign.origin.y, ordinarySign.origin.y, accuracy: 1)
        XCTAssertEqual(scaledSign.width, ordinarySign.width, accuracy: 1)
        XCTAssertEqual(scaledSign.height, ordinarySign.height, accuracy: 1)
    }

    @MainActor
    private func eventIdentity(_ builder: ASSScriptBuilder, at offset: TimeInterval) -> [String] {
        ASSRenderCoordinator.activeDialogueIdentity(in: builder.eventIdentitySnapshot(), at: offset)
    }

    @MainActor
    private func renderedASSnapshot(_ renderer: LibassSubtitleRenderer, builder: ASSScriptBuilder,
                                    at offset: TimeInterval) -> ASSRenderSnapshot {
        var image: ASSFrameImage?
        let loadedExpectation = expectation(description: "loadFrame_\(offset)")
        renderer.loadFrame(offset: offset) { rendered in
            image = rendered
            loadedExpectation.fulfill()
        }
        wait(for: [loadedExpectation], timeout: 2.0)
        return ASSRenderSnapshot(
            offset: offset,
            image: image,
            dialogueIdentity: eventIdentity(builder, at: offset),
            rendererGeneration: 1,
            rendererID: ObjectIdentifier(renderer))
    }

    @MainActor
    private func nilASSnapshot(_ renderer: LibassSubtitleRenderer, builder: ASSScriptBuilder,
                               at offset: TimeInterval) -> ASSRenderSnapshot {
        ASSRenderSnapshot(
            offset: offset,
            image: nil,
            dialogueIdentity: eventIdentity(builder, at: offset),
            rendererGeneration: 1,
            rendererID: ObjectIdentifier(renderer))
    }

    @MainActor
    private func assRenderTarget(
        identity: [String],
        validity: Range<Double>,
        at offset: TimeInterval,
        renderer: LibassSubtitleRenderer,
        timelineRevision: Int = 3,
        playbackRevision: Int = 7
    ) -> ASSRenderCoordinator.RenderTarget {
        ASSRenderCoordinator.RenderTarget(
            offset: offset,
            identity: identity,
            validity: validity,
            rendererGeneration: 1,
            rendererID: ObjectIdentifier(renderer),
            timelineRevision: timelineRevision,
            playbackRevision: playbackRevision
        )
    }

    @MainActor
    func testASSFrameHostFollowsRenderedOffsetsAcrossClockLagSeekAndExpiry() {
        let (renderer, builder) = makeASSFrameTestRenderer()
        let reloadSignal = PassthroughSubject<ASSRenderCoordinator.ReloadEvent, Never>()
        let hostView = ASSFrameHostView(
            renderer: renderer,
            reloadSignal: reloadSignal,
            onCanvasSizeChanged: nil
        )

        let subview = hostView.subviews.first(where: { $0 is UIImageView }) as? UIImageView
        XCTAssertNotNil(subview)
        let lineB = renderedASSnapshot(renderer, builder: builder, at: 3.05)
        XCTAssertNotNil(lineB.image)
        XCTAssertTrue(lineB.dialogueIdentity.contains { $0.contains("AltStyle") })
        reloadSignal.send(.frameRendered(lineB))
        XCTAssertNotNil(subview?.image)
        XCTAssertFalse(subview?.isHidden ?? true)

        // A lagging SwiftUI clock sample (2.95) has no visibility input to apply;
        // the frame rendered at 3.05 remains on screen until another render event.
        let displayedBImage = subview?.image
        XCTAssertNotNil(displayedBImage)
        XCTAssertFalse(subview?.isHidden ?? true)

        // Re-rendering the same active line keeps the UIImage instance when its
        // CGImage and rect are unchanged.
        reloadSignal.send(.frameRendered(renderedASSnapshot(renderer, builder: builder, at: 4.5)))
        XCTAssertTrue(subview?.image === displayedBImage)
        XCTAssertFalse(subview?.isHidden ?? true)

        // Seeking into A/B's gap authoritatively clears the old B frame.
        let gap = renderedASSnapshot(renderer, builder: builder, at: 2.5)
        XCTAssertNil(gap.image)
        XCTAssertTrue(gap.dialogueIdentity.isEmpty)
        reloadSignal.send(.frameRendered(gap))
        XCTAssertNil(subview?.image)
        XCTAssertTrue(subview?.isHidden ?? false)

        // A seek back to A draws only A, and the exact rendered end clears it
        // even when no periodic observer sample has caught up yet.
        let lineA = renderedASSnapshot(renderer, builder: builder, at: 1.5)
        XCTAssertNotNil(lineA.image)
        XCTAssertTrue(lineA.dialogueIdentity.contains { $0.contains("Default") })
        reloadSignal.send(.frameRendered(lineA))
        XCTAssertNotNil(subview?.image)
        XCTAssertFalse(subview?.isHidden ?? true)

        let expired = renderedASSnapshot(renderer, builder: builder, at: 5.1)
        XCTAssertNil(expired.image)
        reloadSignal.send(.frameRendered(expired))
        XCTAssertNil(subview?.image)
        XCTAssertTrue(subview?.isHidden ?? false)
    }

    @MainActor
    func testASSReloadNilPreservesOnlyTheSameActiveDialogueIdentity() {
        let (renderer, builder) = makeASSFrameTestRenderer()
        let timeline = builder.eventIdentitySnapshot()
        let lineBState = ASSRenderCoordinator.dialogueIdentityState(in: timeline, at: 4.5)
        XCTAssertEqual(lineBState.validity, 3.0..<5.0)
        XCTAssertFalse(lineBState.validity.contains(1.5))
        let reloadSignal = PassthroughSubject<ASSRenderCoordinator.ReloadEvent, Never>()
        let hostView = ASSFrameHostView(renderer: renderer, reloadSignal: reloadSignal,
                                        onCanvasSizeChanged: nil)
        let subview = hostView.subviews.first(where: { $0 is UIImageView }) as? UIImageView

        // The renderer's convenience lookup only returns text, so these two
        // same-text lines appear equal there despite their distinct style/times.
        XCTAssertEqual(renderer.dialogues(at: 4.5), renderer.dialogues(at: 1.5))
        XCTAssertNotEqual(eventIdentity(builder, at: 4.5), eventIdentity(builder, at: 1.5))

        reloadSignal.send(.frameRendered(renderedASSnapshot(renderer, builder: builder, at: 3.05)))
        let visibleB = subview?.image
        XCTAssertNotNil(visibleB)

        reloadSignal.send(.began)
        reloadSignal.send(.finished(nilASSnapshot(renderer, builder: builder, at: 4.5)))
        XCTAssertTrue(subview?.image === visibleB)
        XCTAssertFalse(subview?.isHidden ?? true)

        // A nil completion at A's exact rendered offset cannot revive B.
        reloadSignal.send(.began)
        reloadSignal.send(.finished(nilASSnapshot(renderer, builder: builder, at: 1.5)))
        XCTAssertNil(subview?.image)
        XCTAssertTrue(subview?.isHidden ?? false)

        // Nor can a nil completion with no active dialogue preserve a stale frame.
        reloadSignal.send(.frameRendered(renderedASSnapshot(renderer, builder: builder, at: 3.05)))
        XCTAssertNotNil(subview?.image)
        reloadSignal.send(.began)
        reloadSignal.send(.finished(nilASSnapshot(renderer, builder: builder, at: 2.5)))
        XCTAssertNil(subview?.image)
        XCTAssertTrue(subview?.isHidden ?? false)
    }

    private var libassTestHeader: String {
        """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 1920
        PlayResY: 1080

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Arial,40,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1
        """
    }

    @MainActor
    private func loadedLibassRenderer(script: String) -> LibassSubtitleRenderer {
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        renderer.setCanvasSize(CGSize(width: 1920, height: 1080), scale: 1)
        renderer.loadTrack(content: script)
        return renderer
    }

    @MainActor
    private func libassFrame(_ renderer: LibassSubtitleRenderer, at offset: TimeInterval) -> ASSFrameImage? {
        var image: ASSFrameImage?
        let rendered = expectation(description: "libass frame at \(offset)")
        renderer.loadFrame(offset: offset) { frame in
            image = frame
            rendered.fulfill()
        }
        wait(for: [rendered], timeout: 2.0)
        return image
    }

    /// A line arriving while another shows (cues come about a second ahead) used to reload the
    /// whole script and hide the line on screen until the next one started.
    @MainActor
    func testLibassLineAddedLaterKeepsTheLineOnScreen() throws {
        let builder = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(builder.add(rawEventText: "0,0,Default,,0,0,0,,First line", start: 1, end: 3))
        let renderer = loadedLibassRenderer(script: builder.script())
        let before = try XCTUnwrap(libassFrame(renderer, at: 2.0))

        XCTAssertTrue(builder.add(rawEventText: "0,0,Default,,0,0,0,,Second line", start: 3.1, end: 5))
        let added = try XCTUnwrap(builder.eventIdentitySnapshot().last?.identity)
        renderer.appendEvents([added])

        let after = try XCTUnwrap(libassFrame(renderer, at: 2.2))
        XCTAssertTrue(after.image === before.image)
        XCTAssertNil(libassFrame(renderer, at: 3.05))
        XCTAssertNotNil(libassFrame(renderer, at: 4.0))
    }

    @MainActor
    func testLibassWholeScriptReloadKeepsAnUnchangedLine() throws {
        let builder = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(builder.add(rawEventText: "0,0,Default,,0,0,0,,Line", start: 1, end: 3))
        let renderer = loadedLibassRenderer(script: builder.script())
        XCTAssertNotNil(libassFrame(renderer, at: 2.0))

        renderer.loadTrack(content: builder.script())
        XCTAssertNotNil(libassFrame(renderer, at: 2.1))
    }

    /// libass stacks overlapping lines of a layer by ReadOrder; lines added later are numbered
    /// as a whole script numbers them (by start, then arrival).
    @MainActor
    func testLibassLinesAddedLaterStackLikeAWholeScript() throws {
        let early = "0,0,Default,,0,0,0,,Earlier start that arrived later"
        let late = "0,0,Default,,0,0,0,,Later start"
        let whole = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(whole.add(rawEventText: late, start: 2, end: 5))
        XCTAssertTrue(whole.add(rawEventText: early, start: 1, end: 5))
        let wholeRenderer = loadedLibassRenderer(script: whole.script())

        let partial = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(partial.add(rawEventText: late, start: 2, end: 5))
        let appendedRenderer = loadedLibassRenderer(script: partial.script())
        XCTAssertTrue(partial.add(rawEventText: early, start: 1, end: 5))
        let earlyLine = try XCTUnwrap(partial.eventIdentitySnapshot().first?.identity)
        appendedRenderer.appendEvents([earlyLine])

        let wholeFrame = try XCTUnwrap(libassFrame(wholeRenderer, at: 3))
        let appendedFrame = try XCTUnwrap(libassFrame(appendedRenderer, at: 3))
        XCTAssertEqual(appendedFrame.imageRect, wholeFrame.imageRect)
        XCTAssertEqual(
            appendedFrame.pieces.map { $0.image.dataProvider?.data as Data? },
            wholeFrame.pieces.map { $0.image.dataProvider?.data as Data? }
        )
    }

    /// Lines added in start order, as playback brings them, are numbered by continuing the count;
    /// they stack the same as in a whole script.
    @MainActor
    func testLibassLinesAddedInStartOrderStackLikeAWholeScript() throws {
        let lines = (0..<6).map { "0,0,Default,,0,0,0,,Line \($0)" }
        let whole = ASSScriptBuilder(header: libassTestHeader)
        for (index, line) in lines.enumerated() {
            XCTAssertTrue(whole.add(rawEventText: line, start: 1 + Double(index) * 0.1, end: 5))
        }
        let wholeRenderer = loadedLibassRenderer(script: whole.script())

        let partial = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(partial.add(rawEventText: lines[0], start: 1, end: 5))
        let appendedRenderer = loadedLibassRenderer(script: partial.script())
        for (index, line) in lines.enumerated().dropFirst() {
            let start = 1 + Double(index) * 0.1
            XCTAssertTrue(partial.add(rawEventText: line, start: start, end: 5))
            let event = try XCTUnwrap(ASSRenderCoordinator.scriptEvent(line, start: start, end: 5))
            appendedRenderer.appendEvents([event.identity])
        }

        let wholeFrame = try XCTUnwrap(libassFrame(wholeRenderer, at: 3))
        let appendedFrame = try XCTUnwrap(libassFrame(appendedRenderer, at: 3))
        XCTAssertEqual(appendedFrame.imageRect, wholeFrame.imageRect)
        XCTAssertEqual(
            appendedFrame.pieces.map { $0.image.dataProvider?.data as Data? },
            wholeFrame.pieces.map { $0.image.dataProvider?.data as Data? }
        )
    }

    /// Lines far apart get a picture each, so a title at the top and dialogue at the bottom
    /// no longer make one picture of the whole screen between them.
    @MainActor
    func testLibassFarApartLinesGetAPictureEach() throws {
        let builder = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(builder.add(rawEventText: "0,0,Default,,0,0,0,,{\\an8}Title at the top", start: 1, end: 5))
        XCTAssertTrue(builder.add(rawEventText: "0,0,Default,,0,0,0,,Dialogue at the bottom", start: 1, end: 5))
        let renderer = loadedLibassRenderer(script: builder.script())
        let frame = try XCTUnwrap(libassFrame(renderer, at: 2))

        XCTAssertEqual(frame.pieces.count, 2)
        let piecePixels = frame.pieces.reduce(0) { $0 + $1.image.width * $1.image.height }
        let unionPixels = Int(frame.imageRect.width * frame.imageRect.height)
        XCTAssertLessThan(piecePixels * 4, unionPixels)
        for piece in frame.pieces {
            XCTAssertEqual(CGFloat(piece.image.width), piece.rect.width, "shown at its own size")
            XCTAssertEqual(CGFloat(piece.image.height), piece.rect.height)
            XCTAssertTrue(frame.imageRect.contains(piece.rect))
        }
    }

    /// While a sign moves, the dialogue's picture is the one already made, so only the sign is
    /// blended again and handed to the screen.
    @MainActor
    func testLibassKeepsTheUnchangedPictureWhileASignMoves() throws {
        let builder = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(builder.add(rawEventText: "0,0,Default,,0,0,0,,Dialogue at the bottom", start: 1, end: 5))
        XCTAssertTrue(builder.add(
            rawEventText: "0,0,Default,,0,0,0,,{\\an7\\move(100,100,900,100)}Moving sign",
            start: 1,
            end: 5
        ))
        let renderer = loadedLibassRenderer(script: builder.script())
        let first = try XCTUnwrap(libassFrame(renderer, at: 2))
        let second = try XCTUnwrap(libassFrame(renderer, at: 3))
        XCTAssertEqual(first.pieces.count, 2)
        XCTAssertEqual(second.pieces.count, 2)

        func lowest(_ frame: ASSFrameImage) throws -> ASSFrameImage.Piece {
            try XCTUnwrap(frame.pieces.max { $0.rect.maxY < $1.rect.maxY })
        }
        func highest(_ frame: ASSFrameImage) throws -> ASSFrameImage.Piece {
            try XCTUnwrap(frame.pieces.min { $0.rect.minY < $1.rect.minY })
        }
        XCTAssertTrue(try lowest(first).image === lowest(second).image)
        XCTAssertGreaterThan(try highest(second).rect.minX, try highest(first).rect.minX + 100)
        XCTAssertFalse(try highest(first).image === highest(second).image)
    }

    func testASSPieceGroupsJoinNearLayersAndKeepFarOnesApart() {
        let rects = [
            ASSPixelRect(minX: 0, minY: 0, maxX: 100, maxY: 50),
            ASSPixelRect(minX: 0, minY: 1000, maxX: 100, maxY: 1050),
            ASSPixelRect(minX: 110, minY: 0, maxX: 200, maxY: 50),
            ASSPixelRect(minX: 5, minY: 5, maxX: 5, maxY: 40),
            ASSPixelRect(minX: 50, minY: 1010, maxX: 300, maxY: 1040),
        ]
        let groups = LibassSubtitleRenderer.pieceGroups(rects, gap: 16)
        XCTAssertEqual(groups.map(\.members).sorted { $0[0] < $1[0] }, [[0, 2], [1, 4]],
                       "near layers join, an empty one is left out, each keeps libass's order")
        XCTAssertEqual(Set(groups.map(\.bounds)), [
            ASSPixelRect(minX: 0, minY: 0, maxX: 200, maxY: 50),
            ASSPixelRect(minX: 0, minY: 1000, maxX: 300, maxY: 1050),
        ])

        // A layer bridging two areas joins them, whatever order the layers come in.
        let bridged = LibassSubtitleRenderer.pieceGroups([
            ASSPixelRect(minX: 0, minY: 0, maxX: 10, maxY: 10),
            ASSPixelRect(minX: 500, minY: 0, maxX: 510, maxY: 10),
            ASSPixelRect(minX: 0, minY: 0, maxX: 510, maxY: 10),
        ], gap: 16)
        XCTAssertEqual(bridged.map(\.members), [[0, 1, 2]])
    }

    func testASSPieceGroupsPastTheLimitMergeWhereLeastAreaIsAdded() {
        let rects = [
            ASSPixelRect(minX: 0, minY: 0, maxX: 10, maxY: 10),
            ASSPixelRect(minX: 1000, minY: 0, maxX: 1010, maxY: 10),
            ASSPixelRect(minX: 40, minY: 0, maxX: 50, maxY: 10),
        ]
        let groups = LibassSubtitleRenderer.pieceGroups(rects, gap: 16, maximumPieces: 2)
        XCTAssertEqual(groups.map(\.members).sorted { $0[0] < $1[0] }, [[0, 2], [1]])
        for (index, group) in groups.enumerated() {
            for other in groups[(index + 1)...] {
                XCTAssertFalse(group.bounds.isNear(other.bounds, gap: 0), "pictures never overlap")
            }
        }
    }

    /// The Release blend (8 bits, in place) gives what premultiplied blending in floats gives.
    func testASSMaskPackingKeepsEveryMaskApartOnItsPage() {
        let sizes: [(width: Int, height: Int)] = [
            (300, 40), (500, 80), (900, 30), (5000, 20), (200, 3000), (700, 1500), (100, 10), (1024, 600),
        ]
        let packing = LibassSubtitleRenderer.packMasks(sizes, pageWidth: 1024, maximumPageHeight: 2048)
        XCTAssertEqual(packing.spots.count, sizes.count)
        var placed: [Int: [(x: Int, y: Int, width: Int, height: Int)]] = [:]
        for (index, size) in sizes.enumerated() {
            let spot = packing.spots[index]
            let page = packing.pages[spot.page]
            XCTAssertLessThanOrEqual(spot.x + size.width, page.width, "mask \(index) inside its page")
            XCTAssertLessThanOrEqual(spot.y + size.height, page.height, "mask \(index) inside its page")
            for other in placed[spot.page, default: []] {
                let apart = spot.x >= other.x + other.width || other.x >= spot.x + size.width
                    || spot.y >= other.y + other.height || other.y >= spot.y + size.height
                XCTAssertTrue(apart, "mask \(index) overlaps another on page \(spot.page)")
            }
            placed[spot.page, default: []].append((spot.x, spot.y, size.width, size.height))
        }
        // Too wide, or too high, for a shared page: a page of its own, as big as the mask.
        for index in [3, 4] {
            let page = packing.spots[index].page
            XCTAssertEqual(placed[page]?.count, 1)
            XCTAssertEqual(packing.pages[page].width, sizes[index].width)
            XCTAssertEqual(packing.pages[page].height, sizes[index].height)
        }
        for (index, page) in packing.pages.enumerated() where placed[index]?.count ?? 0 > 1 {
            XCTAssertLessThanOrEqual(page.width, 1024)
            XCTAssertLessThanOrEqual(page.height, 2048)
        }
    }

    /// The GPU draws the frame from libass's masks; it must look as the composed picture does:
    /// overlapping layers, a blurred outline, a half-transparent colour.
    @MainActor
    func testLibassGPUFrameDrawsWhatThePictureShows() throws {
        ASSGPUContext.prepare()
        let deadline = Date().addingTimeInterval(10)
        while ASSGPUContext.ready == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        let context = try XCTUnwrap(ASSGPUContext.ready, "Metal in the simulator")
        let builder = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(builder.add(rawEventText: "0,0,Default,,0,0,0,,Dialogue at the bottom", start: 1, end: 5))
        XCTAssertTrue(builder.add(
            rawEventText: "0,0,Default,,0,0,0,,{\\an7\\pos(200,200)\\bord6\\blur4\\c&H00FFFF&}Glowing sign",
            start: 1, end: 5
        ))
        XCTAssertTrue(builder.add(
            rawEventText: "1,0,Default,,0,0,0,,{\\an7\\pos(260,215)\\1a&H80&\\c&HFF4020&\\fs80}Over it",
            start: 1, end: 5
        ))
        let pictureRenderer = loadedLibassRenderer(script: builder.script())
        let gpuRenderer = LibassSubtitleRenderer(
            fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()), gpuFrames: true
        )
        gpuRenderer.setCanvasSize(CGSize(width: 1920, height: 1080), scale: 1)
        gpuRenderer.loadTrack(content: builder.script())
        let picture = try XCTUnwrap(libassFrame(pictureRenderer, at: 2))
        let gpuImage = try XCTUnwrap(libassFrame(gpuRenderer, at: 2))
        XCTAssertTrue(gpuImage.pieces.isEmpty)
        let frame = try XCTUnwrap(gpuImage.gpu)
        XCTAssertEqual(frame.canvasWidth, 1920)
        XCTAssertEqual(frame.canvasHeight, 1080)
        XCTAssertGreaterThan(frame.quads.count, 3)

        let width = 1920, height = 1080
        let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        targetDescriptor.usage = [.renderTarget, .shaderRead]
        targetDescriptor.storageMode = .shared
        let target = try XCTUnwrap(context.device.makeTexture(descriptor: targetDescriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        let commands = try XCTUnwrap(context.queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
        ASSMetalPresenter.encode(frame, pipeline: context.pipeline, into: encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        var drawn = [UInt8](repeating: 0, count: width * height * 4)
        drawn.withUnsafeMutableBytes { bytes in
            target.getBytes(bytes.baseAddress!, bytesPerRow: width * 4,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }

        var composed = [UInt8](repeating: 0, count: width * height * 4)
        composed.withUnsafeMutableBytes { bytes in
            guard let cg = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return }
            cg.interpolationQuality = .none
            for piece in picture.pieces {
                cg.draw(piece.image, in: CGRect(
                    x: piece.rect.minX, y: CGFloat(height) - piece.rect.maxY,
                    width: piece.rect.width, height: piece.rect.height
                ))
            }
        }

        var covered = 0, different = 0, largest = 0
        for index in stride(from: 0, to: drawn.count, by: 4) where drawn[index + 3] > 0 || composed[index + 3] > 0 {
            covered += 1
            let difference = (0..<4).map { abs(Int(drawn[index + $0]) - Int(composed[index + $0])) }.max() ?? 0
            largest = max(largest, difference)
            if difference > 3 { different += 1 }
        }
        XCTAssertGreaterThan(covered, 10_000)
        XCTAssertLessThan(Double(different), Double(covered) * 0.001, "largest difference \(largest)")
    }

    @MainActor
    func testASSHostViewShowsGPUFramesInAMetalLayer() throws {
        ASSGPUContext.prepare()
        let deadline = Date().addingTimeInterval(10)
        while ASSGPUContext.ready == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        _ = try XCTUnwrap(ASSGPUContext.ready)
        let drive = ASSPresentationDrive()
        let signal = PassthroughSubject<ASSRenderCoordinator.ReloadEvent, Never>()
        let gpuRenderer = LibassSubtitleRenderer(
            fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()), gpuFrames: true
        )
        let metalView = ASSFrameHostView(
            renderer: gpuRenderer, reloadSignal: signal, onCanvasSizeChanged: nil, presentationDrive: drive
        )
        XCTAssertTrue(metalView.subviews.isEmpty)
        XCTAssertTrue(metalView.layer.sublayers?.contains { $0 is CAMetalLayer } == true)
        metalView.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        metalView.layoutIfNeeded()
        let metalLayer = try XCTUnwrap(metalView.layer.sublayers?.compactMap { $0 as? CAMetalLayer }.first)
        XCTAssertEqual(metalLayer.frame, metalView.bounds)
        XCTAssertGreaterThan(metalLayer.drawableSize.width, 0)

        // Only while it is on screen does the drive know a presenter shows the renderer.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        window.addSubview(metalView)
        XCTAssertTrue(drive.hasPresenter(for: ObjectIdentifier(gpuRenderer)))
        metalView.removeFromSuperview()
        XCTAssertFalse(drive.hasPresenter(for: ObjectIdentifier(gpuRenderer)))

        let pictureView = ASSFrameHostView(
            renderer: LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory())),
            reloadSignal: signal, onCanvasSizeChanged: nil, presentationDrive: drive
        )
        XCTAssertEqual(pictureView.subviews.count, 1, "a renderer of pictures keeps the image views")
    }

    func testASSPresentationDriveListsTheVideoFramesToDrawFor() {
        let drive = ASSPresentationDrive()
        let frame = { (index: Int) in CMTime(value: CMTimeValue(index * 40), timescale: 1000) }
        for index in 0..<50 { drive.noteVideoFrame(presentation: frame(index), generation: 7) }

        // Nothing drawn yet: the frame on screen, then the ones up to the limit.
        var listed = drive.videoFrames(after: nil, onScreen: 1.01, through: 1.2)
        XCTAssertEqual(listed.frames, (25...30).map(frame))
        XCTAssertEqual(listed.generation, 7)
        // Then only those after the last drawn.
        listed = drive.videoFrames(after: frame(30), onScreen: 1.1, through: 1.32)
        XCTAssertEqual(listed.frames, [frame(31), frame(32), frame(33)])
        XCTAssertTrue(drive.videoFrames(after: frame(49), onScreen: 2, through: 3).frames.isEmpty)

        // A seek: a new generation starts the list again.
        drive.noteVideoFrame(presentation: frame(10), generation: 9)
        drive.noteVideoFrame(presentation: frame(11), generation: 9)
        listed = drive.videoFrames(after: nil, onScreen: 0.0, through: 1)
        XCTAssertEqual(listed.frames, [frame(10), frame(11)])
        XCTAssertEqual(listed.generation, 9)
        // A frame at or before the last one restarts the run from there.
        drive.noteVideoFrame(presentation: frame(11), generation: 9)
        XCTAssertEqual(drive.videoFrames(after: nil, onScreen: 0, through: 1).frames, [frame(10), frame(11)])

        // The subtitle time of a frame: its time less the delay, without the display lead.
        var timebase: CMTimebase?
        _ = CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(),
                                            timebaseOut: &timebase)
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        drive.setPlan(rendererID: ObjectIdentifier(renderer), timebase: timebase!, shift: 0.08 - 0.5, lead: 0.08)
        let plan = drive.plan(for: ObjectIdentifier(renderer))
        XCTAssertEqual(plan?.subtitleTime(ofVideoFrameAt: 10) ?? 0, 9.5, accuracy: 1e-9)

        XCTAssertNil(drive.currentVideoClock)
        drive.setVideoClock(timebase, lead: 0.08)
        XCTAssertTrue(drive.currentVideoClock?.timebase === timebase)
        drive.setVideoClock(nil, lead: 0.08)
        XCTAssertNil(drive.currentVideoClock)
    }

    /// 24 fps frames muxed in decode order (a B-frame pyramid), item time = source time - 100.
    private func noteItemFrames(
        _ range: Range<Int>, in list: ASSItemFrameTimes, epoch: UInt64, shift: Double = 100
    ) {
        for start in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
            for index in [start, start + 3, start + 1, start + 2] where range.contains(index) {
                list.note(
                    source: CMTime(seconds: Double(index) / 24 + shift, preferredTimescale: 90_000),
                    item: CMTime(value: CMTimeValue(index * 1000), timescale: 24_000),
                    epoch: epoch
                )
            }
        }
    }

    func testASSItemFrameTimesListTheFramesAVPlayerShows() throws {
        let list = ASSItemFrameTimes()
        let axis = PresentationAxisMap.anchored(shiftSeconds: 100)
        func frames(after: Int? = nil, onScreen: Double, through: Double, limit: Int = 100,
                    axis map: PresentationAxisMap? = nil) -> [ASSFrameTime]? {
            list.frames(
                after: after.map { CMTime(value: CMTimeValue($0 * 1000), timescale: 24_000) },
                onScreen: onScreen, through: through, limit: limit, delay: 0.5, axis: map ?? axis
            )
        }
        XCTAssertNil(frames(onScreen: 0, through: 1), "no frames yet")
        noteItemFrames(0..<240, in: list, epoch: 5)

        // Sorted, from the one on screen, each with the subtitle time of its source.
        var listed = try XCTUnwrap(frames(onScreen: 49.5 / 24, through: 52.5 / 24))
        XCTAssertEqual(listed.map { Int(($0.presentation.seconds * 24).rounded()) }, [49, 50, 51, 52])
        XCTAssertEqual(listed[0].presentation, CMTime(value: 49_000, timescale: 24_000), "the exact time written")
        XCTAssertEqual(listed[0].subtitle, 49.0 / 24 + 99.5, accuracy: 0.0001)
        listed = try XCTUnwrap(frames(after: 50, onScreen: 49.5 / 24, through: 5, limit: 2))
        XCTAssertEqual(listed.map { Int(($0.presentation.seconds * 24).rounded()) }, [51, 52])
        // Drawn long ago (a skip ahead): from the picture on, not everything in between.
        listed = try XCTUnwrap(frames(after: 3, onScreen: 200.5 / 24, through: 202 / 24))
        XCTAssertEqual(listed.map { Int(($0.presentation.seconds * 24).rounded()) }, [200, 201, 202])
        // Past the last known frame for long: not known.
        XCTAssertNotNil(frames(onScreen: 10.5, through: 11))
        XCTAssertNil(frames(onScreen: 13, through: 14))

        // A skip starts muxing again at frame 120, on another axis; the frames before it stay.
        noteItemFrames(120..<240, in: list, epoch: 8, shift: 100.2)
        noteItemFrames(0..<240, in: list, epoch: 6, shift: 7)
        var seams = axis
        seams.appendSeam(shiftSeconds: 100.2, activatingAtItemSeconds: 5)
        listed = try XCTUnwrap(frames(onScreen: 118.5 / 24, through: 121.5 / 24, axis: seams))
        XCTAssertEqual(listed.map { Int(($0.presentation.seconds * 24).rounded()) }, [118, 119, 120, 121])
        XCTAssertEqual(listed[1].subtitle, 119.0 / 24 + 99.5, accuracy: 0.0001)
        XCTAssertEqual(listed[2].subtitle, 120.0 / 24 + 99.7, accuracy: 0.0001)

        // AVPlayer turned out to hold the stretch 0.3 s later than it was written.
        let moved = PresentationAxisMap.anchored(shiftSeconds: 99.7)
        listed = try XCTUnwrap(frames(onScreen: 48.5 / 24 + 0.3, through: 50.5 / 24 + 0.3, axis: moved))
        XCTAssertEqual(listed.count, 3)
        XCTAssertEqual(listed[0].presentation.seconds, 2.3, accuracy: 0.001)
        XCTAssertEqual(listed[0].subtitle, 101.5, accuracy: 0.001)
    }

    /// MPVKit/Sources/_LibassNEON has to come from the libass version it is linked into.
    func testLibassMatchesItsARMRoutines() {
        XCTAssertEqual(LibassSubtitleRenderer.libassVersion, 0x0170_5000, "update MPVKit/Sources/_LibassNEON too")
    }

    func testASSItemFrameTimesTakeFramesShownBeforeTheFirstMuxedOne() throws {
        let list = ASSItemFrameTimes()
        noteItemFrames(0..<100, in: list, epoch: 1)
        // An open group: frame 52 comes first, then 50 and 51, which show before it.
        for index in [52, 50, 51, 53] {
            list.note(
                source: CMTime(seconds: Double(index) / 24 + 200, preferredTimescale: 90_000),
                item: CMTime(value: CMTimeValue(index * 1000), timescale: 24_000), epoch: 2
            )
        }
        let listed = try XCTUnwrap(list.frames(
            after: nil, onScreen: 48.5 / 24, through: 60, limit: 100, delay: 0, axis: PresentationAxisMap()
        ))
        XCTAssertEqual(listed.map { Int(($0.presentation.seconds * 24).rounded()) }, [48, 49, 50, 51, 52, 53])
        XCTAssertEqual(listed.map { $0.subtitle > 150 }, [false, false, true, true, true, true])
    }

    /// Resume of a title just closed: the engine reports every segment it kept, then muxes on from
    /// where they end, or one of them again.
    func testASSItemFrameTimesTakeAWholeFilmKeptFromTheLastTime() throws {
        let list = ASSItemFrameTimes()
        let film = 3 * 3600 * 24
        XCTAssertLessThan(film, ASSItemFrameTimes.capacity)
        let start = Date()
        noteItemFrames(0..<film, in: list, epoch: 3)
        XCTAssertLessThan(-start.timeIntervalSinceNow, 5)
        func frames(at index: Int, limit: Int = 3) -> [ASSFrameTime]? {
            list.frames(after: nil, onScreen: (Double(index) + 0.5) / 24, through: .infinity, limit: limit, delay: 0, axis: PresentationAxisMap())
        }
        for index in [0, film / 2, film - 3] {
            XCTAssertEqual(frames(at: index)?.map { Int(($0.presentation.seconds * 24).rounded()) }, [index, index + 1, index + 2])
        }
        // Muxed again in the same epoch, a fraction of a millisecond off: one frame, the later one.
        for index in 1000..<1004 {
            list.note(
                source: CMTime(seconds: Double(index) / 24 + 300, preferredTimescale: 90_000),
                item: CMTime(value: CMTimeValue(index * 1000 + 12), timescale: 24_000), epoch: 3
            )
        }
        let listed = try XCTUnwrap(frames(at: 999, limit: 6))
        XCTAssertEqual(listed.map { Int(($0.presentation.seconds * 24).rounded()) }, [999, 1000, 1001, 1002, 1003, 1004])
        XCTAssertEqual(listed.map { $0.subtitle > 330 }, [false, true, true, true, true, false])
    }

    func testASSFrameScheduleSkipsFramesThatCannotBeReady() {
        let frames = (10..<20).map {
            ASSFrameTime(presentation: CMTime(value: CMTimeValue($0 * 40), timescale: 1000), subtitle: Double($0) * 0.04)
        }
        XCTAssertEqual(ASSFrameSchedule.next(frames, ready: 0.3), frames[0], "in time: in order")
        XCTAssertEqual(ASSFrameSchedule.next(frames, ready: 0.41), frames[1], "0.40 s cannot be ready")
        XCTAssertEqual(ASSFrameSchedule.next(frames, ready: 0.55), frames[4])
        XCTAssertEqual(ASSFrameSchedule.next(frames, ready: 5), frames[9], "all late: the newest")
        XCTAssertNil(ASSFrameSchedule.next([], ready: 0))
        XCTAssertEqual(ASSFrameSchedule.expectedCost(after: 0.05, previous: 0.01), 0.05)
        XCTAssertEqual(ASSFrameSchedule.expectedCost(after: 0, previous: 0.05), 0.04, accuracy: 1e-9)
    }

    func testASSPresentationDriveListsRefreshesWhereNoFramesAreKnown() throws {
        let itemFrames = ASSItemFrameTimes()
        let drive = ASSPresentationDrive(itemFrames: itemFrames)
        var timebase: CMTimebase?
        _ = CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(),
                                            timebaseOut: &timebase)
        let clockTimebase = try XCTUnwrap(timebase)
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        drive.setPlan(
            rendererID: ObjectIdentifier(renderer), timebase: clockTimebase, shift: 100 + 0.08 - 0.5, lead: 0.08, delay: 0.5
        )
        let plan = try XCTUnwrap(drive.plan(for: ObjectIdentifier(renderer)))
        func times(_ clock: ASSPresentationDrive.VideoClock, after: Double? = nil, rate: Double = 1) -> [ASSFrameTime] {
            drive.framesToDraw(
                after: after.map { CMTime(seconds: $0, preferredTimescale: 1_000_000) },
                plan: plan, clock: clock, onScreen: 2.005, rate: rate, refresh: 0.02
            )
        }
        let stream = ASSPresentationDrive.VideoClock(timebase: clockTimebase, lead: 0.08, frames: .refreshes)
        var listed = times(stream)
        XCTAssertEqual(listed.first?.presentation.seconds ?? 0, 2.0, accuracy: 1e-6)
        XCTAssertEqual(listed.first?.subtitle ?? 0, 2.01 + 99.5, accuracy: 1e-6, "the middle of the refresh")
        XCTAssertEqual(listed.count, 16, "0.3 s ahead")
        XCTAssertEqual(times(stream, after: 2.1).first?.presentation.seconds ?? 0, 2.12, accuracy: 1e-6)
        XCTAssertEqual(times(stream, rate: 2)[1].presentation.seconds, 2.04, accuracy: 1e-6, "twice as fast")
        XCTAssertTrue(times(stream, rate: 0).isEmpty)

        // AVPlayer's route goes by the muxed frames, and by the refreshes until there are some.
        let item = ASSPresentationDrive.VideoClock(
            timebase: clockTimebase, lead: 0.08, frames: .item(.anchored(shiftSeconds: 100))
        )
        XCTAssertEqual(times(item), listed)
        noteItemFrames(0..<240, in: itemFrames, epoch: 1)
        listed = times(item)
        XCTAssertEqual(listed.first?.presentation, CMTime(value: 48_000, timescale: 24_000))
        XCTAssertEqual(listed.first?.subtitle ?? 0, 101.5, accuracy: 0.0001)
        XCTAssertEqual(listed.count, 25, "a second ahead")

        XCTAssertNil(drive.takeRedraw())
        drive.redraw(from: 5)
        drive.redraw(from: 3)
        XCTAssertEqual(drive.takeRedraw(), 3)
        XCTAssertNil(drive.takeRedraw())
    }

    func testASSPresentationDriveHandsOutOnlyItsRenderersCurrentPlan() throws {
        let drive = ASSPresentationDrive()
        var timebase: CMTimebase?
        _ = CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(),
                                        timebaseOut: &timebase)
        let clock = try XCTUnwrap(timebase)
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        let other = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        XCTAssertNil(drive.plan(for: ObjectIdentifier(renderer)))
        drive.setPlan(rendererID: ObjectIdentifier(renderer), timebase: clock, shift: 0.08)
        let plan = try XCTUnwrap(drive.plan(for: ObjectIdentifier(renderer)))
        XCTAssertNil(drive.plan(for: ObjectIdentifier(other)))
        XCTAssertTrue(drive.isCurrent(plan.epoch))

        // Renewed each refresh with the same values: frames being drawn stay current.
        drive.setPlan(rendererID: ObjectIdentifier(renderer), timebase: clock, shift: 0.08)
        XCTAssertTrue(drive.isCurrent(plan.epoch))
        // A new delay, or the coordinator taking over, makes them stale.
        drive.setPlan(rendererID: ObjectIdentifier(renderer), timebase: clock, shift: 0.18)
        XCTAssertFalse(drive.isCurrent(plan.epoch))
        let delayed = try XCTUnwrap(drive.plan(for: ObjectIdentifier(renderer)))
        drive.clear()
        XCTAssertFalse(drive.isCurrent(delayed.epoch))
        XCTAssertNil(drive.plan(for: ObjectIdentifier(renderer)))

        // The subtitle time of a host time: the timebase's time plus the shift.
        _ = CMTimebaseSetTime(clock, time: CMTime(seconds: 100, preferredTimescale: 1000))
        _ = CMTimebaseSetRate(clock, rate: 0)
        drive.setPlan(rendererID: ObjectIdentifier(renderer), timebase: clock, shift: 0.08)
        let paused = try XCTUnwrap(drive.plan(for: ObjectIdentifier(renderer)))
        XCTAssertEqual(try XCTUnwrap(paused.subtitleTime(atHostTime: CACurrentMediaTime() + 1)), 100.08, accuracy: 1e-6)
    }

    func testASSEightBitBlendMatchesFloatBlending() {
        let width = 4
        var pixels = [UInt8](repeating: 0, count: width * 4)
        let under: [UInt8] = [255, 128, 40, 0]
        let over: [UInt8] = [255, 255, 200, 90]
        let underColor: UInt32 = 0x0000_0000   // black, opaque
        let overColor: UInt32 = 0xFFE0_4040   // yellow-ish, alpha 0xBF
        pixels.withUnsafeMutableBufferPointer { buffer in
            under.withUnsafeBufferPointer { mask in
                LibassSubtitleRenderer.blend(mask: mask.baseAddress!, stride: width, width: width, height: 1,
                                             color: underColor, into: buffer.baseAddress!, pixelsPerRow: width)
            }
            over.withUnsafeBufferPointer { mask in
                LibassSubtitleRenderer.blend(mask: mask.baseAddress!, stride: width, width: width, height: 1,
                                             color: overColor, into: buffer.baseAddress!, pixelsPerRow: width)
            }
        }
        for column in 0..<width {
            var expected = [Double](repeating: 0, count: 4)   // premultiplied B, G, R, A
            for (mask, color) in [(under[column], underColor), (over[column], overColor)] {
                let alpha = Double(mask) / 255 * Double(255 - Int(color & 0xFF)) / 255
                let channels = [Double((color >> 8) & 0xFF), Double((color >> 16) & 0xFF), Double(color >> 24)]
                for channel in 0..<3 {
                    expected[channel] = channels[channel] / 255 * alpha + expected[channel] * (1 - alpha)
                }
                expected[3] = alpha + expected[3] * (1 - alpha)
            }
            for channel in 0..<4 {
                XCTAssertEqual(Double(pixels[column * 4 + channel]), expected[channel] * 255, accuracy: 1.5,
                               "pixel \(column) channel \(channel)")
                XCTAssertLessThanOrEqual(pixels[column * 4 + min(channel, 2)], pixels[column * 4 + 3])
            }
        }
    }

    /// The coordinator keeps the lines it adds itself; they must be the builder's own lines.
    func testASSScriptEventIsTheBuilderLine() throws {
        let raw = "12,3,Sign,Name,0,0,0,,{\\pos(10,20)}Text, with, commas"
        let builder = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(builder.add(rawEventText: raw, start: 61.234, end: 62.006))
        let built = try XCTUnwrap(builder.eventIdentitySnapshot().first)
        let event = try XCTUnwrap(ASSRenderCoordinator.scriptEvent(raw, start: 61.234, end: 62.006))
        XCTAssertEqual(event.identity, built.identity)
        XCTAssertEqual(event.start, built.start)
        XCTAssertEqual(event.end, built.end)
        XCTAssertNil(ASSRenderCoordinator.scriptEvent("not an event line", start: 1, end: 2))
    }

    @MainActor
    func testASSPresentationTimebaseUsesTargetHostTimeAndPausesAtItsCurrentPosition() throws {
        var optionalTimebase: CMTimebase?
        XCTAssertEqual(
            CMTimebaseCreateWithSourceClock(
                allocator: kCFAllocatorDefault,
                sourceClock: CMClockGetHostTimeClock(),
                timebaseOut: &optionalTimebase
            ),
            noErr
        )
        let timebase = try XCTUnwrap(optionalTimebase)
        let anchor = CMClockGetTime(CMClockGetHostTimeClock())
        XCTAssertEqual(
            CMTimebaseSetRateAndAnchorTime(
                timebase,
                rate: 2,
                anchorTime: CMTime(seconds: 10, preferredTimescale: 1_000),
                immediateSourceTime: anchor
            ),
            noErr
        )

        let target = anchor.seconds + 0.25
        let targetTime = try XCTUnwrap(ASSRenderCoordinator.timebaseTime(timebase, atHostTime: target))
        XCTAssertEqual(targetTime, 10.5, accuracy: 0.01)

        XCTAssertEqual(CMTimebaseSetRate(timebase, rate: 0), noErr)
        let pausedAnchor = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        let pausedNow = try XCTUnwrap(ASSRenderCoordinator.timebaseTime(timebase, atHostTime: pausedAnchor))
        let pausedFuture = try XCTUnwrap(ASSRenderCoordinator.timebaseTime(timebase, atHostTime: pausedAnchor + 5))
        XCTAssertEqual(pausedFuture, pausedNow, accuracy: 0.001)
        XCTAssertEqual(
            ASSRenderCoordinator.timeAtTarget(currentTime: 4, rate: 0, now: 10, target: 10.5),
            4,
            accuracy: 0.001
        )
        XCTAssertEqual(
            ASSRenderCoordinator.timeAtTarget(currentTime: 4, rate: 1.5, now: 10, target: 10.2),
            4.3,
            accuracy: 0.001
        )
    }

    @MainActor
    func testASSLateFrameIsRejectedAcrossShortAdjacentCueAndExpiryBoundaries() {
        let builder = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(builder.add(
            rawEventText: "0,0,Default,,0,0,0,,First sign",
            start: 1,
            end: 1.12
        ))
        XCTAssertTrue(builder.add(
            rawEventText: "0,0,Default,,0,0,0,,Next sign",
            start: 1.12,
            end: 1.32
        ))
        let timeline = builder.eventIdentitySnapshot()
        let first = ASSRenderCoordinator.dialogueIdentityState(in: timeline, at: 1.06)
        let adjacent = ASSRenderCoordinator.dialogueIdentityState(in: timeline, at: 1.18)
        let expired = ASSRenderCoordinator.dialogueIdentityState(in: timeline, at: 1.32)

        XCTAssertEqual(first.validity, 1.0..<1.12)
        XCTAssertEqual(adjacent.validity, 1.12..<1.32)
        XCTAssertTrue(expired.identity.isEmpty)
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        let firstFrame = assRenderTarget(
            identity: first.identity, validity: first.validity, at: 1.06, renderer: renderer
        )
        let adjacentAt60ms = assRenderTarget(
            identity: adjacent.identity, validity: adjacent.validity, at: 1.18, renderer: renderer
        )
        XCTAssertEqual(
            ASSRenderCoordinator.renderTransitionDecision(
                from: firstFrame, to: adjacentAt60ms
            ),
            .stale,
            "The prior 60 ms case remains outside the adjacent-event grace window."
        )
        let adjacentAt120ms = assRenderTarget(
            identity: adjacent.identity, validity: adjacent.validity, at: 1.24, renderer: renderer
        )
        XCTAssertEqual(
            ASSRenderCoordinator.renderTransitionDecision(
                from: firstFrame, to: adjacentAt120ms
            ),
            .stale,
            "A completion 120 ms beyond its validity remains rejected."
        )

        let adjacentAt30ms = assRenderTarget(
            identity: adjacent.identity, validity: adjacent.validity, at: 1.15, renderer: renderer
        )
        XCTAssertEqual(
            ASSRenderCoordinator.renderTransitionDecision(
                from: firstFrame, to: adjacentAt30ms
            ),
            .adjacentSuccessor
        )
        let expiredTarget = assRenderTarget(
            identity: expired.identity, validity: expired.validity, at: 1.32, renderer: renderer
        )
        XCTAssertEqual(
            ASSRenderCoordinator.renderTransitionDecision(
                from: adjacentAt30ms, to: expiredTarget
            ),
            .stale
        )
        let nextRevision = assRenderTarget(
            identity: adjacent.identity,
            validity: adjacent.validity,
            at: 1.15,
            renderer: renderer,
            timelineRevision: 4
        )
        XCTAssertEqual(
            ASSRenderCoordinator.renderTransitionDecision(
                from: firstFrame, to: nextRevision
            ),
            .stale,
            "A completion from an obsolete timeline revision cannot be accepted."
        )
        let afterSeek = assRenderTarget(
            identity: adjacent.identity,
            validity: adjacent.validity,
            at: 1.15,
            renderer: renderer,
            playbackRevision: 8
        )
        XCTAssertEqual(
            ASSRenderCoordinator.renderTransitionDecision(
                from: firstFrame, to: afterSeek
            ),
            .stale,
            "A cut/seek cannot use the adjacent-event allowance."
        )
    }

    @MainActor
    func testASS24FPSLateAdjacentSignsProgressWithoutBlankingAndClearAtEnd() throws {
        let builder = ASSScriptBuilder(header: libassTestHeader)
        let frameInterval = 1.0 / 24.0
        let firstStart = 1.0
        let layerColors = ["&H000000FF&", "&H0000FF00&", "&H00FF0000&", "&H0000FFFF&"]
        for cue in 0..<18 {
            let start = firstStart + Double(cue) * frameInterval
            let end = start + frameInterval
            for layer in 0..<layerColors.count {
                let x = 100 + cue * 36 + layer * 5
                let y = 100 + layer * 36
                let raw = "0,0,Default,,0,0,0,,{\\an7\\pos(\(x),\(y))\\p1\\bord0\\shad0\\1c\(layerColors[layer])}m 0 0 l 24 0 24 12 0 12{\\p0}"
                XCTAssertTrue(builder.add(rawEventText: raw, start: start, end: end))
            }
        }

        let renderer = loadedLibassRenderer(script: builder.script())
        let reloadSignal = PassthroughSubject<ASSRenderCoordinator.ReloadEvent, Never>()
        let host = ASSFrameHostView(renderer: renderer, reloadSignal: reloadSignal, onCanvasSizeChanged: nil)
        let imageView = try XCTUnwrap(host.subviews.first(where: { $0 is UIImageView }) as? UIImageView)

        var completedSnapshot = renderedASSnapshot(
            renderer, builder: builder, at: firstStart + frameInterval / 2
        )
        var completedTarget = assRenderTarget(
            identity: completedSnapshot.dialogueIdentity,
            validity: ASSRenderCoordinator.dialogueIdentityState(
                in: builder.eventIdentitySnapshot(), at: completedSnapshot.offset
            ).validity,
            at: completedSnapshot.offset,
            renderer: renderer
        )
        var publishedTarget: ASSRenderCoordinator.RenderTarget?
        var visibleImageOrigins = Set<Int>()
        var clearCount = 0

        for cue in 1..<18 {
            let latestOffset = firstStart + Double(cue) * frameInterval + frameInterval / 2
            let latestState = ASSRenderCoordinator.dialogueIdentityState(
                in: builder.eventIdentitySnapshot(), at: latestOffset
            )
            let latestTarget = assRenderTarget(
                identity: latestState.identity,
                validity: latestState.validity,
                at: latestOffset,
                renderer: renderer
            )

            if let publishedTarget {
                let shouldClear = ASSRenderCoordinator.shouldClearVisibleFrame(
                    from: publishedTarget,
                    to: latestTarget,
                    replacement: completedTarget
                )
                XCTAssertFalse(shouldClear, "A queued one-frame-late replacement keeps the current sign visible.")
                if shouldClear {
                    clearCount += 1
                    reloadSignal.send(.frameRendered(ASSRenderSnapshot(
                        offset: latestOffset,
                        image: nil,
                        dialogueIdentity: latestState.identity,
                        rendererGeneration: 1,
                        rendererID: ObjectIdentifier(renderer)
                    )))
                }
            }

            let completion = ASSRenderCoordinator.renderTransitionDecision(
                from: completedTarget,
                to: latestTarget
            )
            XCTAssertNotEqual(completion, .stale, "Each queued render completes only one adjacent cue late.")
            XCTAssertNotNil(completedSnapshot.image)
            reloadSignal.send(.frameRendered(completedSnapshot))
            publishedTarget = completedTarget
            let visibleRect = try XCTUnwrap(completedSnapshot.image?.imageRect)
            visibleImageOrigins.insert(Int(visibleRect.origin.x.rounded()))
            XCTAssertFalse(imageView.isHidden)

            completedSnapshot = renderedASSnapshot(renderer, builder: builder, at: latestOffset)
            let completedState = ASSRenderCoordinator.dialogueIdentityState(
                in: builder.eventIdentitySnapshot(), at: latestOffset
            )
            completedTarget = assRenderTarget(
                identity: completedState.identity,
                validity: completedState.validity,
                at: latestOffset,
                renderer: renderer
            )
        }

        XCTAssertGreaterThan(visibleImageOrigins.count, 10, "Visible positioned signs should progress across the sequence.")
        XCTAssertEqual(clearCount, 0, "Touching short cues must not receive intermediate nil frames.")

        let endOffset = firstStart + 18 * frameInterval
        let expiredState = ASSRenderCoordinator.dialogueIdentityState(
            in: builder.eventIdentitySnapshot(), at: endOffset
        )
        let expiredTarget = assRenderTarget(
            identity: expiredState.identity,
            validity: expiredState.validity,
            at: endOffset,
            renderer: renderer
        )
        XCTAssertTrue(expiredState.identity.isEmpty)
        XCTAssertTrue(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: try XCTUnwrap(publishedTarget),
            to: expiredTarget,
            replacement: completedTarget
        ))
        reloadSignal.send(.frameRendered(ASSRenderSnapshot(
            offset: endOffset,
            image: nil,
            dialogueIdentity: [],
            rendererGeneration: 1,
            rendererID: ObjectIdentifier(renderer)
        )))
        XCTAssertNil(imageView.image)
        XCTAssertTrue(imageView.isHidden)
        XCTAssertEqual(
            ASSRenderCoordinator.renderTransitionDecision(
                from: completedTarget,
                to: expiredTarget
            ),
            .stale,
            "A late callback after expiry cannot revive the last sign."
        )
    }

    @MainActor
    func testASSFrameTransitionPolicyClearsPureRemovalGapAndSeek() throws {
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        let oldSign = assRenderTarget(
            identity: ["dialogue", "sign-old"],
            validity: 1.0..<1.1,
            at: 1.05,
            renderer: renderer
        )
        let nextSign = assRenderTarget(
            identity: ["dialogue", "sign-next"],
            validity: 1.1..<1.2,
            at: 1.12,
            renderer: renderer
        )
        XCTAssertFalse(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: oldSign, to: nextSign, replacement: nextSign
        ))

        let replacementAfterGap = assRenderTarget(
            identity: ["dialogue", "sign-after-gap"],
            validity: 1.15..<1.25,
            at: 1.16,
            renderer: renderer
        )
        XCTAssertTrue(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: oldSign, to: replacementAfterGap, replacement: replacementAfterGap
        ), "A delayed replacement cannot bridge an actual gap between signs.")

        let dialogueOnly = assRenderTarget(
            identity: ["dialogue"],
            validity: 1.1..<2.0,
            at: 1.12,
            renderer: renderer
        )
        XCTAssertTrue(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: oldSign, to: dialogueOnly, replacement: dialogueOnly
        ), "Pure sign removal clears immediately even while dialogue remains active.")

        let gap = assRenderTarget(identity: [], validity: 1.1..<1.3, at: 1.15, renderer: renderer)
        XCTAssertTrue(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: oldSign, to: gap, replacement: nextSign
        ))

        let afterGap = assRenderTarget(
            identity: ["sign-after-gap"], validity: 1.3..<1.4, at: 1.31, renderer: renderer
        )
        XCTAssertEqual(
            ASSRenderCoordinator.renderTransitionDecision(from: oldSign, to: afterGap),
            .stale
        )

        let afterSeek = assRenderTarget(
            identity: ["sign-next"],
            validity: 1.1..<1.2,
            at: 1.12,
            renderer: renderer,
            playbackRevision: 8
        )
        XCTAssertTrue(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: oldSign, to: afterSeek, replacement: nil
        ), "Nothing drawn for after the skip: the frame from before it goes.")
        XCTAssertTrue(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: oldSign, to: afterSeek, replacement: nextSign
        ), "A frame still drawing for before the skip replaces nothing after it.")
    }

    @MainActor
    func testASSFrameFromBeforeASkipStaysUntilTheFirstOneAfterIt() throws {
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        let beforeSkip = assRenderTarget(
            identity: ["title", "dialogue"],
            validity: 10.0..<12.0,
            at: 10.5,
            renderer: renderer,
            playbackRevision: 7
        )
        let afterSkip = assRenderTarget(
            identity: ["title", "sign"],
            validity: 20.4..<20.44,
            at: 20.41,
            renderer: renderer,
            playbackRevision: 8
        )
        XCTAssertFalse(
            ASSRenderCoordinator.shouldClearVisibleFrame(
                from: beforeSkip, to: afterSkip, replacement: afterSkip
            ),
            "The picture has moved already: a blank before the new subtitles would only blink."
        )
        XCTAssertEqual(
            ASSRenderCoordinator.renderTransitionDecision(from: beforeSkip, to: afterSkip),
            .stale,
            "The frame from before the skip is never shown as one for after it."
        )
    }

    @MainActor
    func testASSSignsFollowingEachOtherAfterASkipKeepTheHold() throws {
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        // Both after the same skip (one playback revision): the settle that follows a skip is
        // ordinary play, so a sign stays until the next one it runs into is drawn.
        let sign = assRenderTarget(
            identity: ["title", "sign-20.40"],
            validity: 20.40..<20.44,
            at: 20.42,
            renderer: renderer,
            playbackRevision: 8
        )
        let nextSign = assRenderTarget(
            identity: ["title", "sign-20.44"],
            validity: 20.44..<20.48,
            at: 20.45,
            renderer: renderer,
            playbackRevision: 8
        )
        XCTAssertFalse(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: sign, to: nextSign, replacement: nextSign
        ))
        XCTAssertEqual(
            ASSRenderCoordinator.renderTransitionDecision(from: sign, to: nextSign),
            .adjacentSuccessor
        )
    }

    @MainActor
    func testASSFrameStaysWhenTheClockStepsBackAsPlaybackResumes() throws {
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        // Drawn while the picture waited at the skip's frame; the engine then starts its clock
        // about a quarter of a second earlier.
        let waiting = assRenderTarget(
            identity: ["title", "sign-20.40"],
            validity: 20.40..<20.44,
            at: 20.41,
            renderer: renderer,
            playbackRevision: 8
        )
        let resumed = assRenderTarget(
            identity: ["title", "sign-20.16"],
            validity: 20.16..<20.20,
            at: 20.17,
            renderer: renderer,
            playbackRevision: 8
        )
        XCTAssertFalse(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: waiting, to: resumed, replacement: resumed
        ), "The earlier frame is on its way: no blank before it.")
        XCTAssertTrue(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: waiting, to: resumed, replacement: nil
        ), "Nothing drawing for the earlier time: the later frame goes.")

        let longBefore = assRenderTarget(
            identity: ["title", "sign-19.60"],
            validity: 19.60..<19.64,
            at: 19.61,
            renderer: renderer,
            playbackRevision: 8
        )
        XCTAssertTrue(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: waiting, to: longBefore, replacement: longBefore
        ), "More than a clock's step back is not held.")

        let nothingThen = assRenderTarget(
            identity: [],
            validity: 20.10..<20.30,
            at: 20.17,
            renderer: renderer,
            playbackRevision: 8
        )
        XCTAssertTrue(ASSRenderCoordinator.shouldClearVisibleFrame(
            from: waiting, to: nothingThen, replacement: nothingThen
        ), "Nothing shows at the earlier time: the picture goes at once.")
    }

    func testASSFramesAreDrawnAheadByTheRefreshesARenderTakes() {
        let refresh = 1.0 / 50
        XCTAssertEqual(
            ASSRenderCoordinator.presentationLead(renderCost: 0.001, refresh: refresh),
            2 * refresh,
            accuracy: 0.000_001,
            "A quick render still keeps a refresh in hand, so one that comes back late is not shown late."
        )
        XCTAssertEqual(
            ASSRenderCoordinator.presentationLead(renderCost: 0.025, refresh: refresh),
            2 * refresh,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            ASSRenderCoordinator.presentationLead(renderCost: 0.07, refresh: refresh),
            5 * refresh,
            accuracy: 0.000_001,
            "A 4K render of heavy signs is asked for that much earlier."
        )
        XCTAssertEqual(
            ASSRenderCoordinator.presentationLead(renderCost: 5, refresh: refresh),
            19 * refresh,
            accuracy: 0.000_001,
            "A stalled render does not push frames seconds ahead."
        )
        XCTAssertEqual(
            ASSRenderCoordinator.presentationLead(renderCost: .nan, refresh: .nan),
            2.0 / 60,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            ASSRenderCoordinator.upcomingRefresh(target: 100.02, refresh: refresh, now: 100.01),
            100.02,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            ASSRenderCoordinator.upcomingRefresh(target: 100.02, refresh: refresh, now: 100.035),
            100.04,
            accuracy: 0.000_001,
            "A request between two display link calls draws for the refresh grid, not for now."
        )
    }

    func testASSFramesAreDrawnForTheMiddleOfTheirRefresh() {
        let refresh = 1.0 / 50
        XCTAssertEqual(
            ASSRenderCoordinator.sampleTime(ofRefreshAt: 100.02, refresh: refresh),
            100.03,
            accuracy: 0.000_001,
            "A 25 fps frame due 5 ms after a refresh starts is on screen there, and so is its sign."
        )
        // The sign of the frame at 100.025 s (a refresh from 100.02 s) shows with that refresh.
        let frameTime = 100.025
        XCTAssertGreaterThanOrEqual(ASSRenderCoordinator.sampleTime(ofRefreshAt: 100.02, refresh: refresh), frameTime)
        XCTAssertLessThan(ASSRenderCoordinator.sampleTime(ofRefreshAt: 100.0, refresh: refresh), frameTime)
        XCTAssertEqual(ASSRenderCoordinator.sampleTime(ofRefreshAt: 7, refresh: .nan), 7)
        XCTAssertTrue(ASSRenderCoordinator.sampleTime(ofRefreshAt: .nan, refresh: refresh).isNaN)
    }

    func testASSOneStalledRenderMovesTheNextFrameOnlyOneRefreshAhead() {
        let refresh = 1.0 / 50
        // A 0.2 s stall on the main thread adds one refresh, not the whole stall.
        XCTAssertEqual(
            ASSRenderCoordinator.nextRenderCost(current: 0.01, measured: 0.2, refresh: refresh),
            0.03,
            accuracy: 1e-9
        )
        // So the next frame is drawn three refreshes ahead, where taking the stall whole drew thirteen.
        XCTAssertEqual(ASSRenderCoordinator.presentationLead(renderCost: 0.03, refresh: refresh), 3 * refresh, accuracy: 1e-9)
        XCTAssertEqual(ASSRenderCoordinator.presentationLead(renderCost: 0.2, refresh: refresh), 13 * refresh, accuracy: 1e-9)
        // Renders that stay slow reach their cost a refresh at a time.
        var cost = 0.01
        for _ in 0..<5 {
            cost = ASSRenderCoordinator.nextRenderCost(current: cost, measured: 0.07, refresh: refresh)
        }
        XCTAssertEqual(cost, 0.07, accuracy: 1e-9)
        // A cheaper render brings it down slowly; a reading that is not a number changes nothing.
        XCTAssertEqual(
            ASSRenderCoordinator.nextRenderCost(current: 0.05, measured: 0.01, refresh: refresh),
            0.046,
            accuracy: 1e-9
        )
        XCTAssertEqual(ASSRenderCoordinator.nextRenderCost(current: 0.02, measured: .nan, refresh: refresh), 0.02)
    }

    func testASSIsDrawnForTheFrameTheSystemShowsAheadOfACalibratedDisplay() {
        XCTAssertEqual(ASSRenderCoordinator.videoDisplayLead(calibratedLatency: 0.08), 0.08, accuracy: 0.000_001)
        XCTAssertEqual(ASSRenderCoordinator.videoDisplayLead(calibratedLatency: 0), 0)
        XCTAssertEqual(ASSRenderCoordinator.videoDisplayLead(calibratedLatency: -0.02), 0)
        XCTAssertEqual(ASSRenderCoordinator.videoDisplayLead(calibratedLatency: .nan), 0)
        XCTAssertEqual(ASSRenderCoordinator.videoDisplayLead(calibratedLatency: 3), 0.5)
    }

    func testASSReadyFrameShowsOnItsRefreshAndALateOneAtOnce() {
        let offsets = [10.00, 10.02, 10.04]
        XCTAssertNil(
            ASSRenderCoordinator.dueFrameIndex(offsets: offsets, displayTime: 9.98, tolerance: 0.01),
            "A frame drawn ahead waits for its refresh."
        )
        XCTAssertEqual(
            ASSRenderCoordinator.dueFrameIndex(offsets: offsets, displayTime: 9.995, tolerance: 0.01),
            0
        )
        XCTAssertEqual(
            ASSRenderCoordinator.dueFrameIndex(offsets: offsets, displayTime: 10.07, tolerance: 0.01),
            2,
            "Of late frames the newest shows and the older ones are skipped."
        )
        XCTAssertNil(ASSRenderCoordinator.dueFrameIndex(offsets: [], displayTime: 10, tolerance: 0.01))
    }

    @MainActor
    func testASSLineEndingUnderOthersKeepsThePictureUntilTheNextFrame() {
        let renderer = LibassSubtitleRenderer(fontsDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        let signOverDialogue = assRenderTarget(
            identity: ["dialogue", "sign"],
            validity: 1.0..<1.1,
            at: 1.05,
            renderer: renderer
        )
        XCTAssertFalse(ASSRenderCoordinator.shouldClearWithoutReplacement(
            published: signOverDialogue,
            playbackRevision: 7,
            displayTime: 1.08,
            identityAtDisplayTime: { XCTFail("Not needed while the picture is valid."); return [] }
        ))
        XCTAssertFalse(ASSRenderCoordinator.shouldClearWithoutReplacement(
            published: signOverDialogue,
            playbackRevision: 7,
            displayTime: 1.12,
            identityAtDisplayTime: { ["dialogue"] }
        ), "The sign ended but the dialogue goes on: no blank frame before the next one is drawn.")
        XCTAssertTrue(ASSRenderCoordinator.shouldClearWithoutReplacement(
            published: signOverDialogue,
            playbackRevision: 7,
            displayTime: 1.12,
            identityAtDisplayTime: { [] }
        ), "Nothing shows any more: the picture goes at once.")
        XCTAssertTrue(ASSRenderCoordinator.shouldClearWithoutReplacement(
            published: signOverDialogue,
            playbackRevision: 8,
            displayTime: 1.06,
            identityAtDisplayTime: { ["dialogue", "sign"] }
        ), "After a skip the old picture goes.")
    }

    @MainActor
    func testLibassShortAdjacentVectorSignsSwitchPositionColorAndExpire() throws {
        let builder = ASSScriptBuilder(header: libassTestHeader)
        XCTAssertTrue(builder.add(
            rawEventText: "0,0,Default,,0,0,0,,{\\an7\\pos(120,100)\\p1\\bord0\\shad0\\1c&H000000FF&}m 0 0 l 80 0 80 40 0 40{\\p0}",
            start: 1,
            end: 1.12
        ))
        XCTAssertTrue(builder.add(
            rawEventText: "0,0,Default,,0,0,0,,{\\an7\\pos(420,280)\\p1\\bord0\\shad0\\1c&H00FF0000&}m 0 0 l 80 0 80 40 0 40{\\p0}",
            start: 1.12,
            end: 1.24
        ))
        let renderer = loadedLibassRenderer(script: builder.script())
        let first = try XCTUnwrap(libassFrame(renderer, at: 1.06))
        let second = try XCTUnwrap(libassFrame(renderer, at: 1.18))

        XCTAssertEqual(first.imageRect.origin.x, 120, accuracy: 3)
        XCTAssertEqual(first.imageRect.origin.y, 100, accuracy: 3)
        XCTAssertEqual(second.imageRect.origin.x, 420, accuracy: 3)
        XCTAssertEqual(second.imageRect.origin.y, 280, accuracy: 3)
        let firstPixel = try XCTUnwrap(centerPixel(in: XCTUnwrap(first.image)))
        let secondPixel = try XCTUnwrap(centerPixel(in: XCTUnwrap(second.image)))
        XCTAssertGreaterThan(firstPixel.red, firstPixel.blue)
        XCTAssertGreaterThan(secondPixel.blue, secondPixel.red)
        XCTAssertGreaterThan(firstPixel.alpha, 240)
        XCTAssertGreaterThan(secondPixel.alpha, 240)
        XCTAssertNil(libassFrame(renderer, at: 1.24))
    }

    private func centerPixel(in image: CGImage) -> (red: Int, green: Int, blue: Int, alpha: Int)? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = bytes.withUnsafeMutableBufferPointer { pixels -> Bool in
            guard let context = CGContext(
                data: pixels.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }
        let index = ((height / 2) * width + width / 2) * 4
        return (
            Int(bytes[index]),
            Int(bytes[index + 1]),
            Int(bytes[index + 2]),
            Int(bytes[index + 3])
        )
    }

    @MainActor
    func testSportGenreMoviesAndSeriesDoNotTriggerLiveSportsClassification() {
        let tedLasso = NuvioMeta(
            id: "tt10986410",
            name: "Ted Lasso",
            type: "series",
            genres: ["Comedy", "Drama", "Sport"]
        )
        let rocky = NuvioMeta(
            id: "tt0075148",
            name: "Rocky",
            type: "movie",
            genres: ["Drama", "Sport"]
        )
        let catchupSports = NuvioMeta(
            id: "catchup:sport-replay-1",
            name: "Match Replay",
            type: "sports",
            genres: ["Sport"]
        )
        let recapSports = NuvioMeta(
            id: "recap:highfly-match-1",
            name: "Match Recap",
            type: "sport",
            genres: ["Sport"]
        )
        XCTAssertFalse(tedLasso.isSports)
        XCTAssertFalse(tedLasso.isLiveOrChannelContent)
        XCTAssertFalse(rocky.isSports)
        XCTAssertFalse(rocky.isLiveOrChannelContent)
        XCTAssertFalse(catchupSports.isSports)
        XCTAssertFalse(recapSports.isSports)
        let queryOnlySportPath = URL(string: "https://cdn.example.test/episode.mp4?token=nuvio_sport")!
        let sportPath = URL(string: "https://cdn.example.test/nuvio_sport/episode.mp4")!
        XCTAssertFalse(PlayerViewModel.isLiveStream(meta: tedLasso, url: nil))
        XCTAssertFalse(PlayerViewModel.isLiveStream(meta: catchupSports, url: nil))
        XCTAssertFalse(PlayerViewModel.isLiveStream(meta: recapSports, url: nil))
        XCTAssertFalse(PlayerViewModel.isLiveStream(meta: tedLasso, url: queryOnlySportPath))
        XCTAssertTrue(PlayerViewModel.isLiveStream(meta: tedLasso, url: sportPath))
        XCTAssertFalse(PlayerViewModel.isLiveStream(
            meta: catchupSports,
            url: sportPath
        ))
        XCTAssertFalse(PlayerViewModel.isLiveStream(
            meta: recapSports,
            url: sportPath
        ))
        XCTAssertTrue(DetailsPlaybackPrewarmPolicy.shouldPrewarm(
            url: queryOnlySportPath,
            backend: .aether,
            backgroundStreamPreFetchEnabled: true,
            smartStreamSelectionEnabled: true,
            usesExternalPlayer: false,
            isPlayableMovieOrEpisode: true,
            isLiveOrSports: PlayerViewModel.isLiveStream(meta: tedLasso, url: queryOnlySportPath)
        ))
        XCTAssertFalse(DetailsPlaybackPrewarmPolicy.shouldPrewarm(
            url: sportPath,
            backend: .aether,
            backgroundStreamPreFetchEnabled: true,
            smartStreamSelectionEnabled: true,
            usesExternalPlayer: false,
            isPlayableMovieOrEpisode: true,
            isLiveOrSports: PlayerViewModel.isLiveStream(meta: tedLasso, url: sportPath)
        ))

        for liveSports in [
            NuvioMeta(id: "sports-1", name: "F1", type: "sports"),
            NuvioMeta(id: "sport-1", name: "NBA", type: "sport"),
            NuvioMeta(id: "tv:espn-sports", name: "ESPN", type: "tv"),
            NuvioMeta(id: "streamed:match-1", name: "Arsenal vs Chelsea", type: "tv"),
            NuvioMeta(id: "nuvio_sport_1", name: "Live Event", type: "movie"),
            NuvioMeta(id: "streamed.pk:123", name: "Live Stream", type: "movie")
        ] {
            XCTAssertTrue(liveSports.isSports, "Expected live sports metadata to stay flagged: \(liveSports.id)")
        }
    }

    @MainActor
    func testSportGenreEpisodeUsesNormalVODPolicyAndPreservesResumeOnHandoff() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        var dispatched: [(PlaybackLoadRequest, PlayerBackendKind)] = []
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { "Auto" },
            loadDispatcher: { request, backend, _ in
                dispatched.append((request, backend))
            }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }

        let tedLasso = NuvioMeta(
            id: "tt10986410",
            name: "Ted Lasso",
            type: "series",
            genres: ["Comedy", "Drama", "Sport"]
        )
        let episode = NuvioVideo(id: "tt10986410:1:1", title: "Pilot", season: 1, episode: 1)
        let remoteURL = URL(string: "https://cdn.example.test/ted-lasso-s01e01.mkv")!
        model.load(
            url: remoteURL,
            meta: tedLasso,
            subtitle: "S1 · E1",
            resumeFrom: 120,
            filename: "Ted.Lasso.S01E01.mkv",
            currentEpisode: episode
        )

        let request = try XCTUnwrap(coordinator.lastRequest)
        XCTAssertFalse(model.isLiveStream)
        XCTAssertFalse(request.isLiveStream)
        XCTAssertFalse(request.isSports)
        XCTAssertEqual(coordinator.activeBackend, .aether)
        XCTAssertTrue(coordinator.lastPolicyReason.contains("movies/shows"), coordinator.lastPolicyReason)
        XCTAssertTrue(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: true, request: request))
        XCTAssertTrue(
            DetailsPlaybackPrewarmPolicy.shouldPrewarm(
                url: remoteURL,
                backend: .aether,
                backgroundStreamPreFetchEnabled: true,
                smartStreamSelectionEnabled: true,
                usesExternalPlayer: false,
                isPlayableMovieOrEpisode: true,
                isLiveOrSports: false
            )
        )

        // Even if a caller supplies isSports without isLiveStream, handoff/switch and Aether live mode stay VOD.
        let sportsVOD = PlaybackLoadRequest(
            videoURL: remoteURL,
            resumePositionSeconds: 42,
            isLiveStream: false,
            isSports: true
        )
        coordinator.load(sportsVOD)
        coordinator.handoffToMPV(reason: "Test handoff", resumeSeconds: 95)
        XCTAssertEqual(dispatched.last?.1, .mpv)
        XCTAssertEqual(dispatched.last?.0.resumePositionSeconds, 95)

        let switchResult = coordinator.switchEngine(to: .aether, resumeSeconds: 110)
        XCTAssertEqual(switchResult, .switched(.aether))
        XCTAssertEqual(dispatched.last?.1, .aether)
        XCTAssertEqual(dispatched.last?.0.resumePositionSeconds, 110)
    }

    @MainActor
    func testSportGenreEpisodePlaysWithVODTimelineOnAetherAndLiveSportsRetainLiveMode() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nuvio-sport-vod-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("sport-genre-sample.mkv")
        try XCTUnwrap(Data(base64Encoded: Self.syntheticVODFixtureBase64, options: .ignoreUnknownCharacters)).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: directory) }

        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            engineSettingProvider: { "Auto" }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = aether
        window.makeKeyAndVisible()
        defer {
            model.shutdown()
            coordinator.stopAll()
            window.isHidden = true
            window.rootViewController = nil
        }

        let tedLasso = NuvioMeta(
            id: "synthetic:offline-sport-series",
            name: "Synthetic Offline Series",
            type: "series",
            genres: ["Comedy", "Drama", "Sport"]
        )
        let episode = NuvioVideo(
            id: "synthetic:offline-sport-s1e1",
            title: "Synthetic Episode",
            season: 1,
            episode: 1
        )
        let playbackStart = ProcessInfo.processInfo.systemUptime
        model.load(
            url: fileURL,
            meta: tedLasso,
            subtitle: "S1 · E1",
            resumeFrom: nil,
            filename: fileURL.lastPathComponent,
            currentEpisode: episode
        )

        let deadline = Date().addingTimeInterval(10)
        var firstPlaybackPosition: TimeInterval?
        var previousPlaybackPosition: TimeInterval = 0
        var previousSampleUptime = playbackStart
        var observedProgressDuration: TimeInterval = 0
        while Date() < deadline,
              !(aether.durationMs > 0
                && model.time.duration > 0
                && model.status == .playing
                && aether.isPlayerPlaying
                && aether.isTransportPlaying
                && observedProgressDuration >= 1.5) {
            try? await Task.sleep(nanoseconds: 50_000_000)
            let position = model.time.current
            let sampleUptime = ProcessInfo.processInfo.systemUptime
            if position > 0 {
                if firstPlaybackPosition == nil {
                    firstPlaybackPosition = position
                }
                XCTAssertGreaterThanOrEqual(position - previousPlaybackPosition, -0.25,
                                            "VOD clock must not move backwards")
                XCTAssertLessThanOrEqual(position - previousPlaybackPosition,
                                         sampleUptime - previousSampleUptime + 0.75,
                                         "VOD clock must not make large forward jumps")
                previousPlaybackPosition = position
                previousSampleUptime = sampleUptime
                observedProgressDuration = position - (firstPlaybackPosition ?? position)
            }
        }

        XCTAssertTrue(model.status == .playing && aether.isPlayerPlaying && aether.isTransportPlaying,
                      "Synthetic VOD should reach active playback before the deadline")
        XCTAssertFalse(model.isLiveStream)
        XCTAssertEqual(coordinator.activeBackend, .aether)
        XCTAssertFalse(aether.engine.isLive)
        XCTAssertGreaterThan(aether.durationMs, 0)
        XCTAssertGreaterThan(model.time.duration, 0)
        let elapsed = ProcessInfo.processInfo.systemUptime - playbackStart
        XCTAssertGreaterThanOrEqual(observedProgressDuration, 1.5, "VOD clock should advance meaningfully")
        XCTAssertLessThanOrEqual(observedProgressDuration, elapsed + 0.75,
                                 "VOD clock must track playback time without skipping ahead")

        // Even with isSports: true directly, AetherPlaybackController keeps isLive false when isLiveStream is false.
        aether.load(
            PlaybackLoadRequest(videoURL: fileURL, isLiveStream: false, isSports: true),
            generation: coordinator.loadGeneration &+ 1
        )
        XCTAssertFalse(aether.engine.isLive)

        // Live sports and IPTV still classify their requests as live; these checks use no-op dispatch.
        for liveMeta in [
            NuvioMeta(id: "sports-feed-1", name: "F1 Live", type: "sports"),
            NuvioMeta(id: "tv:sport-hd", name: "Sports HD", type: "tv"),
            NuvioMeta(id: "streamed:match-1", name: "Arsenal vs Chelsea", type: "tv"),
            NuvioMeta(id: "pp-live:cdnlive~2558809", name: "🔴 LIVE: UFC", type: "tv", genres: ["Sport"]),
            NuvioMeta(id: "iptv:espn", name: "ESPN", type: "channel")
        ] {
            let liveModel = PlayerViewModel(
                sessionCoordinator: PlaybackSessionCoordinator(
                    aetherController: aether,
                    aetherControllerFactory: { aether },
                    engineSettingProvider: { "Auto" },
                    loadDispatcher: { _, _, _ in }
                )
            )
            liveModel.load(url: fileURL, meta: liveMeta, subtitle: "Live", resumeFrom: nil)
            XCTAssertTrue(liveModel.isLiveStream, "Expected live mode for \(liveMeta.id)")
            XCTAssertEqual(liveModel.sessionCoordinator.lastRequest?.isLiveStream, true)
            liveModel.shutdown()
        }
    }

    // 6-second 160x90 23.976 fps H.264 MKV with a moving box and silent AAC audio.
    private static let syntheticVODFixtureBase64 = """
    GkXfo6NChoEBQveBAULygQRC84EIQoKIbWF0cm9za2FCh4EEQoWBAhhTgGcBAAAAAAAZKhFNm3TA
    v4RYpih9TbuLU6uEFUmpZlOsgaFNu4tTq4QWVK5rU6yB8U27jFOrhBJUw2dTrIIB2027jFOrhBxT
    u2tTrIIZDuwBAAAAAAAAUwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFUmpZsu/hITUphoq17GD
    D0JATYCNTGF2ZjYyLjEyLjEwMldBjUxhdmY2Mi4xMi4xMDJzpJBpyLpneP5HCi7Mp+DxS9FqRImI
    QLeHAAAAAAAWVK5rQOS/hMogTA6uAQAAAAAAAIHXgQFzxYguZsmgYhvUIpyBACK1nIN1bmSIgQCG
    j1ZfTVBFRzQvSVNPL0FWQ4OBASPjg4QCfGst4JCwgaC6gVqagQJVsIRVuYEBVe6BAOwBAAAAAAAA
    AgAAY6KmAULACv/hABZnQsAK2go35MBEAAAPpAAC7gA8SJqAAQAFaM4DnICuAQAAAAAAAEvXgQJz
    xYiO0aIutmRzh5yBACK1nIN1bmSIgQCGhUFfQUFDVqqEAWJO84OBAuGRn4EBtYhA5YiAAAAAAGJk
    gSBV7oEAY6KFEghW5QASVMNnQNm/hOp0dJFzc6BjwIBnyJpFo4dFTkNPREVSRIeNTGF2ZjYyLjEy
    LjEwMnNz12PAi2PFiC5myaBiG9QiZ8iiRaOHRU5DT0RFUkSHlUxhdmM2Mi4yOC4xMDIgbGlieDI2
    NGfIoUWjiERVUkFUSU9ORIeTMDA6MDA6MDUuOTY1MDAwMDAwAHNz02PAi2PFiI7Roi62ZHOHZ8ie
    RaOHRU5DT0RFUkSHkUxhdmM2Mi4yOC4xMDIgYWFjZ8ihRaOIRFVSQVRJT05Eh5MwMDowMDowNi4w
    MjMwMDAwMDAAH0O2dVL7v4QcSNBF54EAo5mCAACA3gIATGF2YzYyLjI4LjEwMgACMEAOo0LfgQAA
    gAAAAlQGBf//UNxF6b3m2Ui3lizYINkj7u94MjY0IC0gY29yZSAxNjUgcjMyMjIgYjM1NjA1YSAt
    IEguMjY0L01QRUctNCBBVkMgY29kZWMgLSBDb3B5bGVmdCAyMDAzLTIwMjUgLSBodHRwOi8vd3d3
    LnZpZGVvbGFuLm9yZy94MjY0Lmh0bWwgLSBvcHRpb25zOiBjYWJhYz0wIHJlZj0xIGRlYmxvY2s9
    MDowOjAgYW5hbHlzZT0wOjAgbWU9ZGlhIHN1Ym1lPTAgcHN5PTEgcHN5X3JkPTEuMDA6MC4wMCBt
    aXhlZF9yZWY9MCBtZV9yYW5nZT0xNiBjaHJvbWFfbWU9MSB0cmVsbGlzPTAgOHg4ZGN0PTAgY3Ft
    PTAgZGVhZHpvbmU9MjEsMTEgZmFzdF9wc2tpcD0xIGNocm9tYV9xcF9vZmZzZXQ9MCB0aHJlYWRz
    PTMgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhyZWFkcz0wIG5yPTAgZGVjaW1hdGU9MSBp
    bnRlcmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0cmFpbmVkX2ludHJhPTAgYmZyYW1lcz0w
    IHdlaWdodHA9MCBrZXlpbnQ9MjUwIGtleWludF9taW49MjMgc2NlbmVjdXQ9MCBpbnRyYV9yZWZy
    ZXNoPTAgcmM9Y3JmIG1idHJlZT0wIGNyZj00MC4wIHFjb21wPTAuNjAgcXBtaW49MCBxcG1heD02
    OSBxcHN0ZXA9NCBpcF9yYXRpbz0xLjQwIGFxPTAAgAAAAH9liIQ6JigACBjJycnJycnJycnXXXXX
    HYACSaaA/v8I23f/ByAZnByAZkHIBmXjrUfgAJpNtJJtpP//g4gEZXXXXXXXWA62kx6rA9pMrrrr
    rrrrAAQZSFIUBEJ7kjXLNvd4ACCKUhCFKUBBuMZcdffXXXXXJ111111111111114o4iCABeAARgg
    B6OIggAugAEYIAejjoEAKgAAAAAGQZogqB7Ao4iCAEWAARggB6OIggBdgAEYIAejloEAUwAAAAAO
    QZpAWghxfddVXN4rBXCjiIIAdIABGCAHo4iCAIuAARggB6OOgQB9AAAAAAZBmmB6B7CjiIIAooAB
    GCAHo4iCALqAARggB6OTgQCnAAAAAAtBmoAmg5xW973BDKOIggDRgAEYIAejjoEA0QAAAAAGQZqg
    KoHso4iCAOiAARggB6OIggD/gAEYIAejo4EA+gAAAAAbQZrALoIcX3a2mvF9praa8vaaCXH73d3d
    3wzAo4iCARaAARggB6OIggEugAEYIAejjoEBJAAAAAAGQZrgMoHso4iCAUWAARggB6OIggFcgAEY
    IAejjoEBTgAAAAAGQZsAMoHso4iCAXOAARggB6OIggGLgAEYIAejlYEBdwAAAAANQZsgNoEnCFa1
    dX3cM6OIggGigAEYIAejjoEBoQAAAAAGQZtANoHso4iCAbmAARggB6OIggHQgAEYIAejjoEBywAA
    AAAGQZtgNoHso4iCAeeAARggB6OIggH/gAEYIAejjoEB9QAAAAAGQZuANoHso4iCAhaAARggB6OI
    ggItgAEYIAejjoECHgAAAAAGQZugNoHso4iCAkSAARggB6OIggJbgAEYIAejjoECSAAAAAAGQZvA
    NoHso4iCAnOAARggB6OOgQJyAAAAAAZBm+A2geyjiIICioABGCAHo4iCAqGAARggB6OOgQKbAAAA
    AAZBmgA2geyjiIICuIABGCAHo4iCAtCAARggB6OOgQLFAAAAAAZBmiA2geyjiIIC54ABGCAHo4iC
    Av6AARggB6OOgQLvAAAAAAZBmkA2geyjiIIDFYABGCAHo4iCAyyAARggB6OOgQMYAAAAAAZBmmA2
    geyjiIIDRIABGCAHo46BA0IAAAAABkGagDaB7KOIggNbgAEYIAejiIIDcoABGCAHo46BA2wAAAAA
    BkGaoDaB7KOIggOJgAEYIAejiIIDoYABGCAHo46BA5YAAAAABkGawDaB7KOIggO4gAEYIAejiIID
    z4ABGCAHo46BA78AAAAABkGa4DaB7KOIggPmgAEYIAejiIID/YABGCAHo46BA+kAAAAABkGbADaB
    7KOIggQVgAEYIAejjoEEEwAAAAAGQZsgNoHso4iCBCyAARggB6OIggRDgAEYIAejjoEEPAAAAAAG
    QZtANoHso4iCBFqAARggB6OIggRygAEYIAejjoEEZgAAAAAGQZtgNoHso4iCBImAARggB6OIggSg
    gAEYIAejjoEEkAAAAAAGQZuANoHso4iCBLeAARggB6OIggTOgAEYIAejjoEEugAAAAAGQZugNoHs
    o4iCBOaAARggB6OOgQTjAAAAAAZBm8A2geyjiIIE/YABGCAHo4iCBRSAARggB6OOgQUNAAAAAAZB
    m+A2geyjiIIFK4ABGCAHo4iCBUOAARggB6OOgQU3AAAAAAZBmgA2geyjiIIFWoABGCAHo4iCBXGA
    ARggB6OOgQVgAAAAAAZBmiA2geyjiIIFiIABGCAHo4iCBZ+AARggB6OOgQWKAAAAAAZBmkA2geyj
    iIIFt4ABGCAHo46BBbQAAAAABkGaYDaB7KOIggXOgAEYIAejiIIF5YABGCAHo46BBd4AAAAABkGa
    gDaB7KOIggX8gAEYIAejiIIGFIABGCAHo46BBgcAAAAABkGaoDaB7KOIggYrgAEYIAejiIIGQoAB
    GCAHo46BBjEAAAAABkGawDaB7KOIggZZgAEYIAejiIIGcIABGCAHo46BBlsAAAAABkGa4DaB7KOI
    ggaIgAEYIAejjoEGhAAAAAAGQZsANoHso4iCBp+AARggB6OIgga2gAEYIAejjoEGrgAAAAAGQZsg
    NoHso4iCBs2AARggB6OIggbkgAEYIAejjoEG2AAAAAAGQZtANoHso4iCBvyAARggB6OIggcTgAEY
    IAejjoEHAQAAAAAGQZtgNoHso4iCByqAARggB6OIggdBgAEYIAejjoEHKwAAAAAGQZuANoHso4iC
    B1mAARggB6OOgQdVAAAAAAZBm6A2geyjiIIHcIABGCAHo4iCB4eAARggB6OOgQd/AAAAAAZBm8A2
    geyjiIIHnoABGCAHo4iCB7WAARggB6OOgQeoAAAAAAZBm+A2geyjiIIHzYABGCAHo4iCB+SAARgg
    B6OOgQfSAAAAAAZBmgA2geyjiIIH+4ABGCAHo4iCCBKAARggB6OOgQf8AAAAAAZBmiA2geyjiIII
    KoABGCAHo46BCCUAAAAABkGaQDaB7KOIgghBgAEYIAejiIIIWIABGCAHo46BCE8AAAAABkGaYDaB
    7KOIgghvgAEYIAejiIIIhoABGCAHo46BCHkAAAAABkGagDaB7KOIggiegAEYIAejiIIItYABGCAH
    o46BCKMAAAAABkGaoDaB7KOIggjMgAEYIAejjoEIzAAAAAAGQZrANoHso4iCCOOAARggB6OIggj7
    gAEYIAejjoEI9gAAAAAGQZrgNoHso4iCCRKAARggB6OIggkpgAEYIAejjoEJIAAAAAAGQZsANoHs
    o4iCCUCAARggB6OIgglXgAEYIAejjoEJSQAAAAAGQZsgNoHso4iCCW+AARggB6OIggmGgAEYIAej
    joEJcwAAAAAGQZtANoHso4iCCZ2AARggB6OOgQmdAAAAAAZBm2A2geyjiIIJtIABGCAHo4iCCcyA
    ARggB6OOgQnHAAAAAAZBm4A2geyjiIIJ44ABGCAHo4iCCfqAARggB6OOgQnwAAAAAAZBm6A2geyj
    iIIKEYABGCAHo4iCCiiAARggB6OOgQoaAAAAAAZBm8A2geyjiIIKQIABGCAHo4iCCleAARggB6OO
    gQpEAAAAAAZBm+A2geyjiIIKboABGCAHo46BCm0AAAAABkGaADaB7KOIggqFgAEYIAejiIIKnYAB
    GCAHo46BCpcAAAAABkGaIDaB7KOIggq0gAEYIAejiIIKy4ABGCAHo46BCsEAAAAABkGaQDaB7KOI
    ggrigAEYIAejiIIK+YABGCAHo46BCuoAAAAABkGaYDaB7KOIggsRgAEYIAejiIILKIABGCAHo46B
    CxQAAAAABkGagDaB7KOIggs/gAEYIAejjoELPgAAAAAGQZqgNoHso4iCC1aAARggB6OIggttgAEY
    IAejjoELaAAAAAAGQZrANoHso4iCC4WAARggB6OIggucgAEYIAejjoELkQAAAAAGQZrgNoHso4iC
    C7OAARggB6OIggvKgAEYIAejjoELuwAAAAAGQZsANoHso4iCC+KAARggB6OIggv5gAEYIAejjoEL
    5QAAAAAGQZsgNoHso4iCDBCAARggB6OOgQwOAAAAAAZBm0A2geyjiIIMJ4ABGCAHo4iCDD6AARgg
    B6OOgQw4AAAAAAZBm2A2geyjiIIMVoABGCAHo4iCDG2AARggB6OOgQxiAAAAAAZBm4A2geyjiIIM
    hIABGCAHo4iCDJuAARggB6OOgQyMAAAAAAZBm6A2geyjiIIMs4ABGCAHo4iCDMqAARggB6OOgQy1
    AAAAAAZBm8A2geyjiIIM4YABGCAHo46BDN8AAAAABkGb4DaB7KOIggz4gAEYIAejiIIND4ABGCAH
    o46BDQkAAAAABkGaADaB7KOIgg0ngAEYIAejiIINPoABGCAHo46BDTIAAAAABkGaIDaB7KOIgg1V
    gAEYIAejiIINbIABGCAHo46BDVwAAAAABkGaQDaB7KOIgg2EgAEYIAejiIINm4ABGCAHo46BDYYA
    AAAABkGaYDaB7KOIgg2ygAEYIAejjoENsAAAAAAGQZqANoHso4iCDcmAARggB6OIgg3ggAEYIAej
    joEN2QAAAAAGQZqgNoHso4iCDfiAARggB6OIgg4PgAEYIAejjoEOAwAAAAAGQZrANoHso4iCDiaA
    ARggB6OIgg49gAEYIAejjoEOLQAAAAAGQZrgNoHso4iCDlWAARggB6OIgg5sgAEYIAejjoEOVgAA
    AAAGQZsANoHso4iCDoOAARggB6OOgQ6AAAAAAAZBmyA2geyjiIIOmoABGCAHo4iCDrGAARggB6OO
    gQ6qAAAAAAZBm0A2geyjiIIOyYABGCAHo4iCDuCAARggB6OOgQ7TAAAAAAZBm2A2geyjiIIO94AB
    GCAHo4iCDw6AARggB6OOgQ79AAAAAAZBm4A2geyjiIIPJoABGCAHo4iCDz2AARggB6OOgQ8nAAAA
    AAZBm6A2geyjiIIPVIABGCAHo46BD1EAAAAABkGbwDaB7KOIgg9rgAEYIAejiIIPgoABGCAHo46B
    D3oAAAAABkGb4DaB7KOIgg+agAEYIAejiIIPsYABGCAHo46BD6QAAAAABkGaADaB7KOIgg/IgAEY
    IAejiIIP34ABGCAHo46BD84AAAAABkGaIDaB7KOIgg/2gAEYIAejjoEP9wAAAAAGQZpANoHso4iC
    EA6AARggB6OIghAlgAEYIAejjoEQIQAAAAAGQZpgNoHso4iCEDyAARggB6OIghBTgAEYIAejjoEQ
    SwAAAAAGQZqANoHso4iCEGuAARggB6OIghCCgAEYIAejjoEQdQAAAAAGQZqgNoHso4iCEJmAARgg
    B6OIghCwgAEYIAejjoEQngAAAAAGQZrANoHso4iCEMeAARggB6OOgRDIAAAAAAZBmuA2geyjiIIQ
    34ABGCAHo4iCEPaAARggB6OOgRDyAAAAAAZBmwA2geyjiIIRDYABGCAHo4iCESSAARggB6OOgREb
    AAAAAAZBmyA2geyjiIIRPIABGCAHo4iCEVOAARggB6OOgRFFAAAAAAZBm0A2geyjiIIRaoABGCAH
    o4iCEYGAARggB6OOgRFvAAAAAAZBm2A2geyjiIIRmIABGCAHo46BEZkAAAAABkGbgDaB7KOIghGw
    gAEYIAejiIIRx4ABGCAHo46BEcIAAAAABkGboDaB7KOIghHegAEYIAejiIIR9YABGCAHo46BEewA
    AAAABkGbwDaB7KOIghINgAEYIAejiIISJIABGCAHo46BEhYAAAAABkGb4DaB7KOIghI7gAEYIAej
    iIISUoABGCAHo46BEj8AAAAABkGaADaB7KOIghJpgAEYIAejjoESaQAAAAAGQZogNoHso4iCEoGA
    ARggB6OIghKYgAEYIAejjoESkwAAAAAGQZpANoHso4iCEq+AARggB6OIghLGgAEYIAejjoESvAAA
    AAAGQZpgNoHso4iCEt6AARggB6OIghL1gAEYIAejjoES5gAAAAAGQZqANoHso4iCEwyAARggB6OI
    ghMjgAEYIAejjoETEAAAAAAGQZqgNoHso4iCEzqAARggB6OOgRM6AAAAAAZBmsA2geyjiIITUoAB
    GCAHo4iCE2mAARggB6OOgRNjAAAAAAZBmuA2gewfQ7Z1Q02/hIeUj5/nghOAo4iCAACAARggB6OI
    ggAXgAEYIAejjoEADQAAAAAGQZsANoHso4iCAC+AARggB6OIggBGgAEYIAejjoEANwAAAAAGQZsg
    NoHso4iCAF2AARggB6OIggB0gAEYIAejjoEAYAAAAAAGQZtANoHso4iCAIuAARggB6OOgQCKAAAA
    AAZBm2A2geyjiIIAo4ABGCAHo4iCALqAARggB6OOgQC0AAAAAAZBm4A2geyjiIIA0YABGCAHo4iC
    AOiAARggB6OOgQDeAAAAAAZBm6A2geyjiIIA/4ABGCAHo4iCAReAARggB6OOgQEHAAAAAAZBm8A2
    geyjiIIBLoABGCAHo4iCAUWAARggB6OOgQExAAAAAAZBm+A2geyjiIIBXIABGCAHo46BAVsAAAAA
    BkGaADaB7KOIggF0gAEYIAejiIIBi4ABGCAHo46BAYQAAAAABkGaIDaB7KOIggGigAEYIAejiIIB
    uYABGCAHo46BAa4AAAAABkGaQDaB7KOIggHQgAEYIAejiIIB6IABGCAHo46BAdgAAAAABkGaYDaB
    7KOIggH/gAEYIAejiIICFoABGCAHo46BAgIAAAAABkGagDaB7KOIggItgAEYIAejjoECKwAAAAAG
    QZqgNoHso4iCAkWAARggB6OIggJcgAEYIAejjoECVQAAAAAGQZrANoHso4iCAnOAARggB6OIggKK
    gAEYIAejjoECfwAAAAAGQZrgNoHso4iCAqGAARggB6OIggK5gAEYIAejjoECqAAAAAAGQZsANoHs
    o4iCAtCAARggB6OIggLngAEYIAejjoEC0gAAAAAGQZsgNoHso4iCAv6AARggB6OOgQL8AAAAAAZB
    m0A2geyjiIIDFoABGCAHo4iCAy2AARggB6OOgQMlAAAAAAZBm2A2geyjiIIDRIABGCAHo4iCA1uA
    ARggB6OOgQNPAAAAAAZBm4A2geyjiIIDcoABGCAHo4iCA4qAARggB6OOgQN5AAAAAAZBm6A2geyj
    iIIDoYABGCAHo5mCA7iA3gIATGF2YzYyLjI4LjEwMgACMEAOo46BA6MAAAAABkGbwDaB7KOIggPP
    gAEYIAejiIID54ABGCAHo4iCA/6AARggBxxTu2uXv4SoIyBIu4+zgQC3iveBAfGCArrwgSQ=
    """
}

private final class GeminiURLProtocolStub: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    static func body(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { return nil }
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data.isEmpty ? nil : data
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private struct TraktStubReply {
    let statusCode: Int
    let headers: [String: String]
    let data: Data
}

private final class TraktHistoryURLProtocolStub: URLProtocol {
    static var handler: ((URLRequest) throws -> TraktStubReply)?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let reply = try handler(request)
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: reply.statusCode,
                httpVersion: nil,
                headerFields: reply.headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !reply.data.isEmpty { client?.urlProtocol(self, didLoad: reply.data) }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// Trakt for a drain of the history queue: the movie history is empty until a play is
/// posted, then holds each posted play at `watchedAt`. Records the IMDb id of every post.
private final class TraktQueueDrainMock: @unchecked Sendable {
    private let lock = NSLock()
    private let watchedAt: String
    private var _postedIMDbIDs: [String] = []

    init(watchedAt: String) {
        self.watchedAt = watchedAt
    }

    var postedIMDbIDs: [String] {
        lock.lock(); defer { lock.unlock() }
        return _postedIMDbIDs
    }

    func handle(_ request: URLRequest) throws -> TraktStubReply {
        lock.lock(); defer { lock.unlock() }
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"

        if method == "GET", path == "/users/me/history/movies" {
            let rows: [[String: Any]] = _postedIMDbIDs.enumerated().map { index, imdb in
                [
                    "id": 700 + index,
                    "watched_at": watchedAt,
                    "movie": ["title": "Posted", "year": 2026, "ids": ["imdb": imdb]]
                ]
            }
            return TraktStubReply(
                statusCode: 200,
                headers: ["Content-Type": "application/json", "x-pagination-page-count": "1"],
                data: try JSONSerialization.data(withJSONObject: rows)
            )
        }

        if method == "POST", path == "/sync/history" {
            let data = try XCTUnwrap(GeminiURLProtocolStub.body(from: request))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let items = (object["movies"] as? [[String: Any]]) ?? (object["shows"] as? [[String: Any]]) ?? []
            let ids = try XCTUnwrap(items.first?["ids"] as? [String: Any])
            _postedIMDbIDs.append(try XCTUnwrap(ids["imdb"] as? String))
            let added: [String: Any] = ["added": ["movies": 1, "episodes": 1], "not_found": ["movies": [], "shows": []]]
            return TraktStubReply(
                statusCode: 201,
                headers: ["Content-Type": "application/json"],
                data: try JSONSerialization.data(withJSONObject: added)
            )
        }

        throw URLError(.unsupportedURL)
    }
}

/// Trakt's episode history for a series queue drain. The first POST for episode 1 is
/// deliberately not reflected in history; its retry is accepted and confirmed.
private final class TraktEpisodeQueueDrainMock: @unchecked Sendable {
    private struct EpisodeHistoryRow {
        let season: Int
        let number: Int
        let watchedAt: String
    }

    private let lock = NSLock()
    private let matchingIMDbID: String
    private var _postedEpisodes: [Int] = []
    private var _postCountsByEpisode: [Int: Int] = [:]
    private var _acceptedEpisodes: [EpisodeHistoryRow] = []

    init(matchingIMDbID: String) {
        self.matchingIMDbID = matchingIMDbID
    }

    var postedEpisodes: [Int] {
        lock.lock(); defer { lock.unlock() }
        return _postedEpisodes
    }

    var postCountsByEpisode: [Int: Int] {
        lock.lock(); defer { lock.unlock() }
        return _postCountsByEpisode
    }

    func handle(_ request: URLRequest) throws -> TraktStubReply {
        lock.lock(); defer { lock.unlock() }
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"

        if method == "GET", path == "/users/me/history/episodes" {
            let rows: [[String: Any]] = _acceptedEpisodes.enumerated().map { index, episode in
                [
                    "id": 900 + index,
                    "watched_at": episode.watchedAt,
                    "show": [
                        "title": "Queue Test Series",
                        "year": 2026,
                        "ids": ["imdb": matchingIMDbID]
                    ],
                    "episode": ["season": episode.season, "number": episode.number]
                ]
            }
            return TraktStubReply(
                statusCode: 200,
                headers: ["Content-Type": "application/json", "x-pagination-page-count": "1"],
                data: try JSONSerialization.data(withJSONObject: rows)
            )
        }

        if method == "POST", path == "/sync/history" {
            let data = try XCTUnwrap(GeminiURLProtocolStub.body(from: request))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let shows = try XCTUnwrap(object["shows"] as? [[String: Any]])
            let show = try XCTUnwrap(shows.first)
            let ids = try XCTUnwrap(show["ids"] as? [String: Any])
            XCTAssertEqual(ids["imdb"] as? String, matchingIMDbID)
            let seasons = try XCTUnwrap(show["seasons"] as? [[String: Any]])
            for season in seasons {
                let seasonNumber = try XCTUnwrap(season["number"] as? Int)
                let episodes = try XCTUnwrap(season["episodes"] as? [[String: Any]])
                for episode in episodes {
                    let number = try XCTUnwrap(episode["number"] as? Int)
                    let watchedAt = try XCTUnwrap(episode["watched_at"] as? String)
                    _postedEpisodes.append(number)
                    let postCount = (_postCountsByEpisode[number] ?? 0) + 1
                    _postCountsByEpisode[number] = postCount
                    // Keep the first attempt for episode 1 unconfirmed. Its next POST
                    // becomes visible through the exact-minute history lookup.
                    if number != 1 || postCount > 1 {
                        _acceptedEpisodes.append(EpisodeHistoryRow(
                            season: seasonNumber,
                            number: number,
                            watchedAt: watchedAt
                        ))
                    }
                }
            }
            return TraktStubReply(statusCode: 201, headers: [:], data: Data())
        }

        throw URLError(.unsupportedURL)
    }
}

private final class TraktCompletionHistoryMock: @unchecked Sendable {
    private let lock = NSLock()
    private let expectedWatchedAt: String
    private let matchingMovieID: String
    private var historyContainsCompletion = false
    private var completionPostCount = 0
    private var _postedWatchedAt: [String] = []
    private var _paths: [String] = []
    private var _historyQueryURL: URL?
    var pauseResponseID: Int64? = 501
    var playbackRowID: Int64? = 501
    private let pauseAt = "2026-10-11T12:34:00Z"

    init(expectedWatchedAt: String, matchingMovieID: String) {
        self.expectedWatchedAt = expectedWatchedAt
        self.matchingMovieID = matchingMovieID
    }

    var postedWatchedAt: [String] {
        lock.lock(); defer { lock.unlock() }
        return _postedWatchedAt
    }

    var paths: [String] {
        lock.lock(); defer { lock.unlock() }
        return _paths
    }

    var historyQueryURL: URL? {
        lock.lock(); defer { lock.unlock() }
        return _historyQueryURL
    }

    func resetPlaybackPaths() {
        lock.lock(); defer { lock.unlock() }
        _paths.removeAll()
    }

    func handle(_ request: URLRequest) throws -> TraktStubReply {
        lock.lock(); defer { lock.unlock() }
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        _paths.append("\(method) \(path)")

        if method == "GET", path == "/users/me/history/movies" {
            _historyQueryURL = request.url
            let watchedAt = historyContainsCompletion ? expectedWatchedAt : "2001-01-01T12:34:00Z"
            return jsonReply([
                [
                    "id": 900,
                    "watched_at": watchedAt,
                    "movie": [
                        "title": "Completion Retry",
                        "year": 2026,
                        "ids": ["imdb": matchingMovieID, "tmdb": 42]
                    ]
                ]
            ], headers: ["x-pagination-page-count": "1"])
        }

        if method == "POST", path == "/sync/history" {
            let data = try XCTUnwrap(GeminiURLProtocolStub.body(from: request))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let movies = try XCTUnwrap(object["movies"] as? [[String: Any]])
            let watchedAt = try XCTUnwrap(movies.first?["watched_at"] as? String)
            _postedWatchedAt.append(watchedAt)
            completionPostCount += 1
            if completionPostCount == 2 {
                historyContainsCompletion = true
                throw URLError(.timedOut) // Trakt accepted the retry but its acknowledgment was lost.
            }
            return TraktStubReply(statusCode: 200, headers: [:], data: Data())
        }

        if method == "POST", path == "/scrobble/start" {
            return TraktStubReply(statusCode: 204, headers: [:], data: Data())
        }

        if method == "POST", path == "/scrobble/pause" {
            guard let pauseResponseID else {
                return TraktStubReply(statusCode: 204, headers: [:], data: Data())
            }
            return jsonReply(["id": pauseResponseID, "paused_at": pauseAt])
        }

        if method == "GET", path == "/sync/playback/movies" {
            let rowID = playbackRowID ?? 0
            return jsonReply([
                [
                    "id": rowID,
                    "progress": 75.0,
                    "paused_at": pauseAt,
                    "movie": [
                        "title": "Pause Cleanup",
                        "ids": ["imdb": matchingMovieID]
                    ]
                ]
            ])
        }

        if method == "DELETE", path.hasPrefix("/sync/playback/") {
            return TraktStubReply(statusCode: 204, headers: [:], data: Data())
        }

        throw URLError(.unsupportedURL)
    }

    private func jsonReply(_ object: Any, headers: [String: String] = [:]) -> TraktStubReply {
        TraktStubReply(
            statusCode: 200,
            headers: ["Content-Type": "application/json"].merging(headers) { _, new in new },
            data: (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        )
    }
}

private actor BatchAttemptRecorder {
    private var attempts: [[Int]] = []

    func record(_ ids: [Int]) {
        attempts.append(ids)
    }

    func calls() -> [[Int]] {
        attempts
    }
}

private final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

/// Waits up to 10 seconds for `condition`, yielding to the main actor so the
/// async work under test can complete. The outcome tests used fixed sleeps,
/// which flaked under full-suite load; polling until a condition is
/// deterministic instead.
@MainActor
private func waitForWhile(_ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(10)
    while !condition() && Date() < deadline {
        try? await Task.sleep(nanoseconds: 10_000_000)
        await Task.yield()
    }
}

final class PlaybackCompletionTrackerTests: XCTestCase {
    private let testProgressProfileID = "playback-completion-test-\(UUID().uuidString)"
    private var previousWatchedProfileID: String?
    private var previousWatchProgressProfileID: String?
    private var previousContinueWatchingProfileID: String?
    private var previousDismissalProfileID: String?

    override func setUp() {
        super.setUp()
        previousWatchedProfileID = WatchedStore.activeProfileId
        previousWatchProgressProfileID = WatchProgressLedger.activeProfileId
        previousContinueWatchingProfileID = ContinueWatchingStore.activeProfileId
        previousDismissalProfileID = ContinueWatchingDismissStore.activeProfileId
        WatchedStore.setActiveProfile(testProgressProfileID)
        ContinueWatchingStore.setActiveProfile(testProgressProfileID)
        ContinueWatchingStore.eraseProfile(testProgressProfileID)
        WatchedStore.eraseProfile(testProgressProfileID)
    }

    override func tearDown() {
        ContinueWatchingStore.eraseProfile(testProgressProfileID)
        WatchedStore.eraseProfile(testProgressProfileID)
        WatchedStore.setActiveProfile(previousWatchedProfileID)
        ContinueWatchingStore.setActiveProfile(previousContinueWatchingProfileID)
        WatchProgressLedger.setActiveProfile(previousWatchProgressProfileID)
        ContinueWatchingDismissStore.setActiveProfile(previousDismissalProfileID)
        super.tearDown()
    }

    func testTrackerSupportsTheUnscopedDefaultProfile() {
        let identity = PlaybackCompletionIdentity(
            titleID: "tt-default-profile-completion",
            contentType: "movie",
            season: nil,
            episode: nil,
            episodeID: nil
        )
        let tracker = PlaybackCompletionTracker(profileID: nil, identity: identity)

        XCTAssertEqual(
            tracker.completionIDForRecording(
                identity: identity,
                currentProfileID: nil,
                isAlreadyWatched: false
            ),
            tracker.completionID
        )
        XCTAssertNil(tracker.completionIDForRecording(
            identity: identity,
            currentProfileID: "another-profile",
            isAlreadyWatched: false
        ))
    }

    func testRewatchNeedsCoherentPlayingSampleBelowCompletionBoundary() {
        let identity = PlaybackCompletionIdentity(
            titleID: "tt-rewatch-test",
            contentType: "movie",
            season: nil,
            episode: nil,
            episodeID: nil
        )
        var tracker = PlaybackCompletionTracker(profileID: "profile-a", identity: identity)
        let completionID = tracker.completionID

        XCTAssertEqual(
            tracker.completionIDForRecording(
                identity: identity,
                currentProfileID: "profile-a",
                isAlreadyWatched: false
            ),
            completionID,
            "The first completion keeps its existing behavior"
        )
        XCTAssertNil(tracker.completionIDForRecording(
            identity: identity,
            currentProfileID: "profile-a",
            isAlreadyWatched: true
        ))

        tracker.observePlayingSample(
            isCoherent: false,
            isGenuinelyPlaying: true,
            isBelowCompletionBoundary: true
        )
        tracker.observePlayingSample(
            isCoherent: true,
            isGenuinelyPlaying: true,
            isBelowCompletionBoundary: false
        )
        XCTAssertFalse(tracker.hasEligiblePlayingSample, "A startup clock or credits-only resume must not arm a rewatch")
        XCTAssertNil(tracker.completionIDForRecording(
            identity: identity,
            currentProfileID: "profile-a",
            isAlreadyWatched: true
        ))

        tracker.observePlayingSample(
            isCoherent: true,
            isGenuinelyPlaying: true,
            isBelowCompletionBoundary: true
        )
        XCTAssertTrue(tracker.hasEligiblePlayingSample)
        XCTAssertEqual(tracker.completionIDForRecording(
            identity: identity,
            currentProfileID: "profile-a",
            isAlreadyWatched: true
        ), completionID)
        XCTAssertNil(tracker.completionIDForRecording(
            identity: identity,
            currentProfileID: "profile-b",
            isAlreadyWatched: true
        ), "A play started under another profile must not be recorded here")
    }

    @MainActor
    func testCoordinatorPreservesCompletionGuardAcrossReloadAndPiPAdoptionButResetsForNewEpisode() throws {
        let coordinator = PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let episodeOne = PlaybackCompletionIdentity(
            titleID: "series-1",
            contentType: "series",
            season: 1,
            episode: 1,
            episodeID: "s1e1"
        )
        coordinator.beginNewPlaybackCompletionSession(
            identity: episodeOne,
            profileID: "profile-a",
            resumeTargetSeconds: 900
        )
        let firstID = try XCTUnwrap(coordinator.playbackCompletionTracker?.completionID)
        XCTAssertFalse(coordinator.playbackCompletionTracker?.hasConfirmedResumeTarget == true)
        coordinator.updatePlaybackCompletionTarget(
            episodeOne,
            fallbackProfileID: "profile-b",
            resumeTargetSeconds: 900
        )
        coordinator.preservePlaybackCompletionTargetIdentity(episodeOne, fallbackProfileID: "profile-b")
        XCTAssertFalse(coordinator.playbackCompletionTracker?.hasConfirmedResumeTarget == true)
        coordinator.observePlaybackCompletionSample(
            isCoherent: true,
            isGenuinelyPlaying: true,
            isBelowCompletionBoundary: true,
            hasReachedResumeTarget: true
        )
        coordinator.markPlaybackCompletionRecorded(completionID: firstID)

        // Source reload and PiP restoration both update the same target on the
        // retained coordinator; neither can make another mark for this play.
        coordinator.updatePlaybackCompletionTarget(episodeOne, fallbackProfileID: "profile-b")
        coordinator.updatePlaybackCompletionTarget(episodeOne, fallbackProfileID: "profile-b")
        XCTAssertEqual(coordinator.playbackCompletionTracker?.completionID, firstID)
        XCTAssertTrue(coordinator.playbackCompletionTracker?.wasRecorded == true)
        XCTAssertEqual(coordinator.playbackCompletionTracker?.profileID, "profile-a")

        let episodeTwo = PlaybackCompletionIdentity(
            titleID: "series-1",
            contentType: "series",
            season: 1,
            episode: 2,
            episodeID: "s1e2"
        )
        coordinator.updatePlaybackCompletionTarget(episodeTwo, fallbackProfileID: "profile-b")
        let secondID = try XCTUnwrap(coordinator.playbackCompletionTracker?.completionID)
        XCTAssertNotEqual(secondID, firstID)
        XCTAssertFalse(coordinator.playbackCompletionTracker?.hasEligiblePlayingSample == true)
        XCTAssertFalse(coordinator.playbackCompletionTracker?.wasRecorded == true)
        XCTAssertNil(coordinator.playbackCompletionIDForRecording(
            identity: episodeTwo,
            currentProfileID: "profile-a",
            isAlreadyWatched: true
        ))

        coordinator.beginNewPlaybackCompletionSession(identity: episodeTwo, profileID: "profile-a")
        XCTAssertNotEqual(coordinator.playbackCompletionTracker?.completionID, secondID)
        XCTAssertEqual(coordinator.playbackCompletionTracker?.profileID, "profile-a")
    }

    @MainActor
    func testSaveProgressRecordsFirstCompletionOnceAndRequiresEligibleRewatch() {
        let profileID = "playback-completion-save-progress-\(UUID().uuidString)"
        let profileState = activateProfile(profileID)
        WatchedStore.eraseProfile(profileID)
        defer {
            restore(profileState)
        }

        let movie = NuvioMeta(id: "tt-playback-completion", name: "Completion", type: "movie")
        var sessions: [(PlayerViewModel, PlaybackSessionCoordinator)] = []
        defer {
            for (model, coordinator) in sessions {
                model.shutdown()
                coordinator.stopAll()
            }
        }

        func makeModel(resumeFrom: Double?) -> (PlayerViewModel, PlaybackSessionCoordinator) {
            let coordinator = PlaybackSessionCoordinator(
                engineSettingProvider: { "MPVKit" },
                loadDispatcher: { _, _, _ in }
            )
            let model = PlayerViewModel(sessionCoordinator: coordinator)
            model.load(
                url: URL(fileURLWithPath: "/tmp/playback-completion-test.mkv"),
                meta: movie,
                subtitle: "",
                resumeFrom: resumeFrom
            )
            model.status = .playing
            model.time = PlayerTime(current: 1_100, duration: 1_200)
            let session = (model, coordinator)
            sessions.append(session)
            return session
        }

        let (firstPlay, firstCoordinator) = makeModel(resumeFrom: 6)
        firstPlay.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: movie), 1)
        firstPlay.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: movie), 1, "Repeated completion paths share one playback ID")
        let completedPlayID = firstCoordinator.playbackCompletionTracker?.completionID
        firstPlay.status = .ended
        firstPlay.play()
        XCTAssertNotEqual(firstCoordinator.playbackCompletionTracker?.completionID, completedPlayID)

        let (rewatch, _) = makeModel(resumeFrom: 100)
        rewatch.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: movie), 1, "A resumed play at the completion boundary is not a rewatch")
        rewatch.observePlaybackCompletionEligibility(
            at: PlayerTime(current: 100, duration: 1_200),
            isCoherent: true,
            isGenuinelyPlaying: true,
            isBelowCompletionBoundary: true
        )
        rewatch.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: movie), 2)
        rewatch.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: movie), 2, "Repeated save paths must not count one rewatch twice")

        let (creditsResume, _) = makeModel(resumeFrom: 1_100)
        creditsResume.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: movie), 2, "Credits-only resume must not increment an existing count")

        let (profileSwitch, _) = makeModel(resumeFrom: 100)
        let otherProfileID = "playback-completion-other-profile-\(UUID().uuidString)"
        defer { WatchedStore.eraseProfile(otherProfileID) }
        WatchedStore.eraseProfile(otherProfileID)
        WatchedStore.setActiveProfile(otherProfileID)
        profileSwitch.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: movie), 0, "A play captured under another profile must not be written here")
        WatchedStore.setActiveProfile(profileID)
        XCTAssertEqual(WatchedStore.watchCount(meta: movie), 2)
        WatchedStore.eraseProfile(otherProfileID)
    }

    @MainActor
    func testEligibilityHelperAllowsRewindAfterResumeTargetConfirmation() {
        let profileID = "playback-completion-resume-rewind-\(UUID().uuidString)"
        let profileState = activateProfile(profileID)
        WatchedStore.eraseProfile(profileID)
        let movie = NuvioMeta(id: "tt-resume-rewind", name: "Resume rewind", type: "movie")
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(movie, completionID: "previous-play"))

        let coordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil },
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        model.load(
            url: URL(fileURLWithPath: "/tmp/playback-resume-rewind-test.mkv"),
            meta: movie,
            subtitle: "",
            resumeFrom: 1_100
        )
        model.status = .playing
        model.time = PlayerTime(current: 1_100, duration: 1_200)
        defer {
            model.shutdown()
            coordinator.stopAll()
            restore(profileState)
        }

        model.observePlaybackCompletionEligibility(
            at: PlayerTime(current: 1_100, duration: 1_200),
            isCoherent: true,
            isGenuinelyPlaying: true,
            isBelowCompletionBoundary: false
        )
        XCTAssertTrue(coordinator.playbackCompletionTracker?.hasConfirmedResumeTarget == true)
        XCTAssertFalse(coordinator.playbackCompletionTracker?.hasEligiblePlayingSample == true)

        // The retained request position is still 1,100 after resume settles.
        // A later coherent sample after an intentional rewind must still arm.
        model.observePlaybackCompletionEligibility(
            at: PlayerTime(current: 40, duration: 1_200),
            isCoherent: true,
            isGenuinelyPlaying: true,
            isBelowCompletionBoundary: true
        )
        XCTAssertTrue(coordinator.playbackCompletionTracker?.hasEligiblePlayingSample == true)

        model.time = PlayerTime(current: 1_100, duration: 1_200)
        model.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: movie), 2)
    }

    @MainActor
    func testSaveProgressCountsCompletionsPerEpisode() {
        let profileID = "playback-completion-episode-\(UUID().uuidString)"
        let profileState = activateProfile(profileID)
        WatchedStore.eraseProfile(profileID)
        defer {
            restore(profileState)
        }

        let series = NuvioMeta(id: "series-completion", name: "Episode completion", type: "series")
        var sessions: [(PlayerViewModel, PlaybackSessionCoordinator)] = []
        defer {
            for (model, coordinator) in sessions {
                model.shutdown()
                coordinator.stopAll()
            }
        }

        func makeEpisode(season: Int, episode: Int, resumeFrom: Double?) -> (PlayerViewModel, PlaybackSessionCoordinator) {
            let coordinator = PlaybackSessionCoordinator(
                aetherControllerFactory: { nil },
                engineSettingProvider: { "MPVKit" },
                loadDispatcher: { _, _, _ in }
            )
            let model = PlayerViewModel(sessionCoordinator: coordinator)
            model.load(
                url: URL(fileURLWithPath: "/tmp/playback-episode-completion-test.mkv"),
                meta: series,
                subtitle: "S\(season) · E\(episode)",
                resumeFrom: resumeFrom
            )
            model.status = .playing
            model.time = PlayerTime(current: 1_100, duration: 1_200)
            let session = (model, coordinator)
            sessions.append(session)
            return session
        }

        let (firstEpisode, _) = makeEpisode(season: 1, episode: 1, resumeFrom: 6)
        firstEpisode.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.episodeWatchCount(meta: series, season: 1, episode: 1), 1)
        firstEpisode.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.episodeWatchCount(meta: series, season: 1, episode: 1), 1)

        let (episodeRewatch, _) = makeEpisode(season: 1, episode: 1, resumeFrom: 100)
        episodeRewatch.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.episodeWatchCount(meta: series, season: 1, episode: 1), 1)
        episodeRewatch.observePlaybackCompletionEligibility(
            at: PlayerTime(current: 100, duration: 1_200),
            isCoherent: true,
            isGenuinelyPlaying: true,
            isBelowCompletionBoundary: true
        )
        episodeRewatch.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.episodeWatchCount(meta: series, season: 1, episode: 1), 2)

        let (nextEpisode, _) = makeEpisode(season: 1, episode: 2, resumeFrom: 6)
        nextEpisode.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.episodeWatchCount(meta: series, season: 1, episode: 1), 2)
        XCTAssertEqual(WatchedStore.episodeWatchCount(meta: series, season: 1, episode: 2), 1)
    }

    @MainActor
    func testInferredEpisodeIdentitySurvivesMissingCurrentEpisodeConfiguration() {
        let profileID = "playback-completion-inferred-episode-\(UUID().uuidString)"
        let profileState = activateProfile(profileID)
        WatchedStore.eraseProfile(profileID)
        defer {
            restore(profileState)
        }

        let episode = NuvioVideo(id: "series-inferred:1:1", title: "Episode 1", season: 1, episode: 1)
        let series = NuvioMeta(
            id: "series-inferred",
            name: "Inferred episode",
            type: "series",
            videos: [episode]
        )
        let coordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil },
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        model.load(
            url: URL(fileURLWithPath: "/tmp/playback-inferred-episode-test.mkv"),
            meta: series,
            subtitle: "S1 · E1",
            resumeFrom: 6
        )
        model.configureNextEpisode(
            episodes: [episode],
            current: nil,
            autoPlayEnabled: false,
            autoPlayCountdownSeconds: 10,
            resolver: { _, _ in nil }
        )
        model.status = .playing
        model.time = PlayerTime(current: 1_100, duration: 1_200)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }

        model.saveProgress(force: true)
        XCTAssertEqual(WatchedStore.episodeWatchCount(meta: series, season: 1, episode: 1), 1)
    }

    @MainActor
    func testSaveProgressRetainsTrailerLiveAndReplacementExclusions() {
        let profileID = "playback-completion-exclusion-\(UUID().uuidString)"
        let profileState = activateProfile(profileID)
        WatchedStore.eraseProfile(profileID)
        defer {
            restore(profileState)
        }

        var sessions: [(PlayerViewModel, PlaybackSessionCoordinator)] = []
        defer {
            for (model, coordinator) in sessions {
                model.shutdown()
                coordinator.stopAll()
            }
        }

        func makeModel(meta: NuvioMeta, subtitle: String, duration: Double) -> PlayerViewModel {
            let coordinator = PlaybackSessionCoordinator(
                engineSettingProvider: { "MPVKit" },
                loadDispatcher: { _, _, _ in }
            )
            let model = PlayerViewModel(sessionCoordinator: coordinator)
            model.load(
                url: URL(fileURLWithPath: "/tmp/playback-completion-exclusion.mkv"),
                meta: meta,
                subtitle: subtitle,
                resumeFrom: 6
            )
            model.status = .playing
            model.time = PlayerTime(current: duration - 10, duration: duration)
            sessions.append((model, coordinator))
            return model
        }

        let trailer = NuvioMeta(id: "trailer-only", name: "Trailer", type: "movie")
        makeModel(meta: trailer, subtitle: PlaybackMarkers.trailerSubtitle, duration: 1_200)
            .saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: trailer), 0)

        let live = NuvioMeta(id: "channel:completion-live", name: "Live", type: "channel")
        makeModel(meta: live, subtitle: "", duration: 1_200).saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: live), 0)

        let replacement = NuvioMeta(id: "replacement-slate", name: "Slate", type: "movie", runtime: "120 min")
        makeModel(meta: replacement, subtitle: "", duration: 120).saveProgress(force: true)
        XCTAssertEqual(WatchedStore.watchCount(meta: replacement), 0)
    }

    @MainActor
    private func activateProfile(_ profileID: String) -> PlaybackTestProfile {
        let previousSettingsProfileID = ProfileSettings.activeProfileID
        let previousSettingsProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let previousWatchedProfileID = WatchedStore.activeProfileId
        erasePlaybackTestProfileSettings(profileID)
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        WatchedStore.setActiveProfile(profileID)
        return PlaybackTestProfile(
            id: profileID,
            previousSettingsProfileID: previousSettingsProfileID,
            previousSettingsProfileIsPrimary: previousSettingsProfileIsPrimary,
            previousWatchedProfileID: previousWatchedProfileID
        )
    }

    @MainActor
    private func restore(_ profile: PlaybackTestProfile) {
        WatchedStore.eraseProfile(profile.id)
        WatchedStore.setActiveProfile(profile.previousWatchedProfileID)
        if let previous = profile.previousSettingsProfileID {
            ProfileSettings.setActiveProfile(previous, isPrimary: profile.previousSettingsProfileIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        erasePlaybackTestProfileSettings(profile.id)
    }

    private struct PlaybackTestProfile {
        let id: String
        let previousSettingsProfileID: String?
        let previousSettingsProfileIsPrimary: Bool
        let previousWatchedProfileID: String?
    }
}

final class TraktCompletionHistoryTests: XCTestCase {
    @MainActor
    func testCompletedTraktOrWeTrakrPlayDoesNotReportAnotherProgressHeartbeat() {
        for source in [TraktWatchProgressSource.trakt, .wetrakr] {
            XCTAssertFalse(PlayerViewModel.shouldReportPlaybackProgress(
                afterCompletionWasRecorded: true,
                source: source
            ))
        }
        for source in [TraktWatchProgressSource.simkl, .mdblist, .nuvioSync] {
            XCTAssertTrue(PlayerViewModel.shouldReportPlaybackProgress(
                afterCompletionWasRecorded: true,
                source: source
            ))
        }
        XCTAssertTrue(PlayerViewModel.shouldReportPlaybackProgress(
            afterCompletionWasRecorded: false,
            source: .trakt
        ))
    }

    @MainActor
    func testCompletionAccountRequiresMatchingWatchedAndSettingsProfilesInXCTest() {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }

        XCTAssertEqual(
            TraktHistoryService.completionAccountID(in: profile.store, profileId: profile.id),
            "account-a",
            "The authenticated store is accepted when both active profile owners match"
        )

        let watchedProfileBeforeMismatch = WatchedStore.activeProfileId
        WatchedStore.setActiveProfile("\(profile.id)-different-watched")
        XCTAssertNil(TraktHistoryService.completionAccountID(in: profile.store, profileId: profile.id))
        WatchedStore.setActiveProfile(watchedProfileBeforeMismatch)

        let otherProfile = activateTraktProfile(slug: "account-b")
        defer { restore(otherProfile) }
        WatchedStore.setActiveProfile(profile.id)
        XCTAssertTrue(ProfileSettings.isActiveStore(otherProfile.store))
        XCTAssertNil(
            TraktHistoryService.completionAccountID(in: otherProfile.store, profileId: profile.id),
            "An active authenticated settings store still cannot claim another watched profile"
        )

        ProfileSettings.setActiveProfile(profile.id, isPrimary: false)
        WatchedStore.setActiveProfile(profile.id)
        XCTAssertEqual(TraktHistoryService.completionAccountID(in: profile.store, profileId: profile.id), "account-a")

        let foreignSuiteName = "nuvio.trakt.foreign-\(UUID().uuidString)"
        let foreignStore = try! XCTUnwrap(UserDefaults(suiteName: foreignSuiteName))
        UserDefaults.standard.removePersistentDomain(forName: foreignSuiteName)
        defer { UserDefaults.standard.removePersistentDomain(forName: foreignSuiteName) }
        foreignStore.set("test-trakt-client", forKey: SettingsKey.traktClientID)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "foreign-test-access",
                tokenType: "bearer",
                expiresIn: 3_600,
                refreshToken: "foreign-test-refresh",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "test-trakt-client",
            store: foreignStore,
            isNewLogin: true
        )
        TraktAuthStore.saveUser(username: "Foreign", slug: "foreign-account", store: foreignStore)
        XCTAssertTrue(TraktAuthStore.isAuthenticated(in: foreignStore))
        XCTAssertFalse(ProfileSettings.isActiveStore(foreignStore))
        XCTAssertNil(TraktHistoryService.completionAccountID(in: foreignStore, profileId: profile.id))
    }

    @MainActor
    func testCompletionRetryUsesImmutableMinuteAndConfirmsLostAcknowledgment() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        let movie = NuvioMeta(
            id: "tt-completion-retry",
            name: "Completion Retry",
            imdbId: "tt-completion-retry",
            tmdbId: 42,
            type: "movie",
            year: 2026
        )
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
            movie,
            completionID: "completion-retry-id",
            source: .trakt,
            completionAccounts: [TraktWatchProgressSource.trakt.rawValue: "account-a"]
        ))
        let event = try XCTUnwrap(
            WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id).first
        )

        let mock = TraktCompletionHistoryMock(
            expectedWatchedAt: TraktHistoryService.completionMinuteTimestamp(event.watchedAt),
            matchingMovieID: "tt-completion-retry"
        )
        let session = makeTraktSession(mock: mock)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }

        // A completion captured under A stays queued after the profile is
        // relinked to B; the drain must not issue any request under B.
        TraktAuthStore.saveUser(username: "Account B", slug: "account-b", store: profile.store)
        let mismatchedAccountFlush = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )
        XCTAssertFalse(mismatchedAccountFlush)
        XCTAssertTrue(mock.paths.isEmpty)
        XCTAssertEqual(WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id).count, 1)

        TraktAuthStore.saveUser(username: "Account A", slug: "account-a", store: profile.store)
        let firstAttempt = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )
        XCTAssertFalse(firstAttempt, "A matching item from an earlier minute must not acknowledge this completion")
        XCTAssertTrue(WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id).contains(event))

        let retryAttempt = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )
        XCTAssertTrue(retryAttempt, "The next attempt confirms the exact event after its POST response is lost")
        XCTAssertTrue(WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id).isEmpty)
        let expectedMinute = TraktHistoryService.completionMinuteTimestamp(event.watchedAt)
        XCTAssertEqual(mock.postedWatchedAt, [expectedMinute, expectedMinute])
        XCTAssertEqual(mock.paths.filter { $0.hasPrefix("POST /sync/history") }.count, 2)

        let historyURL = try XCTUnwrap(mock.historyQueryURL)
        let query = try XCTUnwrap(URLComponents(url: historyURL, resolvingAgainstBaseURL: false)?.queryItems)
        let start = try XCTUnwrap(query.first(where: { $0.name == "start_at" })?.value)
        let end = try XCTUnwrap(query.first(where: { $0.name == "end_at" })?.value)
        let formatter = ISO8601DateFormatter()
        let startDate = try XCTUnwrap(formatter.date(from: start))
        let endDate = try XCTUnwrap(formatter.date(from: end))
        XCTAssertEqual(endDate.timeIntervalSince(startDate), 59)
    }

    @MainActor
    func testTraktFinalizerDeletesOnlyItsConfirmedPlaybackAndPartialPauseDoesNotStop() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        let movie = NuvioMeta(
            id: "tt-pause-cleanup",
            name: "Pause Cleanup",
            imdbId: "tt-pause-cleanup",
            type: "movie"
        )
        let mock = TraktCompletionHistoryMock(
            expectedWatchedAt: "2026-10-11T12:34:00Z",
            matchingMovieID: "tt-pause-cleanup"
        )
        mock.pauseResponseID = 501
        mock.playbackRowID = 501
        let session = makeTraktSession(mock: mock)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }

        TraktHistoryService.noteSuccessfulPlaybackStart(
            accountID: "account-a",
            profileId: profile.id,
            playbackID: "finished-playback"
        )
        let matchingRowResult = await TraktHistoryService.finishTraktPlaybackForHistory(
            meta: movie,
            position: 900,
            duration: 1_200,
            season: nil,
            episode: nil,
            store: profile.store,
            profileId: profile.id,
            completionID: "finished-playback",
            expectedAccountID: "account-a",
            session: session
        )
        XCTAssertTrue(matchingRowResult)
        XCTAssertTrue(mock.paths.contains("POST /scrobble/pause"))
        XCTAssertTrue(mock.paths.contains("GET /sync/playback/movies"))
        XCTAssertTrue(mock.paths.contains("DELETE /sync/playback/501"))
        XCTAssertFalse(mock.paths.contains("POST /scrobble/stop"))

        mock.resetPlaybackPaths()
        mock.pauseResponseID = 601
        mock.playbackRowID = 602
        TraktHistoryService.noteSuccessfulPlaybackStart(
            accountID: "account-a",
            profileId: profile.id,
            playbackID: "newer-playback"
        )
        let staleFinalizer = await TraktHistoryService.finishTraktPlaybackForHistory(
            meta: movie,
            position: 900,
            duration: 1_200,
            season: nil,
            episode: nil,
            store: profile.store,
            profileId: profile.id,
            completionID: "stale-playback",
            expectedAccountID: "account-a",
            session: session
        )
        XCTAssertTrue(staleFinalizer)
        XCTAssertTrue(mock.paths.isEmpty, "A stale completion cannot pause the newer same-title session")

        mock.pauseResponseID = 601
        mock.playbackRowID = 602
        let wrongRowResult = await TraktHistoryService.finishTraktPlaybackForHistory(
            meta: movie,
            position: 900,
            duration: 1_200,
            season: nil,
            episode: nil,
            store: profile.store,
            profileId: profile.id,
            completionID: "newer-playback",
            expectedAccountID: "account-a",
            session: session
        )
        XCTAssertTrue(wrongRowResult)
        XCTAssertFalse(mock.paths.contains("DELETE /sync/playback/601"), "A different row ID is not owned by this pause response")

        mock.resetPlaybackPaths()
        let partialStartResult = await TraktProgressService.reportPlayback(
            meta: movie,
            position: 300,
            duration: 1_200,
            season: nil,
            episode: nil,
            action: .start,
            store: profile.store,
            sourceOverride: .trakt,
            expectedAccountID: "account-a",
            playbackID: "partial-playback",
            profileId: profile.id,
            session: session
        )
        XCTAssertTrue(partialStartResult)
        XCTAssertTrue(TraktHistoryService.ownsPlayback(
            accountID: "account-a",
            profileId: profile.id,
            playbackID: "partial-playback"
        ))
        mock.resetPlaybackPaths()
        let partialPauseResult = await TraktProgressService.reportPlayback(
            meta: movie,
            position: 300,
            duration: 1_200,
            season: nil,
            episode: nil,
            action: .pause,
            store: profile.store,
            sourceOverride: .trakt,
            expectedAccountID: "account-a",
            playbackID: "partial-playback",
            profileId: profile.id,
            session: session
        )
        XCTAssertTrue(partialPauseResult)
        XCTAssertTrue(mock.paths.contains("POST /scrobble/pause"))
        XCTAssertFalse(mock.paths.contains("POST /scrobble/stop"))
        XCTAssertFalse(mock.paths.contains(where: { $0.hasPrefix("DELETE /sync/playback/") }))
    }

    func testFallbackEpisodeHistoryCountsDistinctHistoryIDs() {
        let series = NuvioMeta(id: "tmdb:42", name: "Repeated Episode", imdbId: "tt2042", type: "series")
        let earlier = Date(timeIntervalSince1970: 1_800_000_000)
        let later = earlier.addingTimeInterval(120)
        func row(_ watchedAt: Date) -> WatchedStoreItem {
            WatchedStoreItem(meta: series, watchedAt: watchedAt, season: 2, episode: 3)
        }

        let aggregate = TraktHistoryService.aggregateFallbackEpisodeHistory([
            .init(historyID: 100, item: row(earlier)),
            .init(historyID: 100, item: row(earlier)),
            .init(historyID: 101, item: row(later))
        ])
        XCTAssertEqual(aggregate.count, 1)
        XCTAssertEqual(aggregate.first?.watchCountsBySource[TraktWatchProgressSource.trakt.rawValue], 2)
        XCTAssertEqual(aggregate.first?.watchedAt, later)
    }

    @MainActor
    func testFailedEpisodeDoesNotBlockLaterEpisodesAndRetriesAlone() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        let series = NuvioMeta(
            id: "tt0903747",
            name: "Queue Test Series",
            imdbId: "tt0903747",
            type: "series",
            year: 2026
        )
        let accounts = [TraktWatchProgressSource.trakt.rawValue: "account-a"]
        for episode in 1...5 {
            XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
                series,
                season: 1,
                episode: episode,
                completionID: "queue-episode-\(episode)",
                source: .trakt,
                completionAccounts: accounts
            ))
        }

        let mock = TraktEpisodeQueueDrainMock(matchingIMDbID: "tt0903747")
        let session = makeEpisodeQueueDrainSession(mock: mock)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }

        let firstFlush = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )

        XCTAssertFalse(firstFlush, "episode 1 remains queued until Trakt confirms its exact minute")
        XCTAssertEqual(mock.postedEpisodes, [1, 2, 3, 4, 5])
        XCTAssertEqual(mock.postCountsByEpisode, [1: 1, 2: 1, 3: 1, 4: 1, 5: 1])
        let pendingAfterFirstFlush = WatchedStore.pendingPlaybackCompletions(
            provider: .trakt,
            profileId: profile.id
        )
        XCTAssertEqual(pendingAfterFirstFlush.map(\.episode), [1])

        let retryFlush = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )

        XCTAssertTrue(retryFlush)
        XCTAssertTrue(WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id).isEmpty)
        XCTAssertEqual(mock.postedEpisodes, [1, 2, 3, 4, 5, 1])
        XCTAssertEqual(mock.postCountsByEpisode, [1: 2, 2: 1, 3: 1, 4: 1, 5: 1])
    }

    @MainActor
    func testSkippedSameEpisodeCompletionDoesNotOvertakeEarlierOne() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        let series = NuvioMeta(
            id: "tt0903747",
            name: "Queue Test Series",
            imdbId: "tt0903747",
            type: "series",
            year: 2026
        )
        let accounts = [TraktWatchProgressSource.trakt.rawValue: "account-a"]
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
            series,
            season: 1,
            episode: 1,
            completionID: "a-episode-one",
            source: .trakt,
            completionAccounts: accounts
        ))
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
            series,
            season: 1,
            episode: 1,
            completionID: "b-same-episode-replay",
            source: .trakt,
            completionAccounts: accounts
        ))
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
            series,
            season: 1,
            episode: 2,
            completionID: "c-episode-two",
            source: .trakt,
            completionAccounts: accounts
        ))

        let mock = TraktEpisodeQueueDrainMock(matchingIMDbID: "tt0903747")
        let session = makeEpisodeQueueDrainSession(mock: mock)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }

        let flushed = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )

        XCTAssertFalse(flushed)
        XCTAssertEqual(mock.postedEpisodes, [1, 2], "episode 1 must not be posted again ahead of its retry")
        XCTAssertEqual(mock.postCountsByEpisode, [1: 1, 2: 1])
        let pending = WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id)
        XCTAssertEqual(pending.filter { $0.episode == 1 }.count, 2)
        XCTAssertEqual(pending.map(\.episode), [1, 1])
    }

    /// A finished playback Trakt has no id for stopped the queue for good, ahead of every
    /// later one, and an add-on's prefix ("cotonet:tt…") hid the IMDb id of the next.
    @MainActor
    func testCompletionBehindOneTraktCannotIdentifyIsSentByItsPrefixedIMDbID() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        let accounts = [TraktWatchProgressSource.trakt.rawValue: "account-a"]
        let unknown = NuvioMeta(id: "kitsu:4242", name: "Unknown To Trakt", type: "movie", year: 2026)
        let prefixed = NuvioMeta(id: "cotonet:tt7654321", name: "Prefixed Movie", type: "movie", year: 2026)
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
            unknown, completionID: "unknown-completion", source: .trakt, completionAccounts: accounts
        ))
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
            prefixed, completionID: "prefixed-completion", source: .trakt, completionAccounts: accounts
        ))
        let prefixedEvent = try XCTUnwrap(
            WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id)
                .first { $0.meta.id == prefixed.id }
        )

        let mock = TraktQueueDrainMock(
            watchedAt: TraktHistoryService.completionMinuteTimestamp(prefixedEvent.watchedAt)
        )
        let session = makeQueueDrainSession(mock: mock)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }

        let flushed = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )

        XCTAssertTrue(flushed)
        XCTAssertTrue(WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id).isEmpty)
        XCTAssertEqual(mock.postedIMDbIDs, ["tt7654321"])
    }

    @MainActor
    func testPlaybackCompletionAcknowledgesOnAddedResponseEvenWhenHistoryGetIsEmpty() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        let series = NuvioMeta(
            id: "tt31938062",
            name: "Dexter: Resurrection",
            imdbId: "tt31938062",
            type: "series",
            year: 2025
        )
        let accounts = [TraktWatchProgressSource.trakt.rawValue: "account-a"]
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
            series,
            season: 2,
            episode: 7,
            completionID: "dexter-added-body",
            source: .trakt,
            completionAccounts: accounts
        ))

        var postCount = 0
        var getCount = 0
        TraktHistoryURLProtocolStub.handler = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET", path == "/users/me/history/episodes" {
                getCount += 1
                return TraktStubReply(
                    statusCode: 200,
                    headers: ["Content-Type": "application/json", "x-pagination-page-count": "0"],
                    data: Data("[]".utf8)
                )
            }
            if request.httpMethod == "POST", path == "/sync/history" {
                postCount += 1
                let body = #"{"added":{"movies":0,"episodes":1},"not_found":{"movies":[],"shows":[],"seasons":[],"episodes":[]}}"#
                return TraktStubReply(
                    statusCode: 201,
                    headers: ["Content-Type": "application/json"],
                    data: Data(body.utf8)
                )
            }
            throw URLError(.unsupportedURL)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TraktHistoryURLProtocolStub.self]
        let session = URLSession(configuration: config)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }

        var reloaded = false
        let observer = NotificationCenter.default.addObserver(
            forName: TraktSettingsStore.continueWatchingChangedNotification,
            object: nil,
            queue: nil
        ) { _ in reloaded = true }
        defer { NotificationCenter.default.removeObserver(observer) }

        let flushed = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )

        XCTAssertTrue(flushed)
        XCTAssertTrue(WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id).isEmpty)
        XCTAssertEqual(postCount, 1)
        XCTAssertEqual(getCount, 1, "Explicit added=1 body should skip follow-up GET so indexing lag cannot retain or duplicate")
        XCTAssertTrue(reloaded)
    }

    @MainActor
    func testPlaybackCompletionDropsOnNotFoundResponseWithoutRetryingOrReloading() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        let series = NuvioMeta(
            id: "tt31938062",
            name: "Dexter: Resurrection",
            imdbId: "tt31938062",
            type: "series",
            year: 2025
        )
        let accounts = [TraktWatchProgressSource.trakt.rawValue: "account-a"]
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
            series,
            season: 2,
            episode: 7,
            completionID: "dexter-not-found",
            source: .trakt,
            completionAccounts: accounts
        ))

        var postCount = 0
        TraktHistoryURLProtocolStub.handler = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET", path == "/users/me/history/episodes" {
                return TraktStubReply(
                    statusCode: 200,
                    headers: ["Content-Type": "application/json", "x-pagination-page-count": "0"],
                    data: Data("[]".utf8)
                )
            }
            if request.httpMethod == "POST", path == "/sync/history" {
                postCount += 1
                let body = #"{"added":{"movies":0,"episodes":0},"not_found":{"movies":[],"shows":[],"seasons":[],"episodes":[{"ids":{"imdb":"tt31938062"}}]}}"#
                return TraktStubReply(
                    statusCode: 201,
                    headers: ["Content-Type": "application/json"],
                    data: Data(body.utf8)
                )
            }
            throw URLError(.unsupportedURL)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TraktHistoryURLProtocolStub.self]
        let session = URLSession(configuration: config)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }

        var reloaded = false
        let observer = NotificationCenter.default.addObserver(
            forName: TraktSettingsStore.continueWatchingChangedNotification,
            object: nil,
            queue: nil
        ) { _ in reloaded = true }
        defer { NotificationCenter.default.removeObserver(observer) }

        let flushed = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )

        XCTAssertTrue(flushed)
        XCTAssertTrue(WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id).isEmpty)
        XCTAssertEqual(postCount, 1)
        XCTAssertFalse(reloaded, "not_found did not add anything to Trakt")
    }

    @MainActor
    func testPlaybackCompletionWithEmptyPostAndAbsentLookupBacksOffAfterFirstRetry() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        let series = NuvioMeta(
            id: "tt31938062",
            name: "Dexter: Resurrection",
            imdbId: "tt31938062",
            type: "series",
            year: 2025
        )
        let accounts = [TraktWatchProgressSource.trakt.rawValue: "account-a"]
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
            series,
            season: 2,
            episode: 7,
            completionID: "dexter-absent-backoff",
            source: .trakt,
            completionAccounts: accounts
        ))

        var postCount = 0
        TraktHistoryURLProtocolStub.handler = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET", path == "/users/me/history/episodes" {
                return TraktStubReply(
                    statusCode: 200,
                    headers: ["Content-Type": "application/json", "x-pagination-page-count": "0"],
                    data: Data("[]".utf8)
                )
            }
            if request.httpMethod == "POST", path == "/sync/history" {
                postCount += 1
                return TraktStubReply(statusCode: 201, headers: [:], data: Data())
            }
            throw URLError(.unsupportedURL)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TraktHistoryURLProtocolStub.self]
        let session = URLSession(configuration: config)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }

        let first = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )
        XCTAssertFalse(first)
        XCTAssertEqual(postCount, 1)

        // First retry stays immediate to preserve lost-response confirmation behavior.
        let second = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )
        XCTAssertFalse(second)
        XCTAssertEqual(postCount, 2)

        // Subsequent immediate flush is held by exponential backoff without re-POSTing.
        let third = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )
        XCTAssertFalse(third)
        XCTAssertEqual(postCount, 2)
    }

    @MainActor
    func testPlaybackCompletionWithItemErrorsIsNotDroppedOrAcknowledged() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        let series = NuvioMeta(
            id: "tt31938062",
            name: "Dexter: Resurrection",
            imdbId: "tt31938062",
            type: "series",
            year: 2025
        )
        let accounts = [TraktWatchProgressSource.trakt.rawValue: "account-a"]
        XCTAssertTrue(WatchedStore.recordPlaybackCompletion(
            series,
            season: 2,
            episode: 7,
            completionID: "dexter-item-error",
            source: .trakt,
            completionAccounts: accounts
        ))

        TraktHistoryURLProtocolStub.handler = { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET", path == "/users/me/history/episodes" {
                return TraktStubReply(
                    statusCode: 200,
                    headers: ["Content-Type": "application/json", "x-pagination-page-count": "0"],
                    data: Data("[]".utf8)
                )
            }
            if request.httpMethod == "POST", path == "/sync/history" {
                let body = #"{"added":{"movies":0,"episodes":1},"not_found":{"movies":[],"shows":[],"seasons":[],"episodes":[]},"item_errors":[{"code":"conflict","message":"temporary"}]}"#
                return TraktStubReply(
                    statusCode: 201,
                    headers: ["Content-Type": "application/json"],
                    data: Data(body.utf8)
                )
            }
            throw URLError(.unsupportedURL)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TraktHistoryURLProtocolStub.self]
        let session = URLSession(configuration: config)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }

        let flushed = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )

        XCTAssertFalse(flushed)
        XCTAssertEqual(WatchedStore.pendingPlaybackCompletions(provider: .trakt, profileId: profile.id).count, 1)
    }

    /// The same for marks made by hand, such as Mark as watched.
    @MainActor
    func testMarkBehindOneTraktCannotIdentifyIsSentByItsPrefixedIMDbID() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        let unknown = NuvioMeta(id: "kitsu:4243", name: "Unknown Show", type: "series")
        let prefixed = NuvioMeta(id: "ptgdrive:tt7654322", name: "Prefixed Show", type: "series")
        XCTAssertTrue(WatchedStore.markWatched(unknown, season: 1, episode: 1))
        XCTAssertTrue(WatchedStore.markWatched(prefixed, season: 1, episode: 2))

        let mock = TraktQueueDrainMock(watchedAt: "")
        let session = makeQueueDrainSession(mock: mock)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }

        let flushed = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )

        XCTAssertTrue(flushed)
        XCTAssertTrue(WatchedStore.pendingProviderMutations(provider: .trakt, profileId: profile.id).isEmpty)
        XCTAssertEqual(mock.postedIMDbIDs, ["tt7654322"])
    }

    /// Home reloads Trakt's Continue Watching once a drain has sent writes, as after a direct
    /// history write. Before, it caught up only on the next launch. A drain that sends nothing
    /// asks for no reload, so the sync a reload starts doesn't set off another one.
    @MainActor
    func testDrainThatSendsAWriteReloadsContinueWatchingAndAnEmptyOneDoesNot() async throws {
        let profile = activateTraktProfile(slug: "account-a")
        defer { restore(profile) }
        XCTAssertTrue(WatchedStore.markWatched(
            NuvioMeta(id: "tt7654323", name: "Plain Show", type: "series"),
            season: 1,
            episode: 3
        ))
        let mock = TraktQueueDrainMock(watchedAt: "")
        let session = makeQueueDrainSession(mock: mock)
        defer {
            TraktHistoryURLProtocolStub.handler = nil
            session.invalidateAndCancel()
        }
        // The mark posts its own notifications; let those go out before counting.
        try await Task.sleep(nanoseconds: 300_000_000)
        let reloads = RequestCounter()
        let observer = NotificationCenter.default.addObserver(
            forName: TraktSettingsStore.continueWatchingChangedNotification,
            object: nil,
            queue: nil
        ) { _ in reloads.increment() }
        defer { NotificationCenter.default.removeObserver(observer) }

        let sent = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )
        XCTAssertTrue(sent)
        XCTAssertEqual(mock.postedIMDbIDs, ["tt7654323"])
        XCTAssertGreaterThanOrEqual(reloads.value, 1)

        let afterSending = reloads.value
        let nothingLeft = await TraktHistoryService.flushPendingPlaybackCompletions(
            store: profile.store,
            profileId: profile.id,
            session: session
        )
        XCTAssertTrue(nothingLeft)
        XCTAssertEqual(reloads.value, afterSending, "a drain that sends nothing asks for no reload")
    }

    private func makeQueueDrainSession(mock: TraktQueueDrainMock) -> URLSession {
        TraktHistoryURLProtocolStub.handler = { try mock.handle($0) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TraktHistoryURLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    private func makeEpisodeQueueDrainSession(mock: TraktEpisodeQueueDrainMock) -> URLSession {
        TraktHistoryURLProtocolStub.handler = { try mock.handle($0) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TraktHistoryURLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    @MainActor
    private func activateTraktProfile(slug: String) -> TestProfile {
        let previousProfileID = ProfileSettings.activeProfileID
        let previousProfileIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let previousWatchedProfileID = WatchedStore.activeProfileId
        let id = "trakt-completion-\(UUID().uuidString)"
        erasePlaybackTestProfileSettings(id)
        ProfileSettings.setActiveProfile(id, isPrimary: false)
        WatchedStore.setActiveProfile(id)
        let store = ProfileSettings.current
        store.set("test-trakt-client", forKey: SettingsKey.traktClientID)
        TraktAuthStore.saveToken(
            TraktTokenResponse(
                accessToken: "test-access-token",
                tokenType: "bearer",
                expiresIn: 3_600,
                refreshToken: "test-refresh-token",
                createdAt: Int(Date().timeIntervalSince1970)
            ),
            clientID: "test-trakt-client",
            store: store,
            isNewLogin: true
        )
        TraktAuthStore.saveUser(username: slug, slug: slug, store: store)
        return TestProfile(
            id: id,
            store: store,
            previousProfileID: previousProfileID,
            previousProfileIsPrimary: previousProfileIsPrimary,
            previousWatchedProfileID: previousWatchedProfileID
        )
    }

    @MainActor
    private func restore(_ profile: TestProfile) {
        WatchedStore.eraseProfile(profile.id)
        WatchedStore.setActiveProfile(profile.previousWatchedProfileID)
        if let previous = profile.previousProfileID {
            ProfileSettings.setActiveProfile(previous, isPrimary: profile.previousProfileIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        erasePlaybackTestProfileSettings(profile.id)
    }

    private func makeTraktSession(mock: TraktCompletionHistoryMock) -> URLSession {
        TraktHistoryURLProtocolStub.handler = { try mock.handle($0) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TraktHistoryURLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    private struct TestProfile {
        let id: String
        let store: UserDefaults
        let previousProfileID: String?
        let previousProfileIsPrimary: Bool
        let previousWatchedProfileID: String?
    }
}

final class CatalogWatchedPolicyTests: XCTestCase {
    func testSeriesIsWatchedWhenEveryAiredRegularEpisodeIsWatched() {
        let videos = [
            episode(season: 0, episode: 1, released: "2000-01-01"),
            episode(season: 1, episode: 1, released: "2000-01-01"),
            episode(season: 1, episode: 2, released: "2000-01-02"),
            episode(season: 1, episode: 3, released: "2999-01-01"),
        ]

        XCTAssertTrue(
            CatalogWatchedPolicy.hasWatchedAllAiredEpisodes(
                videos: videos,
                watchedEpisodeKeys: ["1:1", "1:2"]
            )
        )
    }

    func testSeriesIsNotWatchedWhenAnAiredEpisodeIsMissing() {
        let videos = [
            episode(season: 1, episode: 1, released: "2000-01-01"),
            episode(season: 1, episode: 2, released: "2000-01-02"),
        ]

        XCTAssertFalse(
            CatalogWatchedPolicy.hasWatchedAllAiredEpisodes(
                videos: videos,
                watchedEpisodeKeys: ["1:1"]
            )
        )
    }

    private func episode(season: Int, episode: Int, released: String) -> NuvioVideo {
        NuvioVideo(
            id: "test:\(season):\(episode)",
            title: "Episode \(episode)",
            season: season,
            episode: episode,
            thumbnail: nil,
            overview: nil,
            released: released,
            rating: nil
        )
    }
}

final class WatchedEpisodeSummaryTests: XCTestCase {
    func testCountsOnlyAiredRegularEpisodes() {
        let videos = [
            episode(season: 0, episode: 1, released: "2000-01-01"),
            episode(season: 1, episode: 1, released: "2000-01-01"),
            episode(season: 1, episode: 2, released: "2000-01-02"),
            episode(season: 1, episode: 3, released: "2999-01-01"),
            episode(season: 2, episode: 1, released: "2000-02-01"),
        ]

        guard let summary = WatchedEpisodeSummary.make(
            videos: videos,
            watchedEpisodeKeys: ["1:1", "2:1"]
        ) else {
            XCTFail("Expected an aired episode summary")
            return
        }

        XCTAssertEqual(summary.watchedCount, 2)
        XCTAssertEqual(summary.totalCount, 3)
        XCTAssertEqual(summary.progress, 2.0 / 3.0, accuracy: 0.0001)
    }

    func testReturnsNilWhenThereAreNoAiredRegularEpisodes() {
        let videos = [
            episode(season: 0, episode: 1, released: "2000-01-01"),
            episode(season: 1, episode: 1, released: "2999-01-01"),
        ]

        XCTAssertNil(
            WatchedEpisodeSummary.make(
                videos: videos,
                watchedEpisodeKeys: ["1:1"]
            )
        )
    }

    private func episode(season: Int, episode: Int, released: String) -> NuvioVideo {
        NuvioVideo(
            id: "summary:\(season):\(episode)",
            title: "Episode \(episode)",
            season: season,
            episode: episode,
            thumbnail: nil,
            overview: nil,
            released: released,
            rating: nil
        )
    }
}

final class TraktWatchedHistoryPaginationTests: XCTestCase {
    func testShortNonEmptyPageWithoutHeaderStillContinues() {
        XCTAssertTrue(
            TraktWatchedHistoryPagination.shouldFetchNextPage(
                page: 1,
                itemCount: 7,
                pageCount: nil
            )
        )
    }

    func testEmptyPageStopsPagination() {
        XCTAssertFalse(
            TraktWatchedHistoryPagination.shouldFetchNextPage(
                page: 2,
                itemCount: 0,
                pageCount: nil
            )
        )
    }

    func testPageCountAndMaximumPageStopPagination() {
        XCTAssertFalse(
            TraktWatchedHistoryPagination.shouldFetchNextPage(
                page: 3,
                itemCount: 250,
                pageCount: 3
            )
        )
        XCTAssertFalse(
            TraktWatchedHistoryPagination.shouldFetchNextPage(
                page: TraktWatchedHistoryPagination.maxPages,
                itemCount: 250,
                pageCount: nil
            )
        )
    }

    func testReadsPaginationHeader() {
        XCTAssertEqual(
            TraktWatchedHistoryPagination.pageCount(
                from: ["x-pagination-page-count": "4, 4"]
            ),
            4
        )
    }
}

final class WholeSeriesWatchedTests: XCTestCase {
    private let profileId = "whole-series-watched-tests"

    override func setUp() {
        super.setUp()
        WatchedStore.setActiveProfile(profileId)
        WatchedStore.eraseProfile(profileId)
    }

    override func tearDown() {
        WatchedStore.eraseProfile(profileId)
        super.tearDown()
    }

    func testMarkingSeriesMarksOnlyAiredRegularEpisodes() {
        let meta = NuvioMeta(
            id: "tt-whole-series",
            name: "Whole Series",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt-whole-series",
            tmdbId: nil,
            type: "series",
            year: 2020,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            videos: [
                episode(season: 0, episode: 1, released: "2000-01-01"),
                episode(season: 1, episode: 1, released: "2000-01-01"),
                episode(season: 1, episode: 2, released: "2999-01-01"),
                episode(season: 2, episode: 1, released: "2000-01-01")
            ]
        )

        XCTAssertTrue(WatchedStore.markWatched(meta, season: 0, episode: 1))
        XCTAssertTrue(WatchedStore.markWatched(meta, season: 1, episode: 2))
        XCTAssertTrue(WatchedStore.toggle(meta: meta))

        let rows = WatchedStore.items().filter { WatchedStore.sameContent($0.meta, meta) }
        let keys = Set(rows.map { row in
            guard let season = row.season, let episode = row.episode else { return "title" }
            return "\(season):\(episode)"
        })
        XCTAssertEqual(keys, ["title", "0:1", "1:1", "1:2", "2:1"])

        XCTAssertFalse(WatchedStore.toggle(meta: meta))
        let remainingRows = WatchedStore.items().filter { WatchedStore.sameContent($0.meta, meta) }
        let remainingKeys = Set(remainingRows.map { row in
            guard let season = row.season, let episode = row.episode else { return "title" }
            return "\(season):\(episode)"
        })
        XCTAssertEqual(remainingKeys, ["0:1", "1:2"])
    }

    func testMarkingFinalSeasonCreatesPortraitSeriesMarker() {
        let meta = NuvioMeta(
            id: "tt-season-marker",
            name: "Season Marker Series",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt-season-marker",
            tmdbId: nil,
            type: "series",
            year: 2020,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            videos: [
                episode(season: 0, episode: 1, released: "2000-01-01"),
                episode(season: 1, episode: 1, released: "2000-01-01"),
                episode(season: 1, episode: 2, released: "2000-01-02"),
                episode(season: 1, episode: 3, released: "2999-01-01")
            ]
        )

        XCTAssertTrue(
            WatchedStore.setSeasonWatched(
                meta: meta,
                season: 1,
                episodes: [1, 2],
                isWatched: true
            )
        )
        XCTAssertTrue(WatchedStore.containsCatalogTitle(meta: meta))

        XCTAssertTrue(
            WatchedStore.setSeasonWatched(
                meta: meta,
                season: 1,
                episodes: [1],
                isWatched: false
            )
        )
        XCTAssertFalse(WatchedStore.containsCatalogTitle(meta: meta))
    }

    func testMarkWatchedUpToSingleSeason() {
        let meta = NuvioMeta(
            id: "tt-single-season-upto",
            name: "Single Season Show",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt-single-season-upto",
            tmdbId: nil,
            type: "series",
            year: 2020,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            language: nil,
            released: nil,
            status: nil,
            videos: (1...10).map { ep in
                episode(season: 1, episode: ep, released: "2020-01-01")
            },
            trailerYtIds: nil,
            externalRatings: nil,
            posterShape: nil
        )

        XCTAssertTrue(WatchedStore.markWatchedUpTo(meta: meta, season: 1, episode: 8))

        for ep in 1...8 {
            XCTAssertTrue(
                WatchedStore.containsEpisode(meta: meta, season: 1, episode: ep),
                "Episode \(ep) should be marked as watched"
            )
        }
        for ep in 9...10 {
            XCTAssertFalse(
                WatchedStore.containsEpisode(meta: meta, season: 1, episode: ep),
                "Episode \(ep) should not be marked as watched"
            )
        }
        XCTAssertFalse(WatchedStore.containsCatalogTitle(meta: meta))
    }

    func testMarkWatchedUpToMultipleSeasons() {
        let meta = NuvioMeta(
            id: "tt-multi-season-upto",
            name: "Multi Season Show",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt-multi-season-upto",
            tmdbId: nil,
            type: "series",
            year: 2020,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            language: nil,
            released: nil,
            status: nil,
            videos: [
                (1...5).map { episode(season: 1, episode: $0, released: "2020-01-01") },
                (1...5).map { episode(season: 2, episode: $0, released: "2021-01-01") },
                (1...5).map { episode(season: 3, episode: $0, released: "2022-01-01") }
            ].flatMap { $0 },
            trailerYtIds: nil,
            externalRatings: nil,
            posterShape: nil
        )

        XCTAssertTrue(WatchedStore.markWatchedUpTo(meta: meta, season: 2, episode: 3))

        // Season 1: all 5 episodes should be watched
        for ep in 1...5 {
            XCTAssertTrue(
                WatchedStore.containsEpisode(meta: meta, season: 1, episode: ep),
                "S1E\(ep) should be marked as watched"
            )
        }
        // Season 2: 1...3 watched, 4...5 unwatched
        for ep in 1...3 {
            XCTAssertTrue(
                WatchedStore.containsEpisode(meta: meta, season: 2, episode: ep),
                "S2E\(ep) should be marked as watched"
            )
        }
        for ep in 4...5 {
            XCTAssertFalse(
                WatchedStore.containsEpisode(meta: meta, season: 2, episode: ep),
                "S2E\(ep) should not be marked as watched"
            )
        }
        // Season 3: all unwatched
        for ep in 1...5 {
            XCTAssertFalse(
                WatchedStore.containsEpisode(meta: meta, season: 3, episode: ep),
                "S3E\(ep) should not be marked as watched"
            )
        }
    }

    func testMarkWatchedUpToFinaleMarksWholeSeries() {
        let meta = NuvioMeta(
            id: "tt-finale-upto",
            name: "Finale Show",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt-finale-upto",
            tmdbId: nil,
            type: "series",
            year: 2020,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            language: nil,
            released: nil,
            status: nil,
            videos: [
                episode(season: 1, episode: 1, released: "2020-01-01"),
                episode(season: 1, episode: 2, released: "2020-01-02"),
                episode(season: 2, episode: 1, released: "2021-01-01"),
                episode(season: 2, episode: 2, released: "2021-01-02")
            ],
            trailerYtIds: nil,
            externalRatings: nil,
            posterShape: nil
        )

        XCTAssertTrue(WatchedStore.markWatchedUpTo(meta: meta, season: 2, episode: 2))
        XCTAssertTrue(WatchedStore.containsCatalogTitle(meta: meta))
    }

    private func episode(season: Int, episode: Int, released: String) -> NuvioVideo {
        NuvioVideo(
            id: "test:\(season):\(episode)",
            title: "Episode \(episode)",
            season: season,
            episode: episode,
            thumbnail: nil,
            overview: nil,
            released: released,
            rating: nil
        )
    }
}

final class WatchedIdentityPolicyTests: XCTestCase {
    /// A mark belongs to the backend that was selected when it was made, and
    /// only that backend confirms it on a pull. Switching the selected source
    /// used to keep showing it, because every read saw the shared local union —
    /// a title watched only in Nuvio Sync kept its checkmark under Simkl, which
    /// neither account agreed with.
    func testAMarkIsOnlyVisibleUnderTheSourceThatHasIt() {
        let movie = makeMeta(id: "tt15047880", imdbId: "tt15047880", tmdbId: nil)
        let nuvioOnly = WatchedStoreItem(
            meta: movie,
            watchedAt: Date(),
            sources: [TraktWatchProgressSource.nuvioSync.rawValue]
        )

        XCTAssertTrue(nuvioOnly.isVisible(under: .nuvioSync))
        XCTAssertFalse(nuvioOnly.isVisible(under: .simkl))
        XCTAssertFalse(nuvioOnly.isVisible(under: .trakt))
    }

    /// The same title can genuinely be watched in two places, so attribution is
    /// a set — and collapsing duplicates has to union it rather than let the
    /// newer row's attribution erase the older one's.
    func testAttributionAccumulatesAcrossBackends() {
        let movie = makeMeta(id: "tt0816692", imdbId: "tt0816692", tmdbId: nil)
        let older = WatchedStoreItem(
            meta: movie,
            watchedAt: Date(timeIntervalSince1970: 1_700_000_000),
            sources: [TraktWatchProgressSource.nuvioSync.rawValue]
        )
        let newer = WatchedStoreItem(
            meta: movie,
            watchedAt: Date(timeIntervalSince1970: 1_800_000_000),
            sources: [TraktWatchProgressSource.simkl.rawValue]
        )

        let merged = WatchedStore.mergedByIdentity([older, newer])

        XCTAssertEqual(merged.count, 1)
        let row = try? XCTUnwrap(merged.first)
        XCTAssertEqual(row?.watchedAt, newer.watchedAt, "newest row still wins on timing")
        XCTAssertTrue(row?.isVisible(under: .nuvioSync) ?? false)
        XCTAssertTrue(row?.isVisible(under: .simkl) ?? false)
    }

    /// Rows written before attribution existed carry an empty set. They stay
    /// visible everywhere until the migration backfills them, so an upgrade
    /// never blanks a user's checkmarks.
    func testUnattributedLegacyRowsStayVisibleUnderEverySource() {
        let legacy = WatchedStoreItem(
            meta: makeMeta(id: "tt0110912", imdbId: "tt0110912", tmdbId: nil),
            watchedAt: Date()
        )

        XCTAssertTrue(legacy.sources.isEmpty)
        for source in [TraktWatchProgressSource.nuvioSync, .simkl, .trakt] {
            XCTAssertTrue(legacy.isVisible(under: source))
        }
    }

    func testMatchesCatalogAndTraktItemsAcrossIMDbAndTMDBAliases() {
        let catalog = makeMeta(id: "tmdb:94997", imdbId: "tt11198330", tmdbId: 94997)
        let trakt = makeMeta(id: "tt11198330", imdbId: "tt11198330", tmdbId: 94997)

        XCTAssertTrue(WatchedStore.sameContent(catalog, trakt))
    }

    func testCatalogSeriesTitleFallbackMatchesProviderLocalAndCanonicalIDs() {
        let catalog = makeMeta(
            id: "provider:reacher", imdbId: nil, tmdbId: nil, name: "Reacher", year: 2022
        )
        let history = makeMeta(
            id: "tt9288030", imdbId: "tt9288030", tmdbId: 108978, name: "Reacher", year: 2022
        )

        XCTAssertTrue(WatchedStore.sameCatalogSeriesTitle(catalog, history))
    }

    func testCatalogSeriesTitleFallbackRejectsDifferentReleaseYears() {
        let original = makeMeta(
            id: "provider:show", imdbId: nil, tmdbId: nil, name: "The Show", year: 1999
        )
        let remake = makeMeta(
            id: "tt-remake", imdbId: "tt-remake", tmdbId: nil, name: "The Show", year: 2024
        )

        XCTAssertFalse(WatchedStore.sameCatalogSeriesTitle(original, remake))
    }

    func testDoesNotMatchDifferentTitlesThatShareAType() {
        let first = makeMeta(id: "tmdb:1", imdbId: nil, tmdbId: 1)
        let second = makeMeta(id: "tmdb:2", imdbId: nil, tmdbId: 2)

        XCTAssertFalse(WatchedStore.sameContent(first, second))
    }

    func testTraktSnapshotDoesNotDeleteWholeSeriesMarker() {
        let series = makeMeta(id: "tt11198330", imdbId: "tt11198330", tmdbId: 94997)
        let wholeSeries = WatchedStoreItem(meta: series, watchedAt: Date())
        let episode = WatchedStoreItem(meta: series, watchedAt: Date(), season: 3, episode: 4)
        let movie = WatchedStoreItem(
            meta: makeMeta(id: "tt0133093", imdbId: "tt0133093", tmdbId: 603, type: "movie"),
            watchedAt: Date()
        )

        XCTAssertFalse(WatchedStore.isRepresentedByTraktSnapshot(wholeSeries))
        XCTAssertTrue(WatchedStore.isRepresentedByTraktSnapshot(episode))
        XCTAssertTrue(WatchedStore.isRepresentedByTraktSnapshot(movie))
    }

    func testLargeHistoryMergeCompletesWithinWatchdogBudget() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        var items = (0..<10_000).map { index in
            WatchedStoreItem(
                meta: makeMeta(id: "tmdb:\(index)", imdbId: nil, tmdbId: index, type: "movie"),
                watchedAt: baseDate.addingTimeInterval(Double(index))
            )
        }
        let replacementDate = baseDate.addingTimeInterval(20_000)
        items.append(
            WatchedStoreItem(
                meta: makeMeta(id: "tt0133093", imdbId: "tt0133093", tmdbId: 603, type: "movie"),
                watchedAt: replacementDate
            )
        )

        let startedAt = Date()
        let merged = WatchedStore.mergedByIdentity(items)
        let elapsed = Date().timeIntervalSince(startedAt)

        XCTAssertEqual(merged.count, 10_000)
        XCTAssertEqual(merged.first?.watchedAt, replacementDate)
        XCTAssertLessThan(elapsed, 5, "History merge must stay below tvOS's 10-second watchdog window")
    }

    private func makeMeta(
        id: String,
        imdbId: String?,
        tmdbId: Int?,
        type: String = "series",
        name: String = "Test",
        year: Int? = nil
    ) -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: name,
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: imdbId,
            tmdbId: tmdbId,
            type: type,
            year: year,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )
    }
}

final class WatchedSourceReconciliationTests: XCTestCase {
    private let profileId = "watched-source-reconciliation-tests"

    override func setUp() {
        super.setUp()
        WatchedStore.setActiveProfile(profileId)
        WatchedStore.eraseProfile(profileId)
    }

    override func tearDown() {
        WatchedStore.eraseProfile(profileId)
        super.tearDown()
    }

    func testTraktAbsencePreservesTheSameEpisodeOwnedByNuvioSync() {
        let item = watchedEpisode(sources: [.nuvioSync, .trakt])
        XCTAssertTrue(WatchedStore.mergeRemote([item], confirmsTombstoneDeletions: false))

        XCTAssertTrue(
            WatchedStore.reconcileTraktSnapshot([], syncStartedAt: Date().addingTimeInterval(1))
        )

        XCTAssertEqual(
            WatchedStore.items().first?.sources,
            Set([TraktWatchProgressSource.nuvioSync.rawValue])
        )
    }

    func testTraktAbsenceRemovesAnEpisodeOwnedOnlyByTrakt() {
        let item = watchedEpisode(sources: [.trakt])
        XCTAssertTrue(WatchedStore.mergeRemote([item], confirmsTombstoneDeletions: false))

        XCTAssertTrue(
            WatchedStore.reconcileTraktSnapshot([], syncStartedAt: Date().addingTimeInterval(1))
        )

        XCTAssertTrue(WatchedStore.items().isEmpty)
        XCTAssertTrue(WatchedStore.tombstones().isEmpty)
    }

    func testSimklAbsencePreservesTheSameEpisodeOwnedByNuvioSync() {
        let merged = watchedEpisode(sources: [.nuvioSync, .simkl])
        let previousSimkl = watchedEpisode(sources: [.simkl])
        XCTAssertTrue(WatchedStore.mergeRemote([merged], confirmsTombstoneDeletions: false))

        XCTAssertTrue(
            WatchedStore.reconcileSimklSnapshot(
                [],
                previousRemoteItems: [previousSimkl],
                syncStartedAt: Date().addingTimeInterval(1)
            )
        )

        XCTAssertEqual(
            WatchedStore.items().first?.sources,
            Set([TraktWatchProgressSource.nuvioSync.rawValue])
        )
    }

    func testNuvioAbsenceRemovesAnEpisodeOwnedOnlyByNuvioSync() {
        let item = watchedEpisode(sources: [.nuvioSync])
        XCTAssertTrue(WatchedStore.mergeRemote([item], confirmsTombstoneDeletions: false))

        XCTAssertTrue(
            WatchedStore.reconcileNuvioSnapshot([], syncStartedAt: Date().addingTimeInterval(1))
        )

        XCTAssertTrue(WatchedStore.items().isEmpty)
        XCTAssertTrue(WatchedStore.tombstones().isEmpty)
    }

    func testNuvioAbsencePreservesTheSameEpisodeOwnedByTrakt() {
        let item = watchedEpisode(sources: [.nuvioSync, .trakt])
        XCTAssertTrue(WatchedStore.mergeRemote([item], confirmsTombstoneDeletions: false))

        XCTAssertTrue(
            WatchedStore.reconcileNuvioSnapshot([], syncStartedAt: Date().addingTimeInterval(1))
        )

        XCTAssertEqual(
            WatchedStore.items().first?.sources,
            Set([TraktWatchProgressSource.trakt.rawValue])
        )
    }

    func testNuvioReconcilePreservesLocalMarksCreatedAfterSyncStarted() {
        let item = watchedEpisode(sources: [.nuvioSync])
        XCTAssertTrue(WatchedStore.mergeRemote([item], confirmsTombstoneDeletions: false))

        // sync started in the past, item marked more recently
        XCTAssertTrue(
            WatchedStore.reconcileNuvioSnapshot([], syncStartedAt: item.watchedAt.addingTimeInterval(-10))
        )

        XCTAssertFalse(WatchedStore.items().isEmpty)
    }

    private func watchedEpisode(
        sources: Set<TraktWatchProgressSource>
    ) -> WatchedStoreItem {
        WatchedStoreItem(
            meta: NuvioMeta(
                id: "tt9288030",
                name: "Reacher",
                description: nil,
                posterUrl: nil,
                backgroundUrl: nil,
                logoUrl: nil,
                imdbId: "tt9288030",
                tmdbId: 108978,
                type: "series",
                year: 2022,
                genres: nil,
                rating: nil,
                releaseInfo: "2022",
                runtime: nil,
                cast: nil,
                director: nil,
                writer: nil,
                certification: nil,
                country: nil,
                released: nil
            ),
            watchedAt: Date(timeIntervalSince1970: 1_700_000_000),
            season: 1,
            episode: 1,
            sources: Set(sources.map(\.rawValue))
        )
    }
}

final class EpisodeResumeIsolationTests: XCTestCase {
    private let profileId = "episode-resume-isolation-tests"

    override func setUp() {
        super.setUp()
        ContinueWatchingStore.setActiveProfile(profileId)
        WatchedStore.setActiveProfile(profileId)
        WatchProgressLedger.setActiveProfile(profileId)
        // Scoped: these suites run inside the app's own container, so a
        // directory-wide erase would take a real install's history with it.
        ContinueWatchingStore.eraseProfile(profileId)
        WatchedStore.eraseProfile(profileId)
        WatchProgressLedger.eraseProfile(profileId)
    }

    override func tearDown() {
        ContinueWatchingStore.eraseProfile(profileId)
        WatchedStore.eraseProfile(profileId)
        WatchProgressLedger.eraseProfile(profileId)
        super.tearDown()
    }

    @MainActor
    func testManuallyWatchedEpisodeSeedsASeasonRolloverAlert() {
        let meta = makeSeries()
        XCTAssertTrue(WatchedStore.markWatched(meta, season: 1, episode: 2))

        let seed = ContinueWatchingBuilder.watchedHistorySeeds().first
        XCTAssertEqual(seed?.season, 1)
        XCTAssertEqual(seed?.episode, 2)

        let day = Calendar.current.dateComponents(
            in: TimeZone.current,
            from: Date()
        )
        let today = String(
            format: "%04d-%02d-%02d",
            day.year ?? 2026,
            day.month ?? 1,
            day.day ?? 1
        )
        let returning = NuvioMeta(
            id: meta.id,
            name: meta.name,
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: meta.imdbId,
            tmdbId: meta.tmdbId,
            type: "series",
            year: meta.year,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            videos: [
                NuvioVideo(
                    id: "tt-test:2:1",
                    title: "Return",
                    season: 2,
                    episode: 1,
                    thumbnail: nil,
                    overview: nil,
                    released: today,
                    rating: nil
                )
            ]
        )
        let item = ContinueWatchingItem(
            meta: returning,
            streamUrl: "",
            position: 1,
            duration: 1_800,
            lastWatchedAt: seed?.lastWatchedAt ?? Date(),
            season: 2,
            episode: 1,
            released: today,
            isUpNext: true,
            upNextSeedSeason: seed?.season
        )
        XCTAssertEqual(item.upNextBadgeText, "AIRS TODAY")
    }

    func testEachEpisodeKeepsItsOwnResumePoint() {
        let meta = makeSeries()
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e01.mkv",
            position: 360,
            duration: 3_000,
            season: 1,
            episode: 1,
            episodeId: "tt-test:1:1"
        )
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e02.mkv",
            position: 480,
            duration: 3_000,
            season: 1,
            episode: 2,
            episodeId: "tt-test:1:2"
        )

        XCTAssertEqual(
            ContinueWatchingStore.resumePosition(
                for: meta, season: 1, episode: 1, episodeId: "tt-test:1:1"
            ),
            360
        )
        XCTAssertEqual(
            ContinueWatchingStore.resumePosition(
                for: meta, season: 1, episode: 2, episodeId: "tt-test:1:2"
            ),
            480
        )
        XCTAssertNil(
            ContinueWatchingStore.resumePosition(
                for: meta, season: 1, episode: 3, episodeId: "tt-test:1:3"
            )
        )
    }

    func testWatchedEpisodeDoesNotResumeOlderProgress() {
        let meta = makeSeries()
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e01.mkv",
            position: 360,
            duration: 3_000,
            season: 1,
            episode: 1,
            episodeId: "tt-test:1:1"
        )
        XCTAssertTrue(WatchedStore.markWatched(meta, season: 1, episode: 1))

        XCTAssertNil(
            ContinueWatchingStore.resumePosition(
                for: meta, season: 1, episode: 1, episodeId: "tt-test:1:1"
            )
        )
    }

    /// Marking an episode watched by hand has to settle the raw ledger as well
    /// as the rendered row: Continue Watching is rebuilt from the ledger, so a
    /// row left in progress there puts the episode's progress bar straight back
    /// on the next Home load or sync pull.
    func testWatchedEpisodeClearsTheLedgerRowBehindTheProgressBar() throws {
        let meta = makeSeries()
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e01.mkv",
            position: 360,
            duration: 3_000,
            season: 1,
            episode: 1,
            episodeId: "tt-test:1:1"
        )
        XCTAssertEqual(
            WatchProgressLedger.continueWatchingCandidates().first?.progressKey,
            "tt-test_s1e1"
        )

        XCTAssertTrue(WatchedStore.markWatched(meta, season: 1, episode: 1))

        XCTAssertTrue(WatchProgressLedger.continueWatchingCandidates().isEmpty)
        let record = try XCTUnwrap(
            WatchProgressLedger.record(contentId: meta.id, season: 1, episode: 1)
        )
        XCTAssertTrue(WatchProgressLedger.isComplete(record))
        // Completed rather than deleted, so it still seeds the next episode's
        // Next Up card exactly as watching it through would have.
        XCTAssertEqual(WatchProgressLedger.upNextSeeds().first?.progressKey, "tt-test_s1e1")
    }

    /// A mark on one episode must not retire another episode's progress.
    func testWatchedEpisodeLeavesOtherEpisodesInProgress() {
        let meta = makeSeries()
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e02.mkv",
            position: 480,
            duration: 3_000,
            season: 1,
            episode: 2,
            episodeId: "tt-test:1:2"
        )

        XCTAssertTrue(WatchedStore.markWatched(meta, season: 1, episode: 1))

        XCTAssertEqual(
            ContinueWatchingStore.resumePosition(
                for: meta, season: 1, episode: 2, episodeId: "tt-test:1:2"
            ),
            480
        )
        XCTAssertEqual(
            WatchProgressLedger.continueWatchingCandidates().first?.progressKey,
            "tt-test_s1e2"
        )
    }

    func testOlderRemoteProgressCannotOverwriteNewerEpisodeResume() {
        let meta = makeSeries()
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e01.mkv",
            position: 360,
            duration: 3_000,
            season: 1,
            episode: 1,
            episodeId: "tt-test:1:1"
        )
        let staleRemote = WatchProgressRecord(
            progressKey: "tt-test_s1e1",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:1",
            season: 1,
            episode: 1,
            position: 120,
            duration: 3_000,
            lastWatchedAt: Date(timeIntervalSinceNow: -3_600)
        )

        XCTAssertTrue(WatchProgressLedger.mergeRemote([staleRemote]))
        XCTAssertEqual(WatchProgressLedger.record(forKey: "tt-test_s1e1")?.position, 360)
        XCTAssertEqual(
            ContinueWatchingStore.resumePosition(
                for: meta, season: 1, episode: 1, episodeId: "tt-test:1:1"
            ),
            360
        )
    }

    /// A finished episode must stay in the ledger: it is the seed that produces
    /// the next episode's Next Up card here and on every other device.
    func testFinishedEpisodeStaysInLedgerAfterLeavingContinueWatching() {
        let meta = makeSeries()
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e01.mkv",
            position: 2_990,
            duration: 3_000,
            season: 1,
            episode: 1,
            episodeId: "tt-test:1:1"
        )

        XCTAssertTrue(ContinueWatchingStore.items().isEmpty, "a finished episode should not render")
        let record = WatchProgressLedger.record(forKey: "tt-test_s1e1")
        XCTAssertNotNil(record, "a finished episode must remain a Next Up seed")
        XCTAssertEqual(WatchProgressLedger.upNextSeeds().first?.progressKey, "tt-test_s1e1")
    }

    func testUpNextCanFollowFurthestEpisodeOrMostRecentRewatch() {
        let now = Date()
        let furthest = WatchProgressRecord(
            progressKey: "tt-test_s3e5",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:3:5",
            season: 3,
            episode: 5,
            position: 3_000,
            duration: 3_000,
            lastWatchedAt: now.addingTimeInterval(-86_400)
        )
        let recentRewatch = WatchProgressRecord(
            progressKey: "tt-test_s1e2",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:2",
            season: 1,
            episode: 2,
            position: 3_000,
            duration: 3_000,
            lastWatchedAt: now
        )

        XCTAssertTrue(WatchProgressLedger.mergeRemote([furthest, recentRewatch]))
        XCTAssertEqual(
            WatchProgressLedger.upNextSeeds(preferFurthestEpisode: true).first?.progressKey,
            furthest.progressKey
        )
        XCTAssertEqual(
            WatchProgressLedger.upNextSeeds(preferFurthestEpisode: false).first?.progressKey,
            recentRewatch.progressKey
        )
    }

    /// Rows the phone stores without a runtime used to be discarded here, which
    /// is what made recently watched titles disappear from this device.
    func testRemoteRowWithoutDurationSurvivesAndRendersAsResumable() {
        let remote = WatchProgressRecord(
            progressKey: "tt-no-duration",
            contentId: "tt-no-duration",
            contentType: "movie",
            videoId: "tt-no-duration",
            season: nil,
            episode: nil,
            position: 600,
            duration: 0,
            lastWatchedAt: Date()
        )

        XCTAssertTrue(WatchProgressLedger.mergeRemote([remote]))
        XCTAssertEqual(WatchProgressLedger.records().count, 1)
        XCTAssertFalse(WatchProgressLedger.isComplete(remote))
        XCTAssertEqual(
            WatchProgressLedger.continueWatchingCandidates().first?.progressKey,
            "tt-no-duration"
        )
    }

    /// Completing during the credits must retire the episode, not leave it as
    /// resume progress. The ending marker fires below the 90% the ledger treats
    /// as finished, so recording the literal position left the row showing
    /// "8m left" forever and never produced a Next Up seed.
    func testCompletingDuringCreditsSeedsTheNextEpisode() {
        let meta = makeSeries()
        // Where a user typically is when the ending marker fires: past the story,
        // still short of the completion threshold.
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e02.mkv",
            position: 2_600,
            duration: 3_000,
            season: 1,
            episode: 2,
            episodeId: "tt-test:1:2"
        )
        XCTAssertTrue(
            WatchProgressLedger.upNextSeeds().isEmpty,
            "87% is not finished on its own"
        )

        ContinueWatchingStore.markPlaybackCompleted(
            meta: meta,
            duration: 3_000,
            season: 1,
            episode: 2
        )

        XCTAssertEqual(WatchProgressLedger.upNextSeeds().first?.progressKey, "tt-test_s1e2")
        XCTAssertFalse(
            WatchProgressLedger.continueWatchingCandidates()
                .contains { $0.progressKey == "tt-test_s1e2" },
            "a finished episode must not also be offered as resume progress"
        )
    }

    func testWatchedEpisodeWithPartialProgressSeedsNextUpAndLeavesCandidates() {
        let meta = makeSeries()
        // Save an in-progress playback position (e.g. 70%)
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e05.mkv",
            position: 1_400,
            duration: 2_000,
            season: 1,
            episode: 5,
            episodeId: "tt-test:1:5"
        )
        // Episode is marked watched in WatchedStore
        WatchedStore.markWatched(meta, season: 1, episode: 5)

        // Must NOT appear as an in-progress resume candidate
        XCTAssertFalse(
            WatchProgressLedger.continueWatchingCandidates()
                .contains { $0.progressKey == "tt-test_s1e5" },
            "an episode in WatchedStore must not be treated as an in-progress resume candidate"
        )
        // Must appear in upNextSeeds so Episode 6 can be surfaced
        XCTAssertTrue(
            WatchProgressLedger.upNextSeeds()
                .contains { $0.progressKey == "tt-test_s1e5" },
            "an episode in WatchedStore must be included in upNextSeeds to advance Next Up"
        )
    }

    /// A metadata rebuild can overlap the final playback save. Its old input
    /// must not be allowed to replace the newer display-only Next Up card.
    @MainActor
    func testRebuildRejectsLedgerSnapshotChangedByEpisodeCompletion() {
        let meta = makeSeries()
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e02.mkv",
            position: 2_400,
            duration: 3_000,
            season: 1,
            episode: 2,
            episodeId: "tt-test:1:2"
        )
        let rebuildProfileId = WatchProgressLedger.activeProfileId
        let rebuildSnapshot = WatchProgressLedger.records()
        XCTAssertTrue(
            ContinueWatchingBuilder.rebuildInputIsCurrent(
                rebuildSnapshot,
                profileId: rebuildProfileId
            )
        )

        ContinueWatchingStore.markPlaybackCompleted(
            meta: meta,
            duration: 3_000,
            season: 1,
            episode: 2
        )
        ContinueWatchingStore.saveUpNext(
            meta: meta,
            duration: 3_000,
            season: 1,
            episode: 3,
            seedSeason: 1
        )

        XCTAssertFalse(
            ContinueWatchingBuilder.rebuildInputIsCurrent(
                rebuildSnapshot,
                profileId: rebuildProfileId
            )
        )
        XCTAssertTrue(ContinueWatchingStore.item(for: meta.id)?.isUpNextEntry == true)
    }

    /// An account switch can leave identical raw ledgers while changing which
    /// watched-history seeds the row represents. A stale rebuild must not commit.
    @MainActor
    func testRebuildRejectsProfileSwitchWithIdenticalLedger() {
        let rebuildProfileId = WatchProgressLedger.activeProfileId
        let rebuildSnapshot = WatchProgressLedger.records()
        XCTAssertTrue(rebuildSnapshot.isEmpty)

        let otherProfileId = "\(profileId)-other"
        WatchProgressLedger.eraseProfile(otherProfileId)
        defer {
            WatchProgressLedger.setActiveProfile(rebuildProfileId)
            WatchProgressLedger.eraseProfile(otherProfileId)
        }

        WatchProgressLedger.setActiveProfile(otherProfileId)
        XCTAssertEqual(WatchProgressLedger.records(), rebuildSnapshot)
        XCTAssertFalse(
            ContinueWatchingBuilder.rebuildInputIsCurrent(
                rebuildSnapshot,
                profileId: rebuildProfileId
            )
        )
    }

    /// A just-finished episode must outrank months-old progress when the metadata
    /// budget is handed out, or the newest entries never get looked up and the
    /// row silently omits them.
    func testUpNextSeedsAreNotStarvedByOlderInProgressRows() {
        let now = Date()
        var records: [WatchProgressRecord] = (0..<70).map { index in
            WatchProgressRecord(
                progressKey: "tt-old-\(index)_s1e1",
                contentId: "tt-old-\(index)",
                contentType: "series",
                videoId: "tt-old-\(index):1:1",
                season: 1,
                episode: 1,
                position: 300,
                duration: 3_000,
                lastWatchedAt: now.addingTimeInterval(-86_400 * Double(index + 2))
            )
        }
        // Finished minutes ago, so it must be resolved before any of the above.
        records.append(
            WatchProgressRecord(
                progressKey: "tt-fresh_s1e1",
                contentId: "tt-fresh",
                contentType: "series",
                videoId: "tt-fresh:1:1",
                season: 1,
                episode: 1,
                position: 3_000,
                duration: 3_000,
                lastWatchedAt: now
            )
        )
        XCTAssertTrue(WatchProgressLedger.mergeRemote(records))

        let candidates = WatchProgressLedger.continueWatchingCandidates()
        let seeds = WatchProgressLedger.upNextSeeds()
        XCTAssertEqual(seeds.first?.contentId, "tt-fresh")

        // The builder's ordering: newest first across both kinds.
        let resolutionOrder = (candidates + seeds)
            .sorted { $0.lastWatchedAt > $1.lastWatchedAt }
        let budgeted = resolutionOrder.prefix(64).map(\.contentId)
        XCTAssertTrue(
            budgeted.contains("tt-fresh"),
            "the freshest record must be inside the metadata budget"
        )
        XCTAssertEqual(budgeted.first, "tt-fresh")
    }

    /// The row pages through the whole account newest-first, so the first page a
    /// cold start shows is always the most recent activity — not whatever the
    /// ledger happened to list first.
    @MainActor
    func testRowPlanIsNewestFirstAndPagesTheWholeAccount() {
        let now = Date()
        let candidates: [WatchProgressRecord] = (0..<30).map { index in
            makeRecord(
                id: "tt-progress-\(index)",
                position: 300,
                lastWatchedAt: now.addingTimeInterval(-3_600 * Double(index + 1))
            )
        }
        let seeds: [WatchProgressRecord] = (0..<10).map { index in
            makeRecord(
                id: "tt-seed-\(index)",
                position: 3_000,
                lastWatchedAt: now.addingTimeInterval(-60 * Double(index + 1))
            )
        }

        let plan = ContinueWatchingBuilder.planEntries(candidates: candidates, seeds: seeds)

        XCTAssertEqual(plan.count, 40, "every title must be reachable by paging")
        // Seeds here are minutes old, progress is hours old, so seeds lead.
        XCTAssertEqual(plan.first?.record.contentId, "tt-seed-0")
        XCTAssertTrue(plan.prefix(10).allSatisfy(\.isSeed))
        let timestamps = plan.map(\.record.lastWatchedAt)
        XCTAssertEqual(timestamps, timestamps.sorted(by: >), "plan must be newest-first")
    }

    /// A title that is both in progress and has a finished episode must appear
    /// once, as resume progress — never as a duplicate Next Up card.
    @MainActor
    func testProgressOutranksASeedForTheSameTitle() {
        let now = Date()
        let candidate = makeRecord(id: "tt-same", position: 300, lastWatchedAt: now)
        let seed = makeRecord(
            id: "tt-same",
            position: 3_000,
            lastWatchedAt: now.addingTimeInterval(-600)
        )

        let plan = ContinueWatchingBuilder.planEntries(candidates: [candidate], seeds: [seed])

        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(plan.first?.isSeed, false)
    }

    private func makeRecord(
        id: String,
        position: Double,
        lastWatchedAt: Date
    ) -> WatchProgressRecord {
        WatchProgressRecord(
            progressKey: "\(id)_s1e1",
            contentId: id,
            contentType: "series",
            videoId: "\(id):1:1",
            season: 1,
            episode: 1,
            position: position,
            duration: 3_000,
            lastWatchedAt: lastWatchedAt
        )
    }

    /// The rendered list lives in Caches, which tvOS evicts under storage
    /// pressure — it is the only directory a tvOS app can write to on device.
    /// Losing it must cost the presentation, never the history.
    func testHistorySurvivesLosingTheRenderedList() {
        let meta = makeSeries()
        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e01.mkv",
            position: 360,
            duration: 3_000,
            season: 1,
            episode: 1,
            episodeId: "tt-test:1:1"
        )
        XCTAssertFalse(ContinueWatchingStore.items().isEmpty)

        // Simulate the eviction: drop the derived file, keep the ledger.
        ContinueWatchingStore.simulateStorageEvictionForTesting()

        XCTAssertTrue(ContinueWatchingStore.items().isEmpty, "the rendered list is gone")
        XCTAssertEqual(
            WatchProgressLedger.continueWatchingCandidates().first?.progressKey,
            "tt-test_s1e1",
            "the history must still be there for the builder to re-render"
        )
    }

    /// Movie rows the backend discarded were still flagged as synced, so a
    /// corrected payload alone would never resend them. The recovery re-flags
    /// exactly those, and leaves episode rows — which did sync — alone.
    func testMovieRowsAreReflaggedForRepushExactlyOnce() {
        let now = Date()
        let movie = WatchProgressRecord(
            progressKey: "tt-movie",
            contentId: "tt-movie",
            contentType: "movie",
            videoId: "tt-movie",
            season: nil,
            episode: nil,
            position: 600,
            duration: 5_400,
            lastWatchedAt: now
        )
        let episode = WatchProgressRecord(
            progressKey: "tt-show_s1e1",
            contentId: "tt-show",
            contentType: "series",
            videoId: "tt-show:1:1",
            season: 1,
            episode: 1,
            position: 600,
            duration: 3_000,
            lastWatchedAt: now
        )
        XCTAssertTrue(WatchProgressLedger.mergeRemote([movie, episode]))
        XCTAssertEqual(WatchProgressLedger.record(forKey: "tt-movie")?.isPendingPush, false)

        WatchProgressLedger.repushMoviesOnceIfNeeded()

        XCTAssertEqual(
            WatchProgressLedger.record(forKey: "tt-movie")?.isPendingPush,
            true,
            "a movie the server never stored must be resent"
        )
        XCTAssertEqual(
            WatchProgressLedger.record(forKey: "tt-show_s1e1")?.isPendingPush,
            false,
            "episode rows synced fine and must not be re-uploaded"
        )

        // Clearing the flag again after a later successful push must stick —
        // the recovery is one-time, not a permanent re-upload loop.
        WatchProgressLedger.markPushed(keys: ["tt-movie"])
        WatchProgressLedger.repushMoviesOnceIfNeeded()
        XCTAssertEqual(WatchProgressLedger.record(forKey: "tt-movie")?.isPendingPush, false)
    }

    /// A pending local row must not shield stale history from newer server
    /// progress — otherwise a backfill from an older install would roll back
    /// what the user has since watched on their phone.
    func testNewerRemoteProgressWinsOverStalePendingLocalRow() {
        let staleLocal = ContinueWatchingItem(
            meta: makeSeries(),
            streamUrl: "",
            position: 300,
            duration: 3_000,
            lastWatchedAt: Date(timeIntervalSinceNow: -86_400),
            season: 1,
            episode: 1
        )
        WatchProgressLedger.backfillIfEmpty(from: [staleLocal])
        XCTAssertEqual(WatchProgressLedger.record(forKey: "tt-test_s1e1")?.isPendingPush, true)

        let newerRemote = WatchProgressRecord(
            progressKey: "tt-test_s1e1",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:1",
            season: 1,
            episode: 1,
            position: 1_800,
            duration: 3_000,
            lastWatchedAt: Date()
        )

        XCTAssertTrue(WatchProgressLedger.mergeRemote([newerRemote]))
        XCTAssertEqual(WatchProgressLedger.record(forKey: "tt-test_s1e1")?.position, 1_800)
    }

    /// Continue Watching shows one row per series, newest first — matching
    /// `continueWatchingProgressEntries` in the phone app.
    func testCandidatesKeepOnlyTheNewestEpisodePerSeries() {
        let older = WatchProgressRecord(
            progressKey: "tt-test_s1e1",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:1",
            season: 1,
            episode: 1,
            position: 300,
            duration: 3_000,
            lastWatchedAt: Date(timeIntervalSinceNow: -7_200)
        )
        let newer = WatchProgressRecord(
            progressKey: "tt-test_s1e2",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:2",
            season: 1,
            episode: 2,
            position: 300,
            duration: 3_000,
            lastWatchedAt: Date()
        )

        XCTAssertTrue(WatchProgressLedger.mergeRemote([older, newer]))
        let candidates = WatchProgressLedger.continueWatchingCandidates()
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.progressKey, "tt-test_s1e2")
        // Both rows stay stored; only the rendered row is deduplicated.
        XCTAssertEqual(WatchProgressLedger.records().count, 2)
    }

    /// A row deleted on another device reaches this Apple TV only as an absence
    /// from the account snapshot. The union-only merge could not express that,
    /// so the deleted title stayed in Continue Watching here forever.
    func testAccountSnapshotDeletesRowsRemovedOnAnotherDevice() {
        let kept = WatchProgressRecord(
            progressKey: "tt-test_s1e1",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:1",
            season: 1,
            episode: 1,
            position: 300,
            duration: 3_000,
            lastWatchedAt: Date(timeIntervalSinceNow: -7_200)
        )
        let deletedElsewhere = WatchProgressRecord(
            progressKey: "tt-test_s1e2",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:2",
            season: 1,
            episode: 2,
            position: 300,
            duration: 3_000,
            lastWatchedAt: Date(timeIntervalSinceNow: -3_600)
        )
        XCTAssertTrue(WatchProgressLedger.mergeRemote([kept, deletedElsewhere]))
        XCTAssertEqual(WatchProgressLedger.records().count, 2)

        // The next pull no longer mentions the second row.
        let outcome = WatchProgressLedger.reconcileRemote([kept], syncStartedAt: Date())
        XCTAssertTrue(outcome.saved)
        XCTAssertEqual(outcome.removedKeys, ["tt-test_s1e2"])
        XCTAssertNil(WatchProgressLedger.record(forKey: "tt-test_s1e2"))
        XCTAssertNotNil(WatchProgressLedger.record(forKey: "tt-test_s1e1"))
    }

    /// Absence is only evidence of deletion for rows the server has seen. A row
    /// written here and not yet pushed is missing from the snapshot for an
    /// entirely different reason, and discarding it would lose real playback.
    func testAccountSnapshotKeepsRowsThisDeviceHasNotPushedYet() {
        let pending = WatchProgressRecord(
            progressKey: "tt-test_s1e1",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:1",
            season: 1,
            episode: 1,
            position: 300,
            duration: 3_000,
            lastWatchedAt: Date(timeIntervalSinceNow: -60),
            isPendingPush: true
        )
        XCTAssertTrue(WatchProgressLedger.upsert(pending))

        let outcome = WatchProgressLedger.reconcileRemote([], syncStartedAt: Date())
        XCTAssertTrue(outcome.saved)
        XCTAssertTrue(outcome.removedKeys.isEmpty)
        XCTAssertNotNil(
            WatchProgressLedger.record(forKey: "tt-test_s1e1"),
            "an unpushed row must survive a snapshot that cannot know about it yet"
        )
    }

    /// An empty successful account snapshot means every server-known row was
    /// removed elsewhere, including the final Continue Watching row.
    func testEmptyAccountSnapshotRemovesLastServerKnownRow() {
        let synced = WatchProgressRecord(
            progressKey: "tt-test_s1e1",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:1",
            season: 1,
            episode: 1,
            position: 300,
            duration: 3_000,
            lastWatchedAt: Date(timeIntervalSinceNow: -7_200)
        )
        XCTAssertTrue(WatchProgressLedger.mergeRemote([synced]))

        let outcome = WatchProgressLedger.reconcileRemote([], syncStartedAt: Date())
        XCTAssertTrue(outcome.saved)
        XCTAssertEqual(outcome.removedKeys, ["tt-test_s1e1"])
        XCTAssertTrue(outcome.didChange)
        XCTAssertNil(WatchProgressLedger.record(forKey: "tt-test_s1e1"))
        XCTAssertTrue(WatchProgressLedger.continueWatchingCandidates().isEmpty)

        let repeatedOutcome = WatchProgressLedger.reconcileRemote([], syncStartedAt: Date())
        XCTAssertTrue(repeatedOutcome.saved)
        XCTAssertTrue(repeatedOutcome.removedKeys.isEmpty)
        XCTAssertFalse(repeatedOutcome.didChange)
    }

    func testEmptyAccountSnapshotRemovesOnlyAcknowledgedRowsOlderThanPull() {
        let syncStartedAt = Date()
        let acknowledged = WatchProgressRecord(
            progressKey: "tt-test_s1e1",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:1",
            season: 1,
            episode: 1,
            position: 300,
            duration: 3_000,
            lastWatchedAt: syncStartedAt.addingTimeInterval(-7_200)
        )
        let pending = WatchProgressRecord(
            progressKey: "tt-test_s1e2",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:2",
            season: 1,
            episode: 2,
            position: 300,
            duration: 3_000,
            lastWatchedAt: syncStartedAt.addingTimeInterval(-60),
            isPendingPush: true
        )
        let writtenDuringPull = WatchProgressRecord(
            progressKey: "tt-test_s1e3",
            contentId: "tt-test",
            contentType: "series",
            videoId: "tt-test:1:3",
            season: 1,
            episode: 3,
            position: 300,
            duration: 3_000,
            lastWatchedAt: syncStartedAt.addingTimeInterval(1)
        )
        XCTAssertTrue(WatchProgressLedger.mergeRemote([acknowledged]))
        XCTAssertTrue(WatchProgressLedger.upsert(pending))
        XCTAssertTrue(WatchProgressLedger.upsert(writtenDuringPull))

        let outcome = WatchProgressLedger.reconcileRemote([], syncStartedAt: syncStartedAt)
        XCTAssertTrue(outcome.saved)
        XCTAssertEqual(outcome.removedKeys, ["tt-test_s1e1"])
        XCTAssertTrue(outcome.didChange)
        XCTAssertNil(WatchProgressLedger.record(forKey: "tt-test_s1e1"))
        XCTAssertEqual(WatchProgressLedger.record(forKey: "tt-test_s1e2"), pending)
        XCTAssertEqual(WatchProgressLedger.record(forKey: "tt-test_s1e3"), writtenDuringPull)
    }

    private func makeSeries() -> NuvioMeta {
        NuvioMeta(
            id: "tt-test",
            name: "Test Series",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt-test",
            tmdbId: 123,
            type: "series",
            year: nil,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            videos: [
                NuvioVideo(id: "tt-test:1:1", title: "One", season: 1, episode: 1, thumbnail: nil, overview: nil, released: nil, rating: nil),
                NuvioVideo(id: "tt-test:1:2", title: "Two", season: 1, episode: 2, thumbnail: nil, overview: nil, released: nil, rating: nil),
            ]
        )
    }
}

/// Removing a Continue Watching card has to stick even where the row is owned
/// by a provider that rebuilds it on every refresh — and it must never outlive
/// the user going back to the title.
final class ContinueWatchingDismissStoreTests: XCTestCase {
    private let profileId = "continue-watching-dismiss-tests"

    override func setUp() {
        super.setUp()
        ContinueWatchingStore.setActiveProfile(profileId)
        ContinueWatchingStore.eraseProfile(profileId)
    }

    override func tearDown() {
        ContinueWatchingStore.eraseProfile(profileId)
        super.tearDown()
    }

    func testDismissHidesOnlyTheRemovedEpisode() {
        let meta = makeSeries()
        let episodeOne = makeItem(meta: meta, season: 1, episode: 1)
        let episodeTwo = makeItem(meta: meta, season: 1, episode: 2)

        ContinueWatchingDismissStore.dismiss(episodeOne)

        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(episodeOne))
        XCTAssertFalse(
            ContinueWatchingDismissStore.isDismissed(episodeTwo),
            "removing one episode must not hide the show's next episode"
        )
    }

    func testDismissedMovieStaysDismissed() {
        let item = makeItem(meta: makeMovie(), season: nil, episode: nil)
        ContinueWatchingDismissStore.dismiss(item)
        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(item))
    }

    func testUpNextSuggestionsDoNotRetireDismissalsWithoutPlayback() throws {
        let meta = makeSeries()
        let removedEpisode = makeItem(meta: meta, season: 1, episode: 1)
        ContinueWatchingDismissStore.dismiss(removedEpisode)
        ContinueWatchingDismissStore.dismiss(contentId: meta.id)
        let dismissalKeys = ContinueWatchingDismissStore.keys()
        XCTAssertEqual(
            dismissalKeys,
            [
                ContinueWatchingDismissStore.key(contentId: meta.id, season: 1, episode: 1),
                ContinueWatchingDismissStore.key(contentId: meta.id, season: nil, episode: nil)
            ]
        )

        ContinueWatchingStore.saveUpNext(
            meta: meta,
            duration: 3_000,
            season: 1,
            episode: 1
        )
        let sameEpisodeSuggestion = try XCTUnwrap(ContinueWatchingStore.items().first)
        XCTAssertEqual(sameEpisodeSuggestion.episode, 1)
        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(sameEpisodeSuggestion))
        XCTAssertEqual(ContinueWatchingDismissStore.keys(), dismissalKeys)

        ContinueWatchingStore.saveUpNext(
            meta: meta,
            duration: 3_000,
            season: 1,
            episode: 2
        )
        let nextEpisodeSuggestion = try XCTUnwrap(ContinueWatchingStore.items().first)
        XCTAssertEqual(nextEpisodeSuggestion.episode, 2)
        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(nextEpisodeSuggestion))
        XCTAssertEqual(ContinueWatchingDismissStore.keys(), dismissalKeys)
        XCTAssertTrue(
            WatchProgressLedger.records().isEmpty,
            "saving a display-only suggestion must not create playback progress"
        )
    }

    func testFreshStoreProgressPersistenceRetainsTheRemoval() {
        let meta = makeSeries()
        let item = makeItem(meta: meta, season: 1, episode: 1)
        ContinueWatchingDismissStore.dismiss(item)

        ContinueWatchingStore.save(
            meta: meta,
            streamUrl: "https://example.test/show.s01e01.mkv",
            position: 360,
            duration: 3_000,
            season: 1,
            episode: 1,
            episodeId: "tt-dismiss-series:1:1"
        )

        XCTAssertTrue(
            ContinueWatchingDismissStore.isDismissed(item),
            "Store-only progress persistence is not an actual playback save and must retain the dismissal."
        )
    }

    func testLocalDismissalSurvivesEmptyRemoteImportAndProfileReload() {
        let meta = makeSeries()
        let item = makeItem(meta: meta, season: 1, episode: 1)
        ContinueWatchingDismissStore.dismiss(item)
        ContinueWatchingDismissStore.dismiss(contentId: meta.id)
        let localKeys = ContinueWatchingDismissStore.keys()

        ContinueWatchingStore.setActiveProfile("\(profileId)-other")
        XCTAssertTrue(ContinueWatchingDismissStore.keys().isEmpty)
        ContinueWatchingStore.setActiveProfile(profileId)

        ContinueWatchingDismissStore.reconcileRemoteKeys([], profileId: profileId)

        XCTAssertEqual(ContinueWatchingDismissStore.keys(), localKeys)
        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(item))
    }

    func testLocalResumeClearBlocksStaleRemoteDismissal() {
        let meta = makeSeries()
        let item = makeItem(meta: meta, season: 1, episode: 1)
        ContinueWatchingDismissStore.dismiss(item)
        ContinueWatchingDismissStore.clear(contentId: meta.id)

        ContinueWatchingDismissStore.reconcileRemoteKeys(
            [ContinueWatchingDismissStore.key(contentId: meta.id, season: 1, episode: 1)],
            profileId: profileId
        )

        XCTAssertTrue(ContinueWatchingDismissStore.keys().isEmpty)
        XCTAssertFalse(ContinueWatchingDismissStore.isDismissed(item))
    }

    func testConfirmedRemoteAbsenceRetiresResumeClearForFutureDismissals() {
        let meta = makeSeries()
        ContinueWatchingDismissStore.dismiss(makeItem(meta: meta, season: 1, episode: 1))
        ContinueWatchingDismissStore.clear(contentId: meta.id)

        ContinueWatchingDismissStore.reconcileRemoteKeys([], profileId: profileId)
        let laterRemoteKey = ContinueWatchingDismissStore.key(
            contentId: meta.id,
            season: 1,
            episode: 2
        )
        ContinueWatchingDismissStore.reconcileRemoteKeys([laterRemoteKey], profileId: profileId)

        XCTAssertEqual(ContinueWatchingDismissStore.keys(), [laterRemoteKey])
        XCTAssertTrue(
            ContinueWatchingDismissStore.isDismissed(
                makeItem(meta: meta, season: 1, episode: 2)
            )
        )
    }

    func testConfirmedRemoteDismissalCanLaterBeRemovedRemotely() {
        let meta = makeSeries()
        let item = makeItem(meta: meta, season: 1, episode: 1)
        let key = ContinueWatchingDismissStore.key(for: item)
        ContinueWatchingDismissStore.dismiss(item)

        ContinueWatchingDismissStore.reconcileRemoteKeys([key], profileId: profileId)
        XCTAssertEqual(ContinueWatchingDismissStore.keys(), [key])

        ContinueWatchingDismissStore.reconcileRemoteKeys([], profileId: profileId)
        XCTAssertTrue(ContinueWatchingDismissStore.keys().isEmpty)
        XCTAssertFalse(ContinueWatchingDismissStore.isDismissed(item))
    }

    func testRemoteContentWideDismissalConfirmsEpisodeAndWildcardOverrides() {
        let meta = makeSeries()
        let item = makeItem(meta: meta, season: 1, episode: 1)
        let wildcard = ContinueWatchingDismissStore.key(contentId: meta.id, season: nil, episode: nil)
        ContinueWatchingDismissStore.dismiss(item)
        ContinueWatchingDismissStore.dismiss(contentId: meta.id)

        ContinueWatchingDismissStore.reconcileRemoteKeys([wildcard], profileId: profileId)
        XCTAssertEqual(ContinueWatchingDismissStore.keys(), [wildcard])
        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(item))

        ContinueWatchingDismissStore.reconcileRemoteKeys([], profileId: profileId)
        XCTAssertTrue(ContinueWatchingDismissStore.keys().isEmpty)
        XCTAssertFalse(ContinueWatchingDismissStore.isDismissed(item))
    }

    func testExactRemoteDismissalDoesNotConfirmPendingContentWildcard() {
        let meta = makeSeries()
        ContinueWatchingDismissStore.dismiss(contentId: meta.id)
        let wildcard = ContinueWatchingDismissStore.key(contentId: meta.id, season: nil, episode: nil)
        let exact = ContinueWatchingDismissStore.key(contentId: meta.id, season: 1, episode: 1)

        ContinueWatchingDismissStore.reconcileRemoteKeys([exact], profileId: profileId)
        XCTAssertTrue(ContinueWatchingDismissStore.keys().contains(wildcard))

        ContinueWatchingDismissStore.reconcileRemoteKeys([], profileId: profileId)
        XCTAssertEqual(ContinueWatchingDismissStore.keys(), [wildcard])
        XCTAssertTrue(
            ContinueWatchingDismissStore.isDismissed(makeItem(meta: meta, season: 1, episode: 2))
        )
    }

    func testBareAndroidContentIDDismissesEveryEpisode() {
        let meta = makeSeries()
        ContinueWatchingDismissStore.reconcileRemoteKeys([meta.id], profileId: profileId)

        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(makeItem(meta: meta, season: 1, episode: 1)))
        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(makeItem(meta: meta, season: 1, episode: 2)))
    }

    func testFreshPlaybackClearsAndroidImportedDismissalAndBlocksStaleReimport() {
        let meta = makeSeries()
        let item = makeItem(meta: meta, season: 1, episode: 1)
        ContinueWatchingDismissStore.reconcileRemoteKeys([meta.id], profileId: profileId)
        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(item))

        ContinueWatchingDismissStore.clear(contentId: meta.id)
        XCTAssertFalse(ContinueWatchingDismissStore.isDismissed(item))

        ContinueWatchingDismissStore.reconcileRemoteKeys([meta.id], profileId: profileId)
        XCTAssertFalse(ContinueWatchingDismissStore.isDismissed(item))
    }

    func testPushedEmptySetAcknowledgesPlaybackClearForLaterAndroidDismissal() {
        let meta = makeSeries()
        let item = makeItem(meta: meta, season: 1, episode: 1)
        ContinueWatchingDismissStore.reconcileRemoteKeys([meta.id], profileId: profileId)
        ContinueWatchingDismissStore.clear(contentId: meta.id)
        let sentKeys = exportedAndroidDismissalKeys()
        XCTAssertTrue(sentKeys.isEmpty)

        ContinueWatchingDismissStore.acknowledgePushedKeys(sentKeys, profileId: profileId)
        let markerStorageKey = "nuvio.tv.continueWatching.resumedContentIDs.\(profileId)"
        XCTAssertNil(UserDefaults.standard.object(forKey: markerStorageKey))

        let laterAndroidDismissal = ContinueWatchingDismissStore.key(
            contentId: meta.id,
            season: nil,
            episode: nil
        )
        ContinueWatchingDismissStore.reconcileRemoteKeys([laterAndroidDismissal], profileId: profileId)
        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(item))
    }

    func testPushedPositiveSetAcknowledgesDismissalForLaterRemoteRemoval() {
        let meta = makeSeries()
        let item = makeItem(meta: meta, season: 1, episode: 1)
        ContinueWatchingDismissStore.dismiss(item)
        ContinueWatchingDismissStore.dismiss(contentId: meta.id)
        let sentKeys = exportedAndroidDismissalKeys()
        XCTAssertEqual(sentKeys, [
            ContinueWatchingDismissStore.key(contentId: meta.id, season: nil, episode: nil)
        ])

        ContinueWatchingDismissStore.acknowledgePushedKeys(sentKeys, profileId: profileId)
        ContinueWatchingDismissStore.reconcileRemoteKeys([], profileId: profileId)

        XCTAssertTrue(ContinueWatchingDismissStore.keys().isEmpty)
        XCTAssertFalse(ContinueWatchingDismissStore.isDismissed(item))
    }

    func testPushedDismissalAcknowledgementPreservesOppositeEditsDuringRequest() {
        let clearedMeta = makeSeries()
        ContinueWatchingDismissStore.dismiss(contentId: clearedMeta.id)
        let sentPositiveKeys = exportedAndroidDismissalKeys()
        ContinueWatchingDismissStore.clear(contentId: clearedMeta.id)
        ContinueWatchingDismissStore.acknowledgePushedKeys(sentPositiveKeys, profileId: profileId)
        let stalePositiveKey = ContinueWatchingDismissStore.key(
            contentId: clearedMeta.id,
            season: nil,
            episode: nil
        )
        ContinueWatchingDismissStore.reconcileRemoteKeys([stalePositiveKey], profileId: profileId)
        XCTAssertFalse(
            ContinueWatchingDismissStore.isDismissed(
                makeItem(meta: clearedMeta, season: 1, episode: 1)
            )
        )

        let newlyDismissedMeta = NuvioMeta(
            id: "tt-dismiss-after-empty-push",
            name: "New dismissal",
            type: "series"
        )
        ContinueWatchingDismissStore.clear(contentId: newlyDismissedMeta.id)
        let sentEmptyKeys = exportedAndroidDismissalKeys()
        XCTAssertTrue(sentEmptyKeys.isEmpty)
        ContinueWatchingDismissStore.dismiss(contentId: newlyDismissedMeta.id)
        ContinueWatchingDismissStore.acknowledgePushedKeys(sentEmptyKeys, profileId: profileId)
        ContinueWatchingDismissStore.reconcileRemoteKeys([], profileId: profileId)

        XCTAssertTrue(
            ContinueWatchingDismissStore.isDismissed(
                makeItem(meta: newlyDismissedMeta, season: 1, episode: 1)
            )
        )
    }

    func testLatePushAcknowledgementAfterProfileEraseDoesNotRecreateDismissalState() {
        let meta = makeSeries()
        let item = makeItem(meta: meta, season: 1, episode: 1)
        ContinueWatchingDismissStore.dismiss(item)
        ContinueWatchingDismissStore.dismiss(contentId: meta.id)
        let sentKeys = exportedAndroidDismissalKeys()
        ContinueWatchingDismissStore.clear(contentId: meta.id)
        ContinueWatchingDismissStore.eraseProfile(profileId)

        ContinueWatchingDismissStore.acknowledgePushedKeys(sentKeys, profileId: profileId)

        for storageKey in [
            "nuvio.tv.continueWatching.dismissedKeys.\(profileId)",
            "nuvio.tv.continueWatching.pendingDismissedKeys.\(profileId)",
            "nuvio.tv.continueWatching.resumedContentIDs.\(profileId)"
        ] {
            XCTAssertNil(UserDefaults.standard.object(forKey: storageKey))
        }
    }

    private func exportedAndroidDismissalKeys() -> Set<String> {
        let feature = ContinueWatchingSyncMapper.exportAndroidTraktFeature(
            existing: nil,
            dismissedKeys: ContinueWatchingDismissStore.keysForExport(profileId: profileId)
        )
        return ContinueWatchingSyncMapper.androidDismissalKeys(from: feature).keys ?? []
    }

    func testRemovalsAreScopedToTheActiveProfile() {
        let item = makeItem(meta: makeSeries(), season: 1, episode: 1)
        ContinueWatchingDismissStore.dismiss(item)

        ContinueWatchingStore.setActiveProfile("\(profileId)-other")
        XCTAssertFalse(ContinueWatchingDismissStore.isDismissed(item))

        ContinueWatchingStore.setActiveProfile(profileId)
        XCTAssertTrue(ContinueWatchingDismissStore.isDismissed(item))
    }

    func testUnreleasedPolicyUsesTheFullDateWithinTheCurrentYear() {
        let future = makeDatedMeta(id: "future", released: "2026-12-01")
        let past = makeDatedMeta(id: "past", released: "2026-01-01")

        XCTAssertTrue(ContentReleasePolicy.isUnreleased(future, today: "2026-07-26"))
        XCTAssertFalse(ContentReleasePolicy.isUnreleased(past, today: "2026-07-26"))
    }

    func testEpisodeAiringTodayUsesTodayLabel() {
        let item = makeUpNextItem(released: isoDay(daysAgo: 0), watchedDaysAgo: 1)

        XCTAssertEqual(item.airDateText, "Today")
        XCTAssertEqual(item.upNextBadgeText, "AIRS TODAY")
    }

    func testEpisodeReleaseDatePreservesISO8601TimestampAndDateOnlyFallback() {
        guard let timestamp = EpisodeReleasePolicy.releaseDate(for: "2026-08-13T10:20:30.123Z") else {
            return XCTFail("fractional ISO8601 timestamp should parse")
        }
        guard let wholeSecond = EpisodeReleasePolicy.releaseDate(for: "2026-08-13T10:20:30Z") else {
            return XCTFail("whole-second ISO8601 timestamp should parse")
        }
        XCTAssertEqual(timestamp.timeIntervalSince1970, wholeSecond.timeIntervalSince1970 + 0.123, accuracy: 0.001)

        guard let timezoneTimestamp = EpisodeReleasePolicy.releaseDate(for: "2026-08-13T10:20:30+02:00") else {
            return XCTFail("timezone ISO8601 timestamp should parse")
        }
        guard let equivalentUTC = EpisodeReleasePolicy.releaseDate(for: "2026-08-13T08:20:30Z") else {
            return XCTFail("equivalent UTC timestamp should parse")
        }
        XCTAssertEqual(timezoneTimestamp.timeIntervalSince1970, equivalentUTC.timeIntervalSince1970, accuracy: 0.001)

        let dateOnly = EpisodeReleasePolicy.releaseDate(for: " 2026-08-13 ")
        XCTAssertEqual(
            dateOnly,
            EpisodeReleasePolicy.releaseDate(for: "2026-08-13T00:00:00Z")
        )
        XCTAssertNil(EpisodeReleasePolicy.releaseDate(for: "not-a-date"))
    }

    func testEpisodeGuideDateOverridesAStaleStoredAirDate() {
        let today = isoDay(daysAgo: 0)
        let item = ContinueWatchingItem(
            meta: makeMeta(id: "guide-date", type: "series", videos: [
                NuvioVideo(
                    id: "guide-date:1:4",
                    title: "Episode Four",
                    season: 1,
                    episode: 4,
                    thumbnail: nil,
                    overview: nil,
                    released: today,
                    rating: nil
                )
            ]),
            streamUrl: "",
            position: 1,
            duration: 1_800,
            lastWatchedAt: Date().addingTimeInterval(-86_400),
            season: 1,
            episode: 4,
            released: isoDay(daysAgo: 1),
            isUpNext: true
        )

        XCTAssertEqual(item.airDateText, "Today")
        XCTAssertEqual(item.upNextBadgeText, "AIRS TODAY")
    }

    func testEpisodeAiringTodaySurfacesWhenUpcomingEpisodesAreHidden() {
        let settings = ProfileSettings.current
        let previousValue = settings.object(forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
        settings.set(false, forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
        defer {
            if let previousValue {
                settings.set(previousValue, forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
            } else {
                settings.removeObject(forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
            }
        }

        XCTAssertTrue(
            EpisodeReleasePolicy.shouldSurfaceNextEpisode(
                watchedSeason: 1,
                candidateSeason: 1,
                released: isoDay(daysAgo: 0)
            )
        )
    }

    func testContinueWatchingSeasonRolloverSurfacesAiredEpisodeWithMissingReleaseDate() {
        XCTAssertTrue(
            EpisodeReleasePolicy.shouldSurfaceNextEpisode(
                watchedSeason: 1,
                candidateSeason: 2,
                released: nil
            )
        )
    }

    func testContinueWatchingSeasonRolloverSurfacesAiredEpisodeWithDateOnlyReleaseDate() {
        XCTAssertTrue(
            EpisodeReleasePolicy.shouldSurfaceNextEpisode(
                watchedSeason: 1,
                candidateSeason: 2,
                released: isoDay(daysAgo: 30)
            )
        )
    }

    func testContinueWatchingSeasonRolloverWithUnknownReleaseDateHonorsSetting() {
        let settings = ProfileSettings.current
        let previousValue = settings.object(forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
        settings.set(false, forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
        defer {
            if let previousValue {
                settings.set(previousValue, forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
            } else {
                settings.removeObject(forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
            }
        }

        // Even when unaired suggestions are hidden, an episode that has already aired (nil release date treated as available) surfaces
        XCTAssertTrue(
            EpisodeReleasePolicy.shouldSurfaceNextEpisode(
                watchedSeason: 1,
                candidateSeason: 2,
                released: nil
            )
        )
    }

    func testDatedSeriesDoesNotSurfaceUndatedSeasonRolloverPlaceholder() {
        let settings = ProfileSettings.current
        let previousValue = settings.object(forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
        defer {
            if let previousValue {
                settings.set(previousValue, forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
            } else {
                settings.removeObject(forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
            }
        }

        for showUnaired in [true, false] {
            settings.set(showUnaired, forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
            XCTAssertFalse(
                EpisodeReleasePolicy.shouldSurfaceNextEpisode(
                    watchedSeason: 4,
                    candidateSeason: 5,
                    released: nil,
                    seriesHasDatedEpisodes: true
                )
            )
        }
    }

    func testDatedSeriesContinueWatchingItemWithUndatedEpisodeHasAiredFalse() {
        let meta = makeMeta(id: "from-test", type: "series", videos: [
            NuvioVideo(id: "from-test:4:10", title: "S4 Finale", season: 4, episode: 10, thumbnail: nil, overview: nil, released: "2026-11-01", rating: nil),
            NuvioVideo(id: "from-test:5:1", title: "TBA", season: 5, episode: 1, thumbnail: nil, overview: nil, released: nil, rating: nil)
        ])
        let item = ContinueWatchingItem(
            meta: meta,
            streamUrl: "",
            position: 1,
            duration: 1_800,
            lastWatchedAt: Date().addingTimeInterval(-86_400),
            season: 5,
            episode: 1,
            released: nil,
            isUpNext: true,
            upNextSeedSeason: 4
        )

        XCTAssertFalse(item.hasAired)
        XCTAssertEqual(item.upNextBadgeText, "UPCOMING")
        XCTAssertFalse(EpisodeReleasePolicy.hasAired(nil, in: meta.videos))
    }

    func testContinueWatchingNextUpSortMovesSuggestionsFirst() {
        let now = Date()
        let resume = ContinueWatchingItem(
            meta: makeDatedMeta(id: "resume", released: "2026-01-01"),
            streamUrl: "",
            position: 360,
            duration: 3_000,
            lastWatchedAt: now,
            isUpNext: false
        )
        let nextUp = ContinueWatchingItem(
            meta: makeDatedMeta(id: "next", released: "2025-01-01"),
            streamUrl: "",
            position: 1,
            duration: 3_000,
            lastWatchedAt: now.addingTimeInterval(-3_600),
            isUpNext: true
        )

        let sorted = ContinueWatchingSortPolicy.sorted(
            [resume, nextUp],
            preference: "Next up"
        )

        XCTAssertEqual(sorted.map(\.meta.id), ["next", "resume"])
    }

    /// A drop that landed while the viewer was away is news.
    func testUpNextBadgeReadsNewEpisodeWhenTheDropFollowedTheSeedWatch() {
        let item = makeUpNextItem(released: isoDay(daysAgo: 5), watchedDaysAgo: 30)
        XCTAssertEqual(item.upNextBadgeText, "NEW EPISODE")
    }

    /// The regression: an episode already out when the viewer finished the
    /// previous one is a backlog entry, so it must read "Next Up" even though it
    /// aired inside the release-alert window.
    func testUpNextBadgeReadsNextUpWhenTheEpisodeWasOutBeforeTheSeedWatch() {
        let item = makeUpNextItem(released: isoDay(daysAgo: 40), watchedDaysAgo: 2)
        XCTAssertEqual(item.upNextBadgeText, "NEXT UP")
    }

    /// Outside the window nothing is news, whatever the watch history says.
    func testUpNextBadgeReadsNextUpForAnEpisodeOlderThanTheAlertWindow() {
        let item = makeUpNextItem(
            released: isoDay(daysAgo: EpisodeReleasePolicy.newEpisodeWindowDays + 10),
            watchedDaysAgo: 400
        )
        XCTAssertEqual(item.upNextBadgeText, "NEXT UP")
    }

    /// A drop that opens a later season than the one being watched says so.
    func testUpNextBadgeReadsNewSeasonWhenTheDropCrossesASeason() {
        let item = makeUpNextItem(
            released: isoDay(daysAgo: 5),
            watchedDaysAgo: 30,
            season: 3,
            episode: 1,
            seedSeason: 2
        )
        XCTAssertEqual(item.upNextBadgeText, "NEW SEASON")
    }

    /// Within a season it stays "New Episode" — the premiere claim needs a real
    /// rollover, not just an episode 1.
    func testUpNextBadgeStaysNewEpisodeWithinTheSameSeason() {
        let item = makeUpNextItem(
            released: isoDay(daysAgo: 5),
            watchedDaysAgo: 30,
            season: 3,
            episode: 7,
            seedSeason: 3
        )
        XCTAssertEqual(item.upNextBadgeText, "NEW EPISODE")
    }

    /// A card persisted before the seed season was recorded must not guess at a
    /// rollover; it falls back to the plain drop badge.
    func testUpNextBadgeWithoutASeedSeasonDoesNotClaimANewSeason() {
        let item = makeUpNextItem(released: isoDay(daysAgo: 5), watchedDaysAgo: 30, season: 3, episode: 1)
        XCTAssertEqual(item.upNextBadgeText, "NEW EPISODE")
    }

    /// A rollover outside the alert window is not news at all, so it must not
    /// jump the "New Season" queue either.
    func testUpNextBadgeDoesNotClaimANewSeasonOutsideTheAlertWindow() {
        let item = makeUpNextItem(
            released: isoDay(daysAgo: EpisodeReleasePolicy.newEpisodeWindowDays + 10),
            watchedDaysAgo: 400,
            season: 3,
            episode: 1,
            seedSeason: 2
        )
        XCTAssertEqual(item.upNextBadgeText, "NEXT UP")
    }

    func testContinueWatchingDefaultSortsByRecencyAndPreservesTies() {
        let tieDate = Date(timeIntervalSince1970: 2_000)
        let older = makeSortItem(id: "older", lastWatchedAt: Date(timeIntervalSince1970: 1_000))
        let tieFirst = makeSortItem(id: "tie-first", lastWatchedAt: tieDate)
        let tieSecond = makeSortItem(id: "tie-second", lastWatchedAt: tieDate)
        let newer = makeSortItem(id: "newer", lastWatchedAt: Date(timeIntervalSince1970: 3_000))

        let sorted = ContinueWatchingSortPolicy.sorted(
            [older, tieFirst, newer, tieSecond],
            preference: "Default"
        )

        XCTAssertEqual(sorted.map(\.meta.id), ["newer", "tie-first", "tie-second", "older"])
    }

    func testContinueWatchingContentEqualityIncludesMetadataAndStoredEnrichment() {
        let base = ContinueWatchingItem(
            meta: makeDatedMeta(id: "same", released: "2026-01-01"),
            streamUrl: "https://example.test/one",
            position: 10,
            duration: 100,
            lastWatchedAt: Date(timeIntervalSince1970: 100),
            released: "2026-01-01",
            episodeTitleOverride: "Episode",
            episodeOverviewOverride: "Overview",
            episodeThumbnailOverride: "thumb",
            isUpNext: true,
            upNextSeedSeason: 1
        )
        let changedMeta = ContinueWatchingItem(
            meta: makeDatedMeta(id: "same", released: "2026-01-02"),
            streamUrl: base.streamUrl,
            position: base.position,
            duration: base.duration,
            lastWatchedAt: base.lastWatchedAt,
            released: base.released,
            episodeTitleOverride: base.episodeTitleOverride,
            episodeOverviewOverride: base.episodeOverviewOverride,
            episodeThumbnailOverride: base.episodeThumbnailOverride,
            isUpNext: base.isUpNext,
            upNextSeedSeason: base.upNextSeedSeason
        )
        XCTAssertFalse(base.isContentEqual(to: changedMeta))

        let changedOverview = ContinueWatchingItem(
            meta: base.meta,
            streamUrl: base.streamUrl,
            position: base.position,
            duration: base.duration,
            lastWatchedAt: base.lastWatchedAt,
            released: base.released,
            episodeTitleOverride: base.episodeTitleOverride,
            episodeOverviewOverride: "changed",
            episodeThumbnailOverride: base.episodeThumbnailOverride,
            isUpNext: base.isUpNext,
            upNextSeedSeason: base.upNextSeedSeason
        )
        XCTAssertFalse(base.isContentEqual(to: changedOverview))
    }

    func testContinueWatchingStreamingStyleSortsReleasedAndUpcomingGroups() {
        let drop = makeSortItem(
            id: "drop",
            lastWatchedAt: Date().addingTimeInterval(-86_400 * 200),
            released: isoDay(daysAgo: 1),
            isUpNext: true
        )
        let watched = makeSortItem(
            id: "watched",
            lastWatchedAt: Date().addingTimeInterval(-86_400 * 10)
        )
        let upcomingLate = makeSortItem(
            id: "upcoming-late",
            lastWatchedAt: Date().addingTimeInterval(-86_400 * 30),
            released: isoDay(daysFromToday: 5),
            isUpNext: true
        )
        let upcomingSoon = makeSortItem(
            id: "upcoming-soon",
            lastWatchedAt: Date().addingTimeInterval(-86_400 * 40),
            released: isoDay(daysFromToday: 2),
            isUpNext: true
        )

        let sorted = ContinueWatchingSortPolicy.sorted(
            [upcomingLate, watched, upcomingSoon, drop],
            preference: "Streaming Style"
        )

        XCTAssertEqual(sorted.map(\.meta.id), ["drop", "watched", "upcoming-soon", "upcoming-late"])
    }

    func testContinueWatchingSeparateUpcomingRowSplitsAndSortsBothRows() {
        let upcomingLate = makeSortItem(
            id: "upcoming-late",
            lastWatchedAt: Date(timeIntervalSince1970: 1_000),
            released: isoDay(daysFromToday: 6),
            isUpNext: true
        )
        let released = makeSortItem(
            id: "released",
            lastWatchedAt: Date(timeIntervalSince1970: 3_000)
        )
        let upcomingSoon = makeSortItem(
            id: "upcoming-soon",
            lastWatchedAt: Date(timeIntervalSince1970: 2_000),
            released: isoDay(daysFromToday: 1),
            isUpNext: true
        )
        let items = [upcomingLate, released, upcomingSoon]

        XCTAssertEqual(
            ContinueWatchingSortPolicy.sorted(items, preference: "Separate Upcoming Row").map(\.meta.id),
            ["released"]
        )
        XCTAssertEqual(
            ContinueWatchingSortPolicy.upcomingItems(items).map(\.meta.id),
            ["upcoming-soon", "upcoming-late"]
        )
    }

    func testUpcomingSortUsesCorrectedEpisodeGuideDateOverStaleStoredDate() {
        let correctedDate = isoDay(daysFromToday: 4)
        let correctedMeta = makeMeta(id: "corrected", type: "series", videos: [
            NuvioVideo(
                id: "corrected:1:1",
                title: "Episode One",
                season: 1,
                episode: 1,
                thumbnail: nil,
                overview: nil,
                released: correctedDate,
                rating: nil
            )
        ])
        let corrected = ContinueWatchingItem(
            meta: correctedMeta,
            streamUrl: "",
            position: 1,
            duration: 1_000,
            lastWatchedAt: Date(timeIntervalSince1970: 1_000),
            season: 1,
            episode: 1,
            // The persisted value is stale; the episode guide is authoritative.
            released: isoDay(daysAgo: 1),
            isUpNext: true
        )
        let middle = makeSortItem(
            id: "middle",
            lastWatchedAt: Date(timeIntervalSince1970: 2_000),
            released: isoDay(daysFromToday: 2),
            isUpNext: true
        )
        let later = makeSortItem(
            id: "later",
            lastWatchedAt: Date(timeIntervalSince1970: 3_000),
            released: isoDay(daysFromToday: 6),
            isUpNext: true
        )

        XCTAssertEqual(
            ContinueWatchingSortPolicy.upcomingItems([later, corrected, middle]).map(\.meta.id),
            ["middle", "corrected", "later"]
        )
    }

    /// A drop is ordered by its air date, so a show returning today outranks a
    /// title watched yesterday instead of sinking to the seed's age.
    func testNewEpisodeDropSortsByItsAirDateRatherThanTheSeedWatch() {
        let drop = makeUpNextItem(released: isoDay(daysAgo: 1), watchedDaysAgo: 200)
        let recentlyWatched = ContinueWatchingItem(
            meta: makeDatedMeta(id: "resume", released: "2026-01-01"),
            streamUrl: "",
            position: 600,
            duration: 3_000,
            lastWatchedAt: Date().addingTimeInterval(-86_400 * 3)
        )

        let sorted = ContinueWatchingSortPolicy.sorted(
            [recentlyWatched, drop],
            preference: "Recently watched"
        )
        XCTAssertEqual(sorted.map(\.meta.id), ["series", "resume"])
    }

    /// The same promotion applies among suggestions, where the up-next-first rule
    /// cannot be what decides the order.
    func testNewEpisodeDropOutranksAFresherPlainSuggestion() {
        let drop = makeUpNextItem(released: isoDay(daysAgo: 1), watchedDaysAgo: 200)
        let backlog = ContinueWatchingItem(
            meta: makeDatedMeta(id: "backlog", released: isoDay(daysAgo: 90)),
            streamUrl: "",
            position: 1,
            duration: 1_800,
            lastWatchedAt: Date().addingTimeInterval(-86_400 * 3),
            season: 1,
            episode: 4,
            released: isoDay(daysAgo: 90),
            isUpNext: true
        )

        let sorted = ContinueWatchingSortPolicy.sorted([backlog, drop], preference: "Next up")
        XCTAssertEqual(sorted.map(\.meta.id), ["series", "backlog"])
    }

    /// Only a drop is promoted: a plain Next Up still sorts on the watch time, or
    /// every stale suggestion would climb the row on its episode's release date.
    func testPlainNextUpKeepsSortingByWatchTime() {
        let backlog = makeUpNextItem(released: isoDay(daysAgo: 10), watchedDaysAgo: 2)
        XCTAssertEqual(backlog.recencySortDate, backlog.lastWatchedAt)
    }

    private func makeUpNextItem(
        released: String,
        watchedDaysAgo: Int,
        season: Int = 1,
        episode: Int = 4,
        seedSeason: Int? = nil
    ) -> ContinueWatchingItem {
        ContinueWatchingItem(
            meta: makeDatedMeta(id: "series", released: released),
            streamUrl: "",
            position: 1,
            duration: 1_800,
            lastWatchedAt: Date().addingTimeInterval(-86_400 * Double(watchedDaysAgo)),
            season: season,
            episode: episode,
            released: released,
            isUpNext: true,
            upNextSeedSeason: seedSeason
        )
    }

    private func isoDay(daysAgo: Int) -> String {
        let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        let components = Calendar(identifier: .gregorian)
            .dateComponents(in: TimeZone.current, from: day)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 2026,
            components.month ?? 1,
            components.day ?? 1
        )
    }

    private func isoDay(daysFromToday: Int) -> String {
        let day = Calendar.current.date(byAdding: .day, value: daysFromToday, to: Date()) ?? Date()
        let components = Calendar(identifier: .gregorian)
            .dateComponents(in: TimeZone.current, from: day)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 2026,
            components.month ?? 1,
            components.day ?? 1
        )
    }

    private func makeSortItem(
        id: String,
        lastWatchedAt: Date,
        released: String? = nil,
        isUpNext: Bool = false
    ) -> ContinueWatchingItem {
        ContinueWatchingItem(
            meta: makeDatedMeta(id: id, released: released ?? "2000-01-01"),
            streamUrl: "",
            position: 100,
            duration: 1_000,
            lastWatchedAt: lastWatchedAt,
            released: released,
            isUpNext: isUpNext
        )
    }

    func testContinueWatchingSelectActionPicksDetailsOrStream() {
        let upcoming = makeSortItem(
            id: "upcoming",
            lastWatchedAt: Date(),
            released: isoDay(daysFromToday: 3),
            isUpNext: true
        )
        let airedNextUp = makeSortItem(
            id: "aired",
            lastWatchedAt: Date(),
            released: isoDay(daysAgo: 3),
            isUpNext: true
        )
        let inProgress = makeSortItem(id: "resume", lastWatchedAt: Date())

        func opensDetails(_ action: ContinueWatchingSelectAction) -> [Bool] {
            [upcoming, airedNextUp, inProgress].map { action.opensDetails(for: $0) }
        }
        XCTAssertEqual(opensDetails(.stream), [false, false, false])
        XCTAssertEqual(opensDetails(.details), [true, true, true])
        XCTAssertEqual(opensDetails(.detailsForUpcoming), [true, false, false])
    }

    func testContinueWatchingSelectActionDefaultsToDetailsForUpcoming() {
        XCTAssertEqual(ContinueWatchingSelectAction.stored(nil), .detailsForUpcoming)
        XCTAssertEqual(ContinueWatchingSelectAction.stored("bogus"), .detailsForUpcoming)
        XCTAssertEqual(ContinueWatchingSelectAction.stored("Open Details"), .details)
        XCTAssertEqual(ContinueWatchingSelectAction.stored("Open Stream"), .stream)

        let suite = "ContinueWatchingSelectActionTests"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ContinueWatchingSelectAction.current(in: defaults), .detailsForUpcoming)
        defaults.set("Open Details", forKey: SettingsKey.continueWatchingSelectAction)
        XCTAssertEqual(ContinueWatchingSelectAction.current(in: defaults), .details)
    }

    func testContinueWatchingReleaseSortUsesExactReleaseDate() {
        let older = ContinueWatchingItem(
            meta: makeDatedMeta(id: "older", released: "2026-02-01"),
            streamUrl: "",
            position: 100,
            duration: 1_000,
            lastWatchedAt: Date()
        )
        let newer = ContinueWatchingItem(
            meta: makeDatedMeta(id: "newer", released: "2026-09-01"),
            streamUrl: "",
            position: 100,
            duration: 1_000,
            lastWatchedAt: Date().addingTimeInterval(-86_400)
        )

        let sorted = ContinueWatchingSortPolicy.sorted(
            [older, newer],
            preference: "Release order"
        )

        XCTAssertEqual(sorted.map(\.meta.id), ["newer", "older"])
    }

    private func makeDatedMeta(id: String, released: String) -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: id,
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: nil,
            tmdbId: nil,
            type: "movie",
            year: Int(released.prefix(4)),
            genres: nil,
            rating: nil,
            releaseInfo: released,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: released
        )
    }

    private func makeItem(meta: NuvioMeta, season: Int?, episode: Int?) -> ContinueWatchingItem {
        ContinueWatchingItem(
            meta: meta,
            streamUrl: "",
            position: 360,
            duration: 3_000,
            lastWatchedAt: Date(),
            season: season,
            episode: episode
        )
    }

    private func makeSeries() -> NuvioMeta {
        makeMeta(id: "tt-dismiss-series", type: "series", videos: [
            NuvioVideo(id: "tt-dismiss-series:1:1", title: "One", season: 1, episode: 1, thumbnail: nil, overview: nil, released: nil, rating: nil),
            NuvioVideo(id: "tt-dismiss-series:1:2", title: "Two", season: 1, episode: 2, thumbnail: nil, overview: nil, released: nil, rating: nil),
        ])
    }

    private func makeMovie() -> NuvioMeta {
        makeMeta(id: "tt-dismiss-movie", type: "movie", videos: nil)
    }

    private func makeMeta(id: String, type: String, videos: [NuvioVideo]?) -> NuvioMeta {
        NuvioMeta(
            id: id,
            name: "Dismiss Test",
            description: nil,
            posterUrl: nil,
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: id,
            tmdbId: nil,
            type: type,
            year: nil,
            genres: nil,
            rating: nil,
            releaseInfo: nil,
            runtime: nil,
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            videos: videos
        )
    }

    // MARK: - Expired Stream & Resume Protection Tests

    func testLastPlaybackStreamStoreRemoveEvictsEntry() {
        let metaId = "tt-expired-stream-test"
        LastPlaybackStreamStore.save(
            metaId: metaId,
            url: "https://expired.example.com/stream.m3u8",
            httpHeaders: ["Authorization": "Bearer expired"],
            season: 1,
            episode: 3
        )
        XCTAssertNotNil(LastPlaybackStreamStore.load(metaId: metaId, season: 1, episode: 3))

        LastPlaybackStreamStore.remove(metaId: metaId, season: 1, episode: 3)
        XCTAssertNil(LastPlaybackStreamStore.load(metaId: metaId, season: 1, episode: 3))
    }

    func testLastPlaybackStreamStoreTTLExpiredRemoteStreamReturnsNil() {
        let metaId = "tt-ttl-stream-test"
        let savedDate = Date(timeIntervalSince1970: 1000)
        LastPlaybackStreamStore.save(
            metaId: metaId,
            url: "https://debrid.example.com/stream.mkv",
            httpHeaders: [:],
            season: 2,
            episode: 5,
            savedAt: savedDate
        )

        // Loading within TTL (1 hour later) returns the stream
        let freshDate = savedDate.addingTimeInterval(3600)
        let freshLoad = LastPlaybackStreamStore.load(metaId: metaId, season: 2, episode: 5, now: freshDate, customTTL: LastPlaybackStreamStore.remoteStreamTTL)
        XCTAssertNotNil(freshLoad)
        XCTAssertEqual(freshLoad?.url, "https://debrid.example.com/stream.mkv")

        // Loading past TTL (3 hours later) returns nil and evicts the entry
        let expiredDate = savedDate.addingTimeInterval(10800)
        let expiredLoad = LastPlaybackStreamStore.load(metaId: metaId, season: 2, episode: 5, now: expiredDate, customTTL: LastPlaybackStreamStore.remoteStreamTTL)
        XCTAssertNil(expiredLoad)

        // Subsequent lookup even at fresh time is now nil because it was evicted
        XCTAssertNil(LastPlaybackStreamStore.load(metaId: metaId, season: 2, episode: 5, now: freshDate, customTTL: LastPlaybackStreamStore.remoteStreamTTL))
    }

    func testLastPlaybackStreamStoreLocalStreamsDoNotExpire() {
        let metaId = "tt-local-stream-test"
        let savedDate = Date(timeIntervalSince1970: 1000)
        LastPlaybackStreamStore.save(
            metaId: metaId,
            url: "smb://192.168.1.50/share/movie.mkv",
            httpHeaders: [:],
            season: nil,
            episode: nil,
            savedAt: savedDate
        )

        // 24 hours later, local stream is still valid
        let nextDay = savedDate.addingTimeInterval(86400)
        let loaded = LastPlaybackStreamStore.load(metaId: metaId, season: nil, episode: nil, now: nextDay)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.url, "smb://192.168.1.50/share/movie.mkv")
    }

    @MainActor
    func testTraktAndSimklContinueWatchingCheckpointsPreserveResumePosition() async {
        let series = makeSeries()
        TraktProgressService.recordLocalPlayback(
            meta: series,
            position: 780, // 13 minutes in (27 min left of 40m)
            duration: 2400,
            season: 1,
            episode: 1,
            source: .trakt,
            notify: false
        )

        let resolved = TraktProgressService.currentContinueWatchingItem(for: series, source: .trakt)
        XCTAssertNotNil(resolved)
        XCTAssertEqual(resolved?.position, 780)
        XCTAssertEqual(resolved?.duration, 2400)
        XCTAssertEqual(resolved?.remainingText, "27m left")

        // Simkl progress record
        TraktProgressService.recordLocalPlayback(
            meta: series,
            position: 1200, // 20 min in (20 min left of 40m)
            duration: 2400,
            season: 1,
            episode: 2,
            source: .simkl,
            notify: false
        )

        let resolvedSimkl = TraktProgressService.currentContinueWatchingItem(for: series, source: .simkl)
        XCTAssertNotNil(resolvedSimkl)
        XCTAssertEqual(resolvedSimkl?.position, 1200)
        XCTAssertEqual(resolvedSimkl?.duration, 2400)
        XCTAssertEqual(resolvedSimkl?.remainingText, "20m left")
    }

    @MainActor
    func testNowPlayingArtworkResolutionForMoviesAndEpisodes() {
        let coordinator = PlaybackSessionCoordinator(aetherControllerFactory: { nil }, engineSettingProvider: { "AetherEngine" }, loadDispatcher: { _, _, _ in })
        let model = PlayerViewModel(sessionCoordinator: coordinator)

        // 1. Movie with poster and backdrop prefers poster
        let movie = NuvioMeta(
            id: "tt1375666",
            name: "Inception",
            description: "A thief who steals corporate secrets...",
            posterUrl: "https://image.tmdb.org/t/p/w500/poster.jpg",
            backgroundUrl: "https://image.tmdb.org/t/p/w1280/backdrop.jpg",
            logoUrl: nil,
            imdbId: "tt1375666",
            tmdbId: 27205,
            type: "movie",
            year: 2010,
            genres: ["Action", "Sci-Fi"],
            rating: 8.8,
            releaseInfo: "2010",
            runtime: "148 min",
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            status: nil,
            videos: nil,
            trailerYtIds: nil,
            externalRatings: nil,
            posterShape: nil
        )
        let movieArtwork = model.resolveArtworkURL(for: movie, episode: nil, isTrailer: false)
        XCTAssertEqual(movieArtwork, URL(string: "https://image.tmdb.org/t/p/w500/poster.jpg"))

        // 2. Series episode with thumbnail prefers episode thumbnail
        let ep1 = NuvioVideo(
            id: "tt0903747:1:1",
            title: "Pilot",
            season: 1,
            episode: 1,
            thumbnail: "https://image.tmdb.org/t/p/w500/ep1_thumb.jpg",
            overview: "A high school chemistry teacher...",
            released: "2008-01-20",
            rating: "9.0"
        )
        let series = NuvioMeta(
            id: "tt0903747",
            name: "Breaking Bad",
            description: "A chemistry teacher diagnosed with inoperable lung cancer...",
            posterUrl: "https://image.tmdb.org/t/p/w500/series_poster.jpg",
            backgroundUrl: "https://image.tmdb.org/t/p/w1280/series_backdrop.jpg",
            logoUrl: nil,
            imdbId: "tt0903747",
            tmdbId: 1396,
            type: "series",
            year: 2008,
            genres: ["Drama", "Crime"],
            rating: 9.5,
            releaseInfo: "2008-2013",
            runtime: "47 min",
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil,
            status: "Ended",
            videos: [ep1],
            trailerYtIds: nil,
            externalRatings: nil,
            posterShape: nil
        )
        let ep1Artwork = model.resolveArtworkURL(for: series, episode: ep1, isTrailer: false)
        XCTAssertEqual(ep1Artwork, URL(string: "https://image.tmdb.org/t/p/w500/ep1_thumb.jpg"))

        // 3. Series episode without thumbnail falls back to series background
        let ep2NoThumb = NuvioVideo(
            id: "tt0903747:1:2",
            title: "Cat's in the Bag...",
            season: 1,
            episode: 2,
            thumbnail: nil,
            overview: nil,
            released: nil,
            rating: nil
        )
        let ep2Artwork = model.resolveArtworkURL(for: series, episode: ep2NoThumb, isTrailer: false)
        XCTAssertEqual(ep2Artwork, URL(string: "https://image.tmdb.org/t/p/w1280/series_backdrop.jpg"))

        // 4. Trailer uses movie poster/backdrop
        let trailerArtwork = model.resolveArtworkURL(for: movie, episode: nil, isTrailer: true)
        XCTAssertEqual(trailerArtwork, URL(string: "https://image.tmdb.org/t/p/w500/poster.jpg"))
    }
}

final class LibraryStoreSyncTests: XCTestCase {
    private let profileId = "library-store-sync-\(UUID().uuidString)"
    private var previousActiveProfileId: String?
    private var additionalProfileIds: [String] = []

    override func setUp() {
        super.setUp()
        previousActiveProfileId = LibraryStore.activeProfileId
        LibraryStore.setActiveProfile(profileId)
        LibraryStore.eraseProfile(profileId)
    }

    override func tearDown() {
        for profileId in additionalProfileIds {
            LibraryStore.eraseProfile(profileId)
        }
        LibraryStore.eraseProfile(profileId)
        LibraryStore.setActiveProfile(previousActiveProfileId)
        super.tearDown()
    }

    func testLastLocalRemovalPushesAnEmptySnapshotAndSurvivesStalePull() {
        let removed = makeItem("tt-library-removed")
        LibraryStore.replaceAll([removed])
        let stalePullContext = LibraryStore.capturePullContext(profileId: profileId)

        LibraryStore.remove(metaId: removed.meta.id, type: removed.meta.type)

        let push = LibraryStore.capturePushSnapshot(profileId: profileId)
        XCTAssertTrue(push.items.isEmpty)
        XCTAssertNotNil(push.pendingMutationTokens["movie:tt-library-removed"])
        XCTAssertTrue(LibraryStore.reconcileRemote([removed], context: stalePullContext))
        XCTAssertTrue(
            LibraryStore.items().isEmpty,
            "a stale full snapshot must not restore a locally removed title"
        )
    }

    func testRemoteSnapshotDeletesRowsAndAnEmptySnapshotClearsLastRow() {
        let first = makeItem("tt-library-first")
        let second = makeItem("tt-library-second")
        LibraryStore.replaceAll([first, second])

        let partialContext = LibraryStore.capturePullContext(profileId: profileId)
        XCTAssertTrue(LibraryStore.reconcileRemote([second], context: partialContext))
        XCTAssertEqual(LibraryStore.items().map(\.meta.id), [second.meta.id])

        let emptyContext = LibraryStore.capturePullContext(profileId: profileId)
        XCTAssertTrue(LibraryStore.reconcileRemote([], context: emptyContext))
        XCTAssertTrue(LibraryStore.items().isEmpty)
    }

    func testPendingLocalAddSurvivesAnEmptyRemoteSnapshot() {
        let pullContext = LibraryStore.capturePullContext(profileId: profileId)
        let added = makeMeta("tt-library-pending")
        LibraryStore.add(added)

        XCTAssertTrue(LibraryStore.reconcileRemote([], context: pullContext))
        XCTAssertEqual(LibraryStore.items().map(\.meta.id), [added.id])
        XCTAssertNotNil(
            LibraryStore.capturePushSnapshot(profileId: profileId)
                .pendingMutationTokens["movie:tt-library-pending"]
        )
    }

    func testLegacyRawArrayLoadsAsBaselineAndAcceptsAuthoritativeEmptySnapshot() throws {
        let legacyItem = makeItem("tt-library-legacy")
        let legacyData = try JSONEncoder().encode([legacyItem])
        XCTAssertTrue(
            LargePayloadStore.write(
                legacyData,
                key: "nuvio.tv.library.items.\(profileId)",
                directory: "LibraryStore"
            )
        )
        XCTAssertEqual(LibraryStore.items().map(\.meta.id), [legacyItem.meta.id])

        let pullContext = LibraryStore.capturePullContext(profileId: profileId)
        XCTAssertEqual(pullContext.acknowledgmentGeneration, 0)
        XCTAssertTrue(LibraryStore.reconcileRemote([], context: pullContext))
        XCTAssertTrue(LibraryStore.items().isEmpty)
    }

    func testPendingMutationSurvivesProfileSwitchAndReload() {
        let added = makeMeta("tt-library-persisted")
        LibraryStore.add(added)
        let pendingToken = LibraryStore.capturePushSnapshot(profileId: profileId)
            .pendingMutationTokens["movie:tt-library-persisted"]
        let otherProfileId = makeOtherProfileId()

        LibraryStore.setActiveProfile(otherProfileId)
        XCTAssertTrue(LibraryStore.items().isEmpty)
        LibraryStore.add(makeMeta("tt-library-other-profile"))

        LibraryStore.setActiveProfile(profileId)
        XCTAssertEqual(LibraryStore.items().map(\.meta.id), [added.id])
        XCTAssertEqual(
            LibraryStore.capturePushSnapshot(profileId: profileId)
                .pendingMutationTokens["movie:tt-library-persisted"],
            pendingToken
        )
    }

    func testAcknowledgedPushAllowsTheNextPullToApplyRemoteDeletion() {
        let added = makeMeta("tt-library-acknowledged")
        LibraryStore.add(added)
        let pushed = LibraryStore.capturePushSnapshot(profileId: profileId)
        XCTAssertTrue(LibraryStore.acknowledgePush(pushed))
        XCTAssertTrue(
            LibraryStore.capturePushSnapshot(profileId: profileId)
                .pendingMutationTokens.isEmpty
        )

        let postAckContext = LibraryStore.capturePullContext(profileId: profileId)
        XCTAssertGreaterThan(postAckContext.acknowledgmentGeneration, 0)
        XCTAssertTrue(LibraryStore.reconcileRemote([], context: postAckContext))
        XCTAssertTrue(LibraryStore.items().isEmpty)
    }

    func testEditDuringPushKeepsTheNewMutationPending() {
        let original = makeMeta("tt-library-edited", name: "Original")
        LibraryStore.add(original)
        let oldPush = LibraryStore.capturePushSnapshot(profileId: profileId)
        let oldToken = oldPush.pendingMutationTokens["movie:tt-library-edited"]

        LibraryStore.add(makeMeta("tt-library-edited", name: "Updated"))

        XCTAssertFalse(
            LibraryStore.acknowledgePush(oldPush),
            "a completed older push must not acknowledge a newer edit"
        )
        let retry = LibraryStore.capturePushSnapshot(profileId: profileId)
        XCTAssertNotEqual(retry.pendingMutationTokens["movie:tt-library-edited"], oldToken)
        XCTAssertEqual(LibraryStore.items().first?.meta.name, "Updated")
    }

    func testPreAckPullCannotResurrectAnAcknowledgedRemoval() {
        let removed = makeItem("tt-library-inflight")
        LibraryStore.replaceAll([removed])
        let oldPullContext = LibraryStore.capturePullContext(profileId: profileId)

        LibraryStore.remove(metaId: removed.meta.id, type: removed.meta.type)
        let push = LibraryStore.capturePushSnapshot(profileId: profileId)
        XCTAssertTrue(push.items.isEmpty)
        XCTAssertTrue(LibraryStore.acknowledgePush(push))

        XCTAssertTrue(LibraryStore.reconcileRemote([removed], context: oldPullContext))
        XCTAssertTrue(
            LibraryStore.items().isEmpty,
            "a pull started before the push acknowledgement must preserve its removal"
        )
    }

    func testPushAcknowledgementForInactiveProfileDoesNotChangeActiveProfile() {
        let activeItem = makeItem("tt-library-active")
        LibraryStore.replaceAll([activeItem])
        let otherProfileId = makeOtherProfileId()
        LibraryStore.setActiveProfile(otherProfileId)
        LibraryStore.eraseProfile(otherProfileId)
        LibraryStore.add(makeMeta("tt-library-inactive"))
        let inactivePush = LibraryStore.capturePushSnapshot(profileId: otherProfileId)

        LibraryStore.setActiveProfile(profileId)
        XCTAssertTrue(LibraryStore.acknowledgePush(inactivePush))
        XCTAssertEqual(LibraryStore.activeProfileId, profileId)
        XCTAssertEqual(LibraryStore.items().map(\.meta.id), [activeItem.meta.id])

        LibraryStore.setActiveProfile(otherProfileId)
        XCTAssertTrue(
            LibraryStore.capturePushSnapshot(profileId: otherProfileId)
                .pendingMutationTokens.isEmpty
        )
    }

    private func makeOtherProfileId() -> String {
        let id = "\(profileId)-other-\(UUID().uuidString)"
        additionalProfileIds.append(id)
        return id
    }

    private func makeItem(_ id: String) -> LibraryStoreItem {
        LibraryStoreItem(meta: makeMeta(id), addedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private func makeMeta(_ id: String, name: String? = nil) -> NuvioMeta {
        NuvioMeta(id: id, name: name ?? id, type: "movie")
    }

    @MainActor
    func testFallbackPreservesAlternateAudioAndSubtitlesOff() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }

        let request = PlaybackLoadRequest(videoURL: URL(string: "https://example.test/stream.mkv")!)
        coordinator.load(request)

        model.audioTracks = [
            AudioTrack(id: "0", name: "English", language: "en", isSelected: false),
            AudioTrack(id: "1", name: "Japanese", language: "ja", isSelected: true)
        ]
        model.subtitles = [
            SubtitleTrack(id: "off", name: "Off", language: "", isSelected: true),
            SubtitleTrack(id: "0", name: "English", language: "en", isSelected: false)
        ]

        model.selectAudio(model.audioTracks[1])
        model.selectSubtitle(model.subtitles[0])

        coordinator.handoffToMPV(reason: "Aether failed", resumeSeconds: 15.0)
        XCTAssertEqual(coordinator.activeBackend, .mpv)

        coordinator.mpvController.audioTracks = [
            PlaybackTrackInfo(index: 1, id: 1, type: "audio", title: "English", lang: "en", selected: true, externalFilename: ""),
            PlaybackTrackInfo(index: 2, id: 2, type: "audio", title: "Japanese", lang: "ja", selected: false, externalFilename: "")
        ]
        coordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 1, id: 10, type: "sub", title: "English", lang: "en", selected: true, externalFilename: "")
        ]

        model.syncTracks()

        let selectedAudio = model.audioTracks.first(where: { $0.isSelected })
        XCTAssertEqual(selectedAudio?.name, "Japanese")
        XCTAssertEqual(selectedAudio?.id, "2")

        let selectedSubtitle = model.subtitles.first(where: { $0.isSelected })
        XCTAssertEqual(selectedSubtitle?.id, "off")
    }

    @MainActor
    func testFallbackPreservesEmbeddedAndLateExternalSubtitlesWithoutDuplicates() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }

        let initialSub = NuvioSubtitle(url: "https://example.test/initial.srt", language: "en", label: "English Initial")
        let request = PlaybackLoadRequest(
            videoURL: URL(string: "https://example.test/stream.mkv")!,
            externalSubtitles: [initialSub]
        )
        coordinator.load(request)

        let lateSub = NuvioSubtitle(url: "https://example.test/late_spanish.srt", language: "es", label: "Spanish Late")
        model.mergeExternalSubtitles([initialSub, lateSub])

        XCTAssertTrue(model.availableExternalSubtitles.contains(where: { $0.url == lateSub.url }))

        model.selectExternalSubtitle(lateSub)

        coordinator.handoffToMPV(reason: "Fallback test", resumeSeconds: 30.0)

        let handoffRequest = try XCTUnwrap(coordinator.lastRequest)
        let subURLs = handoffRequest.externalSubtitles.map(\.url)
        XCTAssertEqual(Set(subURLs).count, subURLs.count, "External subtitles must not have duplicates")
        XCTAssertTrue(subURLs.contains(lateSub.url), "External subtitles fetched after loading must be included")
        XCTAssertTrue(subURLs.contains(initialSub.url))

        coordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 1, id: 5, type: "sub", title: "Spanish (Embedded)", lang: "es", selected: false, externalFilename: ""),
            PlaybackTrackInfo(index: 2, id: 6, type: "sub", title: "Spanish Late", lang: "es", selected: false, externalFilename: lateSub.url)
        ]

        model.syncTracks()

        let selectedSub = model.subtitles.first(where: { $0.isSelected })
        XCTAssertEqual(selectedSub?.externalFilename, lateSub.url)
        XCTAssertEqual(selectedSub?.id, "6")
    }

    @MainActor
    func testFallbackPreservesEmbeddedSubtitlesWithDifferentTrackIDs() throws {
        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }

        let request = PlaybackLoadRequest(videoURL: URL(string: "https://example.test/stream.mkv")!)
        coordinator.load(request)

        model.subtitles = [
            SubtitleTrack(id: "off", name: "Off", language: "", isSelected: false),
            SubtitleTrack(id: "0", name: "English", language: "en", isSelected: false),
            SubtitleTrack(id: "1", name: "Spanish", language: "es", isSelected: true)
        ]
        model.selectSubtitle(model.subtitles[2])

        coordinator.handoffToMPV(reason: "Fallback", resumeSeconds: 10.0)

        coordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 1, id: 1, type: "sub", title: "French", lang: "fr", selected: true, externalFilename: ""),
            PlaybackTrackInfo(index: 2, id: 7, type: "sub", title: "Spanish", lang: "es", selected: false, externalFilename: "")
        ]

        model.syncTracks()

        let selectedSub = model.subtitles.first(where: { $0.isSelected })
        XCTAssertEqual(selectedSub?.name, "Spanish")
        XCTAssertEqual(selectedSub?.id, "7")
    }

    @MainActor
    func testLateExternalEnglishSubtitlesBeforeAudioTracksAreSelectedWhenForeignAudioArrives() throws {
        let savedSubtitleLanguages = ProfileSettings.current.string(forKey: SettingsKey.subtitleLanguages)
        let savedAudioLanguage = ProfileSettings.current.string(forKey: SettingsKey.audioLanguage)
        let savedSmartMatching = ProfileSettings.current.object(forKey: SettingsKey.smartSubtitleMatching)
        let savedForcedSubtitles = ProfileSettings.current.object(forKey: SettingsKey.forcedSubtitles)
        let savedPreferExternal = ProfileSettings.current.object(forKey: SettingsKey.preferExternalSubtitles)
        addTeardownBlock {
            if let savedSubtitleLanguages {
                ProfileSettings.current.set(savedSubtitleLanguages, forKey: SettingsKey.subtitleLanguages)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.subtitleLanguages)
            }
            if let savedAudioLanguage {
                ProfileSettings.current.set(savedAudioLanguage, forKey: SettingsKey.audioLanguage)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.audioLanguage)
            }
            if let savedSmartMatching {
                ProfileSettings.current.set(savedSmartMatching, forKey: SettingsKey.smartSubtitleMatching)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.smartSubtitleMatching)
            }
            if let savedForcedSubtitles {
                ProfileSettings.current.set(savedForcedSubtitles, forKey: SettingsKey.forcedSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.forcedSubtitles)
            }
            if let savedPreferExternal {
                ProfileSettings.current.set(savedPreferExternal, forKey: SettingsKey.preferExternalSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.preferExternalSubtitles)
            }
        }

        ProfileSettings.current.set(SubtitleLanguagePreferences.encode(["English"]), forKey: SettingsKey.subtitleLanguages)
        ProfileSettings.current.set("English", forKey: SettingsKey.audioLanguage)
        ProfileSettings.current.set(true, forKey: SettingsKey.smartSubtitleMatching)
        ProfileSettings.current.set(true, forKey: SettingsKey.forcedSubtitles)
        ProfileSettings.current.set(false, forKey: SettingsKey.preferExternalSubtitles)

        let coordinator = PlaybackSessionCoordinator(
            aetherControllerFactory: { nil },
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/early-ext-before-audio.mkv")!))
        model.activeMeta = NuvioMeta(id: "tt-early-ext", name: "Early Ext", type: "movie")

        // External subtitles arrive before the demuxer publishes audio tracks.
        let englishAddon = NuvioSubtitle(url: "https://example.test/en.srt", language: "eng", label: "English")
        model.mergeExternalSubtitles([englishAddon])

        // Demuxer opens with Japanese audio and only a non-English embedded subtitle.
        coordinator.mpvController.audioTracks = [
            PlaybackTrackInfo(index: 0, id: 1, type: "audio", title: "Japanese", lang: "jpn", selected: true, externalFilename: "")
        ]
        coordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 0, id: 2, type: "sub", title: "Spanish", lang: "spa", selected: false, externalFilename: "")
        ]

        // Running preference matching must pick up the already-fetched English external subtitle instead of locking to Off.
        model.syncTracks()

        XCTAssertTrue(model.isExternalSubtitleSelected(englishAddon))
        XCTAssertTrue(model.pendingExternalSubtitles.contains(where: { $0.url == englishAddon.url }))
    }

    @MainActor
    func testHandoffBeforeSubtitleSelectionDoesNotLockMPVToOff() throws {
        let savedSubtitleLanguages = ProfileSettings.current.string(forKey: SettingsKey.subtitleLanguages)
        let savedAudioLanguage = ProfileSettings.current.string(forKey: SettingsKey.audioLanguage)
        let savedSmartMatching = ProfileSettings.current.object(forKey: SettingsKey.smartSubtitleMatching)
        let savedForcedSubtitles = ProfileSettings.current.object(forKey: SettingsKey.forcedSubtitles)
        addTeardownBlock {
            if let savedSubtitleLanguages {
                ProfileSettings.current.set(savedSubtitleLanguages, forKey: SettingsKey.subtitleLanguages)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.subtitleLanguages)
            }
            if let savedAudioLanguage {
                ProfileSettings.current.set(savedAudioLanguage, forKey: SettingsKey.audioLanguage)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.audioLanguage)
            }
            if let savedSmartMatching {
                ProfileSettings.current.set(savedSmartMatching, forKey: SettingsKey.smartSubtitleMatching)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.smartSubtitleMatching)
            }
            if let savedForcedSubtitles {
                ProfileSettings.current.set(savedForcedSubtitles, forKey: SettingsKey.forcedSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.forcedSubtitles)
            }
        }

        ProfileSettings.current.set(SubtitleLanguagePreferences.encode(["English"]), forKey: SettingsKey.subtitleLanguages)
        ProfileSettings.current.set("Japanese", forKey: SettingsKey.audioLanguage)
        ProfileSettings.current.set(true, forKey: SettingsKey.smartSubtitleMatching)
        ProfileSettings.current.set(false, forKey: SettingsKey.forcedSubtitles)

        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/handoff-no-sub.mkv")!))
        model.subtitles = [SubtitleTrack(id: "off", name: "Off", language: "", isSelected: true)]

        coordinator.handoffToMPV(reason: "Fallback before sub selection", resumeSeconds: 0)

        coordinator.mpvController.audioTracks = [
            PlaybackTrackInfo(index: 0, id: 1, type: "audio", title: "Japanese", lang: "jpn", selected: true, externalFilename: "")
        ]
        coordinator.mpvController.subtitleTracks = [
            PlaybackTrackInfo(index: 0, id: 2, type: "sub", title: "English", lang: "eng", selected: false, externalFilename: "")
        ]

        model.syncTracks()

        XCTAssertEqual(model.subtitles.first(where: { $0.isSelected })?.id, "2")
    }

    @MainActor
    func testFailedExternalSubtitleFallsBackToNextCandidate() throws {
        let savedSubtitleLanguages = ProfileSettings.current.string(forKey: SettingsKey.subtitleLanguages)
        let savedSmartMatching = ProfileSettings.current.object(forKey: SettingsKey.smartSubtitleMatching)
        let savedForcedSubtitles = ProfileSettings.current.object(forKey: SettingsKey.forcedSubtitles)
        addTeardownBlock {
            if let savedSubtitleLanguages {
                ProfileSettings.current.set(savedSubtitleLanguages, forKey: SettingsKey.subtitleLanguages)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.subtitleLanguages)
            }
            if let savedSmartMatching {
                ProfileSettings.current.set(savedSmartMatching, forKey: SettingsKey.smartSubtitleMatching)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.smartSubtitleMatching)
            }
            if let savedForcedSubtitles {
                ProfileSettings.current.set(savedForcedSubtitles, forKey: SettingsKey.forcedSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.forcedSubtitles)
            }
        }

        ProfileSettings.current.set(SubtitleLanguagePreferences.encode(["English"]), forKey: SettingsKey.subtitleLanguages)
        ProfileSettings.current.set(true, forKey: SettingsKey.smartSubtitleMatching)
        ProfileSettings.current.set(false, forKey: SettingsKey.forcedSubtitles)

        let coordinator = PlaybackSessionCoordinator(aetherControllerFactory: { nil })
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }

        let badSub = NuvioSubtitle(url: "https://example.test/broken.srt", language: "eng", label: "English 1")
        let goodSub = NuvioSubtitle(url: "https://example.test/working.srt", language: "eng", label: "English 2")
        model.audioTracks = [AudioTrack(id: "1", name: "Japanese", language: "jpn", isSelected: true)]
        model.subtitles = [SubtitleTrack(id: "off", name: "Off", language: "", isSelected: true)]
        model.mergeExternalSubtitles([badSub, goodSub])
        XCTAssertTrue(model.isExternalSubtitleSelected(badSub))

        model.handleExternalSubtitleLoadFailed(badSub.url)

        XCTAssertTrue(model.failedExternalSubtitleURLs.contains(badSub.url))
        XCTAssertFalse(model.isExternalSubtitleSelected(badSub))
        XCTAssertTrue(model.isExternalSubtitleSelected(goodSub))
    }

    @MainActor
    func testPreferExternalSubtitlesChoosesExternalOverEmbeddedOfSameLanguage() throws {
        let savedSubtitleLanguages = ProfileSettings.current.string(forKey: SettingsKey.subtitleLanguages)
        let savedSmartMatching = ProfileSettings.current.object(forKey: SettingsKey.smartSubtitleMatching)
        let savedForcedSubtitles = ProfileSettings.current.object(forKey: SettingsKey.forcedSubtitles)
        let savedPreferExternal = ProfileSettings.current.object(forKey: SettingsKey.preferExternalSubtitles)
        addTeardownBlock {
            if let savedSubtitleLanguages {
                ProfileSettings.current.set(savedSubtitleLanguages, forKey: SettingsKey.subtitleLanguages)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.subtitleLanguages)
            }
            if let savedSmartMatching {
                ProfileSettings.current.set(savedSmartMatching, forKey: SettingsKey.smartSubtitleMatching)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.smartSubtitleMatching)
            }
            if let savedForcedSubtitles {
                ProfileSettings.current.set(savedForcedSubtitles, forKey: SettingsKey.forcedSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.forcedSubtitles)
            }
            if let savedPreferExternal {
                ProfileSettings.current.set(savedPreferExternal, forKey: SettingsKey.preferExternalSubtitles)
            } else {
                ProfileSettings.current.removeObject(forKey: SettingsKey.preferExternalSubtitles)
            }
        }

        ProfileSettings.current.set(SubtitleLanguagePreferences.encode(["English"]), forKey: SettingsKey.subtitleLanguages)
        ProfileSettings.current.set(true, forKey: SettingsKey.smartSubtitleMatching)
        ProfileSettings.current.set(false, forKey: SettingsKey.forcedSubtitles)
        ProfileSettings.current.set(true, forKey: SettingsKey.preferExternalSubtitles)

        let fileEnglish = SubtitleTrack(id: "2", name: "English", language: "eng", isSelected: true)
        let extEnglish = NuvioSubtitle(url: "https://example.test/ext-en.srt", language: "eng", label: "English")

        XCTAssertEqual(
            PlayerViewModel.betterRankedAddonSubtitle(
                selected: fileEnglish,
                available: [extEnglish],
                onTheirWay: [],
                preferredLanguages: ["English"],
                preferExternal: true
            )?.url,
            extEnglish.url
        )

        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            aetherControllerFactory: { aether },
            engineSettingProvider: { "Auto" },
            loadDispatcher: { _, _, _ in }
        )
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }
        coordinator.load(PlaybackLoadRequest(videoURL: URL(string: "https://example.test/prefer-external.mkv")!))
        model.activeMeta = NuvioMeta(id: "tt-prefer-ext", name: "Prefer Ext", type: "movie")
        model.audioTracks = [AudioTrack(id: "1", name: "Japanese", language: "jpn", isSelected: true)]
        model.subtitles = [SubtitleTrack(id: "off", name: "Off", language: "", isSelected: false), fileEnglish]

        model.mergeExternalSubtitles([extEnglish])
        XCTAssertTrue(model.isExternalSubtitleSelected(extEnglish))

        let reg = AetherExternalSubtitleRegistration.make(subtitles: [extEnglish])
        XCTAssertEqual(
            reg.preferredInitialTrackID(
                for: ["English"],
                preferExternalSubtitles: true,
                preferredAudioLanguages: ["Japanese"]
            ),
            AetherEngine.externalSubtitleTrackIDBase
        )
        XCTAssertNil(
            reg.preferredInitialTrackID(
                for: ["English"],
                preferExternalSubtitles: false,
                preferredAudioLanguages: ["Japanese"]
            )
        )
    }
}
