import SwiftUI
import XCTest
@testable import NuvioTV

/// The hero slideshow's thumb moves four times a second for as long as the hero is in view. Core
/// Animation takes it from one tick to the next, so the app has nothing to draw in between.
@MainActor
final class HeroSliderThumbTests: XCTestCase {
    func testCoreAnimationMovesTheThumbFromTickToTick() throws {
        let model = TVHeroSliderProgressModel()
        let window = try show(model, isFocused: false)
        defer { window.isHidden = true }
        XCTAssertTrue(wait { self.thumb(in: window)?.width == 14 }, "The thumb should start at its shortest")
        // Core Animation's clock stands still: a glide stays there until it is counted, however slow the machine.
        window.layer.speed = 0

        var glides: [CAAnimation] = []
        for progress in [0.25, 0.5, 0.75, 1] {
            model.setCountdownProgress(progress)
            XCTAssertTrue(wait { self.thumb(in: window)?.width == 14 + 26 * progress }, "The thumb should reach the tick")
            let layer = thumb(in: window)?.layer
            glides += layer?.animationKeys()?.compactMap { layer?.animation(forKey: $0) }.prefix(1) ?? []
            layer?.removeAllAnimations()
        }
        XCTAssertEqual(glides.count, 4, "ticks handed to Core Animation, of 4")
        XCTAssertTrue(glides.allSatisfy { $0.duration == 0.25 && $0.timingFunction == CAMediaTimingFunction(name: .linear) })
    }

    func testTheThumbIsLongerWhileTheHeroHasFocus() throws {
        let model = TVHeroSliderProgressModel()
        model.setCountdownProgress(0.5)
        let window = try show(model, isFocused: true)
        defer { window.isHidden = true }
        XCTAssertTrue(wait { self.thumb(in: window)?.width == 30 })
    }

    func testTheThumbGrowsFromTheLeadingEdge() throws {
        for (direction, edge) in [(LayoutDirection.leftToRight, \CGRect.minX), (.rightToLeft, \CGRect.maxX)] {
            let model = TVHeroSliderProgressModel()
            model.setCountdownProgress(0.5)
            let window = try show(model, isFocused: false, direction: direction)
            defer { window.isHidden = true }
            XCTAssertTrue(wait { self.thumb(in: window)?.width == 27 })
            let bars = self.bars(in: window)
            let track = try XCTUnwrap(bars.first)
            let thumb = try XCTUnwrap(bars.last)
            XCTAssertEqual(
                thumb.layer.convert(thumb.layer.bounds, to: window.layer)[keyPath: edge],
                track.layer.convert(track.layer.bounds, to: window.layer)[keyPath: edge],
                accuracy: 0.5, "\(direction)"
            )
        }
    }

    private func show(
        _ model: TVHeroSliderProgressModel, isFocused: Bool, direction: LayoutDirection = .leftToRight
    ) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: AppleTvPageSlider(
            totalCount: 3, selectedIndex: 0, isFocused: isFocused, showsCountdownProgress: true, progressModel: model
        ).environment(\.layoutDirection, direction))
        window.makeKeyAndVisible()
        return window
    }

    /// The dots are smaller and their pill taller: only the track and its thumb are 8 pt high.
    private func bars(in window: UIWindow) -> [(width: Double, layer: CALayer)] {
        func bars(in layer: CALayer) -> [(width: Double, layer: CALayer)] {
            let own = layer.bounds.height == 8 && (14...46).contains(layer.bounds.width) && layer.backgroundColor != nil
                ? [(width: Double(layer.bounds.width), layer: layer)] : []
            return own + (layer.sublayers ?? []).flatMap { bars(in: $0) }
        }
        return bars(in: window.layer)
    }

    /// Drawn over its track.
    private func thumb(in window: UIWindow) -> (width: Double, layer: CALayer)? {
        let found = bars(in: window)
        return found.count > 1 ? found.last : nil
    }

    private func wait(until condition: () -> Bool) -> Bool {
        let limit = Date(timeIntervalSinceNow: 30)
        while !condition() {
            guard Date() < limit else { return false }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        return true
    }
}
