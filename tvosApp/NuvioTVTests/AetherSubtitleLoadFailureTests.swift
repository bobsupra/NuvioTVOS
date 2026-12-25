import AetherEngine
import Combine
import XCTest
@testable import NuvioTV

@MainActor
final class AetherSubtitleLoadFailureTests: XCTestCase {
    private func track(id: Int = 100_000, codec: String = "subrip", isExternal: Bool = true, isNative: Bool = false) -> TrackInfo {
        TrackInfo(id: id, name: "English", codec: codec, language: "en", isDefault: false,
                  isExternal: isExternal, isNativelyRenderedSubtitle: isNative)
    }

    private func failed(_ track: TrackInfo?, isLoading: Bool = false, hasCues: Bool = false, hasASSHeader: Bool = false,
                        route: VideoRoute = .loopback, sidecar: String = "https://subs.test/1") -> Bool {
        AetherPlaybackController.externalSubtitleLoadFailed(
            isLoadingSubtitles: isLoading, activeTrack: track, sidecarURL: URL(string: sidecar),
            mediaURL: URL(string: "http://plex.test:32400/library/parts/1/film.mkv"),
            hasCues: hasCues, hasASSHeader: hasASSHeader, videoRoute: route)
    }

    func testOnlyAnIdleExternalTextTrackWithNothingToDrawHasFailed() {
        for codec in ["subrip", "ass", "webvtt"] { XCTAssertTrue(failed(track(codec: codec)), codec) }
        XCTAssertFalse(failed(track(), hasCues: true), "It loaded")
        XCTAssertFalse(failed(track(codec: "ass"), hasASSHeader: true), "An ASS file can hold styles and no line")
        XCTAssertFalse(failed(track(), isLoading: true), "A newer pick is loading")
        XCTAssertFalse(failed(nil), "Subtitles were turned off meanwhile")
        XCTAssertFalse(failed(track(id: 3, isExternal: false)), "An embedded track took over")
        XCTAssertFalse(failed(track(codec: "pgssub")), "Picture subtitles arrive after the load")
        XCTAssertFalse(failed(track(isNative: true)), "AVPlayer draws it")
        XCTAssertFalse(failed(track(), route: .remoteBypass), "AVPlayer draws a declared sidecar there")
        XCTAssertFalse(failed(track(), sidecar: "http://plex.test:32400/library/streams/7"), "Plex may serve pictures there")
    }

    func testOnlyTheSidecarThatFailedIsReportedAndUnregistered() async throws {
        let controller = try XCTUnwrap(AetherPlaybackController())
        // The engine is only observed once the view exists.
        controller.loadViewIfNeeded()
        let good = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).srt")
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).srt")
        try Data("1\n00:00:01,000 --> 00:00:02,000\nTest subtitle\n".utf8).write(to: good)
        defer {
            controller.destroyPlayer()
            try? FileManager.default.removeItem(at: good)
        }
        var reported: [String] = []
        let failure = expectation(description: "The failed sidecar reaches the handler")
        controller.onExternalSubtitleLoadFailed = { url in
            reported.append(url)
            failure.fulfill()
        }
        // Subscribed after the controller, so its own check of this load has already run.
        let loaded = expectation(description: "The first sidecar finished loading")
        let observer = controller.engine.$isLoadingSubtitles
            .removeDuplicates().dropFirst().filter { !$0 }.first().receive(on: DispatchQueue.main)
            .sink { _ in loaded.fulfill() }
        defer { observer.cancel() }

        controller.addSubtitle(NuvioSubtitle(url: good.absoluteString, language: "en", label: "English"), select: true)
        await fulfillment(of: [loaded], timeout: 10)
        XCTAssertEqual(reported, [])
        XCTAssertEqual(controller.subtitleTracks.map(\.selected), [true])

        controller.addSubtitle(NuvioSubtitle(url: missing.absoluteString, language: "en", label: "Missing"), select: true)
        await fulfillment(of: [failure], timeout: 10)
        XCTAssertEqual(reported, [missing.absoluteString])
        XCTAssertEqual(controller.subtitleTracks.map(\.externalFilename), [good.absoluteString])
    }

    func testTheAutomaticPickLeavesAFailedTrackThatWasSelected() {
        let settings: [String: Any] = [
            SettingsKey.subtitleLanguages: SubtitleLanguagePreferences.encode(["English"]),
            SettingsKey.smartSubtitleMatching: true,
            SettingsKey.forcedSubtitles: false
        ]
        for (key, value) in settings {
            let saved = ProfileSettings.current.object(forKey: key)
            // Setting nil removes the key.
            addTeardownBlock { ProfileSettings.current.set(saved, forKey: key) }
            ProfileSettings.current.set(value, forKey: key)
        }
        let coordinator = PlaybackSessionCoordinator(aetherControllerFactory: { nil })
        let model = PlayerViewModel(sessionCoordinator: coordinator)
        defer {
            model.shutdown()
            coordinator.stopAll()
        }
        let badSub = NuvioSubtitle(url: "https://example.test/broken.srt", language: "eng", label: "English 1")
        let goodSub = NuvioSubtitle(url: "https://example.test/working.srt", language: "eng", label: "English 2")
        model.audioTracks = [AudioTrack(id: "1", name: "Japanese", language: "jpn", isSelected: true)]
        // AetherEngine lists a sidecar as the selected track before it has loaded.
        model.subtitles = [
            SubtitleTrack(id: "off", name: "Off", language: "", isSelected: false),
            SubtitleTrack(id: "100000", name: "English 1", language: "eng", isSelected: true, externalFilename: badSub.url)
        ]
        model.mergeExternalSubtitles([badSub, goodSub])
        XCTAssertTrue(model.isExternalSubtitleSelected(badSub))

        model.handleExternalSubtitleLoadFailed(badSub.url)

        XCTAssertFalse(model.isExternalSubtitleSelected(badSub))
        XCTAssertTrue(model.isExternalSubtitleSelected(goodSub))
    }
}
