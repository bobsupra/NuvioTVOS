import XCTest
@testable import NuvioTV

final class ContinueWatchingRewatchResumeTests: XCTestCase {
    func testUnwatchedMovieResumes() {
        XCTAssertFalse(ContentView.continueWatchingMovieStartsOver(isWatched: false, position: 7_480, duration: 13_698))
    }

    func testWatchedMovieRewatchInProgressResumes() {
        XCTAssertFalse(ContentView.continueWatchingMovieStartsOver(isWatched: true, position: 7_480, duration: 13_698))
    }

    func testWatchedMovieWithCompleteProgressStartsOver() {
        XCTAssertTrue(ContentView.continueWatchingMovieStartsOver(isWatched: true, position: 13_000, duration: 13_698))
    }

    func testWatchedMovieWithUnknownProgressStartsOver() {
        XCTAssertTrue(ContentView.continueWatchingMovieStartsOver(isWatched: true, position: 0, duration: 0))
        XCTAssertTrue(ContentView.continueWatchingMovieStartsOver(isWatched: true, position: 600, duration: 0))
    }

    /// Another player's return and the phone can leave a position without a length at the end of a movie, newer
    /// than its watched mark. It must not open on the end credits, from its card or from Details.
    func testAWatchedMovieFinishedElsewhereStartsOver() throws {
        let decision = ExternalPlaybackCallbackDecision.resolve(
            report: nil, positionOnlySeconds: 7_100, startPosition: nil, completionFraction: 0.9,
            selectedSource: .nuvioSync, scrobbleSources: [], shouldSaveNuvioSync: true
        )
        XCTAssertEqual(decision.outcome, .progress)
        XCTAssertNil(decision.duration)

        let movie = NuvioMeta(id: "tt9900199", name: "Film", type: "movie")
        for isFromThePhone in [false, true] {
            try inItsOwnProfile {
                XCTAssertTrue(WatchedStore.markWatched(movie))
                if isFromThePhone {
                    WatchProgressLedger.mergeRemote([WatchProgressRecord(
                        progressKey: movie.id, contentId: movie.id, contentType: "movie", videoId: movie.id,
                        season: nil, episode: nil, position: 7_100, duration: 0, lastWatchedAt: Date().addingTimeInterval(60)
                    )])
                } else {
                    ContinueWatchingStore.save(meta: movie, streamUrl: "https://example.test/film.mkv",
                                               position: try XCTUnwrap(decision.position), duration: 0, allowUnknownDuration: true)
                }
                let row = try XCTUnwrap(WatchProgressLedger.continueWatchingCandidates().first, "phone: \(isFromThePhone)")
                let card = ContinueWatchingItem(meta: movie, streamUrl: "", position: row.position, duration: row.duration,
                                                lastWatchedAt: row.lastWatchedAt, season: nil, episode: nil)
                XCTAssertNil(ContentView.resumePosition(for: card), "phone: \(isFromThePhone)")
                XCTAssertNil(ContentView.resumePosition(for: movie, episode: nil), "phone: \(isFromThePhone)")
            }
        }
    }

    private func inItsOwnProfile(_ work: () throws -> Void) rethrows {
        let profile = "rewatch-\(UUID().uuidString)"
        let previous = (watched: WatchedStore.activeProfileId, progress: ContinueWatchingStore.activeProfileId)
        WatchedStore.setActiveProfile(profile)
        ContinueWatchingStore.setActiveProfile(profile)
        defer {
            ContinueWatchingStore.eraseProfile(profile)
            WatchedStore.eraseProfile(profile)
            WatchedStore.setActiveProfile(previous.watched)
            ContinueWatchingStore.setActiveProfile(previous.progress)
        }
        try work()
    }

    // Details page (Resume button / source list) for a movie: same rule as the row above.

    func testDetailsResumesWatchedMovieRewatchInProgress() {
        let resume = ContentView.detailsMovieResumePosition(
            isWatched: true,
            continueWatching: (position: 4_609, duration: 9_326, resumePosition: 4_609),
            fallback: { XCTFail("fallback not needed when Continue Watching has the movie"); return nil }
        )
        XCTAssertEqual(resume, 4_609)
    }

    func testDetailsStartsWatchedMovieOverWhenProgressIsComplete() {
        XCTAssertNil(ContentView.detailsMovieResumePosition(
            isWatched: true,
            continueWatching: (position: 9_200, duration: 9_326, resumePosition: 9_200),
            fallback: { 1_000 }
        ))
    }

    func testDetailsStartsWatchedMovieOverWithoutContinueWatching() {
        XCTAssertNil(ContentView.detailsMovieResumePosition(isWatched: true, continueWatching: nil, fallback: { 1_000 }))
    }

    func testDetailsResumesUnwatchedMovie() {
        XCTAssertEqual(ContentView.detailsMovieResumePosition(
            isWatched: false,
            continueWatching: (position: 600, duration: 9_326, resumePosition: 600),
            fallback: { nil }
        ), 600)
        XCTAssertEqual(ContentView.detailsMovieResumePosition(isWatched: false, continueWatching: nil, fallback: { 1_000 }), 1_000)
    }
}
