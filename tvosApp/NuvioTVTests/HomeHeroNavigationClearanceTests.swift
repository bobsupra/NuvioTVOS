import SwiftUI
import XCTest
@testable import NuvioTV

/// Home's hero starts at the top of the screen, so its text has to stay below the navigation.
@MainActor
final class HomeHeroNavigationClearanceTests: XCTestCase {
    /// Where the top navigation bar ends on screen. The sidebar's button ends at 109.
    private let navigationBottom = 114
    private let longName = "A Very Long Name of a Second Season That Needs Two Lines Under Its Logo"
    private let overview = "A detective wakes from a coma and crosses the country to find the son who left without a word, while an old friend asks the questions nobody else dared to."
    private let logo = UIGraphicsImageRenderer(size: CGSize(width: 150, height: 136)).pngData { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 150, height: 136))
    }

    func testCompactLogoIsBelowTheNavigation() async throws {
        let hero = try await drawnHero("Compact")
        XCTAssertGreaterThan(hero.logo.lowerBound, navigationBottom)
        XCTAssertEqual(Double(hero.logo.count), 136, accuracy: 1, "The logo keeps its size when nothing else needs the room")
    }

    func testCompactLogoIsBelowTheNavigationOnAContinueWatchingCard() async throws {
        let hero = try await drawnHero("Compact", continuing: true)
        XCTAssertGreaterThan(hero.logo.lowerBound, navigationBottom)
    }

    func testCompactLogoIsBelowTheNavigationWithAnAniListName() async throws {
        let hero = try await drawnHero("Compact", id: "anilist:1", name: longName)
        XCTAssertGreaterThan(hero.logo.lowerBound, navigationBottom)
        let continuing = try await drawnHero("Compact", id: "anilist:1", name: longName, continuing: true)
        XCTAssertGreaterThan(continuing.logo.lowerBound, navigationBottom)
    }

    func testDefaultLayoutKeepsItsHero() async throws {
        let hero = try await drawnHero("Modern", continuing: true)
        XCTAssertEqual(hero.height, 500)
        XCTAssertEqual(Double(hero.logo.count), 136, accuracy: 1)
        XCTAssertEqual(Double(hero.logo.lowerBound), 159, accuracy: 1)
        let named = try await drawnHero("Modern", id: "anilist:1", name: longName, continuing: true)
        XCTAssertEqual(Double(named.logo.count), 100, accuracy: 1)
        XCTAssertEqual(Double(named.logo.lowerBound), 117, accuracy: 1)
    }

    /// The rows stay where they are when focus moves between a folder and a title.
    func testCompactFolderHeroIsAsTallAsATitleHero() async throws {
        let suite = "HomeHeroNavigationClearanceTests.folder"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Compact", forKey: SettingsKey.homeLayout)
        let folder = try JSONDecoder().decode(NuvioCollectionFolder.self, from: Data(#"{"id":"f","title":"Folder"}"#.utf8))
        let view = TVCollectionFolderHeroView(folder: TVCollectionFolderItem(collectionId: "c", folder: folder, sources: []))
            .defaultAppStorage(defaults)
        let height = UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 1920, height: 1080)).height
        let title = try await drawnHero("Compact")
        XCTAssertEqual(height, title.height)
    }

    /// The rows of points the logo covers, from the top of the screen, and the hero's height.
    private func drawnHero(
        _ layout: String, id: String = "synthetic:hero", name: String = "Film", continuing: Bool = false
    ) async throws -> (logo: Range<Int>, height: CGFloat) {
        let suite = "HomeHeroNavigationClearanceTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(layout, forKey: SettingsKey.homeLayout)
        let logoURL = "data:image/png;base64," + logo.base64EncodedString()
        // A small image: the cache takes it only when told not to expect a full-size one.
        _ = await BackdropImageCache.shared.image(for: try XCTUnwrap(URL(string: logoURL)), minimumBytes: 0)

        let meta = NuvioMeta(
            id: id, name: name, description: overview, logoUrl: logoURL, type: "series",
            genres: ["Crime"], rating: 7.5, released: "2025-07-11", status: "Ended"
        )
        let item = ContinueWatchingItem(
            meta: meta, streamUrl: "", position: 600, duration: 1800,
            lastWatchedAt: Date(timeIntervalSince1970: 1), season: 1, episode: 1, released: "2025-07-11"
        )
        let hero = TVHeroView(meta: meta, continueItem: continuing ? item : nil) {}.defaultAppStorage(defaults)
        let height = UIHostingController(rootView: hero).sizeThatFits(in: CGSize(width: 1920, height: 1080)).height

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: hero
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.black)
            .ignoresSafeArea())
        window.isHidden = false
        defer {
            window.isHidden = true
            defaults.removePersistentDomain(forName: suite)
        }
        var rows: Range<Int>?
        for _ in 0..<100 where rows == nil {
            try await Task.sleep(for: .milliseconds(20))
            rows = redRows(of: window)
        }
        return (try XCTUnwrap(rows, "The logo never appeared"), height)
    }

    private func redRows(of window: UIWindow) -> Range<Int>? {
        let width = 300, height = 520
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        UIGraphicsPopContext()
        let red = (0..<height).filter { row in
            (0..<width).contains { pixels[(row * width + $0) * 4] > 200 && pixels[(row * width + $0) * 4 + 1] < 60 }
        }
        guard let first = red.first, let last = red.last else { return nil }
        return first..<(last + 1)
    }
}
