import SwiftUI
import XCTest
@testable import NuvioTV

/// The player's controls stay mounted while they are hidden: the buffered part of the progress
/// bar then follows the buffer without an animation.
final class HiddenProgressBarAnimationTests: XCTestCase {
    private func animations(controlsVisible: Bool) -> [Animation] {
        let buffered = stride(from: 0.1, through: 0.9, by: 0.1).map { $0 }
        return zip(buffered, buffered.dropFirst()).compactMap {
            PlayerProgressTrack.bufferedAnimation(from: $0, to: $1, controlsVisible: controlsVisible)
        }
    }

    func testABufferMovingForwardStartsNoAnimationUnderHiddenControls() {
        XCTAssertEqual(animations(controlsVisible: false).count, 0)
    }

    func testABufferMovingForwardIsAnimatedUnderVisibleControls() {
        XCTAssertEqual(animations(controlsVisible: true), Array(repeating: .easeOut(duration: 0.45), count: 8))
    }

    func testABufferMovingBackOrStartingSnaps() {
        for controlsVisible in [true, false] {
            XCTAssertNil(PlayerProgressTrack.bufferedAnimation(from: 0.8, to: 0.2, controlsVisible: controlsVisible))
            XCTAssertNil(PlayerProgressTrack.bufferedAnimation(from: 0, to: 0.2, controlsVisible: controlsVisible))
        }
    }

    @MainActor
    func testTheBarIsAtTheBufferedPositionWhenTheControlsShow() throws {
        let model = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(
            engineSettingProvider: { "MPVKit" },
            loadDispatcher: { _, _, _ in }
        ))
        defer { model.shutdown() }
        model.clock.duration = 100
        model.clock.buffered = 20

        func controls(visible: Bool) -> PlayerControls {
            PlayerControls(
                viewModel: model,
                isQuickMenuPresented: .constant(false),
                isControlsLayerVisible: visible,
                requestedFocus: .constant(nil)
            )
        }
        let host = UIHostingController(rootView: controls(visible: false))
        host.view.backgroundColor = .black
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let before = try barPixels(in: window)
        model.clock.buffered = 80
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.rootView = controls(visible: true)
        let firstFrame = try barPixels(in: window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let settled = try barPixels(in: window)

        XCTAssertNotEqual(before, settled, "The buffered part should have moved")
        XCTAssertEqual(firstFrame, settled, "The bar was still moving when the controls showed")
    }

    /// The strip of the screen that holds the bar, without the buttons above it: their look
    /// changes with focus.
    @MainActor
    private func barPixels(in window: UIWindow) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let strip = CGRect(x: 0, y: 900, width: window.bounds.width, height: 30)
        let image = UIGraphicsImageRenderer(bounds: strip, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        return try XCTUnwrap(image.cgImage?.dataProvider?.data as Data?)
    }
}
