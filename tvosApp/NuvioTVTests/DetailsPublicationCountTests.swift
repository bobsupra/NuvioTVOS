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
}
