import UIKit
import XCTest
@testable import NuvioTV

/// Settings > Look > Appearance > Nuvio Branding and App Icon.
final class NuvioBrandingTests: XCTestCase {
    func testNuvioBrandingGetsTheWholeLaunchAnimation() {
        XCTAssertEqual(
            LaunchSplashOverlay.kind(nuvioBranding: true, reduceMotion: false, hasAnimation: true),
            .logoAnimation
        )
    }

    func testWithoutNuvioBrandingOnlyTheNameIsDrawn() {
        XCTAssertEqual(
            LaunchSplashOverlay.kind(nuvioBranding: false, reduceMotion: false, hasAnimation: true),
            .wordmarkAnimation
        )
    }

    func testReduceMotionOrAMissingFileShowsTheStillSplash() {
        XCTAssertEqual(
            LaunchSplashOverlay.kind(nuvioBranding: true, reduceMotion: true, hasAnimation: true),
            .banner
        )
        XCTAssertEqual(
            LaunchSplashOverlay.kind(nuvioBranding: false, reduceMotion: true, hasAnimation: true),
            .wordmark
        )
        XCTAssertEqual(
            LaunchSplashOverlay.kind(nuvioBranding: true, reduceMotion: false, hasAnimation: false),
            .banner
        )
    }

    func testTheSplashHoldsThroughTheWholeAnimationAndAsLongAsBeforeOtherwise() {
        XCTAssertEqual(LaunchSplashOverlay.holdSeconds(.logoAnimation), 1.5)
        XCTAssertEqual(LaunchSplashOverlay.holdSeconds(.wordmarkAnimation), 1.2)
        XCTAssertEqual(LaunchSplashOverlay.holdSeconds(.banner), 1.2)
        XCTAssertEqual(LaunchSplashOverlay.holdSeconds(.wordmark), 1.2)
    }

    func testTheNameOnlyAnimationKeepsTheFiveLetterLayersAndNothingElse() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "NuvioLaunchAnimation", ofType: "json"))
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let nameOnly = try XCTUnwrap(LaunchSplashOverlay.wordmarkAnimationData(from: data))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: nameOnly) as? [String: Any])
        let names = try XCTUnwrap(json["layers"] as? [[String: Any]]).compactMap { $0["nm"] as? String }
        XCTAssertEqual(Set(names), ["N", "U", "V", "I", "O"])
        XCTAssertEqual(names.count, 5)
        XCTAssertEqual(json["op"] as? Double, 72)
    }

    func testTheLaunchSplashStaysWhileTheAppPreparesTheFirstProfile() {
        XCTAssertFalse(LaunchSplashGate.splashShouldLeave(elapsed: .seconds(1), hold: .seconds(1.5), appIsPreparing: false))
        XCTAssertTrue(LaunchSplashGate.splashShouldLeave(elapsed: .seconds(1.5), hold: .seconds(1.5), appIsPreparing: false))
        XCTAssertFalse(LaunchSplashGate.splashShouldLeave(elapsed: .seconds(3), hold: .seconds(1.5), appIsPreparing: true))
    }

    func testTheLaunchSplashNeverStaysLongerThanItsLimit() {
        XCTAssertTrue(LaunchSplashGate.splashShouldLeave(elapsed: .seconds(6), hold: .seconds(1.5), appIsPreparing: true))
    }

    func testTheAnimationsSymbolTakesTheChosenIconsColours() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "NuvioLaunchAnimation", ofType: "json"))
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let colours = try XCTUnwrap(LaunchSplashOverlay.symbolColours(for: .emerald))
        let recoloured = try XCTUnwrap(LaunchSplashOverlay.recolouredAnimationData(from: data, colours: colours))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: recoloured) as? [String: Any])
        let layers = try XCTUnwrap(json["layers"] as? [[String: Any]])
        let aqua = try XCTUnwrap(layers.first { $0["nm"] as? String == "Aqua" })
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: aqua), as: UTF8.self)
        // Emerald's first Aqua stop is #69EC7F: green 236 of 255.
        XCTAssertTrue(encoded.contains("0.92549"), encoded.prefix(200).description)
        XCTAssertEqual(layers.count, 12)
    }

    func testOriginalKeepsTheAnimationsOwnColours() {
        XCTAssertNil(LaunchSplashOverlay.symbolColours(for: .original))
        for icon in [NuvioAppIcon.arcticBlue, .emerald, .roseGold, .copper, .graphite] {
            XCTAssertEqual(LaunchSplashOverlay.symbolColours(for: icon)?.count, 5, icon.rawValue)
        }
    }

    func testTheLaunchAnimationFileIsInTheAppAndIsNuviosOwn() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "NuvioLaunchAnimation", ofType: "json"))
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["fr"] as? Double, 60)
        XCTAssertEqual(json["op"] as? Double, 72)
        XCTAssertNotNil(Bundle.main.path(forResource: "NuvioLaunchAnimation-NOTICE", ofType: "txt"))
        XCTAssertNotNil(Bundle.main.path(forResource: "Lottie-LICENSE", ofType: "txt"))
    }

    func testBrandingIsOffUntilSwitchedOnAndStaysOutOfSettingsSync() {
        withSavedValue(for: NuvioBranding.key) { defaults in
            defaults.removeObject(forKey: NuvioBranding.key)
            XCTAssertFalse(NuvioBranding.isOn)
            defaults.set(true, forKey: NuvioBranding.key)
            XCTAssertTrue(NuvioBranding.isOn)
            // A `-nuvio.tv.device.nuvioBranding YES` launch argument arrives as text,
            // and the splash must read it as the sign-in screen's @AppStorage does.
            defaults.set("YES", forKey: NuvioBranding.key)
            XCTAssertTrue(NuvioBranding.isOn)
        }
        // The switch and the icon belong to this Apple TV, not to the synced settings.
        XCTAssertFalse(SettingsKey.all.contains(NuvioBranding.key))
        XCTAssertFalse(SettingsKey.all.contains(NuvioBranding.appIconKey))
    }

    func testAnUnknownSavedIconFallsBackToOriginal() {
        withSavedValue(for: NuvioBranding.appIconKey) { defaults in
            defaults.set("no-such-icon", forKey: NuvioBranding.appIconKey)
            XCTAssertEqual(NuvioBranding.appIcon, .original)
            defaults.set(NuvioAppIcon.copper.rawValue, forKey: NuvioBranding.appIconKey)
            XCTAssertEqual(NuvioBranding.appIcon, .copper)
        }
    }

    func testTheDesktopAppsSixIconsInItsOrder() {
        XCTAssertEqual(
            NuvioAppIcon.allCases.map(\.label),
            ["Original", "Arctic Blue", "Emerald", "Rose Gold", "Copper", "Graphite"]
        )
    }

    func testEveryNuvioIconIsBuiltAsAnAlternateIcon() {
        // The asset catalog compiler lists each alternate icon it built here,
        // from ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES in Project.swift:
        // keyed by name, or as a plain list of names.
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let built: Set<String>
        switch icons?["CFBundleAlternateIcons"] {
        case let names as [String]: built = Set(names)
        case let byName as [String: Any]: built = Set(byName.keys)
        default: built = []
        }
        XCTAssertEqual(built, Set(NuvioAppIcon.allCases.map(\.alternateIconName)))
        // The app's own icon stays the primary one.
        let primary = icons?["CFBundlePrimaryIcon"]
        XCTAssertNotNil(primary)
        XCTAssertFalse(String(describing: primary ?? "").contains("NuvioIcon"))
    }

    func testThePreviewsWordmarkAndBannerShipWithTheApp() {
        for icon in NuvioAppIcon.allCases {
            XCTAssertNotNil(UIImage(named: icon.previewImageName), icon.previewImageName)
        }
        XCTAssertNotNil(UIImage(named: "NuvioWordmark"))
        XCTAssertNotNil(Bundle.main.path(forResource: "NuvioLaunchBanner", ofType: "png"))
        // The splash drawn over the first second with Nuvio Branding off.
        XCTAssertNotNil(UIImage(named: "SplashScreenLegacy"))
    }

    private func withSavedValue(for key: String, _ body: (UserDefaults) -> Void) {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: key)
        defer {
            if let saved {
                defaults.set(saved, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        body(defaults)
    }
}
