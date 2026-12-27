import Combine
import SwiftUI
import XCTest
@testable import NuvioTV

/// The player's controls stay mounted at zero opacity while they are hidden: the timeline and the
/// finish time then stop following the playback clock, and are right at once when the controls show.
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
        // The finish time is given up to a week ahead: on a film this long, a tick across that
        // limit shows it or removes it, which is seen without reading its text.
        model.clock.duration = 1_000_000
        model.status = .playing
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
        XCTAssertEqual(reading(in: window).texts.count, 1)
        XCTAssertEqual(tick(to: 300_000), [0.3])
        XCTAssertEqual(reading(in: window).texts.count, 0)

        host.rootView = controls(visible: false)
        XCTAssertTrue(wait { self.reading(in: window).opacity == 0 }, "The controls should hide")
        var updates = [0, 0], texts = 0
        for index in 1...10 {
            if tick(to: Double(index) * 10_000 + (index.isMultiple(of: 2) ? 100_000 : 600_000)) != [0.3] { updates[0] += 1 }
            if reading(in: window).texts.count != texts { updates[1] += 1 }
            texts = reading(in: window).texts.count
        }
        XCTAssertEqual(updates, [0, 0], "Ticks that changed the hidden timeline, and the hidden finish time")

        // The film goes on, then the controls show: both are right in their first frame.
        _ = tick(to: 700_000)
        host.rootView = controls(visible: true)
        XCTAssertTrue(wait { self.reading(in: window).opacity > 0 }, "The controls should show")
        let first = reading(in: window)
        XCTAssertEqual(first.played, [0.7], "The timeline was still moving when the controls showed")
        XCTAssertEqual(first.texts, [first.opacity], "The finish time was missing or still fading in when the controls showed")
        XCTAssertEqual(tick(to: 800_000), [0.8])

        // A paused film keeps the Apple TV's clock above its finish time, which still follows.
        model.status = .paused
        XCTAssertTrue(wait { self.reading(in: window).texts.count == 2 }, "The clock should show above the finish time")
        XCTAssertEqual(tick(to: 150_000), [0.15])
        XCTAssertEqual(reading(in: window).texts.count, 1)
    }

    /// What the window's layers hold, which keep their sizes at zero opacity: the mark, the only
    /// one 3 points high; the bar's, wide and thin, the track being the longest, with their
    /// opacity; the opacity of each text at the top (the finish time, a paused film's clock).
    @MainActor
    private func reading(in window: UIWindow) -> (mark: Double?, played: [Double], opacity: Float, texts: [Float]) {
        var mark: Double?, bars: [Double] = [], barOpacity: Float = 0, texts: [Float] = []
        func read(_ layer: CALayer, opacity: Float) {
            let opacity = opacity * layer.opacity
            if layer.bounds.height == 3 {
                mark = Double(layer.bounds.width)
            } else if layer.bounds.width > 100, (8...14).contains(layer.bounds.height) {
                bars.append(Double(layer.bounds.width))
                barOpacity = opacity
            } else if layer.bounds.height > 10, layer.convert(layer.bounds, to: window.layer).maxY < 200 {
                texts.append(opacity)
            }
            layer.sublayers?.forEach { read($0, opacity: opacity) }
        }
        read(window.layer, opacity: 1)
        let track = bars.max() ?? 1
        return (mark, bars.filter { $0 < track }.map { ($0 / track * 1000).rounded() / 1000 }, barOpacity, texts)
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
