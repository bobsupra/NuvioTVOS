import XCTest
@testable import NuvioTV

/// Where the player read when a release's file started, kept beside its NZB for the next start.
final class UsenetStartupReadsTests: XCTestCase {
    private let url = URL(string: "https://indexer.test/nzb/\(UUID().uuidString)")!

    override func tearDown() {
        UsenetNZBCache.remove(url)
        super.tearDown()
    }

    func testTheReadsOfAFileAreKeptForItsNextStart() {
        XCTAssertEqual(UsenetNZBCache.startupReads(url, file: "Movie.mkv"), [])
        UsenetNZBCache.noteStartupReads([50_000_000, 900_000_000], url: url, file: "Movie.mkv")
        UsenetNZBCache.noteStartupReads([70_000_000], url: url, file: "Show.S01E02.mkv")
        XCTAssertEqual(UsenetNZBCache.startupReads(url, file: "Movie.mkv"), [50_000_000, 900_000_000])
        XCTAssertEqual(UsenetNZBCache.startupReads(url, file: "Show.S01E02.mkv"), [70_000_000])
    }

    func testOnlyTheLatestStartAndAFewReadsAreKept() {
        UsenetNZBCache.noteStartupReads([1], url: url, file: "Movie.mkv")
        let many = (1...20).map { Int64($0) * 10_000_000 }
        UsenetNZBCache.noteStartupReads(many, url: url, file: "Movie.mkv")
        XCTAssertEqual(UsenetNZBCache.startupReads(url, file: "Movie.mkv"),
                       Array(many.prefix(UsenetNZBCache.maxStartupReads)))
    }

    func testRemovingTheNZBRemovesItsReads() {
        UsenetNZBCache.noteStartupReads([50_000_000], url: url, file: "Movie.mkv")
        UsenetNZBCache.remove(url)
        XCTAssertEqual(UsenetNZBCache.startupReads(url, file: "Movie.mkv"), [])
    }
}
