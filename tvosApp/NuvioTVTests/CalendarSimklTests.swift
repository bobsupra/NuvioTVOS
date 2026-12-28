import Foundation
import XCTest
@testable import NuvioTV

private final class SimklFilesHTTP: CalendarAnimeHTTPClient, @unchecked Sendable {
    /// Path after "v2/" → body; a missing one answers 503.
    private let files: [String: String]
    private let lock = NSLock()
    private var requested: [URL] = []

    init(_ files: [String: String]) { self.files = files }

    var urls: [URL] { lock.withLock { requested } }

    func post(_ url: URL, json: Data) async throws -> (Data, Int) { (Data(), 404) }

    func getWithoutRedirect(_ url: URL, headers: [String: String]) async throws -> (Data, Int, String?) {
        lock.withLock { requested.append(url) }
        guard let body = files[String(url.path.dropFirst("/calendar/v2/".count))] else { return (Data(), 503, nil) }
        return (Data(body.utf8), 200, nil)
    }
}

final class CalendarSimklTimesTests: XCTestCase {
    private let prague = TimeZone(identifier: "Europe/Prague")!
    private let today = CalendarDay(year: 2026, month: 12, day: 23)

    private func entry(_ show: Int, _ season: Int, _ number: Int, on day: CalendarDay, anime: Bool = false) -> CalendarEntry {
        var entry = CalendarEntry(itemId: "tt\(show)", kind: .series, tmdbId: show, title: "S\(show)", date: day,
                                  releaseKind: .episode, seasonNumber: season, episodeNumber: number)
        entry.isAnime = anime
        return entry
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private let tv = #"""
    {"calendar":[
      {"simkl_id":1,"date":"2026-12-25T08:00:00Z","has_time":true,"episode":{"season":2,"episode":3,"title":"A"}},
      {"simkl_id":1,"date":"2027-01-01T05:00:00Z","has_time":false,"episode":{"season":2,"episode":4,"title":"B"}},
      {"simkl_id":2,"date":"2026-12-26T02:00:00Z","episode":{"season":1,"episode":1,"title":"C"}},
      {"simkl_id":3,"date":"2026-12-26T02:00:00Z","has_time":true,"episode":{"season":1,"episode":1,"title":"No ids"}}
    ],"metadata":{
      "1":{"ids":{"simkl_id":1,"tmdb":"100","imdb":"tt0000100"}},
      "2":{"ids":{"simkl_id":2,"imdb":"tt0000200"}},
      "3":{"ids":{"simkl_id":3,"slug":"x"}}
    }}
    """#
    private let anime = #"""
    {"calendar":[
      {"simkl_id":9,"date":"2026-12-24T17:30:00Z","has_time":true,"episode":{"episode":12,"title":"Episode 12"}},
      {"simkl_id":9,"date":"2026-12-30T15:00:00Z","has_time":false,"episode":{"episode":13,"title":"Episode 13"}}
    ],"metadata":{"9":{"ids":{"tmdb":900,"anilist":"77"}}}}
    """#

    func testReadsTheFile() {
        let shows = CalendarSimklTimes.parse(Data(tv.utf8), list: .tv)
        XCTAssertEqual(shows.map(\.simkl), [1, 2], "a show with no id to match is left out")
        XCTAssertEqual(shows[0].tmdb, 100)
        XCTAssertEqual(shows[0].airings.map(\.at), [date("2026-12-25T08:00:00Z"), nil])
        XCTAssertEqual(shows[0].airings.map(\.airdate), ["2026-12-25", "2027-01-01"])
        // 21:00 in New York: the show's own day is the 25th, and no `has_time` is a real time.
        XCTAssertEqual(shows[1].airings, [.init(season: 1, number: 1, airdate: "2026-12-25", at: date("2026-12-26T02:00:00Z"))])
        XCTAssertTrue(CalendarSimklTimes.parse(Data("<html>".utf8), list: .tv).isEmpty)
    }

    func testFillsOnlyWhatHasNoTimeYet() async {
        let http = SimklFilesHTTP(["tv.json": tv, "anime.json": anime])
        let times = CalendarSimklTimes(http: http, clientID: "id", timeZone: prague, cache: .init(fileURL: nil))
        var timed = entry(100, 2, 2, on: today)
        timed.airTime = date("2026-12-23T20:00:00Z")
        timed.airTimeSource = .tvmaze
        let out = await times.apply(
            to: [
                timed,
                entry(100, 2, 3, on: CalendarDay(year: 2026, month: 12, day: 25)),
                entry(100, 2, 4, on: CalendarDay(year: 2027, month: 1, day: 1)),
                entry(200, 1, 1, on: CalendarDay(year: 2026, month: 12, day: 25)),
                entry(900, 1, 12, on: CalendarDay(year: 2026, month: 12, day: 25), anime: true),
                entry(900, 1, 13, on: CalendarDay(year: 2026, month: 12, day: 31), anime: true),
            ],
            imdbByTmdb: [200: "tt0000200"], today: today
        )
        XCTAssertEqual(out[0], timed)
        XCTAssertEqual(out[1].airTime, date("2026-12-25T08:00:00Z"))
        XCTAssertEqual(out[1].airTimeSource, .simkl)
        XCTAssertNil(out[2].airTime, "only the day is known")
        XCTAssertEqual(out[3].airTime, date("2026-12-26T02:00:00Z"), "found by its IMDb id")
        XCTAssertEqual(out[3].date, CalendarDay(year: 2026, month: 12, day: 26))
        XCTAssertEqual(out[4].airTime, date("2026-12-24T17:30:00Z"))
        XCTAssertEqual(out[4].date, CalendarDay(year: 2026, month: 12, day: 24))
        XCTAssertNil(out[5].airTime)

        XCTAssertEqual(http.urls.map(\.lastPathComponent), ["tv.json", "anime.json"])
        XCTAssertTrue(http.urls.allSatisfy { ($0.query ?? "").contains("client_id=id") && $0.query!.contains("app-name=nuvio-tvos") })
    }

    func testNothingIsAskedWithoutAClientIDOrOutsideTheFilesDays() async {
        let http = SimklFilesHTTP(["tv.json": tv])
        let near = [entry(100, 2, 3, on: CalendarDay(year: 2026, month: 12, day: 25))]
        let without = await CalendarSimklTimes(http: http, clientID: "", timeZone: prague, cache: .init(fileURL: nil))
            .apply(to: near, imdbByTmdb: [:], today: today)
        XCTAssertEqual(without, near)
        let far = [entry(100, 3, 1, on: today.adding(days: 50))]
        let outside = await CalendarSimklTimes(http: http, clientID: "id", timeZone: prague, cache: .init(fileURL: nil))
            .apply(to: far, imdbByTmdb: [:], today: today)
        XCTAssertEqual(outside, far)
        XCTAssertTrue(http.urls.isEmpty)
    }

    func testAFileIsKeptSixHoursAndPastTimesOfFollowedShowsLonger() async {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        clock.now = date("2026-12-23T12:00:00Z")
        let cache = CalendarSimklCache(fileURL: nil, now: { clock.now })
        let day = CalendarDay(year: 2026, month: 12, day: 25)
        let wanted = [entry(100, 2, 3, on: day)]

        let first = SimklFilesHTTP(["tv.json": tv])
        for _ in 0..<2 {
            _ = await CalendarSimklTimes(http: first, clientID: "id", timeZone: prague, cache: cache)
                .apply(to: wanted, imdbByTmdb: [:], today: today)
        }
        XCTAssertEqual(first.urls.count, 1)

        // Two days on the file no longer has the 25th.
        clock.now = date("2026-12-27T12:00:00Z")
        let later = #"{"calendar":[{"simkl_id":1,"date":"2027-01-02T08:00:00Z","has_time":true,"episode":{"season":2,"episode":4}}],"metadata":{"1":{"ids":{"tmdb":"100"}}}}"#
        let out = await CalendarSimklTimes(http: SimklFilesHTTP(["tv.json": later]), clientID: "id", timeZone: prague, cache: cache)
            .apply(to: wanted + [entry(100, 2, 4, on: CalendarDay(year: 2027, month: 1, day: 2))], imdbByTmdb: [:], today: today.adding(days: 4))
        XCTAssertEqual(out.map(\.airTime), [date("2026-12-25T08:00:00Z"), date("2027-01-02T08:00:00Z")])

        // No answer: the last file does.
        clock.now = date("2026-12-28T12:00:00Z")
        let offline = await CalendarSimklTimes(http: SimklFilesHTTP([:]), clientID: "id", timeZone: prague, cache: cache)
            .apply(to: wanted, imdbByTmdb: [:], today: today.adding(days: 5))
        XCTAssertEqual(offline[0].airTime, date("2026-12-25T08:00:00Z"))
    }

    func testPastDaysComeFromTheirMonthsFileOncePerShow() async {
        let november = #"""
        {"calendar":[
          {"simkl_id":1,"date":"2026-11-16T01:00:00Z","has_time":true,"episode":{"season":2,"episode":1}},
          {"simkl_id":5,"date":"2026-11-16T01:00:00Z","has_time":true,"episode":{"season":1,"episode":1}}
        ],"metadata":{"1":{"ids":{"tmdb":"100"}},"5":{"ids":{"tmdb":"500"}}}}
        """#
        let http = SimklFilesHTTP(["2026/11/tv.json": november])
        let cache = CalendarSimklCache(fileURL: nil, now: { [today = date("2026-12-23T12:00:00Z")] in today })
        let times = CalendarSimklTimes(http: http, clientID: "id", timeZone: prague, cache: cache)
        let november15 = CalendarDay(year: 2026, month: 11, day: 15)
        for _ in 0..<2 {
            let out = await times.apply(to: [entry(100, 2, 1, on: november15), entry(300, 1, 1, on: november15)], imdbByTmdb: [:], today: today)
            XCTAssertEqual(out.map(\.airTime), [date("2026-11-16T01:00:00Z"), nil])
            XCTAssertEqual(out[0].date, CalendarDay(year: 2026, month: 11, day: 16))
        }
        XCTAssertEqual(http.urls.map(\.path), ["/calendar/v2/2026/11/tv.json"], "asked once, also for the show it doesn't have")
        let kept = await cache.monthShows(.tv)
        XCTAssertEqual(kept.map(\.simkl), [1], "only the followed shows are kept")

        // A show followed later is looked up too; one on the last day of a month in both.
        let out = await times.apply(to: [entry(500, 1, 1, on: november15)], imdbByTmdb: [:], today: today)
        XCTAssertEqual(out[0].airTime, date("2026-11-16T01:00:00Z"))
        XCTAssertEqual(http.urls.count, 2)
        XCTAssertEqual(CalendarSimklTimes.Month.of(CalendarDay(year: 2026, month: 12, day: 31)),
                       [.init(year: 2026, month: 12), .init(year: 2027, month: 1)])
    }

    func testAMovedEpisodeForgetsItsOldDate() async {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        clock.now = date("2026-12-23T12:00:00Z")
        let cache = CalendarSimklCache(fileURL: nil, now: { clock.now })
        func show(_ day: String, _ at: Date) -> CalendarSimklTimes.Show {
            .init(simkl: 1, tmdb: 100, imdb: nil, airings: [.init(season: 1, number: 4, airdate: day, at: at)])
        }
        _ = await cache.replace(.tv, with: [show("2026-12-24", date("2026-12-24T08:00:00Z"))], keeping: [100])
        clock.now = date("2026-12-27T12:00:00Z")
        let moved = show("2026-12-31", date("2026-12-31T08:00:00Z"))
        let shows = await cache.replace(.tv, with: [moved], keeping: [100])
        XCTAssertEqual(shows, [moved])
    }

    func testCreditNamesWhoseTimesAreShown() {
        XCTAssertNil(CalendarFormat.airTimesCredit(for: [.anilist]))
        let tvmaze = CalendarFormat.airTimesCredit(for: [.tvmaze, .anilist]) ?? ""
        XCTAssertTrue(tvmaze.contains("TVmaze (CC BY-SA)"))
        XCTAssertFalse(tvmaze.contains("Simkl"))
        let simkl = CalendarFormat.airTimesCredit(for: [.simkl]) ?? ""
        XCTAssertTrue(simkl.contains("Simkl (simkl.com)"))
        XCTAssertFalse(simkl.contains("TVmaze"))
        XCTAssertTrue(CalendarFormat.airTimesCredit(for: [.simkl, .tvmaze])!.contains("TVmaze (CC BY-SA), Simkl (simkl.com)"))
        XCTAssertFalse(CalendarFormat.airTimesOption(withSimkl: false).contains("Simkl"))
        XCTAssertTrue(CalendarFormat.airTimesOption(withSimkl: true).contains("TVmaze, Simkl"))
    }

    /// The credit replaces that part of the text, so every language has to have it as is.
    func testEveryLanguageNamesTVmazeAsTheCreditNeedsIt() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "AppLanguageCatalog", withExtension: "json"))
        let catalog = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: url))
        for (language, texts) in catalog {
            XCTAssertTrue(texts["calendar_tvmaze_credit"]?.contains("TVmaze (CC BY-SA)") == true, language)
            XCTAssertTrue(texts["calendar_option_tvmaze"]?.contains("TVmaze") == true, language)
        }
    }
}
