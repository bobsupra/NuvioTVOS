import AVFoundation
import SwiftUI
import XCTest
@testable import NuvioTV

/// The Trailer button on the real Details page, with its background trailer playing.
///
/// Classes run in the order of their names. Switching automation on loads accessibility libraries that stay
/// for the rest of the run and slow down every later page: enough, on CI, to fail a test with a fixed wait.
/// Hence a name after `SettingsRebuiltFocusTests`, which already loads them.
@MainActor
final class TrailerButtonOnDetailsTests: XCTestCase {
    private let suite = "nuvio.tests.details-trailer-button"
    private var window: UIWindow!

    override func setUp() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        try switchAutomation(true)
    }

    override func tearDown() async throws {
        window.isHidden = true
        window.rootViewController = nil
        window = nil
        TrailerPlaybackHandoff.shared.clear()
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try switchAutomation(false)
    }

    /// Details empties the player away from the main thread as the trailer ends, sometimes before
    /// fullscreen hears of the end and looks for its trailer in it.
    func testTrailerEndingInFullscreenLeavesDetailsUsable() async throws {
        let player = try await openFullscreenTrailer()
        let item = try XCTUnwrap(player.currentItem)

        player.replaceCurrentItem(with: nil)
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)

        try await wait(for: "Play to work again") { isEnabled("Play") }
    }

    /// Paused in fullscreen, the trailer stayed behind Details as a still picture. Pressed from the cast it
    /// did not: the page scrolls back up, which starts it again. Hence the button next to Play, by remote.
    func testTrailerPausedInFullscreenPlaysOnBehindDetails() async throws {
        let meta = NuvioMeta(id: "nuvio-tests-trailer-button", name: "Title", type: "movie")
        TrailerPlaybackHandoff.shared.recordHandoff(
            metaId: meta.id, time: 0, playbackSource: TrailerPlaybackSource(videoUrl: try makeSilentAudioFile().absoluteString)
        )
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        window.rootViewController = UIHostingController(rootView: TvDetailsContent(
            uiState: DetailsUiState(isLoading: false, meta: meta),
            onPlayClick: {}, onEpisodeSelected: { _ in }, onWatchlistClick: {}, onWatchedClick: {},
            onShareClick: {}, onTrailerClick: { _ in }, onBack: {}
        ).defaultAppStorage(store))
        window.makeKeyAndVisible()
        try await wait(for: "the background trailer") { (trailerPlayer(in: window)?.rate ?? 0) > 0 }
        try await wait(for: "the focus on Play") { isFocused("Play") }
        // Trailer is the last button of the row: a press too many stays on it.
        for _ in 0..<20 where !isFocused("Trailer") {
            try await press(.rightArrow)
            try await Task.sleep(for: .milliseconds(200))
        }
        try await press(.select)
        try await wait(for: "fullscreen") { !isEnabled("Play") }
        let player = try XCTUnwrap(trailerPlayer(in: window))

        player.pause()
        // A first Back may come before fullscreen listens, and one only hides the trailer's controls.
        for _ in 0..<5 where !isEnabled("Play") {
            try await press(.menu)
            _ = try await holds { isEnabled("Play") }
        }

        try await wait(for: "Details") { isEnabled("Play") }
        try await wait(for: "the trailer to play on") { player.rate > 0 }
    }

    /// Opened by its TMDB id, a title takes its IMDb id once its full page loads, and its trailer is
    /// looked for again. Here there is none, found without a request: a live title has no trailer.
    func testTitleTakingAnotherIDInFullscreenSaysItHasNoTrailer() async throws {
        _ = try await openFullscreenTrailer()
        let page = try XCTUnwrap(window.rootViewController as? UIHostingController<AnyView>)

        page.rootView = try details(NuvioMeta(id: "live:nuvio-tests-trailer-button", name: "Title", type: "movie"))

        try await wait(for: "fullscreen to say so") { !elements("No trailer available", .staticText).isEmpty }
    }

    /// Opens Details on a title whose trailer a Home card was playing, presses Trailer and returns the
    /// trailer's player. A test can press the Trailer button of the cast, not the one next to Play, and only
    /// with the focus on the cast. Details gives the focus half a second to get there, then puts it on Play:
    /// on a slow machine the page may have to be opened again.
    private func openFullscreenTrailer() async throws -> AVPlayer {
        let meta = NuvioMeta(id: "nuvio-tests-trailer-button", name: "Title", type: "movie")
        let trailer = TrailerPlaybackSource(videoUrl: try makeSilentAudioFile().absoluteString)
        for _ in 0..<10 {
            var isFocusSettled = false
            TrailerPlaybackHandoff.shared.recordHandoff(metaId: meta.id, time: 0, playbackSource: trailer)
            window.rootViewController = UIHostingController(rootView: try details(meta) { isFocusSettled = true })
            window.makeKeyAndVisible()
            try await wait(for: "the background trailer and the focus") {
                isFocusSettled && trailerPlayer(in: window)?.currentItem != nil && isEnabled("Trailer")
            }
            if buttons("Trailer").contains(where: { $0.accessibilityActivate() }) { break }
        }
        try await wait(for: "fullscreen") { !isEnabled("Play") }
        return try XCTUnwrap(trailerPlayer(in: window))
    }

    /// Details with the focus asked for on its cast.
    private func details(_ meta: NuvioMeta, onFocusSettled: @escaping () -> Void = {}) throws -> AnyView {
        let person = TmdbPersonMetadata(name: "Person", role: nil, profileURL: nil, tmdbId: nil)
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        return AnyView(TvDetailsContent(
            uiState: DetailsUiState(isLoading: false, meta: meta, people: [person]),
            initialFocusTarget: DetailsFocusTarget(kind: .cast, itemID: person.id),
            onFocusRequestFinished: { _ in onFocusSettled() },
            onPlayClick: {}, onEpisodeSelected: { _ in }, onWatchlistClick: {}, onWatchedClick: {},
            onShareClick: {}, onTrailerClick: { _ in }, onBack: {}
        ).defaultAppStorage(store))
    }

    private func isEnabled(_ label: String) -> Bool {
        buttons(label).contains { !$0.accessibilityTraits.contains(.notEnabled) }
    }

    private func trailerPlayer(in view: UIView) -> AVPlayer? {
        (view as? TrailerPlayerLayerView)?.playerLayer.player ?? view.subviews.lazy.compactMap(trailerPlayer).first
    }

    private func buttons(_ label: String) -> [NSObject] { elements(label, .button) }

    private func elements(_ label: String, _ trait: UIAccessibilityTraits) -> [NSObject] {
        func inside(_ parent: NSObject) -> [NSObject] {
            let isMatch = parent.isAccessibilityElement && parent.accessibilityLabel == label
                && parent.accessibilityTraits.contains(trait)
            let children = (parent.accessibilityElements ?? []) + ((parent as? UIView)?.subviews ?? [])
            return (isMatch ? [parent] : []) + children.compactMap { $0 as? NSObject }.flatMap(inside)
        }
        return inside(window)
    }

    private func isFocused(_ label: String) -> Bool {
        guard let item = UIFocusSystem.focusSystem(for: window)?.focusedItem,
              let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return false }
        let frame = space.convert(item.frame, to: window.screen.coordinateSpace)
        return buttons(label).contains { $0.accessibilityFrame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
    }

    /// Presses a button of the remote, for what listens to it in the window and in the page.
    private func press(_ type: UIPress.PressType) async throws {
        let press = RemotePress(type), event = RemoteEvent(press)
        let listeners = [window, window.rootViewController?.view].flatMap { $0?.gestureRecognizers ?? [] }
            .filter { $0.allowedPressTypes.contains(type.rawValue as NSNumber) }
        listeners.forEach { $0.pressesBegan([press], with: event) }
        try await Task.sleep(for: .milliseconds(60))
        press.current = .ended
        listeners.forEach { $0.pressesEnded([press], with: event) }
    }

    private func wait(for what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        if try await !holds(condition) { XCTFail("timed out waiting for \(what)", line: line) }
    }

    private func holds(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// SwiftUI describes its buttons, and lets them be pressed, only while automation is on.
    private func switchAutomation(_ isOn: Bool) throws {
        let symbol = try XCTUnwrap(dlsym(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW), "_AXSSetAutomationEnabled"))
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(isOn ? 1 : 0)
    }

    /// A minute long, so that it never ends by itself during the test.
    private func makeSilentAudioFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480_000))
        buffer.frameLength = 480_000
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }
}

private final class RemotePress: UIPress {
    private let button: UIPress.PressType
    var current = UIPress.Phase.began
    init(_ button: UIPress.PressType) { self.button = button }
    override var type: UIPress.PressType { button }
    override var phase: UIPress.Phase { current }
}

private final class RemoteEvent: UIPressesEvent {
    private let press: UIPress
    init(_ press: UIPress) { self.press = press }
    override var type: UIEvent.EventType { .presses }
    override var allPresses: Set<UIPress> { [press] }
    override func presses(for gesture: UIGestureRecognizer) -> Set<UIPress> { [press] }
}
