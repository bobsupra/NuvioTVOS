import XCTest
import SwiftUI
import UIKit
@testable import NuvioTV

final class CardAppearanceTests: XCTestCase {
    func testEmptyStoreGivesTheCardDefaults() {
        let suite = "nuvio.tests.cardAppearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(CardAppearance.stored(in: defaults), CardAppearance())
        XCTAssertTrue(CardAppearance().liquidGlassCards)
        XCTAssertTrue(CardAppearance().cardDepth.isEnabled)
        XCTAssertEqual(CardAppearance().cardDepth.edge, CardDepthStyle.subtleEdge)
        XCTAssertEqual(CardAppearance().cardDepth.sheen, 0)
        XCTAssertEqual(CardAppearance().cardDepth.coverage, 0)
        XCTAssertTrue(CardAppearance().cardDepth.usesLiquidGlassEdge)
        XCTAssertTrue(CardAppearance().smoothFocus)
        XCTAssertEqual(CardAppearance().trailerDelay, 7)
    }

    func testSavedSettingsAreRead() {
        let suite = "nuvio.tests.cardAppearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: SettingsKey.liquidGlassCards)
        defaults.set(true, forKey: SettingsKey.posterLabels)
        defaults.set(12, forKey: SettingsKey.trailerDelay)
        defaults.set(CardCornerRadiusOption.pill.rawValue, forKey: SettingsKey.cardCornerRadius)
        defaults.set(true, forKey: SettingsKey.amoled)

        let appearance = CardAppearance.stored(in: defaults)
        XCTAssertFalse(appearance.liquidGlassCards)
        XCTAssertFalse(appearance.cardDepth.isEnabled)
        XCTAssertTrue(appearance.posterLabels)
        XCTAssertEqual(appearance.trailerDelay, 12)
        XCTAssertEqual(appearance.cardCornerRadius, CardCornerRadiusOption.pill.rawValue)
        XCTAssertTrue(appearance.amoled)
        XCTAssertFalse(appearance.amoledSurfaces)
    }

    func testCardDepthSubtleMatchesLiquidGlassEdgeAndRespectsOverrides() {
        let suite = "nuvio.tests.cardAppearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: SettingsKey.cardDepthEnabled)
        defaults.set(false, forKey: SettingsKey.liquidGlassCards)
        var style = CardDepthStyle.stored(in: defaults)
        XCTAssertTrue(style.isEnabled)
        XCTAssertTrue(style.usesLiquidGlassEdge)
        XCTAssertTrue(style.applies(to: .posters))

        defaults.set(42, forKey: SettingsKey.cardDepthEdge)
        style = CardDepthStyle.stored(in: defaults)
        XCTAssertFalse(style.usesLiquidGlassEdge)
        XCTAssertTrue(style.applies(to: .posters))

        defaults.set(CardDepthStyle.subtleEdge, forKey: SettingsKey.cardDepthEdge)
        defaults.set(50, forKey: SettingsKey.cardDepthCoverage)
        style = CardDepthStyle.stored(in: defaults)
        XCTAssertFalse(style.usesLiquidGlassEdge)

        defaults.set(0, forKey: SettingsKey.cardDepthCoverage)
        defaults.set(false, forKey: SettingsKey.cardDepthPosters)
        style = CardDepthStyle.stored(in: defaults)
        XCTAssertTrue(style.usesLiquidGlassEdge)
        XCTAssertFalse(style.applies(to: .posters))
        XCTAssertTrue(style.applies(to: .continueWatching))
    }

    func testLabelAndSpoilerSettingsAreRead() {
        let suite = "nuvio.tests.cardAppearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(CardAppearance().focusedPosterBackdropEnabled)
        XCTAssertEqual(CardAppearance().continueWatchingLabels, CardLabelVisibility.always.rawValue)
        XCTAssertFalse(CardAppearance().blurUnwatchedEpisodes)

        defaults.set(false, forKey: SettingsKey.focusedPosterBackdropEnabled)
        defaults.set(CardLabelVisibility.focused.rawValue, forKey: SettingsKey.continueWatchingLabels)
        defaults.set(true, forKey: SettingsKey.continueWatchingBlurNextUp)
        defaults.set(true, forKey: SettingsKey.blurUnwatchedEpisodes)
        defaults.set(true, forKey: SettingsKey.hideUnwatchedEpisodeTitles)
        defaults.set(true, forKey: SettingsKey.hideUnwatchedEpisodeDescriptions)
        let appearance = CardAppearance.stored(in: defaults)
        XCTAssertFalse(appearance.focusedPosterBackdropEnabled)
        XCTAssertEqual(appearance.continueWatchingLabels, CardLabelVisibility.focused.rawValue)
        XCTAssertTrue(appearance.continueWatchingBlurNextUp)
        XCTAssertTrue(appearance.blurUnwatchedEpisodes)
        XCTAssertTrue(appearance.hideUnwatchedEpisodeTitles)
        XCTAssertTrue(appearance.hideUnwatchedEpisodeDescriptions)
    }

    func testCustomPosterEnabledScreensArePreservedWhenURLIsPresent() {
        let suite = "nuvio.tests.cardAppearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("https://example.com/poster?id={id}", forKey: SettingsKey.customPosterURLPattern)
        defaults.set("home,library", forKey: SettingsKey.customPosterEnabledScreens)

        let appearance = CardAppearance.stored(in: defaults)
        XCTAssertEqual(appearance.customPosterURLPattern, "https://example.com/poster?id={id}")
        XCTAssertEqual(appearance.customPosterEnabledScreens, "home,library")
    }

    func testCustomPosterEnabledScreensDefaultToAllWhenUnset() {
        let suite = "nuvio.tests.cardAppearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("https://example.com/poster?id={id}", forKey: SettingsKey.customPosterURLPattern)

        let appearance = CardAppearance.stored(in: defaults)
        XCTAssertEqual(appearance.customPosterURLPattern, "https://example.com/poster?id={id}")
        XCTAssertEqual(appearance.customPosterEnabledScreens, "all")
    }

    func testDetailsBackdropIsBlurredOnceAtASmallSize() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: CGSize(width: 1280, height: 720), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 720))
            UIColor.blue.setFill()
            context.fill(CGRect(x: 640, y: 0, width: 640, height: 720))
        }
        let blurred = try XCTUnwrap(TvDetailsBlurredBackdrop.render(source))
        let cgImage = try XCTUnwrap(blurred.cgImage)
        XCTAssertEqual(cgImage.width, 640)
        XCTAssertEqual(cgImage.height, 360)
    }

    func testIPTVLiveAppearanceTracksAppBackgroundAndAmoledSettings() {
        XCTAssertEqual(
            UIColor(IPTVLiveView.backgroundColor(amoled: false, bodyColor: SettingsBackground.ocean.rawValue)),
            UIColor(SettingsBackground.ocean.color)
        )
        XCTAssertEqual(
            UIColor(IPTVLiveView.backgroundColor(amoled: false, bodyColor: SettingsBackground.crimson.rawValue)),
            UIColor(SettingsBackground.crimson.color)
        )
        XCTAssertEqual(
            UIColor(IPTVLiveView.backgroundColor(amoled: true, bodyColor: SettingsBackground.ocean.rawValue)),
            UIColor(Color.black)
        )
        XCTAssertEqual(
            UIColor(IPTVLiveView.surfaceFill(amoled: true, amoledSurfaces: true)),
            UIColor(Color.black)
        )
        XCTAssertEqual(
            UIColor(IPTVLiveView.surfaceFill(amoled: true, amoledSurfaces: false)),
            UIColor(Color.white.opacity(0.045))
        )
    }

    func testDetailsPosterCornerRadiusFollowsCardCornerRadiusSetting() {
        for option in CardCornerRadiusOption.allCases {
            XCTAssertEqual(
                TvDetailsPoster.cornerRadius(for: option.rawValue),
                option.radius,
                "Expected Details poster corner radius to match \(option.rawValue)"
            )
        }
        XCTAssertEqual(TvDetailsPoster.cornerRadius(for: nil), CardCornerRadiusOption.classic.radius)
    }

    @MainActor
    func testCenteredPosterGridProducesSymmetricMarginsForAllCardSizes() {
        let containerWidth: CGFloat = 1662
        let horizontalInset: CGFloat = 12
        let baseWidth: CGFloat = 210
        let gap: CGFloat = 28

        for option in CardSizeOption.allCases {
            let scale = option.scale
            let cardWidth = AppCardStyle.scaled(baseWidth, by: scale)
            let count = AppCardStyle.columnsFitting(
                standardCount: 7,
                baseWidth: baseWidth,
                gap: gap,
                scale: scale
            )

            let fixedFrames = measureLazyVGridRowFrames(
                columns: Array(
                    repeating: GridItem(.fixed(cardWidth), spacing: gap, alignment: .top),
                    count: count
                ),
                cardWidth: cardWidth,
                gap: gap,
                containerWidth: containerWidth,
                horizontalInset: horizontalInset,
                itemCount: count + 2
            )
            XCTAssertEqual(fixedFrames.count, count + 2, "Expected all items measured for \(option.rawValue)")
            let fixedFirstRow = fixedFrames.prefix(count)
            let fixedLeftMargin = fixedFirstRow.first!.minX
            let fixedRightMargin = containerWidth - fixedFirstRow.last!.maxX
            XCTAssertEqual(
                fixedLeftMargin,
                fixedRightMargin,
                accuracy: 1.0,
                "Expected symmetric margins for fixed \(option.rawValue) grid"
            )

            let adaptiveFrames = measureLazyVGridRowFrames(
                columns: [GridItem(.adaptive(minimum: cardWidth, maximum: cardWidth), spacing: gap, alignment: .top)],
                cardWidth: cardWidth,
                gap: gap,
                containerWidth: containerWidth,
                horizontalInset: horizontalInset,
                itemCount: count + 2
            )
            XCTAssertEqual(adaptiveFrames.count, count + 2, "Expected all items measured for adaptive \(option.rawValue)")
            let adaptiveFirstRow = adaptiveFrames.prefix(count)
            let adaptiveLeftMargin = adaptiveFirstRow.first!.minX
            let adaptiveRightMargin = containerWidth - adaptiveFirstRow.last!.maxX
            XCTAssertEqual(
                adaptiveLeftMargin,
                adaptiveRightMargin,
                accuracy: 1.0,
                "Expected symmetric margins for adaptive \(option.rawValue) grid"
            )
        }
    }

    @MainActor
    private func measureLazyVGridRowFrames(
        columns: [GridItem],
        cardWidth: CGFloat,
        gap: CGFloat,
        containerWidth: CGFloat,
        horizontalInset: CGFloat,
        itemCount: Int
    ) -> [CGRect] {
        var frames: [Int: CGRect] = [:]
        let spaceName = "centeredGridTestSpace"
        let rootView = ScrollView {
            LazyVGrid(columns: columns, alignment: .center, spacing: gap) {
                ForEach(0..<itemCount, id: \.self) { index in
                    Color.clear
                        .frame(width: cardWidth, height: 120)
                        .background(
                            GeometryReader { geo in
                                Color.clear.onAppear {
                                    frames[index] = geo.frame(in: .named(spaceName))
                                }
                            }
                        )
                }
            }
            .padding(.horizontal, horizontalInset)
        }
        .coordinateSpace(name: spaceName)
        .frame(width: containerWidth, height: 600)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: containerWidth, height: 600))
        let host = UIHostingController(rootView: rootView)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        window.isHidden = true

        return (0..<itemCount).compactMap { frames[$0] }
    }

    @MainActor
    func testNativeSearchKeyboardHostDoesNotClipHorizontalEdges() {
        let hostView = VStack(alignment: .leading, spacing: 0) {
            NativeSearchKeyboardHost(
                text: .constant("Fast"),
                prompt: "Search movies & series",
                isPresented: .constant(true),
                isDisabled: false,
                topPadding: 56,
                expandedHeight: 220
            )
            Color.clear
        }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let host = UIHostingController(rootView: hostView)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))

        var keyboardView: UIView?
        func findKeyboard(_ view: UIView) {
            if String(describing: type(of: view)) == "UIKeyboard" {
                keyboardView = view
                return
            }
            for sub in view.subviews {
                findKeyboard(sub)
                if keyboardView != nil { return }
            }
        }
        findKeyboard(window)

        var current = keyboardView?.superview
        var clippingAncestors: [(String, CGRect)] = []
        while let view = current {
            let name = String(describing: type(of: view))
            let frameInWindow = view.convert(view.bounds, to: window)
            if view.clipsToBounds || view.layer.masksToBounds {
                clippingAncestors.append((name, frameInWindow))
                print("CLIP_ANCESTOR: \(name) frame=\(frameInWindow)")
            }
            current = view.superview
        }

        if let keyboard = keyboardView {
            let kbFrame = keyboard.convert(keyboard.bounds, to: window)
            print("KEYBOARD_FRAME: \(kbFrame)")
            for (name, clipFrame) in clippingAncestors {
                XCTAssertLessThan(
                    clipFrame.minX,
                    kbFrame.minX,
                    "Expected \(name) not to clip the left edge of UIKeyboard"
                )
                XCTAssertGreaterThan(
                    clipFrame.maxX,
                    kbFrame.maxX,
                    "Expected \(name) not to clip the right edge of UIKeyboard"
                )
            }
        }
        window.isHidden = true
        XCTAssertNotNil(keyboardView, "Expected UIKeyboard inside NativeSearchKeyboardHost")
    }
}
