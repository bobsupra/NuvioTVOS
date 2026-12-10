import Combine
import XCTest
import AetherEngine
@testable import NuvioTV

/// Pins the playback defaults and hot-path rules that keep an A15 Apple TV on the native
/// AVPlayer route with headroom over real time.
final class PlaybackPerformanceDefaultsTests: XCTestCase {
    /// Spatial Audio and Upscaling remain enabled by default; disabling upscaling still routes off the software host.
    func testUpscalingAndSpatialAudioDefaultEnabled() {
        XCTAssertTrue(AetherPlaybackController.defaultUpscalingEnabled)
        XCTAssertTrue(SpatialAudioSettings.defaultEnabled)

        let enabledByDefault = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: nil,
            lowResEnabled: AetherPlaybackController.defaultUpscalingEnabled,
            isAnime: false
        )
        XCTAssertTrue(enabledByDefault.upscalesLowResolutionVideo)
        XCTAssertTrue(enabledByDefault.upscalesFullHDVideo)

        let disabled = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "smart", lowResEnabled: false, isAnime: false
        )
        XCTAssertFalse(disabled.upscalesLowResolutionVideo)
        XCTAssertFalse(disabled.upscalesFullHDVideo)

        let autoConfig = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "smart", lowResEnabled: true, isAnime: false
        )
        let metalOnlyConfig = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "automatic", lowResEnabled: true, isAnime: false
        )
        let lineArtConfig = AetherPlaybackController.resolvedUpscaleConfiguration(
            choice: "lineArt", lowResEnabled: true, isAnime: true
        )

        // Eligible live SDR preview streams bypass zero-reconnect handoff so fullscreen builds the upscale stage.
        XCTAssertTrue(
            AetherPlaybackController.shouldBypassLivePreviewHandoffForUpscale(
                config: autoConfig,
                hasActiveUpscale: false,
                sourceVideoFormat: .sdr,
                sourceDVProfile: nil,
                sourceWidth: 1920,
                sourceHeight: 1080
            )
        )
        XCTAssertTrue(
            AetherPlaybackController.shouldBypassLivePreviewHandoffForUpscale(
                config: metalOnlyConfig,
                hasActiveUpscale: false,
                sourceVideoFormat: .sdr,
                sourceDVProfile: nil,
                sourceWidth: 1280,
                sourceHeight: 720
            )
        )
        XCTAssertTrue(
            AetherPlaybackController.shouldBypassLivePreviewHandoffForUpscale(
                config: lineArtConfig,
                hasActiveUpscale: false,
                sourceVideoFormat: .sdr,
                sourceDVProfile: nil,
                sourceWidth: 1920,
                sourceHeight: 1080
            )
        )

        // Non-upscalable or disabled cases keep the zero-reconnect live preview handoff.
        XCTAssertFalse(
            AetherPlaybackController.shouldBypassLivePreviewHandoffForUpscale(
                config: disabled,
                hasActiveUpscale: false,
                sourceVideoFormat: .sdr,
                sourceDVProfile: nil,
                sourceWidth: 1280,
                sourceHeight: 720
            )
        )
        XCTAssertFalse(
            AetherPlaybackController.shouldBypassLivePreviewHandoffForUpscale(
                config: autoConfig,
                hasActiveUpscale: true,
                sourceVideoFormat: .sdr,
                sourceDVProfile: nil,
                sourceWidth: 1280,
                sourceHeight: 720
            )
        )
        XCTAssertFalse(
            AetherPlaybackController.shouldBypassLivePreviewHandoffForUpscale(
                config: autoConfig,
                hasActiveUpscale: false,
                sourceVideoFormat: .hdr10,
                sourceDVProfile: nil,
                sourceWidth: 1920,
                sourceHeight: 1080
            )
        )
        XCTAssertFalse(
            AetherPlaybackController.shouldBypassLivePreviewHandoffForUpscale(
                config: autoConfig,
                hasActiveUpscale: false,
                sourceVideoFormat: .sdr,
                sourceDVProfile: 8,
                sourceWidth: 1920,
                sourceHeight: 1080
            )
        )
        XCTAssertFalse(
            AetherPlaybackController.shouldBypassLivePreviewHandoffForUpscale(
                config: autoConfig,
                hasActiveUpscale: false,
                sourceVideoFormat: .sdr,
                sourceDVProfile: nil,
                sourceWidth: 3840,
                sourceHeight: 2160
            )
        )
        XCTAssertFalse(
            AetherPlaybackController.shouldBypassLivePreviewHandoffForUpscale(
                config: metalOnlyConfig,
                hasActiveUpscale: false,
                sourceVideoFormat: .sdr,
                sourceDVProfile: nil,
                sourceWidth: 1920,
                sourceHeight: 1080
            )
        )
        XCTAssertFalse(
            AetherPlaybackController.shouldBypassLivePreviewHandoffForUpscale(
                config: autoConfig,
                hasActiveUpscale: false,
                sourceVideoFormat: .sdr,
                sourceDVProfile: nil,
                sourceWidth: 0,
                sourceHeight: 0
            )
        )
    }

    func testSessionCacheBudgetFollowsTheForwardWindow() {
        let mib = 1024 * 1024
        // The engine's own sizing covers its default window.
        XCTAssertNil(AetherPlaybackController.resolvedSessionCacheByteBudget(forwardBufferSegments: 4))
        XCTAssertNil(AetherPlaybackController.resolvedSessionCacheByteBudget(forwardBufferSegments: 10))
        XCTAssertEqual(AetherPlaybackController.resolvedSessionCacheByteBudget(forwardBufferSegments: 18), 720 * mib)
        XCTAssertEqual(AetherPlaybackController.resolvedSessionCacheByteBudget(forwardBufferSegments: 25), 1000 * mib)
        XCTAssertEqual(AetherPlaybackController.resolvedSessionCacheByteBudget(forwardBufferSegments: 2700), 1024 * mib)
        // Below this much free space the engine fails segment writes, so it stays small.
        XCTAssertEqual(AetherPlaybackController.sessionCacheFreeReserveBytes, 512 * mib)
    }

    func testLocalPlaybackCacheDisablesHeldSourceConnection() {
        XCTAssertFalse(
            AetherPlaybackController.usesHeldSourceConnection(
                isLocalPlaybackCache: true, isRemote: false, isUsenetStream: false
            )
        )
        XCTAssertFalse(
            AetherPlaybackController.usesHeldSourceConnection(
                isLocalPlaybackCache: true, isRemote: true, isUsenetStream: false
            )
        )
        XCTAssertTrue(
            AetherPlaybackController.usesHeldSourceConnection(
                isLocalPlaybackCache: false, isRemote: true, isUsenetStream: false
            )
        )
        XCTAssertTrue(
            AetherPlaybackController.usesHeldSourceConnection(
                isLocalPlaybackCache: false, isRemote: false, isUsenetStream: true
            )
        )
        XCTAssertTrue(
            AetherPlaybackController.usesHeldSourceConnection(
                isLocalPlaybackCache: false, isRemote: false, isUsenetStream: false, isTorrentStream: true
            )
        )
    }

    @MainActor
    func testSubtitleOverlayPublishesOnCueBoundariesNotClockTicks() {
        let state = AetherSubtitleOverlayState()
        var publishes = 0
        let observation = state.objectWillChange.sink { publishes += 1 }
        defer { observation.cancel() }

        state.updateCues([
            SubtitleCue(id: 1, startTime: 10, endTime: 12, body: .text("first")),
            SubtitleCue(id: 2, startTime: 11, endTime: 13, body: .text("second"))
        ])
        let afterCues = publishes

        // Fourteen seconds of the engine's 10 Hz clock cross four cue boundaries.
        for tick in 0...140 { state.updateSourceTime(Double(tick) / 10) }
        XCTAssertEqual(publishes - afterCues, 4)
        XCTAssertEqual(state.sourceTime, 14)

        // A delay change moves the evaluation time, so it redraws once.
        state.updateSourceTime(11.5)
        let beforeDelay = publishes
        state.updateSubtitleDelay(5)
        XCTAssertEqual(publishes, beforeDelay + 1)
        state.updateSubtitleDelay(5)
        XCTAssertEqual(publishes, beforeDelay + 1)
    }

    /// The player repeats one save every few seconds; repeats inside the window are skipped, and
    /// nothing else about the store may change because of it.
    func testRepeatedLastPlaybackSaveStillReadsBackAndRemoveStillEvicts() {
        let metaId = "tt-perf-\(UUID().uuidString)"
        let url = "https://192.168.1.10/video.mkv"

        LastPlaybackStreamStore.save(metaId: metaId, url: url, season: 1, episode: 2)
        LastPlaybackStreamStore.save(metaId: metaId, url: url, season: 1, episode: 2)
        XCTAssertEqual(LastPlaybackStreamStore.load(metaId: metaId, season: 1, episode: 2)?.url, url)

        LastPlaybackStreamStore.remove(metaId: metaId, season: 1, episode: 2)
        XCTAssertNil(LastPlaybackStreamStore.load(metaId: metaId, season: 1, episode: 2))

        // A save after a removal is written even though the same record was saved a moment ago.
        LastPlaybackStreamStore.save(metaId: metaId, url: url, season: 1, episode: 2)
        XCTAssertEqual(LastPlaybackStreamStore.load(metaId: metaId, season: 1, episode: 2)?.url, url)

        // A different link for the same title replaces the record at once.
        let other = "https://192.168.1.10/other.mkv"
        LastPlaybackStreamStore.save(metaId: metaId, url: other, season: 1, episode: 2)
        XCTAssertEqual(LastPlaybackStreamStore.load(metaId: metaId, season: 1, episode: 2)?.url, other)

        // So does the same link played from another source, or from none.
        LastPlaybackStreamStore.save(metaId: metaId, url: other, sourceID: "source-a", season: 1, episode: 2)
        XCTAssertEqual(LastPlaybackStreamStore.sourceID(metaId: metaId, season: 1, episode: 2), "source-a")
        LastPlaybackStreamStore.save(metaId: metaId, url: other, season: 1, episode: 2)
        XCTAssertNil(LastPlaybackStreamStore.sourceID(metaId: metaId, season: 1, episode: 2))

        LastPlaybackStreamStore.remove(metaId: metaId, season: 1, episode: 2)
    }
}
