import XCTest
@testable import NuvioTV

/// CloudStream extensions for a title from another catalog: anime sites keep each season on its
/// own page and number its episodes without a season (`CS3Streams.bestMatch`,
/// `seasonlessNumber`, `seasonlessLinkData`).
final class CS3EpisodeMatchingTests: XCTestCase {
    private let romaji = "Shin no Nakama ja Nai to Yuusha no Party wo Oidasareta node, Henkyou de Slow Life suru Koto ni Shimashita"
    private let english = "Banished from the Hero's Party, I Decided to Live a Quiet Life in the Countryside"

    private func item(_ name: String, _ url: String, year: Int? = nil) -> CS3SearchItem {
        var object: [String: Any] = ["name": name, "url": url, "type": "Anime"]
        if let year { object["year"] = NSNumber(value: year) }
        return CS3SearchItem(object)!
    }

    func testSeasonMarkersInPageNames() {
        let titles = [english, romaji]
        XCTAssertEqual(CS3Streams.seasonMarker("\(romaji) Season 2", titles: titles)?.season, 2)
        XCTAssertEqual(CS3Streams.seasonMarker("\(romaji) Season 2", titles: titles)?.base, romaji.lowercased())
        XCTAssertEqual(CS3Streams.seasonMarker("Re:Zero kara Hajimeru Isekai Seikatsu 2nd Season", titles: ["Re:ZERO"])?.season, 2)
        XCTAssertEqual(CS3Streams.seasonMarker("Overlord III", titles: ["Overlord"])?.season, 3)
        XCTAssertEqual(CS3Streams.seasonMarker("Haikyuu!! 2", titles: ["Haikyu!!"])?.season, 2)
        XCTAssertNil(CS3Streams.seasonMarker(romaji, titles: titles))
        XCTAssertNil(CS3Streams.seasonMarker("Lv2 kara Cheat datta Motoyuusha Kouho no Mattari Isekai Life", titles: ["Chillin' in Another World"]))
        XCTAssertNil(CS3Streams.seasonMarker("Kaiju No. 8", titles: ["Kaiju No. 8"]), "a number of the title's own isn't a season")
    }

    func testTheSeasonsOwnPageWinsAndOtherSeasonsAreLeftOut() {
        let items = [
            item("\(romaji) Season 2", "https://site/s2", year: 2024),
            item(romaji, "https://site/s1", year: 2021)
        ]
        let titles = [english, romaji]
        let second = CS3Streams.bestMatch(items, titles: titles, year: 2021, isMovie: false, season: 2, seasonYear: 2024)
        XCTAssertEqual(second?.url, "https://site/s2")
        XCTAssertEqual(second?.season, 2)

        let first = CS3Streams.bestMatch(items, titles: titles, year: 2021, isMovie: false, season: 1, seasonYear: 2021)
        XCTAssertEqual(first?.url, "https://site/s1")
        XCTAssertNil(first?.season)
    }

    func testAPageWithoutASeasonServesALaterSeasonWhenItIsTheOnlyOne() {
        let items = [item("One Piece", "https://site/op", year: 1999)]
        let match = CS3Streams.bestMatch(items, titles: ["One Piece"], year: 1999, isMovie: false, season: 3, seasonYear: 2001)
        XCTAssertEqual(match?.url, "https://site/op")
        XCTAssertNil(match?.season)
    }

    func testTheEpisodeNumberOnASeasonlessPage() {
        let seasons: [Int: CS3Titles.Season] = [1: .init(episodes: 12, year: 2021), 2: .init(episodes: 12, year: 2024)]
        XCTAssertEqual(CS3Streams.seasonlessNumber(season: 1, episode: 11, pageSeason: nil, seasons: [:]), 11)
        XCTAssertEqual(CS3Streams.seasonlessNumber(season: 2, episode: 3, pageSeason: 2, seasons: [:]), 3)
        XCTAssertEqual(CS3Streams.seasonlessNumber(season: 2, episode: 3, pageSeason: nil, seasons: seasons), 15)
        XCTAssertEqual(CS3Streams.seasonlessNumber(season: 3, episode: 1, pageSeason: nil, seasons: seasons), 25)
        XCTAssertNil(CS3Streams.seasonlessNumber(season: 4, episode: 1, pageSeason: nil, seasons: seasons), "a season's count is missing")
        XCTAssertNil(CS3Streams.seasonlessNumber(season: 2, episode: 3, pageSeason: 3, seasons: seasons), "another season's page")
    }

    func testEpisodesAreFoundByNumberOnlyWhenThePageDoesNotSpanSeasons() {
        let seasonless: [String: Any] = ["episodes": [
            ["episode": NSNumber(value: 10), "data": "e10"],
            ["episode": NSNumber(value: 11), "data": "e11"]
        ]]
        XCTAssertEqual(CS3Streams.seasonlessLinkData(seasonless, number: 11)?.map { $0.data }, ["e11"])
        XCTAssertNil(CS3Streams.seasonlessLinkData(seasonless, number: 12))

        let oneSeason: [String: Any] = ["episodes": [["season": NSNumber(value: 1), "episode": NSNumber(value: 3), "data": "s1e3"]]]
        XCTAssertEqual(CS3Streams.seasonlessLinkData(oneSeason, number: 3)?.map { $0.data }, ["s1e3"])

        let twoSeasons: [String: Any] = ["episodes": [
            ["season": NSNumber(value: 1), "episode": NSNumber(value: 3), "data": "s1e3"],
            ["season": NSNumber(value: 2), "episode": NSNumber(value: 3), "data": "s2e3"]
        ]]
        XCTAssertNil(CS3Streams.seasonlessLinkData(twoSeasons, number: 3))
    }

    func testSeasonCountsFromTMDBAndCinemeta() {
        let tmdb = CS3Titles.tmdbSeasons([
            ["season_number": NSNumber(value: 0), "episode_count": NSNumber(value: 4), "air_date": "2021-12-01"],
            ["season_number": NSNumber(value: 1), "episode_count": NSNumber(value: 13), "air_date": "2021-10-06"],
            ["season_number": NSNumber(value: 2), "episode_count": NSNumber(value: 12), "air_date": "2024-01-03"]
        ])
        XCTAssertEqual(tmdb, [1: .init(episodes: 13, year: 2021), 2: .init(episodes: 12, year: 2024)])

        let cinemeta = CS3Titles.cinemetaSeasons([
            ["season": NSNumber(value: 1), "episode": NSNumber(value: 1), "released": "2021-10-06T00:00:00.000Z"],
            ["season": NSNumber(value: 1), "episode": NSNumber(value: 2), "released": "2021-10-13T00:00:00.000Z"],
            ["season": NSNumber(value: 2), "episode": NSNumber(value: 1), "released": "2024-01-03T00:00:00.000Z"],
            ["season": NSNumber(value: 0), "episode": NSNumber(value: 1)]
        ])
        XCTAssertEqual(cinemeta, [1: .init(episodes: 2, year: 2021), 2: .init(episodes: 1, year: 2024)])
    }

    // MARK: AniList entries (CS3AniList)

    func testTheAniListEntrysOwnSeasonPageIsTaken() {
        let items = [item(romaji, "https://site/s1"), item("\(romaji) Season 2", "https://site/s2")]
        let names = ["\(romaji) 2nd", "\(english) Season 2"]
        XCTAssertEqual(CS3AniList.closestPage(items, names: names)?.url, "https://site/s2")
        XCTAssertNil(CS3AniList.closestPage([items[0]], names: names), "the first season's page is not the second's")
        XCTAssertEqual(CS3AniList.closestPage(items, names: [romaji, english])?.url, "https://site/s1")
    }

    func testAnArcNamedSeasonIsFoundByItsName() {
        let items = [item("Kimetsu no Yaiba", "https://site/s1"), item("Kimetsu no Yaiba: Yuukaku-hen Sub Indo", "https://site/arc")]
        let names = ["Kimetsu no Yaiba: Yuukaku-hen", "Demon Slayer: Kimetsu no Yaiba Entertainment District Arc"]
        XCTAssertEqual(CS3AniList.closestPage(items, names: names)?.url, "https://site/arc")
    }

    func testSeasonsAndPartsInNames() {
        XCTAssertEqual(CS3AniList.seasonNumber("Shingeki no Kyojin 3 Part 2"), 3)
        XCTAssertEqual(CS3AniList.partNumber("Shingeki no Kyojin 3 Part 2"), 2)
        XCTAssertEqual(CS3AniList.seasonNumber("Jujutsu Kaisen 2nd Season"), 2)
        XCTAssertEqual(CS3AniList.seasonNumber("\(romaji) 2nd"), 2)
        XCTAssertEqual(CS3AniList.seasonNumber("Shingeki no Kyojin: The Final Season"), 1)
        XCTAssertEqual(CS3AniList.partNumber("Kimetsu no Yaiba"), 1)
        XCTAssertEqual(CS3AniList.plainName("Kimetsu no Yaiba: Yuukaku-hen (2021) Sub Indo"), "kimetsu no yaiba yuukaku hen")
    }
}
