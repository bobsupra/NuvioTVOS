import Combine
import SwiftUI
import XCTest
@testable import NuvioTV

/// While left or right is held, the amount changes ten times a second: it is published to the
/// timeline, the finish time and the seek card, and not to the whole player.
@MainActor
final class HeldSeekPublicationTests: XCTestCase {
    private final class NoStills: ScrubThumbnailProviding {
        let supportsScrubThumbnails = true
        func cachedScrubThumbnail(atSeconds seconds: Double, duration: Double) async -> CGImage? { nil }
        func scrubThumbnail(atSeconds seconds: Double, maxWidth: Int, precise: Bool) async -> CGImage? { nil }
    }

    private func makePlayer(position: Double, duration: Double, status: PlayerStatus = .playing) -> PlayerViewModel {
        let model = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        ), scrubThumbnailProvider: NoStills())
        model.seekStepSeconds = 10
        model.clock.position = position
        model.clock.duration = duration
        model.status = status
        model.showControls = true
        return model
    }

    /// Twenty steps of a hold that has begun, ten at each of its first two speeds, and what they published.
    private func holdTwentySteps(_ model: PlayerViewModel) -> (player: Int, display: Int) {
        var published = (player: 0, display: 0)
        let player = model.objectWillChange.sink { published.player += 1 }
        let display = model.clock.objectWillChange.sink { published.display += 1 }
        defer { [player, display].forEach { $0.cancel() } }
        let start = Date()
        for step in 1...20 { model.advanceHoldSeek(now: start.addingTimeInterval(step <= 10 ? 0.6 : 1.85)) }
        return published
    }

    func testAHeldSeekPublishesItsAmountToTheSeekDisplayOnly() {
        for status in [PlayerStatus.playing, .paused] {
            let model = makePlayer(position: 100, duration: 1000, status: status)
            defer { model.shutdown() }
            model.beginRepeatingSkipForward()

            let published = holdTwentySteps(model)

            XCTAssertLessThanOrEqual(published.player, 2, "\(status)")
            XCTAssertEqual(published.display, 20, "\(status)")
            // The first step and ten more of one second, then ten of 2.5.
            XCTAssertEqual(model.pendingSeekDelta, 36, accuracy: 0.001)
        }
    }

    func testAHoldAgainstTheStartOfTheFilmPublishesNothingMore() {
        let model = makePlayer(position: 0, duration: 1000)
        defer { model.shutdown() }
        model.beginRepeatingSkipBackward()

        XCTAssertLessThanOrEqual(holdTwentySteps(model).player, 2)
        XCTAssertEqual(model.pendingSeekDelta, 0)
    }

    func testTheSeekLandsWhereTheHoldEnded() {
        for (forward, landing) in [(true, 136.0), (false, 64)] {
            let model = makePlayer(position: 100, duration: 1000)
            defer { model.shutdown() }
            if forward { model.beginRepeatingSkipForward() } else { model.beginRepeatingSkipBackward() }
            _ = holdTwentySteps(model)

            model.stopRepeatingSkip()

            XCTAssertEqual(model.clock.position, landing, accuracy: 0.001)
            XCTAssertEqual(model.time.current, landing, accuracy: 0.001)
            XCTAssertEqual(model.pendingSeekDelta, 0)
        }
    }

    /// The real controls in a window: each amount moves the timeline and the seek card and changes
    /// the finish time, which is given up to a week ahead: across that limit it shows or not.
    func testTheTimelineTheFinishTimeAndTheSeekCardFollowTheAmount() throws {
        let defaults = ProfileSettings.current
        let previous = defaults.object(forKey: SettingsKey.seekPreviewEnabled)
        defaults.set(true, forKey: SettingsKey.seekPreviewEnabled)
        defer { defaults.set(previous, forKey: SettingsKey.seekPreviewEnabled) }
        let model = makePlayer(position: 300_000, duration: 1_000_000)
        defer { model.shutdown() }
        model.isHoldingSeek = true
        let host = UIHostingController(rootView: PlayerControls(
            viewModel: model, isQuickMenuPresented: .constant(false), requestedFocus: .constant(nil)
        ))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        for (amount, played, finishTimes) in [(50_000.0, 0.35, 0), (300_000, 0.6, 1), (-100_000, 0.2, 0), (200_000, 0.5, 1)] {
            model.pendingSeekDelta = amount
            for _ in 0..<200 where reading(in: window) != Reading(played: [played], cards: [played], finishTimes: finishTimes) {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            XCTAssertEqual(reading(in: window), Reading(played: [played], cards: [played], finishTimes: finishTimes))
        }
    }

    /// Shares of the timeline's width: the played part, and the middle of the seek card.
    private struct Reading: Equatable {
        var played: [Double], cards: [Double], finishTimes: Int
    }

    private func reading(in window: UIWindow) -> Reading {
        var bars: [CGRect] = [], cards: Set<CGFloat> = [], finishTimes = 0
        func read(_ layer: CALayer) {
            let frame = layer.convert(layer.bounds, to: window.layer)
            if frame.width > 100, (8...14).contains(frame.height) {
                bars.append(frame)
            } else if frame.size == CGSize(width: 480, height: 270) {
                cards.insert(frame.midX)
            } else if (10...60).contains(frame.height), frame.maxY < 200 {
                finishTimes += 1
            }
            layer.sublayers?.forEach(read)
        }
        read(window.layer)
        guard let track = bars.max(by: { $0.width < $1.width }) else { return Reading(played: [], cards: [], finishTimes: 0) }
        func share(_ length: CGFloat) -> Double { Double((length / track.width * 1000).rounded() / 1000) }
        return Reading(
            played: bars.filter { $0.width < track.width }.map { share($0.width) },
            cards: cards.map { share($0 - track.minX) },
            finishTimes: finishTimes
        )
    }
}
