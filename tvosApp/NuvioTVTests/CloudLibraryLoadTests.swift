import Foundation
import XCTest
@testable import NuvioTV

@MainActor
final class CloudLibraryLoadTests: XCTestCase {
    private func item(_ id: String) -> CloudItem {
        CloudItem(providerId: "torbox", id: id, type: .torrent, name: id,
                  status: nil, sizeBytes: nil, files: [])
    }

    private func store() -> UserDefaults {
        UserDefaults(suiteName: "nuvio.tv.tests.cloud-load.\(UUID().uuidString)")!
    }

    func testSuccessfulLoadPublishesItemsAndFinishesLoading() async {
        let expected = [item("current")]
        let model = CloudLibraryViewModel(store: store(), loadItems: { expected })
        await model.load()
        XCTAssertEqual(model.items, expected)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
    }

    func testCurrentEmptyLoadStillReportsEmptyLibrary() async {
        let model = CloudLibraryViewModel(store: store(), loadItems: { [] })
        await model.load()
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testAlreadyCancelledLoadDoesNotStartProviderWork() async {
        var calls = 0
        let model = CloudLibraryViewModel(store: store()) {
            calls += 1
            return []
        }
        let task = Task { await model.load() }
        task.cancel()
        await task.value
        XCTAssertEqual(calls, 0)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
    }

    func testCancelledLateSuccessPreservesExistingItems() async {
        let started = expectation(description: "pending load")
        let gate = CloudLoadGate { started.fulfill() }
        let existing = [item("existing")]
        var calls = 0
        let model = CloudLibraryViewModel(store: store()) {
            calls += 1
            if calls == 1 { return existing }
            return try await gate.load()
        }
        await model.load()
        let pending = Task { await model.load() }
        await fulfillment(of: [started], timeout: 2)
        pending.cancel()
        gate.finish(.success([]))
        await pending.value
        XCTAssertEqual(model.items, existing)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testOlderSuccessCannotReplaceLatestItems() async {
        let started = expectation(description: "old load")
        let gate = CloudLoadGate { started.fulfill() }
        let current = [item("current")]
        var calls = 0
        let model = CloudLibraryViewModel(store: store()) {
            calls += 1
            if calls == 1 { return try await gate.load() }
            return current
        }
        let old = Task { await model.load() }
        await fulfillment(of: [started], timeout: 2)
        await model.load()
        gate.finish(.success([]))
        await old.value
        XCTAssertEqual(model.items, current)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testOlderFailureCannotStopNewerSpinnerOrPublishError() async {
        let firstStarted = expectation(description: "old load")
        let secondStarted = expectation(description: "new load")
        let firstGate = CloudLoadGate { firstStarted.fulfill() }
        let secondGate = CloudLoadGate { secondStarted.fulfill() }
        var calls = 0
        let model = CloudLibraryViewModel(store: store()) {
            calls += 1
            return try await (calls == 1 ? firstGate : secondGate).load()
        }
        let old = Task { await model.load() }
        await fulfillment(of: [firstStarted], timeout: 2)
        let latest = Task { await model.load() }
        await fulfillment(of: [secondStarted], timeout: 2)
        firstGate.finish(.failure(URLError(.cannotConnectToHost)))
        await old.value
        XCTAssertTrue(model.isLoading)
        XCTAssertNil(model.errorMessage)
        let expected = [item("current")]
        secondGate.finish(.success(expected))
        await latest.value
        XCTAssertEqual(model.items, expected)
        XCTAssertFalse(model.isLoading)
    }
}

@MainActor
private final class CloudLoadGate {
    private let onStarted: () -> Void
    private var continuation: CheckedContinuation<[CloudItem], Error>?

    init(onStarted: @escaping () -> Void) { self.onStarted = onStarted }

    func load() async throws -> [CloudItem] {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            onStarted()
        }
    }

    func finish(_ result: Result<[CloudItem], Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}


@MainActor
final class CloudPlaybackMetadataTests: XCTestCase {
    func testCloudSelectionParsesMovieAndPreservesFilenameAndSize() {
        let url = URL(string: "https://cdn.example/movie.mkv")!
        let file = CloudFile(
            id: "f-movie",
            name: "Inception.2010.1080p.BluRay.x264.mkv",
            sizeBytes: 4_200_000_000,
            mimeType: "video/x-matroska",
            playable: true,
            playbackUrl: nil
        )
        let selection = NuvioMeta.cloudSelection(
            url: url,
            itemName: "Inception",
            file: file,
            resolvedFilename: nil,
            resolvedVideoSize: 4_300_000_000
        )
        XCTAssertEqual(selection.meta.id, "cloud:f-movie")
        XCTAssertEqual(selection.meta.type, "movie")
        XCTAssertEqual(selection.meta.name, "Inception")
        XCTAssertEqual(selection.meta.year, 2010)
        XCTAssertEqual(selection.subtitle, "")
        XCTAssertEqual(selection.filename, "Inception.2010.1080p.BluRay.x264.mkv")
        XCTAssertEqual(selection.videoSize, 4_300_000_000)

        let noExtFile = CloudFile(
            id: "f-noext",
            name: "The.Matrix.1999",
            sizeBytes: 2_000_000_000,
            mimeType: nil,
            playable: true,
            playbackUrl: nil
        )
        let overridden = NuvioMeta.cloudSelection(
            url: url,
            itemName: "The.Matrix.1999",
            file: noExtFile,
            resolvedFilename: "The.Matrix.1999.UHD.mkv",
            resolvedVideoSize: nil
        )
        XCTAssertEqual(overridden.meta.type, "movie")
        XCTAssertEqual(overridden.meta.name, "The Matrix")
        XCTAssertEqual(overridden.meta.year, 1999)
        XCTAssertEqual(overridden.filename, "The.Matrix.1999.UHD.mkv")
        XCTAssertEqual(overridden.videoSize, 2_000_000_000)
    }

    func testCloudSelectionParsesSeriesEpisodeFromFileOrParentFolder() {
        let url = URL(string: "https://cdn.example/episode.mkv")!
        let directEpisode = CloudFile(
            id: "f-ep1",
            name: "Breaking.Bad.S01E02.1080p.WEB-DL.mkv",
            sizeBytes: 1_500_000_000,
            mimeType: "video/x-matroska",
            playable: true,
            playbackUrl: nil
        )
        let parsedDirect = NuvioMeta.cloudSelection(
            url: url,
            itemName: "Breaking Bad",
            file: directEpisode,
            resolvedFilename: nil,
            resolvedVideoSize: nil
        )
        XCTAssertEqual(parsedDirect.meta.type, "series")
        XCTAssertEqual(parsedDirect.meta.name, "Breaking Bad")
        XCTAssertEqual(parsedDirect.subtitle, "S1 · E2")

        let folderEpisode = CloudFile(
            id: "f-ep2",
            name: "02 - Cat's in the Bag.mkv",
            sizeBytes: 1_200_000_000,
            mimeType: "video/x-matroska",
            playable: true,
            playbackUrl: nil
        )
        let parsedFolder = NuvioMeta.cloudSelection(
            url: url,
            itemName: "Breaking Bad/Season 01",
            file: folderEpisode,
            resolvedFilename: nil,
            resolvedVideoSize: nil
        )
        XCTAssertEqual(parsedFolder.meta.type, "series")
        XCTAssertEqual(parsedFolder.subtitle, "S1 · E2")
    }

    func testCloudLibraryViewModelPlaySelectionResolvesMetadataForSubtitles() {
        let previousProfileID = ProfileSettings.activeProfileID
        let previousPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let profileID = "cloud-selection-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        defer {
            ProfileSettings.current.removeObject(forKey: SettingsKey.premiumizeAccessToken)
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousPrimary)
            }
        }

        ProfileSettings.current.set("prem-test-key", forKey: SettingsKey.premiumizeAccessToken)
        let viewModel = CloudLibraryViewModel(
            store: ProfileSettings.current,
            resolveMetadata: { selection, _ in selection }
        )
        let file = CloudFile(
            id: "prem-ep-2",
            name: "Breaking.Bad.S01E02.1080p.mkv",
            sizeBytes: 1_800_000_000,
            mimeType: "video/x-matroska",
            playable: true,
            playbackUrl: "https://prem.example/bb-s01e02.mkv"
        )
        let item = CloudItem(
            providerId: "premiumize",
            id: "folder-bb",
            type: .torrent,
            name: "Breaking Bad",
            status: nil,
            sizeBytes: 1_800_000_000,
            files: [file]
        )

        let resolvedExpectation = expectation(description: "playSelection resolves")
        var resolvedSelection: CloudPlaybackSelection?
        viewModel.playSelection(item: item, file: file) { selection in
            resolvedSelection = selection
            resolvedExpectation.fulfill()
        }

        wait(for: [resolvedExpectation], timeout: 2)
        XCTAssertEqual(resolvedSelection?.url.absoluteString, "https://prem.example/bb-s01e02.mkv")
        XCTAssertEqual(resolvedSelection?.meta.type, "series")
        XCTAssertEqual(resolvedSelection?.meta.name, "Breaking Bad")
        XCTAssertEqual(resolvedSelection?.subtitle, "S1 · E2")
        XCTAssertEqual(resolvedSelection?.filename, "Breaking.Bad.S01E02.1080p.mkv")
        XCTAssertEqual(resolvedSelection?.videoSize, 1_800_000_000)
    }

    func testCloudPlaybackMetadataResolverEnrichesMoviePosterAndBackdrop() async {
        let url = URL(string: "https://cdn.example/inception.mkv")!
        let file = CloudFile(
            id: "f-inc",
            name: "Inception.2010.1080p.BluRay.x264.mkv",
            sizeBytes: 5_000_000_000,
            mimeType: "video/x-matroska",
            playable: true,
            playbackUrl: nil
        )
        let base = NuvioMeta.cloudSelection(
            url: url,
            itemName: "Inception (2010)",
            file: file,
            resolvedFilename: nil,
            resolvedVideoSize: nil
        )

        let enriched = await CloudPlaybackMetadataResolver.resolve(
            for: base,
            itemName: "Inception (2010)",
            resolveTitleToImdb: { title, year, isSeries in
                XCTAssertEqual(title, "Inception")
                XCTAssertEqual(year, 2010)
                XCTAssertFalse(isSeries)
                return "tt1375666"
            },
            fetchMetadata: { id, type in
                XCTAssertEqual(id, "tt1375666")
                XCTAssertEqual(type, "movie")
                return NuvioMeta(
                    id: "tt1375666",
                    name: "Inception",
                    posterUrl: "https://images.example/inception-poster.jpg",
                    backgroundUrl: "https://images.example/inception-bg.jpg",
                    imdbId: "tt1375666",
                    tmdbId: 27205,
                    type: "movie",
                    year: 2010
                )
            }
        )

        XCTAssertEqual(enriched.meta.id, "tt1375666")
        XCTAssertEqual(enriched.meta.posterUrl, "https://images.example/inception-poster.jpg")
        XCTAssertEqual(enriched.meta.backgroundUrl, "https://images.example/inception-bg.jpg")
        XCTAssertEqual(enriched.meta.imdbId, "tt1375666")
        XCTAssertEqual(enriched.meta.tmdbId, 27205)
        XCTAssertEqual(enriched.filename, "Inception.2010.1080p.BluRay.x264.mkv")
        XCTAssertEqual(enriched.videoSize, 5_000_000_000)
    }

    func testCloudPlaybackMetadataResolverMatchesSeriesEpisodeAndRespectsTimeout() async {
        let url = URL(string: "https://cdn.example/bb-s01e02.mkv")!
        let file = CloudFile(
            id: "f-bb",
            name: "Breaking.Bad.S01E02.1080p.WEB-DL.mkv",
            sizeBytes: 1_500_000_000,
            mimeType: "video/x-matroska",
            playable: true,
            playbackUrl: nil
        )
        let base = NuvioMeta.cloudSelection(
            url: url,
            itemName: "Breaking Bad",
            file: file,
            resolvedFilename: nil,
            resolvedVideoSize: nil
        )

        let ep2 = NuvioVideo(
            id: "tt0903747:1:2",
            title: "Cat's in the Bag...",
            season: 1,
            episode: 2,
            thumbnail: "https://images.example/bb-s01e02.jpg"
        )
        let enriched = await CloudPlaybackMetadataResolver.resolve(
            for: base,
            itemName: "Breaking Bad",
            resolveTitleToImdb: { _, _, isSeries in
                XCTAssertTrue(isSeries)
                return "tt0903747"
            },
            fetchMetadata: { _, _ in
                NuvioMeta(
                    id: "tt0903747",
                    name: "Breaking Bad",
                    posterUrl: "https://images.example/bb-poster.jpg",
                    backgroundUrl: "https://images.example/bb-bg.jpg",
                    imdbId: "tt0903747",
                    tmdbId: 1396,
                    type: "series",
                    year: 2008,
                    videos: [ep2]
                )
            }
        )

        XCTAssertEqual(enriched.meta.id, "tt0903747")
        XCTAssertEqual(enriched.meta.posterUrl, "https://images.example/bb-poster.jpg")
        XCTAssertEqual(enriched.currentEpisode, ep2)
        XCTAssertEqual(enriched.episodes, [ep2])
        XCTAssertEqual(enriched.subtitle, "S1 · E2 · Cat's in the Bag...")

        let timedOut = await CloudPlaybackMetadataResolver.resolve(
            for: base,
            itemName: "Breaking Bad",
            timeoutSeconds: 0.05,
            resolveTitleToImdb: { _, _, _ in
                try? await Task.sleep(nanoseconds: 500_000_000)
                return "tt0903747"
            },
            fetchMetadata: { _, _ in nil }
        )
        XCTAssertEqual(timedOut, base)
    }

    func testCloudLibraryViewModelPlaySelectionEnrichesMetadataConcurrentlyWithProviderResolve() {
        let previousProfileID = ProfileSettings.activeProfileID
        let previousPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        let profileID = "cloud-enriched-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        defer {
            ProfileSettings.current.removeObject(forKey: SettingsKey.premiumizeAccessToken)
            if let previousProfileID {
                ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousPrimary)
            }
        }

        ProfileSettings.current.set("prem-test-key", forKey: SettingsKey.premiumizeAccessToken)
        let ep2 = NuvioVideo(id: "tt0903747:1:2", title: "Cat's in the Bag...", season: 1, episode: 2)
        let enrichedSeries = NuvioMeta(
            id: "tt0903747",
            name: "Breaking Bad",
            posterUrl: "https://images.example/bb-poster.jpg",
            backgroundUrl: "https://images.example/bb-bg.jpg",
            imdbId: "tt0903747",
            tmdbId: 1396,
            type: "series",
            year: 2008,
            videos: [ep2]
        )
        let viewModel = CloudLibraryViewModel(
            store: ProfileSettings.current,
            resolveMetadata: { selection, _ in
                selection.applyingResolvedMetadata(enrichedSeries, season: 1, episode: 2)
            }
        )
        let file = CloudFile(
            id: "prem-ep-2",
            name: "Breaking.Bad.S01E02.1080p.mkv",
            sizeBytes: 1_800_000_000,
            mimeType: "video/x-matroska",
            playable: true,
            playbackUrl: "https://prem.example/bb-s01e02.mkv"
        )
        let item = CloudItem(
            providerId: "premiumize",
            id: "folder-bb",
            type: .torrent,
            name: "Breaking Bad",
            status: nil,
            sizeBytes: 1_800_000_000,
            files: [file]
        )

        let resolvedExpectation = expectation(description: "playSelection enriches")
        var resolvedSelection: CloudPlaybackSelection?
        viewModel.playSelection(item: item, file: file) { selection in
            resolvedSelection = selection
            resolvedExpectation.fulfill()
        }

        wait(for: [resolvedExpectation], timeout: 2)
        XCTAssertEqual(resolvedSelection?.meta.id, "tt0903747")
        XCTAssertEqual(resolvedSelection?.meta.posterUrl, "https://images.example/bb-poster.jpg")
        XCTAssertEqual(resolvedSelection?.currentEpisode, ep2)
        XCTAssertEqual(resolvedSelection?.episodes, [ep2])
        XCTAssertEqual(resolvedSelection?.subtitle, "S1 · E2 · Cat's in the Bag...")
    }
}
