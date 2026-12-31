import XCTest
@testable import NuvioTV

/// "shannara", filter on All: every film came before the first show, whatever their names.
@MainActor
final class SearchResultOrderTests: XCTestCase {
    private let films = titles("movie", ["Bholaa Shankar", "The Sword of Shannara", "Shankara"])
    private let shows = titles("series", ["Shankar's Fairies", "The Shannara Chronicles"])
    private lazy var ranked = [shows[1], films[1], films[0], films[2], shows[0]]

    func testTheClosestNameComesFirstFilmOrShow() async throws {
        let repository = StepwiseSearchRepository()
        for model in [SearchViewModel(repository: repository), NetflixSearchViewModel(repository: repository)] as [any OrderedSearchModel] {
            repository.search = nil
            model.searchText = "shannara"
            try await waitUntil { repository.search != nil }
            repository.answer(films + shows)
            try await waitUntil { model.results == self.ranked }
            XCTAssertEqual(model.listedResults, films + shows, "voice search reads the sources' order")
            model.setType(.movie)
            XCTAssertEqual(model.results, films)
            model.setType(.series)
            XCTAssertEqual(model.results, shows)
            model.order.focusMoved(to: shows[0].id)
            model.setType(.all)
            XCTAssertEqual(model.results, ranked)
            model.searchText = ""
        }
    }

    func testTitlesOnScreenKeepTheirPlacesOnceOneHasFocus() {
        var order = SearchResultOrder()
        order.focusMoved(to: "person:1")
        XCTAssertFalse(order.isHeld)
        order.focusMoved(to: films[2].id)
        XCTAssertEqual(
            order.arrange(films + shows, for: "shannara", shown: [films[2]]),
            [films[2], shows[1], films[1], films[0], shows[0]]
        )
        order.release()
        XCTAssertEqual(order.arrange(films + shows, for: "shannara", shown: [films[2]]), ranked)
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", line: line)
    }
}

private func titles(_ type: String, _ names: [String]) -> [NuvioMeta] {
    names.map { NuvioMeta(id: "\(type):\($0)", name: $0, type: type, year: nil) }
}

@MainActor
private protocol OrderedSearchModel: AnyObject {
    var searchText: String { get set }
    var results: [NuvioMeta] { get }
    var listedResults: [NuvioMeta] { get }
    var order: SearchResultOrder { get set }
    func setType(_ type: SearchContentType)
}

extension SearchViewModel: OrderedSearchModel {}
extension NetflixSearchViewModel: OrderedSearchModel {}

/// Answers when told to, and leaves the search open.
private final class StepwiseSearchRepository: MockCatalogRepository {
    var search: AsyncThrowingStream<CatalogSearchProgress, Error>.Continuation?

    override func searchProgressively(query: String) -> AsyncThrowingStream<CatalogSearchProgress, Error> {
        AsyncThrowingStream { self.search = $0 }
    }

    func answer(_ results: [NuvioMeta]) {
        search?.yield(CatalogSearchProgress(results: results, isFinal: false, isComplete: false))
    }
}
