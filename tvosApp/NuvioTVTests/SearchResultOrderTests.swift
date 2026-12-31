import XCTest
@testable import NuvioTV

/// "shannara", filter on All: every film came before the first show, whatever their names.
@MainActor
final class SearchResultOrderTests: XCTestCase {
    private let films = titles("movie", ["Bholaa Shankar", "The Sword of Shannara", "Shankara"])
    private let shows = titles("series", ["Shankar's Fairies", "The Shannara Chronicles"])
    private lazy var ranked = [shows[1]] + films + [shows[0]]

    func testTheClosestNameComesFirstFilmOrShow() async throws {
        let repository = StepwiseSearchRepository()
        for model in models(repository) {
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
            model.order.focusMoved(to: shows[0].id)
            model.searchText = "shannara c"
            XCTAssertFalse(model.order.isHeld, "other words start afresh")
            model.searchText = ""
        }
    }

    func testNoShowIsMovedAboveATitleThatHasFocus() {
        var order = SearchResultOrder()
        order.focusMoved(to: "person:1")
        XCTAssertFalse(order.isHeld)
        XCTAssertEqual(order.arrange(films, for: "shannara"), films)
        order.focusMoved(to: films[2].id)
        for _ in 0..<2 { XCTAssertEqual(order.arrange(films + shows, for: "shannara"), films + shows) }
        order.release()
        XCTAssertEqual(order.arrange(films + shows, for: "shannara"), ranked)
        // One that is up already stays there.
        order.focusMoved(to: films[2].id)
        XCTAssertEqual(order.arrange(films + shows, for: "shannara"), ranked)
    }

    func testOneShowGoesAboveTheFilmsThatMatchLess() {
        let train = NuvioMeta(id: "anilist:112151", name: "Kimetsu no Yaiba: Mugen Ressha-hen", type: "movie", year: nil)
        for (query, films, shows, expected) in [
            ("fargo", ["Fargo", "Wells Fargo"], ["Fargo", "Fargo Rock City"], ["Fargo", "Fargo", "Wells Fargo", "Fargo Rock City"]),
            ("AMELIE", ["Little Amélie"], ["Amélie"], ["Amélie", "Little Amélie"]),
            ("oceans 11", ["Oceans of 11"], ["Ocean's 11"], ["Ocean's 11", "Oceans of 11"]),
            ("the godfather", ["Le Parrain", "The Godfather"], ["The Godfather of Harlem"], ["Le Parrain", "The Godfather", "The Godfather of Harlem"]),
            ("ten", ["Tenet", "Castle in the Sky"], ["Ten Percent"], ["Tenet", "Ten Percent", "Castle in the Sky"]),
            ("?!", ["Shankara"], ["Dark"], ["Shankara", "Dark"]),
        ] {
            var order = SearchResultOrder()
            XCTAssertEqual(order.arrange(titles("movie", films) + titles("series", shows), for: query).map(\.name), expected, query)
        }
        var order = SearchResultOrder()
        let film = titles("movie", ["Immortal Demon Slayer"]), show = titles("series", ["Demon Slayer"])
        XCTAssertEqual(order.arrange([train] + film + show, for: "demon slayer"), [train] + show + film, "AniList's cards stay first")
    }

    /// TMDB translates names after the search, and the search keeps the translated titles for later.
    func testATranslatedNameKeepsItsPlace() {
        var order = SearchResultOrder()
        let translated = NuvioMeta(id: shows[1].id, name: "Les Chroniques", type: "series", year: nil)
        XCTAssertEqual(order.arrange(films + shows, for: "shannara"), ranked)
        _ = order.arrange(films, for: "bholaa")
        XCTAssertEqual(order.arrange(films + [shows[0], translated], for: "shannara").first, translated)
    }

    /// Sources also find a title by its original name, a translation or a synonym, which its card doesn't
    /// show: it keeps its place. Real answers, shortened: AniList with romaji titles, a TMDB add-on in
    /// French, Cinemeta.
    func testATitleFoundByAnotherNameKeepsItsPlace() async throws {
        let repository = StepwiseSearchRepository()
        let aniList = NuvioMeta(id: "anilist:16498", name: "Shingeki no Kyojin", type: "series", year: nil)
        for model in models(repository) {
            for (query, answers) in [
                ("attack on titan", [aniList] + titles("movie", (1...20).map { "Attack on Titan \($0)" })),
                ("the shining", titles("movie", ["Shining", "Making 'The Shining'", "L'Ensorceleuse", "The Shining Future"])),
                ("le parrain", titles("movie", ["The Godfather", "Gotti"]) + titles("series", ["Steve Schapiro raconte Le parrain"])),
            ] {
                repository.search = nil
                model.searchText = query
                try await waitUntil { repository.search != nil }
                repository.answer(answers)
                try await waitUntil { model.results.count == answers.count }
                XCTAssertEqual(model.results.map(\.name), answers.map(\.name), query)
            }
            model.searchText = ""
        }
    }

    /// The source listed first answers last, and a card has the focus already.
    func testTheFirstSourcesTitlesComeFirstHoweverLateTheyAnswer() async throws {
        let repository = StepwiseSearchRepository()
        let late = titles("movie", ["The Matrix", "The Matrix Reloaded"]), early = titles("movie", ["Matrix Fan Film", "Matrix Recut"])
        for model in models(repository) {
            repository.search = nil
            model.searchText = "matrix"
            try await waitUntil { repository.search != nil }
            repository.answer(early)
            try await waitUntil { model.results == early }
            model.order.focusMoved(to: early[0].id)
            repository.answer(late + early)
            try await waitUntil { model.results.count == 4 }
            XCTAssertEqual(model.results, late + early)
            model.searchText = ""
        }
    }

    /// Only the first titles get their full record: the show moved up, and the films that had it without the show.
    func testTheShowMovedUpGetsItsFullRecord() async throws {
        let settings = ProfileSettings.current, history = settings.object(forKey: SearchHistoryStore.storageKey)
        defer { settings.set(history, forKey: SearchHistoryStore.storageKey) }
        let repository = StepwiseSearchRepository()
        let films = titles("movie", (1...30).map { "Unrelated \($0)" }), show = titles("series", ["Shannara"])
        for model in models(repository) {
            repository.search = nil
            model.searchText = "shannara"
            try await waitUntil { repository.search != nil }
            repository.answer(films)
            try await waitUntil { model.results == films }
            // The show comes after a film has had the focus: it is moved up later, by the filter.
            model.order.focusMoved(to: films[0].id)
            repository.answer(films + show, isFinal: true)
            try await waitUntil { model.results.contains { $0.tmdbId != nil } }
            XCTAssertEqual(model.results.map(\.id), (films + show).map(\.id))
            model.setType(.all)
            XCTAssertEqual(model.results.map(\.id), (show + films).map(\.id))
            XCTAssertEqual(model.results.filter { $0.tmdbId != nil }.map(\.id), (show + films.prefix(24)).map(\.id))
            XCTAssertEqual(model.listedResults.map(\.id), (films + show).map(\.id), "voice search reads the sources' order")
            model.searchText = ""
        }
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", line: line)
    }
}

private func titles(_ type: String, _ names: [String]) -> [NuvioMeta] {
    names.map { NuvioMeta(id: "\(type):\($0)", name: $0, type: type, year: nil) }
}

/// Never timed out: a slow machine must not end a search that the test left open.
@MainActor
private func models(_ repository: CatalogRepository) -> [any OrderedSearchModel] {
    [SearchViewModel(repository: repository, searchTimeout: 600), NetflixSearchViewModel(repository: repository, searchTimeout: 600)]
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

    func answer(_ results: [NuvioMeta], isFinal: Bool = false) {
        search?.yield(CatalogSearchProgress(results: results, isFinal: isFinal, isComplete: isFinal))
    }

    override func getMetadata(id: String, type: String) async throws -> NuvioMeta {
        NuvioMeta(id: id, name: "Full", tmdbId: abs(id.hashValue), type: type, year: nil)
    }
}
