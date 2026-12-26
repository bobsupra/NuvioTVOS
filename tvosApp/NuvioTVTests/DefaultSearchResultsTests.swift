import SwiftUI
import XCTest
@testable import NuvioTV

/// Every move along the results redraws the default Search layout, which tested the release date of
/// every title again at each reading of the list.
@MainActor
final class DefaultSearchResultsTests: XCTestCase {
    private let suite = "default-search-results-\(UUID().uuidString)"
    private lazy var settings = UserDefaults(suiteName: suite)!
    private let repository = OpenEndedSearchRepository()
    private lazy var viewModel = NetflixSearchViewModel(repository: repository, searchTimeout: 600)
    private var window: UIWindow!
    private var releaseTests = 0

    override func setUp() async throws {
        settings.set(true, forKey: SettingsKey.hideUnreleased)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
    }

    override func tearDown() async throws {
        // Ends the search left open.
        viewModel.searchText = ""
        window.isHidden = true
        window = nil
        settings.removePersistentDomain(forName: suite)
    }

    func testAMoveTestsNoReleaseDate() async throws {
        try await show(titles: 40)
        XCTAssertGreaterThanOrEqual(releaseTests, 40)
        try await moveFocus(toCard: 0)
        releaseTests = 0
        try await moveFocus(toCard: 1)
        XCTAssertEqual(releaseTests, 0)
    }

    func testTheListFollowsTheResultsTheTypeAndTheSetting() async throws {
        try await show(titles: 8)
        XCTAssertEqual(cards.count, 5)

        repository.answer(titles: 5)
        try await waitUntil { self.cards.count == 3 }

        settings.set(false, forKey: SettingsKey.hideUnreleased)
        try await waitUntil { self.cards.count == 5 }

        settings.set(true, forKey: SettingsKey.hideUnreleased)
        try await waitUntil { self.cards.count == 3 }

        // Of titles 2, 3 and 5, only 2 is a series.
        viewModel.setType(.series)
        try await waitUntil { self.cards.count == 1 }
    }

    private func show(titles: Int) async throws {
        let memo = ReleasedTitlesMemo { [unowned self] in
            releaseTests += 1
            return ContentReleasePolicy.isUnreleased($0)
        }
        window.rootViewController = FocusHost(rootView: AnyView(NetflixSearchView(
            viewModel: viewModel, showDiscover: false, onContentClick: { _, _ in }, resultsMemo: memo
        )
        .transaction { $0.animation = nil }
        .defaultAppStorage(settings)))
        window.makeKeyAndVisible()
        repository.titles = titles
        viewModel.searchText = "title"
        try await waitUntil { !self.cards.isEmpty }
    }

    private func moveFocus(toCard index: Int) async throws {
        let host = try XCTUnwrap(window.rootViewController as? FocusHost)
        let card = cards[index]
        host.preferredItem = card
        host.setNeedsFocusUpdate()
        try await waitUntil { UIFocusSystem.focusSystem(for: self.window)?.focusedItem?.frame == card.frame }
        // Draws what the move changed.
        window.layoutIfNeeded()
    }

    /// The posters on screen, in reading order, without the rows of the list of titles beside them.
    private var cards: [UIFocusItem] {
        func scrollViews(in view: UIView) -> [UIScrollView] {
            (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        func items(in container: UIFocusItemContainer) -> [UIFocusItem] {
            container.focusItems(in: CGRect(x: 0, y: 0, width: 2000, height: 2000)).flatMap { item in
                (item.canBecomeFocused && item.frame.height > 200 ? [item] : [])
                    + (item.focusItemContainer.map(items) ?? [])
            }
        }
        return scrollViews(in: window).flatMap(items)
            .sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        guard condition() else {
            XCTFail("timed out", line: line)
            throw CancellationError()
        }
    }
}

private final class FocusHost: UIHostingController<AnyView> {
    var preferredItem: UIFocusEnvironment?
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        preferredItem.map { [$0] } ?? super.preferredFocusEnvironments
    }
}

/// Answers a search and leaves it open, so that no title is refreshed behind the results.
private final class OpenEndedSearchRepository: MockCatalogRepository {
    var titles = 0
    private var continuation: AsyncThrowingStream<CatalogSearchProgress, Error>.Continuation?

    override func searchProgressively(query: String) -> AsyncThrowingStream<CatalogSearchProgress, Error> {
        AsyncThrowingStream { continuation in
            self.continuation = continuation
            answer(titles: titles)
        }
    }

    /// Every third title from the first is not released, every second one is a series.
    func answer(titles: Int) {
        let results = (1...titles).map { number in
            NuvioMeta(
                id: "title_\(number)", name: "Title \(number)", posterUrl: nil, backgroundUrl: nil, logoUrl: nil,
                imdbId: nil, tmdbId: number, type: number.isMultiple(of: 2) ? "series" : "movie",
                year: number % 3 == 1 ? 2999 : 2020, runtime: nil
            )
        }
        continuation?.yield(CatalogSearchProgress(results: results, isFinal: false, isComplete: false))
    }
}
