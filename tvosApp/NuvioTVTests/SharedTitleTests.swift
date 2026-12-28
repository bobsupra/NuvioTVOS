import XCTest
@testable import NuvioTV

final class SharedTitleTests: XCTestCase {
    func testLinksToTitles() {
        let links: [(String, SharedTitle)] = [
            ("https://www.imdb.com/title/tt0133093/", .imdb("tt0133093")),
            ("https://m.imdb.com/title/tt0903747/episodes/?season=2&ref_=ttep", .imdb("tt0903747")),
            ("https://www.imdb.com/cs/title/tt0133093/?ref_=ext_shr_lnk", .imdb("tt0133093")),
            ("The Matrix (1999) - https://www.imdb.com/title/tt0133093", .imdb("tt0133093")),
            ("imdb.com/title/tt10872600", .imdb("tt10872600")),
            ("tt0133093", .imdb("tt0133093")),
            ("https://www.themoviedb.org/movie/603-the-matrix?language=cs-CZ", .tmdb(603, isSeries: false)),
            ("https://www.themoviedb.org/tv/1396-breaking-bad/season/1", .tmdb(1396, isSeries: true)),
            ("https://www.themoviedb.org/movie/603", .tmdb(603, isSeries: false)),
        ]
        for (text, title) in links { XCTAssertEqual(SharedTitle(text), title, text) }
    }

    func testWhatIsNoTitle() {
        for text in [
            "play The Matrix", "tt01", "the number tt0133093 please", "https://www.imdb.com/name/nm0000206/", "https://www.imdb.com/chart/top/",
            "https://www.themoviedb.org/person/6384", "https://www.themoviedb.org/collection/2344", "https://example.com/title/tt0133093",
        ] { XCTAssertNil(SharedTitle(text), text) }
    }

    func testTheNamesAreOnesAPhoneCanAskFor() throws {
        let hosts = PhoneName.hosts(for: "ab12cd34")
        XCTAssertEqual(hosts, ["nuvio-ab12cd34.local", "61623132-6364-4333-8400-006e7576696f.local"])
        // Safari connects only to a name that is a UUID of the fourth version.
        XCTAssertNotNil(UUID(uuidString: String(hosts[1].dropLast(6))))
    }
}
