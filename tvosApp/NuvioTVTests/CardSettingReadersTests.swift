import SwiftUI
import XCTest
@testable import NuvioTV

/// The cards of Discover, the Library and a company's page take their settings from the shared
/// `CardAppearance`: a reader of their own is one more settings observer for each card on screen.
@MainActor
final class CardSettingReadersTests: XCTestCase {
    private let suite = "nuvio.tests.cardSettingReaders.\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!

    private let discover = DiscoverCard(
        meta: NuvioMeta(id: "tt0000143", name: "Dune", type: "movie"), retainFocusAppearance: true, action: {}
    )
    private let library = LibraryItemButton(
        item: StremioMeta(id: "tt0000143", name: "Dune", contentType: "movie"), retainFocusAppearance: true, action: {}
    )
    private let company = ProductionBrowseCard(title: RelatedTitle(
        id: "tt0000143", type: "movie", name: "Dune", posterURL: nil, year: nil, rating: nil, overview: nil
    ), onSelect: {})

    /// `smoothFocus` is not here: it changes how a card moves, not how it looks at rest.
    private let changes: [(key: String, value: Any)] = [
        (SettingsKey.posterLabels, true),
        (SettingsKey.focusHighlighter, true),
        (SettingsKey.cardCornerRadius, CardCornerRadiusOption.pill.rawValue),
        (SettingsKey.liquidGlassCards, false),
        (SettingsKey.customPosterURLPattern, "https://card-setting-readers.invalid/{imdb_id}.png"),
        (SettingsKey.customPosterEnabledScreens, CustomPosterScreen.home.rawValue)
    ]

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        await PosterArtworkCache.clearAllArtwork()
    }

    func testNoCardReadsASettingByItself() {
        XCTAssertEqual(settingReaders(of: discover), [])
        XCTAssertEqual(settingReaders(of: library), [])
        XCTAssertEqual(settingReaders(of: company), [])
    }

    func testTheSharedValueFollowsEachSettingTheCardsUse() async throws {
        var shared: CardAppearance?
        let window = try show(AppearanceProbe { shared = $0 })
        defer { window.isHidden = true }
        XCTAssertEqual(shared, CardAppearance())

        for (key, value) in changes + [(SettingsKey.smoothFocus, false)] {
            let before = shared
            defaults.set(value, forKey: key)
            for _ in 0..<100 where shared == before { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertNotEqual(shared, before, key)
            XCTAssertEqual(shared, CardAppearance.stored(in: defaults), key)
        }
    }

    func testEachCardShowsEachSettingAsItChanges() async throws {
        let poster = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 30)).pngData {
            UIColor.red.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 20, height: 30))
        }
        let posterURL = try XCTUnwrap(URL(string: "https://card-setting-readers.invalid/tt0000143.png"))
        await PosterDiskCache.shared.store(poster, for: posterURL)
        try await assertShowsChanges("Discover", discover, changes)
        try await assertShowsChanges("Library", library, changes)
        try await assertShowsChanges("company", company, changes.filter { !$0.key.contains("customPoster") })
    }

    private func assertShowsChanges(_ name: String, _ card: some View, _ changes: [(key: String, value: Any)]) async throws {
        defaults.removePersistentDomain(forName: suite)
        let window = try show(card)
        defer { window.isHidden = true }
        for (key, value) in changes {
            // At rest once ten frames in a row are the same: the last change and the focus are drawn.
            var before = Data(), same = 0
            for _ in 0..<200 where same < 10 {
                try await Task.sleep(for: .milliseconds(20))
                let next = try pixels(in: window)
                (before, same) = (next, next == before ? same + 1 : 0)
            }
            XCTAssertEqual(same, 10, "The \(name) card never came to rest")
            defaults.set(value, forKey: key)
            var after = before
            for _ in 0..<100 where after == before {
                try await Task.sleep(for: .milliseconds(20))
                after = try pixels(in: window)
            }
            XCTAssertNotEqual(after, before, "\(key) changed nothing on the \(name) card")
        }
    }

    /// Shows `view` below the app's one reader of the card settings, in the key window: the company
    /// card looks focused only when it is.
    private func show(_ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: view.modifier(CardAppearanceProvider()).defaultAppStorage(defaults)
        )
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func pixels(in window: UIWindow) throws -> Data {
        let card = CGRect(x: window.bounds.midX - 200, y: window.bounds.midY - 300, width: 400, height: 600)
        let image = UIGraphicsImageRenderer(bounds: card).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        return try XCTUnwrap(image.cgImage?.dataProvider?.data as Data?)
    }

    private func settingReaders(of card: some View) -> [String] {
        Mirror(reflecting: card).children
            .filter { String(describing: type(of: $0.value)).hasPrefix("AppStorage<") }.compactMap(\.label)
    }
}

private struct AppearanceProbe: View {
    let onChange: (CardAppearance) -> Void
    @Environment(\.cardAppearance) private var cardAppearance

    var body: some View {
        let _ = onChange(cardAppearance)
        Color.clear
    }
}
