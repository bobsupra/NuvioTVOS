import UIKit
import XCTest
@testable import NuvioTV

final class SidebarClockFormatTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    func testUnknownStoredValueFallsBackToAutomatic() {
        XCTAssertEqual(SidebarClockFormat.fromStored("unknown"), .automatic)
        XCTAssertEqual(SidebarClockFormat.fromStored("12 hours"), .twelveHour)
        XCTAssertEqual(SidebarClockFormat.fromStored("24 hours"), .twentyFourHour)
    }

    func testMidnightUsesTwelveAMAndZeroHour() {
        let value = date("2026-10-17T00:05:00Z")
        XCTAssertEqual(SidebarClockFormat.twelveHour.formatter(timeZone: utc).string(from: value), "12:05 AM")
        XCTAssertEqual(SidebarClockFormat.twentyFourHour.formatter(timeZone: utc).string(from: value), "00:05")
    }

    func testNoonUsesTwelvePMAndTwelveHour() {
        let value = date("2026-10-17T12:05:00Z")
        XCTAssertEqual(SidebarClockFormat.twelveHour.formatter(timeZone: utc).string(from: value), "12:05 PM")
        XCTAssertEqual(SidebarClockFormat.twentyFourHour.formatter(timeZone: utc).string(from: value), "12:05")
    }

    func testExplicitHourCycleDoesNotFollowTheSuppliedLocale() {
        let value = date("2026-10-17T17:05:00Z")
        let twelve = SidebarClockFormat.twelveHour.formatter(locale: Locale(identifier: "en_GB"), timeZone: utc)
        let twentyFour = SidebarClockFormat.twentyFourHour.formatter(locale: Locale(identifier: "en_US"), timeZone: utc)
        XCTAssertEqual(twelve.string(from: value), "5:05 PM")
        XCTAssertEqual(twentyFour.string(from: value), "17:05")
    }

    func testTimeZoneUsesSummerAndWinterOffsets() {
        let formatter = SidebarClockFormat.twentyFourHour.formatter(timeZone: TimeZone(identifier: "America/New_York")!)
        XCTAssertEqual(formatter.string(from: date("2026-10-17T21:05:00Z")), "17:05")
        XCTAssertEqual(formatter.string(from: date("2026-01-17T21:05:00Z")), "16:05")
    }

    func testUpdatesAlignToMinuteBoundaries() {
        XCTAssertEqual(SidebarClockFormat.secondsUntilNextMinute(after: Date(timeIntervalSince1970: 0)), 60)
        XCTAssertEqual(SidebarClockFormat.secondsUntilNextMinute(after: Date(timeIntervalSince1970: 61)), 59)
        XCTAssertEqual(SidebarClockFormat.secondsUntilNextMinute(after: Date(timeIntervalSince1970: 119.5)), 0.5)
        XCTAssertEqual(SidebarClockFormat.secondsUntilNextMinute(after: Date(timeIntervalSince1970: -0.5)), 0.5)
    }
}

@MainActor
final class TVTabBarAppearanceConfiguratorTests: XCTestCase {
    func testConfigureStripsHierarchicalWhiteFromAlwaysTemplateTVSymbol() throws {
        let hierarchicalWhiteTV = try XCTUnwrap(
            UIImage(
                systemName: "tv",
                withConfiguration: UIImage.SymbolConfiguration(hierarchicalColor: .white)
            )?.withRenderingMode(.alwaysTemplate)
        )
        XCTAssertEqual(hierarchicalWhiteTV.renderingMode, .alwaysTemplate)

        let item = UITabBarItem(
            title: "Live TV",
            image: hierarchicalWhiteTV,
            selectedImage: hierarchicalWhiteTV
        )
        let tabBar = UITabBar()
        tabBar.items = [item]

        TVTabBarAppearanceConfigurator.configure(tabBar: tabBar)

        let configuredImage = try XCTUnwrap(item.image)
        let configuredSelectedImage = try XCTUnwrap(item.selectedImage)
        XCTAssertEqual(configuredImage.renderingMode, .alwaysTemplate)
        XCTAssertEqual(configuredSelectedImage.renderingMode, .alwaysTemplate)
        XCTAssertNotEqual(configuredImage, hierarchicalWhiteTV)
        XCTAssertNotEqual(configuredSelectedImage, hierarchicalWhiteTV)
        XCTAssertEqual(tabBar.standardAppearance.inlineLayoutAppearance.focused.iconColor, .black)

        // Verify a black-tinted UIImageView actually renders black bezel pixels (not white).
        let imageView = UIImageView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = .black
        imageView.image = configuredImage
        imageView.backgroundColor = .clear

        let renderer = UIGraphicsImageRenderer(size: imageView.bounds.size)
        let rendered = renderer.image { context in
            imageView.layer.render(in: context.cgContext)
        }
        let cgImage = try XCTUnwrap(rendered.cgImage)
        let data = try XCTUnwrap(cgImage.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        let bytesPerPixel = cgImage.bitsPerPixel / 8
        let bytesPerRow = cgImage.bytesPerRow

        var foundOpaquePixel = false
        for y in 0..<cgImage.height {
            for x in 0..<cgImage.width {
                let offset = y * bytesPerRow + x * bytesPerPixel
                if bytes[offset + 3] > 200 {
                    foundOpaquePixel = true
                    XCTAssertEqual(bytes[offset], 0, "Expected monochrome template symbol to tint black")
                    XCTAssertEqual(bytes[offset + 1], 0, "Expected monochrome template symbol to tint black")
                    XCTAssertEqual(bytes[offset + 2], 0, "Expected monochrome template symbol to tint black")
                }
            }
        }
        XCTAssertTrue(foundOpaquePixel, "Expected rendered tv symbol to contain opaque pixels")

        // Second pass should be idempotent.
        TVTabBarAppearanceConfigurator.configure(tabBar: tabBar)
        XCTAssertEqual(item.image, configuredImage)
        XCTAssertEqual(item.selectedImage, configuredSelectedImage)
    }

    func testConfigureDoesNotReassignAppearanceWhenAlreadyConfigured() {
        final class CountingTabBar: UITabBar {
            var standardAppearanceWrites = 0
            var scrollEdgeAppearanceWrites = 0

            override var standardAppearance: UITabBarAppearance {
                get { super.standardAppearance }
                set {
                    standardAppearanceWrites += 1
                    super.standardAppearance = newValue
                }
            }

            override var scrollEdgeAppearance: UITabBarAppearance? {
                get { super.scrollEdgeAppearance }
                set {
                    scrollEdgeAppearanceWrites += 1
                    super.scrollEdgeAppearance = newValue
                }
            }
        }

        let tabBar = CountingTabBar()
        tabBar.items = [
            UITabBarItem(title: "Home", image: UIImage(systemName: "house"), tag: 0),
            UITabBarItem(title: "Live TV", image: UIImage(systemName: "tv"), tag: 1)
        ]

        TVTabBarAppearanceConfigurator.configure(tabBar: tabBar)
        XCTAssertEqual(tabBar.standardAppearanceWrites, 1)
        XCTAssertEqual(tabBar.scrollEdgeAppearanceWrites, 1)

        // Repeat calls (e.g. during tab switches or accessory attach) must be a no-op
        // so UIKit does not refresh and blink the top bar.
        TVTabBarAppearanceConfigurator.configure(tabBar: tabBar)
        TVTabBarAppearanceConfigurator.configure(tabBar: tabBar)
        XCTAssertEqual(tabBar.standardAppearanceWrites, 1)
        XCTAssertEqual(tabBar.scrollEdgeAppearanceWrites, 1)
    }

    func testConfigurePreservesOriginalRenderingForBitmapArtwork() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40))
        let circularLogo = renderer.image { context in
            UIColor(white: 0.2, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 40, height: 40)).fill()
            UIColor.red.setFill()
            context.fill(CGRect(x: 12, y: 12, width: 16, height: 16))
        }
        XCTAssertFalse(circularLogo.isSymbolImage)
        XCTAssertEqual(circularLogo.renderingMode, .automatic)

        let item = UITabBarItem(title: "A24", image: circularLogo, selectedImage: circularLogo)
        let tabBar = UITabBar()
        tabBar.items = [item]

        TVTabBarAppearanceConfigurator.configure(tabBar: tabBar)

        let configured = try XCTUnwrap(item.image)
        let configuredSelected = try XCTUnwrap(item.selectedImage)
        XCTAssertEqual(configured.renderingMode, .alwaysOriginal)
        XCTAssertEqual(configuredSelected.renderingMode, .alwaysOriginal)

        // Verify a white-tinted UIImageView still renders the original red center, not a solid white blob.
        let imageView = UIImageView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        imageView.tintColor = .white
        imageView.image = configured
        let rendered = UIGraphicsImageRenderer(size: imageView.bounds.size).image { context in
            imageView.layer.render(in: context.cgContext)
        }
        let cgImage = try XCTUnwrap(rendered.cgImage)
        let data = try XCTUnwrap(cgImage.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        let offset = (cgImage.height / 2) * cgImage.bytesPerRow + (cgImage.width / 2) * (cgImage.bitsPerPixel / 8)
        let b = bytes[offset]
        let g = bytes[offset + 1]
        let r = bytes[offset + 2]
        let a = bytes[offset + 3]
        XCTAssertGreaterThan(a, 200)
        XCTAssertGreaterThan(r, 200, "Expected original red logo pixel, not solid white template tint")
        XCTAssertLessThan(g, 50)
        XCTAssertLessThan(b, 50)
    }
}
