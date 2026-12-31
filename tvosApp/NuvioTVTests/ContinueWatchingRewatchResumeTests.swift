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

    /// A file that does not tell its length leaves a position only. Newer than the watched mark, it is a rewatch.
    func testAWatchedMoviesProgressWithoutALengthIsARewatchOnlyWhenNewer() {
        let previous = WatchedStore.activeProfileId
        let profile = "rewatch-\(UUID().uuidString)"
        WatchedStore.setActiveProfile(profile)
        defer {
            WatchedStore.eraseProfile(profile)
            WatchedStore.setActiveProfile(previous)
        }
        let movie = NuvioMeta(id: "tt9900199", name: "Film", type: "movie")
        func progress(_ duration: Double, savedIn seconds: TimeInterval) -> ContinueWatchingItem {
            ContinueWatchingItem(meta: movie, streamUrl: "", position: 100, duration: duration,
                                 lastWatchedAt: Date().addingTimeInterval(seconds), season: nil, episode: nil)
        }
        XCTAssertFalse(ContentView.isWatched(movie, progress: progress(0, savedIn: 60)))
        XCTAssertTrue(WatchedStore.markWatched(movie))
        XCTAssertFalse(ContentView.isWatched(movie, progress: progress(0, savedIn: 60)))
        XCTAssertTrue(ContentView.isWatched(movie, progress: progress(0, savedIn: -60)))
        XCTAssertTrue(ContentView.isWatched(movie, progress: progress(600, savedIn: 60)))
        XCTAssertTrue(ContentView.isWatched(movie, progress: nil))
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
