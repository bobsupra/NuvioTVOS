import AVFoundation
import SwiftUI
import XCTest
@testable import NuvioTV

/// The Trailer button on the real Details page, with its background trailer playing.
@MainActor
final class DetailsTrailerButtonTests: XCTestCase {
    private let suite = "nuvio.tests.details-trailer-button"
    private var window: UIWindow!

    override func setUp() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        try setAutomation(true)
    }

    override func tearDown() async throws {
        window.isHidden = true
        window.rootViewController = nil
        TrailerPlaybackHandoff.shared.clear()
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try setAutomation(false)
    }

    /// Details empties the player away from the main thread as the trailer ends, sometimes before
    /// fullscreen hears of the end and looks for its trailer in it.
    func testTrailerEndingInFullscreenLeavesDetailsUsable() async throws {
        let player = try await openDetailsWithItsTrailer()
        let item = try XCTUnwrap(player.currentItem)
        try await wait(for: "a Trailer button to press") { buttons("Trailer").contains { $0.accessibilityActivate() } }
        try await wait(for: "fullscreen") { !isPlayEnabled }

        player.replaceCurrentItem(with: nil)
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)

        try await wait(for: "Play to work again") { isPlayEnabled }
    }

    /// Opens Details on a title whose trailer a Home card was playing, and returns its player. The focus
    /// is on the cast: a test can press the Trailer button there, not the one next to Play.
    private func openDetailsWithItsTrailer() async throws -> AVPlayer {
        let person = TmdbPersonMetadata(name: "Person", role: nil, profileURL: nil, tmdbId: nil)
        let meta = NuvioMeta(id: "nuvio-tests-trailer-button", name: "Title", type: "movie")
        TrailerPlaybackHandoff.shared.recordHandoff(
            metaId: meta.id, time: 0, playbackSource: TrailerPlaybackSource(videoUrl: try makeSilentAudioFile().absoluteString)
        )
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        window.rootViewController = UIHostingController(rootView: TvDetailsContent(
            uiState: DetailsUiState(isLoading: false, meta: meta, people: [person]),
            initialFocusTarget: DetailsFocusTarget(kind: .cast, itemID: person.id),
            onPlayClick: {}, onEpisodeSelected: { _ in }, onWatchlistClick: {}, onWatchedClick: {},
            onShareClick: {}, onTrailerClick: { _ in }, onBack: {}
        ).defaultAppStorage(store))
        window.makeKeyAndVisible()
        try await wait(for: "the background trailer") { trailerPlayer(in: window)?.currentItem != nil && isPlayEnabled }
        return try XCTUnwrap(trailerPlayer(in: window))
    }

    private var isPlayEnabled: Bool {
        buttons("Play").contains { !$0.accessibilityTraits.contains(.notEnabled) }
    }

    private func trailerPlayer(in view: UIView) -> AVPlayer? {
        (view as? TrailerPlayerLayerView)?.playerLayer.player ?? view.subviews.lazy.compactMap(trailerPlayer).first
    }

    private func buttons(_ label: String) -> [NSObject] {
        func inside(_ parent: NSObject) -> [NSObject] {
            let isMatch = parent.isAccessibilityElement && parent.accessibilityLabel == label
                && parent.accessibilityTraits.contains(.button)
            let children = (parent.accessibilityElements ?? []) + ((parent as? UIView)?.subviews ?? [])
            return (isMatch ? [parent] : []) + children.compactMap { $0 as? NSObject }.flatMap(inside)
        }
        return inside(window)
    }

    private func wait(for what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out waiting for \(what)", line: line)
    }

    /// SwiftUI describes its buttons, and lets them be pressed, only while automation is on.
    private func setAutomation(_ isOn: Bool) throws {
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
