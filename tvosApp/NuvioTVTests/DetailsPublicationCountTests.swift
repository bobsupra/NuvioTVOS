import Combine
import XCTest
@testable import NuvioTV

private final class PublicationCountRepository: MockCatalogRepository {
    override func getMetadata(id: String, type: String) async throws -> NuvioMeta {
        NuvioMeta(id: id, name: "full", type: type)
    }
}

/// The title's page is evaluated again at each publication of its model. These tests count the
/// publications of one moment, so that a write no view reads does not come back.
@MainActor
final class DetailsPublicationCountTests: XCTestCase {
    private let titleID = "publication-count-title"

    private func makeViewModel(_ repository: CatalogRepository) -> DetailsViewModel {
        DetailsViewModel(
            repository: repository,
            streamDiscoveryMode: .repository,
            // The deferred preparation (stream pre-fetch) is kept out of the counts.
            deferredPreparationDelay: { throw CancellationError() },
            enrichmentStarter: { _, _ in },
            isParentalGuideEnabled: { false }
        )
    }

    func testCancellingAModelThatLoadedNothingPublishesNothing() {
        let viewModel = makeViewModel(PublicationCountRepository())
        var publications = 0
        let counter = viewModel.$uiState.dropFirst().sink { _ in publications += 1 }
        defer { counter.cancel() }

        viewModel.cancelAllTasks()

        XCTAssertEqual(publications, 0, "Nothing was loaded, so the page has nothing to draw again")
    }

    func testLoadWithStubbedEnrichmentPublishesTheSeedAndTheMetadataOnly() async {
        let repository = PublicationCountRepository()
        repository.cacheCatalogMetadata(NuvioMeta(id: titleID, name: "seed", type: "movie"))
        let viewModel = makeViewModel(repository)
        var publishedTitles: [String?] = []
        let counter = viewModel.$uiState.dropFirst().sink { publishedTitles.append($0.meta?.name) }
        defer { counter.cancel() }

        await viewModel.loadDetails(id: titleID, type: "movie").value

        XCTAssertEqual(publishedTitles, ["seed", "full"], "One page pass for the seed, one for the metadata")
        viewModel.cancelAllTasks()
    }

    /// A series page whose two episodes got their SeriesGraph ratings (7.1 and 8.2) over the
    /// provider's own (6.0 and 6.6).
    private func makeViewModelWithAppliedEpisodeRatings() -> DetailsViewModel {
        let videos = [
            NuvioVideo(id: "\(titleID):1:1", title: "Ep 1", season: 1, episode: 1, released: "2020-01-01", rating: "6.0"),
            NuvioVideo(id: "\(titleID):1:2", title: "Ep 2", season: 1, episode: 2, released: "2020-01-15", rating: "6.6")
        ]
        let viewModel = makeViewModel(PublicationCountRepository())
        viewModel.applySeriesGraphRatingsForTesting([
            "1:1": SeriesGraphEpisodeRating(season: 1, episode: 1, rating: 7.1, airDate: "2020-01-01"),
            "1:2": SeriesGraphEpisodeRating(season: 1, episode: 2, rating: 8.2, airDate: "2020-01-15")
        ], to: NuvioMeta(id: titleID, name: "Series", type: "series", videos: videos))
        XCTAssertEqual(viewModel.uiState.meta?.videos?.map(\.rating), ["7.1", "8.2"])
        return viewModel
    }

    func testLeavingASeriesPageWithAppliedEpisodeRatingsPublishesNothing() {
        let viewModel = makeViewModelWithAppliedEpisodeRatings()
        var publications = 0
        let counter = viewModel.$uiState.dropFirst().sink { _ in publications += 1 }
        defer { counter.cancel() }

        // Back: the page stops its model's work, then asks to be removed.
        viewModel.cancelAllTasks()

        XCTAssertEqual(publications, 0, "The page is about to go: nothing to draw again")
    }

    func testTheSameTitleLoadedAgainStartsFromTheEpisodeListWithoutTheAppliedRatings() {
        let viewModel = makeViewModelWithAppliedEpisodeRatings()
        viewModel.cancelAllTasks()

        viewModel.loadDetails(id: titleID, type: "series")

        XCTAssertEqual(viewModel.uiState.meta?.videos?.map(\.rating), ["6.0", "6.6"])
        viewModel.cancelAllTasks()
    }
}
