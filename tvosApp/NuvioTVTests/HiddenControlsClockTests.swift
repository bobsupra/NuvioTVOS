import Combine
import SwiftUI
import XCTest
@testable import NuvioTV

/// The player's controls stay mounted at zero opacity while they are hidden: the timeline then
/// stops following the playback clock, and is at the position at once when the controls show.
final class HiddenControlsClockTests: XCTestCase {
    /// The rule behind the views of the controls that read the clock. The seek preview is one of
    /// them and draws nothing at rest, so the test below cannot see it.
    @MainActor
    func testNoTickIsPublishedToHiddenControls() {
        let clock = PlaybackClock()
        var published = [0, 0]
        let hidden = clock.ticks(controlsVisible: false).objectWillChange.sink { published[0] += 1 }
        let visible = clock.ticks(controlsVisible: true).objectWillChange.sink { published[1] += 1 }
        for tick in 1...10 { clock.position = Double(tick) }
        XCTAssertEqual(published, [0, 10])
        [hidden, visible].forEach { $0.cancel() }
    }

    @MainActor
    func testTheControlsFollowTheClockOnlyWhileTheyShow() throws {
        continueAfterFailure = false
        let model = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        ))
        defer { model.shutdown() }
        model.clock.duration = 1_000_000
        // As the player mounts them (`playerControlsLayer`), over a mark that follows the clock
        // whatever they do: once the mark is as wide as the position, the window has drawn the tick.
        func controls(visible: Bool) -> some View {
            ZStack(alignment: .topLeading) {
                Mark(clock: model.clock)
                PlayerControls(
                    viewModel: model,
                    isQuickMenuPresented: .constant(false),
                    isControlsLayerVisible: visible,
                    requestedFocus: .constant(nil)
                )
                .opacity(visible ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: visible)
            }
        }
        let host = UIHostingController(rootView: controls(visible: true))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        /// Moves the clock and returns the played parts of the bar once the window has drawn that tick.
        func tick(to position: Double) -> [Double] {
            model.clock.position = position
            XCTAssertTrue(wait { self.reading(in: window).mark == position / 1000 }, "The tick should be drawn")
            return reading(in: window).played
        }
        XCTAssertEqual(tick(to: 600_000), [0.6])
        XCTAssertEqual(tick(to: 300_000), [0.3])

        host.rootView = controls(visible: false)
        XCTAssertTrue(wait { self.reading(in: window).opacity == 0 }, "The controls should hide")
        let moves = (1...10).filter { tick(to: 300_000 + Double($0) * 10_000) != [0.3] }
        XCTAssertEqual(moves.count, 0, "Ticks that moved the hidden timeline")

        // The film goes on, then the controls show: the bar is there in its first frame.
        _ = tick(to: 700_000)
        host.rootView = controls(visible: true)
        XCTAssertTrue(wait { self.reading(in: window).opacity > 0 }, "The controls should show")
        XCTAssertEqual(reading(in: window).played, [0.7], "The timeline was still moving when the controls showed")
        XCTAssertEqual(tick(to: 800_000), [0.8])
    }

    /// What the window's layers hold, which keep their sizes at zero opacity: the mark, the only
    /// one 3 points high; the bar's, wide and thin, the track being the longest, with their opacity.
    @MainActor
    private func reading(in window: UIWindow) -> (mark: Double?, played: [Double], opacity: Float) {
        var mark: Double?, bars: [Double] = [], barOpacity: Float = 0
        func read(_ layer: CALayer, opacity: Float) {
            let opacity = opacity * layer.opacity
            if layer.bounds.height == 3 {
                mark = Double(layer.bounds.width)
            } else if layer.bounds.width > 100, (8...14).contains(layer.bounds.height) {
                bars.append(Double(layer.bounds.width))
                barOpacity = opacity
            }
            layer.sublayers?.forEach { read($0, opacity: opacity) }
        }
        read(window.layer, opacity: 1)
        let track = bars.max() ?? 1
        return (mark, bars.filter { $0 < track }.map { ($0 / track * 1000).rounded() / 1000 }, barOpacity)
    }

    @MainActor
    private func wait(until condition: () -> Bool) -> Bool {
        let limit = Date(timeIntervalSinceNow: 30)
        while !condition() {
            guard Date() < limit else { return false }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        return true
    }
}

private struct Mark: View {
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        Rectangle().frame(width: clock.position / 1000, height: 3)
    }
}
