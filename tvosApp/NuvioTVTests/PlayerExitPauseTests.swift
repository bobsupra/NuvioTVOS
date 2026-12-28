import SwiftUI
import XCTest
@testable import AetherEngine
@testable import NuvioTV

@MainActor
final class PlayerExitPauseTests: XCTestCase {
    override func setUp() async throws {
        PictureInPictureManager.shared.invalidateSession()
    }

    override func tearDown() async throws {
        PictureInPictureManager.shared.invalidateSession()
    }

    func testBackPausesTheEngineBeforeTheScreenChanges() throws {
        let (model, aether) = try makePlayer()
        defer { model.shutdown() }
        var wasPlayingAtScreenChange: Bool?
        let view = makeView(model: model, onRemoteBack: {
            wasPlayingAtScreenChange = aether.engine.playIntentMirror.get()
        })
        aether.engine.playIntentMirror.set(true)
        model.hideControls()

        view.handleRemoteBack()

        XCTAssertEqual(wasPlayingAtScreenChange, false, "The film must be paused before the player is left")
    }

    func testBackThatOnlyHidesTheControlsKeepsPlaying() throws {
        let (model, aether) = try makePlayer()
        defer { model.shutdown() }
        let view = makeView(model: model, onRemoteBack: { XCTFail("The player must stay on screen") })
        aether.engine.playIntentMirror.set(true)
        model.revealControls()

        view.handleRemoteBack()

        XCTAssertFalse(model.showControls)
        XCTAssertTrue(aether.engine.playIntentMirror.get())
    }

    func testShrinkingIntoPictureInPictureKeepsPlaying() async throws {
        let (model, aether) = try makePlayer()
        let left = expectation(description: "the fullscreen player is left")
        var wasPlayingAtScreenChange: Bool?
        let view = makeView(model: model, onBack: {
            wasPlayingAtScreenChange = aether.engine.playIntentMirror.get()
            left.fulfill()
        })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer {
            model.shutdown()
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
        window.layoutIfNeeded()
        aether.engine.playIntentMirror.set(true)

        model.isPictureInPictureActive = true

        await fulfillment(of: [left], timeout: 5)
        XCTAssertEqual(wasPlayingAtScreenChange, true)
        XCTAssertTrue(aether.engine.playIntentMirror.get())
    }

    func testBackWhilePictureInPicturePlaysKeepsPlaying() throws {
        let (model, aether) = try makePlayer()
        defer { model.shutdown() }
        var didLeave = false
        let view = makeView(model: model, onRemoteBack: { didLeave = true })
        aether.engine.playIntentMirror.set(true)
        model.hideControls()
        model.isPictureInPictureActive = true

        view.handleRemoteBack()

        XCTAssertTrue(didLeave)
        XCTAssertTrue(aether.engine.playIntentMirror.get())
    }

    func testClosingByVoicePausesTheEngineBeforeTheScreenChanges() throws {
        let (model, aether) = try makePlayer()
        try show(makeView(model: model), model: model)
        aether.engine.playIntentMirror.set(true)
        var wasPlayingAtScreenChange: Bool?

        say(.close, leave: { wasPlayingAtScreenChange = aether.engine.playIntentMirror.get() })

        XCTAssertEqual(wasPlayingAtScreenChange, false, "The film must be paused before the player is left")
    }

    func testStoppingByVoicePausesTheEngineAtOnce() throws {
        let (model, aether) = try makePlayer()
        try show(makeView(model: model), model: model)
        aether.engine.playIntentMirror.set(true)

        say(.stop, leave: nil)

        // The app changes the screen on its next line.
        XCTAssertFalse(aether.engine.playIntentMirror.get())
    }

    func testClosingAPanelByVoiceKeepsPlaying() throws {
        let (model, aether) = try makePlayer()
        try show(makeView(model: model), model: model)
        aether.engine.playIntentMirror.set(true)
        model.showSettingsPanel = true

        say(.close, leave: { XCTFail("The player must stay on screen") })

        XCTAssertFalse(model.showSettingsPanel)
        XCTAssertTrue(aether.engine.playIntentMirror.get())
    }

    func testNeverMindKeepsPlaying() throws {
        let (model, aether) = try makePlayer()
        try show(makeView(model: model), model: model)
        aether.engine.playIntentMirror.set(true)

        say(.close, leave: nil)

        XCTAssertTrue(aether.engine.playIntentMirror.get())
    }

    private func say(_ action: VoicePlayerAction, leave: (() -> Void)?) {
        let request = VoiceInbox.PlayerRequest(action, leave: leave)
        NotificationCenter.default.post(name: VoiceInbox.playerNotification, object: request)
    }

    private func show(_ view: PlayerView, model: PlayerViewModel) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        addTeardownBlock { @MainActor in
            model.shutdown()
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }

    private func makePlayer() throws -> (PlayerViewModel, AetherPlaybackController) {
        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether,
            engineSettingProvider: { "AetherEngine" },
            loadDispatcher: { _, _, _ in }
        )
        return (PlayerViewModel(sessionCoordinator: coordinator), aether)
    }

    private func makeView(
        model: PlayerViewModel,
        onBack: @escaping () -> Void = {},
        onRemoteBack: (() -> Void)? = nil
    ) -> PlayerView {
        PlayerView(
            url: URL(string: "https://example.test/film.mkv")!,
            meta: NuvioMeta(id: "synthetic:exit-pause", name: "Exit Pause", type: "movie"),
            subtitle: "",
            httpHeaders: [:],
            externalSubtitles: [],
            resumeFrom: nil,
            isActionPlaybackSession: true,
            viewModel: model,
            onBack: onBack,
            onRemoteBack: onRemoteBack
        )
    }
}
