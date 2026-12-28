import Foundation
import XCTest
@testable import NuvioTV

private final class CountingTMDB: CalendarHTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: String]
    private var requested: [String] = []
    private var offline = false

    init(_ routes: [String: String]) { self.routes = routes }

    func set(_ path: String, _ body: String?) { lock.withLock { routes[path] = body } }
    func goOffline() { lock.withLock { offline = true } }
    /// The paths asked for since the last call.
    func taken() -> [String] {
        lock.withLock {
            defer { requested = [] }
            return requested.sorted()
        }
    }

    func get(_ url: URL) async throws -> (Data, Int) {
        let path = String(url.path.dropFirst(2))
        let (body, isOffline) = lock.withLock { () -> (String?, Bool) in
            requested.append(path)
            return (routes[path], offline)
        }
        if isOffline { throw URLError(.notConnectedToInternet) }
        return (Data((body ?? "{}").utf8), body == nil ? 404 : 200)
    }
}

final class CalendarTitleCacheTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var now = ISO8601DateFormatter().date(from: "2026-10-19T12:00:00Z")!
        func advance(hours: Double) { now += hours * 3600 }
    }

    private let first = CalendarDay(year: 2026, month: 9, day: 1)
    private let last = CalendarDay(year: 2026, month: 12, day: 31)
    private let today = CalendarDay(year: 2026, month: 10, day: 19)

    /// 1 has an episode tomorrow, 2 is between seasons, 3 has ended; 4 is a movie.
    private let routes = [
        "/tv/1": #"{"id":1,"name":"Airing","status":"Returning Series","next_episode_to_air":{"air_date":"2026-10-20","episode_number":2,"season_number":1},"seasons":[{"season_number":1,"air_date":"2026-10-13"}]}"#,
        "/tv/1/season/1": #"{"episodes":[{"air_date":"2026-10-13","episode_number":1,"season_number":1},{"air_date":"2026-10-20","episode_number":2,"season_number":1}]}"#,
        "/tv/2": #"{"id":2,"name":"Waiting","status":"Returning Series","last_episode_to_air":{"air_date":"2025-03-01","episode_number":8,"season_number":1},"seasons":[{"season_number":1,"air_date":"2025-01-01"}]}"#,
        "/tv/3": #"{"id":3,"name":"Over","status":"Ended","last_episode_to_air":{"air_date":"2020-03-01","episode_number":8,"season_number":5}}"#,
        "/movie/4": #"{"id":4,"title":"Film","release_dates":{"results":[{"iso_3166_1":"CZ","release_dates":[{"release_date":"2026-11-05T00:00:00.000Z","type":3}]},{"iso_3166_1":"DE","release_dates":[{"release_date":"2026-11-06T00:00:00.000Z","type":3}]}]}}"#,
    ]
    private let items = [
        CalendarItem(id: "tmdb:1", kind: .series), CalendarItem(id: "tmdb:2", kind: .series),
        CalendarItem(id: "tmdb:3", kind: .series), CalendarItem(id: "tmdb:4", kind: .movie),
    ]

    private func service(_ http: CountingTMDB, _ cache: CalendarTitleCache?, region: String = "CZ", language: String = "en-US") -> CalendarService {
        CalendarService(
            client: CalendarTmdb.Client(apiKey: "k", language: language, http: http, retryDelays: []),
            maxConcurrent: 2, region: region, titles: cache
        ) { Int($0.id.dropFirst(5)) }
    }

    func testOnlyTitlesThatMayHaveChangedAreAskedForAgain() async throws {
        let clock = Clock()
        let http = CountingTMDB(routes)
        let service = service(http, CalendarTitleCache(fileURL: nil, now: { clock.now }))
        let before = try await service.load(items: items, first: first, last: last)
        XCTAssertEqual(http.taken(), ["/movie/4", "/tv/1", "/tv/1/season/1", "/tv/2", "/tv/3"])

        let again = try await service.load(items: items, first: first, last: last, previous: before)
        XCTAssertEqual(http.taken(), [])
        XCTAssertEqual(again.allEntries, before.allEntries)

        clock.advance(hours: 8)
        _ = try await service.load(items: items, first: first, last: last)
        XCTAssertEqual(http.taken(), ["/tv/1", "/tv/1/season/1"])

        clock.advance(hours: 24)
        _ = try await service.load(items: items, first: first, last: last)
        XCTAssertEqual(http.taken(), ["/movie/4", "/tv/1", "/tv/1/season/1", "/tv/2"])

        clock.advance(hours: 24 * 8)
        _ = try await service.load(items: items, first: first, last: last)
        XCTAssertTrue(http.taken().contains("/tv/3"))
    }

    func testANewTitleCostsOnlyItsOwnRequestsAndRefreshAsksForAll() async throws {
        let http = CountingTMDB(routes)
        let clock = Clock()
        let service = service(http, CalendarTitleCache(fileURL: nil, now: { clock.now }))
        _ = try await service.load(items: Array(items.dropFirst()), first: first, last: last)
        _ = http.taken()
        let all = try await service.load(items: items, first: first, last: last)
        XCTAssertEqual(http.taken(), ["/tv/1", "/tv/1/season/1"])
        XCTAssertEqual(all.allEntries.count, 3)

        http.set("/tv/1/season/1", #"{"episodes":[{"air_date":"2026-10-27","episode_number":2,"season_number":1}]}"#)
        let refreshed = try await service.load(items: items, first: first, last: last, refreshAll: true)
        XCTAssertEqual(http.taken().count, 5)
        XCTAssertEqual(refreshed.allEntries.filter { $0.kind == .series }.map(\.date.iso), ["2026-10-27"])
        // And that is what's kept.
        let kept = try await service.load(items: items, first: first, last: last)
        XCTAssertEqual(kept.allEntries, refreshed.allEntries)
        XCTAssertEqual(http.taken(), [])
    }

    func testAnotherLanguageOrRegionOrANewSeasonIsAskedFor() async throws {
        let clock = Clock()
        let cache = CalendarTitleCache(fileURL: nil, now: { clock.now })
        let http = CountingTMDB(routes)
        _ = try await service(http, cache).load(items: items, first: first, last: last)
        _ = http.taken()
        let german = try await service(http, cache, region: "DE").load(items: items, first: first, last: last)
        XCTAssertEqual(http.taken(), ["/movie/4"], "a movie's dates depend on the region")
        XCTAssertEqual(german.allEntries.first { $0.kind == .movie }?.date.iso, "2026-11-06")
        _ = try await service(http, cache, region: "DE", language: "cs-CZ").load(items: items, first: first, last: last)
        XCTAssertEqual(http.taken().count, 5)

        // The next month brings a season that lay outside the period.
        http.set("/tv/2", #"{"id":2,"name":"Waiting","status":"Returning Series","seasons":[{"season_number":2,"air_date":"2027-01-10"}]}"#)
        http.set("/tv/2/season/2", #"{"episodes":[{"air_date":"2027-01-10","episode_number":1,"season_number":2}]}"#)
        let show = [items[1]]
        let service = service(http, cache)
        _ = try await service.load(items: show, first: first, last: last, refreshAll: true)
        _ = http.taken()
        let next = try await service.load(
            items: show, first: CalendarDay(year: 2026, month: 10, day: 1), last: CalendarDay(year: 2027, month: 1, day: 31)
        )
        XCTAssertEqual(http.taken(), ["/tv/2", "/tv/2/season/2"])
        XCTAssertEqual(next.allEntries.map(\.date.iso), ["2027-01-10"])
    }

    func testWithoutAnAnswerOrWithOnlyHalfOfItTheTitleIsAskedForAgain() async throws {
        let clock = Clock()
        let cache = CalendarTitleCache(fileURL: nil, now: { clock.now })
        let http = CountingTMDB(routes)
        let service = service(http, cache)
        let before = try await service.load(items: items, first: first, last: last)

        // Offline with some titles due: those keep what they had, the rest needs no answer.
        clock.advance(hours: 8)
        http.goOffline()
        let offline = try await service.load(items: items, first: first, last: last, manualFollowItemIDs: Set(items.map(\.sourceIdentityKey)), previous: before)
        XCTAssertEqual(offline.allEntries, before.allEntries)
        XCTAssertEqual(offline.unansweredCount, 1)

        // Gone from TMDB: not kept any longer.
        let online = CountingTMDB(routes)
        online.set("/tv/1", nil)
        let gone = try await self.service(online, cache).load(items: items, first: first, last: last, previous: before)
        XCTAssertFalse(gone.allEntries.contains { $0.tmdbId == 1 })
        clock.advance(hours: -8)
        _ = online.taken()
        _ = try await self.service(online, cache).load(items: [items[0]], first: first, last: last)
        XCTAssertEqual(online.taken(), ["/tv/1"])
    }

    func testIdsFoundBeforeAreNotLookedUpAgain() async throws {
        actor Lookups { var count = 0; func add() { count += 1 } }
        let lookups = Lookups()
        let clock = Clock()
        var service = CalendarService(
            client: CalendarTmdb.Client(apiKey: "k", http: CountingTMDB(routes), retryDelays: []), region: "CZ",
            titles: CalendarTitleCache(fileURL: nil, now: { clock.now })
        ) { _ in await lookups.add(); return 1 }
        let item = CalendarItem(id: "tt0000001", kind: .series)
        let first = try await service.load(items: [item], first: self.first, last: last)
        let second = try await service.load(items: [item], first: self.first, last: last, previous: first)
        XCTAssertEqual(second.allEntries, first.allEntries)
        var count = await lookups.count
        XCTAssertEqual(count, 1)
        _ = try await service.load(items: [item], first: self.first, last: last, previous: first, refreshAll: true)
        service.titles = nil
        _ = try await service.load(items: [item], first: self.first, last: last, previous: first)
        count = await lookups.count
        XCTAssertEqual(count, 3)
    }

    func testAShowsOtherIdsComeWithIt() async throws {
        let clock = Clock()
        let cache = CalendarTitleCache(fileURL: nil, now: { clock.now })
        let http = CountingTMDB(routes)
        http.set("/tv/1", #"{"id":1,"name":"Airing","external_ids":{"imdb_id":"tt0000001","tvdb_id":77}}"#)
        _ = try await service(http, cache).load(items: [items[0]], first: first, last: last)
        clock.advance(hours: 24 * 5)
        let ids = await cache.externalIds(tmdbShow: 1)
        XCTAssertEqual(ids, .init(imdbId: "tt0000001", tvdbId: 77))
        let unknown = await cache.externalIds(tmdbShow: 9)
        XCTAssertNil(unknown)
    }

    func testKeptOnDiskWithoutWhatTheCalendarNeverUses() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("titles-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let clock = Clock()
        let http = CountingTMDB(routes)
        http.set("/tv/1/season/1", #"{"episodes":[{"air_date":"2026-01-02","episode_number":1,"season_number":1,"overview":"long ago"},{"air_date":"2026-10-20","episode_number":2,"season_number":1}]}"#)
        let before = try await service(http, CalendarTitleCache(fileURL: url, now: { clock.now })).load(items: items, first: first, last: last)
        _ = http.taken()
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("long ago"))
        XCTAssertFalse(text.contains("\"DE\""))
        let after = try await service(http, CalendarTitleCache(fileURL: url, now: { clock.now })).load(items: items, first: first, last: last)
        XCTAssertEqual(after.allEntries, before.allEntries)
        XCTAssertEqual(http.taken(), [])
        let cache = CalendarTitleCache(fileURL: url, now: { clock.now })
        await cache.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testHowLongAnAnswerIsGoodFor() {
        func hours(_ title: CalendarTitleCache.Title) -> Double {
            CalendarTitleCache.lifetime(of: title, today: today) / 3600
        }
        func show(_ status: String?, _ days: [Int]) -> CalendarTitleCache.Title {
            .init(
                show: .init(id: 1, name: "S", status: status),
                episodes: days.enumerated().map { .init(airDate: today.adding(days: $1).iso, episodeNumber: $0 + 1, seasonNumber: 1) }
            )
        }
        XCTAssertEqual(hours(show("Returning Series", [-14, -7, 0, 7])), 6)
        XCTAssertEqual(hours(show("Ended", [-2])), 6, "the finale was the day before yesterday")
        XCTAssertEqual(hours(show("Returning Series", [40])), 24)
        XCTAssertEqual(hours(show("Ended", [-30])), 7 * 24)
        XCTAssertEqual(hours(show("Canceled", [])), 7 * 24)
        XCTAssertEqual(hours(show("Ended", [40])), 24, "revived, not yet marked so")
        XCTAssertEqual(hours(show(nil, [])), 24)
        func movie(_ day: Int?) -> CalendarTitleCache.Title {
            .init(movie: .init(id: 1, title: "M", releaseDate: day.map { today.adding(days: $0).iso }))
        }
        XCTAssertEqual(hours(movie(nil)), 24)
        XCTAssertEqual(hours(movie(-60)), 24)
        XCTAssertEqual(hours(movie(-400)), 7 * 24)
    }
}
