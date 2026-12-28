import SwiftUI
import XCTest
@testable import NuvioTV

/// The root view shows none of the Search, Library and Home models' values: observing them would
/// evaluate it at each typed letter, search result, Home row and library change.
@MainActor
final class RootModelObservationTests: XCTestCase {
    private let repository = ScriptedSearchRepository()
    private var models: TVTabModels!
    private var recentSearches: Any?

    override func setUp() async throws {
        recentSearches = ProfileSettings.current.object(forKey: SearchHistoryStore.storageKey)
        ProfileSettings.current.removeObject(forKey: SearchHistoryStore.storageKey)
        models = TVTabModels(
            search: SearchViewModel(repository: repository),
            netflixSearch: NetflixSearchViewModel(repository: repository)
        )
    }

    override func tearDown() async throws {
        models = nil
        ProfileSettings.current.set(recentSearches, forKey: SearchHistoryStore.storageKey)
    }

    func testRootObservesNoTabModel() {
        let properties = Mirror(reflecting: ContentView()).children
        for property in properties {
            let name = property.label ?? ""
            XCTAssertFalse(observes(SearchViewModel.self, property.value), "\(name) observes Search")
            XCTAssertFalse(observes(NetflixSearchViewModel.self, property.value), "\(name) observes Netflix Search")
            XCTAssertFalse(observes(LibraryViewModel.self, property.value), "\(name) observes Library")
            XCTAssertFalse(observes(TVHomeStore.self, property.value), "\(name) observes Home")
        }
        XCTAssertTrue(properties.contains { $0.value is StateObject<TVTabModels> })
    }

    func testSearchPublishesNothingToTheRoot() async throws {
        var rootPublications = 0
        var searchPublications = 0
        let subscriptions = [
            models.objectWillChange.sink { rootPublications += 1 },
            models.search.objectWillChange.sink { searchPublications += 1 },
            models.netflixSearch.objectWillChange.sink { searchPublications += 1 }
        ]
        defer { subscriptions.forEach { $0.cancel() } }

        models.search.searchText = "Du"
        try await waitUntil { models.search.results.count == 1 && models.search.isLoading }
        repository.finish()
        try await waitUntil { models.search.results.count == 2 && !models.search.isLoading }
        models.netflixSearch.searchText = "Du"
        try await waitUntil { models.netflixSearch.results.count == 1 && models.netflixSearch.isLoading }
        repository.finish()
        try await waitUntil { models.netflixSearch.results.count == 2 && !models.netflixSearch.isLoading }

        XCTAssertGreaterThan(searchPublications, 0)
        XCTAssertEqual(rootPublications, 0)
    }

    func testHomeAndLibraryPublishNothingToTheRoot() {
        var rootPublications = 0
        var tabPublications: [String] = []
        let subscriptions = [
            models.objectWillChange.sink { rootPublications += 1 },
            models.home.objectWillChange.sink { tabPublications.append("home") },
            models.library.objectWillChange.sink { tabPublications.append("library") }
        ]
        defer { subscriptions.forEach { $0.cancel() } }

        models.home.sections = []
        models.library.items = []

        XCTAssertEqual(Set(tabPublications), ["home", "library"])
        XCTAssertEqual(rootPublications, 0)
    }

    func testSearchTabShowsResultsWithoutTheRoot() async throws {
        try await assertShowsResultsWithoutTheRoot(models.search) {
            SearchView(viewModel: $0.search, showDiscover: false, onContentClick: { _, _ in })
        }
    }

    func testNativeSearchTabShowsResultsWithoutTheRoot() async throws {
        try await assertShowsResultsWithoutTheRoot(models.search) {
            NativeSearchView(
                viewModel: $0.search, showDiscover: false, forcedLayoutMode: .linear, onContentClick: { _, _ in }
            )
        }
    }

    func testNetflixSearchTabShowsResultsWithoutTheRoot() async throws {
        try await assertShowsResultsWithoutTheRoot(models.netflixSearch) {
            NetflixSearchView(viewModel: $0.netflixSearch, showDiscover: false, onContentClick: { _, _ in })
        }
    }

    private func assertShowsResultsWithoutTheRoot(
        _ search: any RootTestSearchModel,
        @ViewBuilder tab: @escaping (TVTabModels) -> some View
    ) async throws {
        var rootEvaluations = 0
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: RootStandIn(models: self.models, onEvaluation: { rootEvaluations += 1 }, tab: tab)
        )
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        XCTAssertEqual(rootEvaluations, 1)
        XCTAssertEqual(cardCount(in: window), 0)

        search.searchText = "Du"
        try await waitUntil { cardCount(in: window) == 1 }
        repository.finish()
        try await waitUntil { cardCount(in: window) == 2 }

        XCTAssertEqual(rootEvaluations, 1)
    }

    private func observes<Model: ObservableObject>(_: Model.Type, _ property: Any) -> Bool {
        property is StateObject<Model> || property is ObservedObject<Model> || property is EnvironmentObject<Model>
    }

    /// The focusable cards of the results grid. Netflix Search's list of titles is a scroll view too,
    /// but its rows are not reported.
    private func cardCount(in view: UIView) -> Int {
        guard let grid = view as? UIScrollView else { return view.subviews.reduce(0) { $0 + cardCount(in: $1) } }
        return focusableCount(in: grid)
    }

    private func focusableCount(in container: UIFocusItemContainer) -> Int {
        container.focusItems(in: CGRect(x: 0, y: 0, width: 2000, height: 2000)).reduce(0) { count, item in
            count + (item.canBecomeFocused ? 1 : 0) + (item.focusItemContainer.map { focusableCount(in: $0) } ?? 0)
        }
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) async throws {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out", line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
private protocol RootTestSearchModel: AnyObject {
    var searchText: String { get set }
}

extension SearchViewModel: RootTestSearchModel {}
extension NetflixSearchViewModel: RootTestSearchModel {}

/// Keeps the tab models as `ContentView` does, with a Search tab under it.
private struct RootStandIn<Tab: View>: View {
    @StateObject var models: TVTabModels
    let onEvaluation: () -> Void
    @ViewBuilder let tab: (TVTabModels) -> Tab

    var body: some View {
        let _ = onEvaluation()
        tab(models)
    }
}

/// Answers a search with one title, then with two when the test ends it.
private final class ScriptedSearchRepository: MockCatalogRepository {
    private var continuation: AsyncThrowingStream<CatalogSearchProgress, Error>.Continuation?

    override func searchProgressively(query: String) -> AsyncThrowingStream<CatalogSearchProgress, Error> {
        AsyncThrowingStream { continuation in
            self.continuation = continuation
            continuation.yield(CatalogSearchProgress(results: [title(1)], isFinal: false, isComplete: false))
        }
    }

    func finish() {
        continuation?.yield(CatalogSearchProgress(results: [title(1), title(2)], isFinal: true, isComplete: true))
        continuation?.finish()
    }

    private func title(_ number: Int) -> NuvioMeta {
        NuvioMeta(
            id: "dune_\(number)", name: "Dune \(number)", posterUrl: "poster", backgroundUrl: "backdrop",
            logoUrl: "logo", imdbId: "tt000000\(number)", tmdbId: number, type: "movie", year: 2024, runtime: "100 min"
        )
    }
}
