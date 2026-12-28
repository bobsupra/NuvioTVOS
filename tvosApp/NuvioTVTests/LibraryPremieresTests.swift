import XCTest
@testable import NuvioTV

final class LibraryPremieresTests: XCTestCase {
    private let show = NuvioMeta(id: "tt1234567", name: "Pilot show", type: "series")

    private func series(_ date: String?, season: Int = 1, episode: Int = 1) -> NuvioMeta {
        show.withVideos([NuvioVideo(id: "pilot", title: "Pilot", season: season, episode: episode, released: date)])
    }

    func testSevenDayWindowRequiresDatedSeriesPilot() throws {
        let date = "2026-12-01T12:00:00Z"
        let now = try XCTUnwrap(EpisodeReleasePolicy.releaseDate(for: date))
        for offset in [-604800.0, 604800.0] {
            XCTAssertNotNil(LibraryPremieres.card(for: series(date), now: now.addingTimeInterval(offset)))
            XCTAssertNil(LibraryPremieres.card(for: series(date), now: now.addingTimeInterval(offset * 1.01)))
        }
        XCTAssertNil(LibraryPremieres.card(for: series(nil), now: now))
        XCTAssertNil(LibraryPremieres.card(for: series("TBA"), now: now))
        XCTAssertNil(LibraryPremieres.card(for: series(date, season: 2), now: now))
        XCTAssertNil(LibraryPremieres.card(for: series(date, episode: 2), now: now))
    }

    func testLibraryEligibilityAndHistoryExclusion() {
        let saved = LibraryStoreItem(meta: show, addedAt: Date())
        let movie = LibraryStoreItem(meta: NuvioMeta(id: "movie", name: "Movie", type: "movie"), addedAt: Date())
        XCTAssertEqual(LibraryPremieres.candidates([saved, saved, movie], excluding: [], year: 2026), [show])
        XCTAssertTrue(LibraryPremieres.candidates([saved], excluding: WatchedStore.contentIdentityKeys(for: show), year: 2026).isEmpty)
        for status in [LibraryListStatus.onHold, .completed, .dropped] {
            let entry = LibraryStoreItem(meta: show, addedAt: Date(), status: status)
            XCTAssertTrue(LibraryPremieres.candidates([entry], excluding: [], year: 2026).isEmpty)
        }
    }

    func testReleaseChangesCardEvenIfGuideIsUnchanged() throws {
        let date = "2026-12-01T12:00:00Z"
        let now = try XCTUnwrap(EpisodeReleasePolicy.releaseDate(for: date))
        let before = try XCTUnwrap(LibraryPremieres.card(for: series(date), now: now.addingTimeInterval(-1)))
        let after = try XCTUnwrap(LibraryPremieres.card(for: series(date), now: now))
        XCTAssertFalse(before.hasAired)
        XCTAssertTrue(after.hasAired)
        XCTAssertNotEqual(before, after)
        XCTAssertEqual(LibraryPremieres.merging([after], into: [], showUnaired: false), [after])
    }

    func testUpcomingToggleAndExistingResumePriority() throws {
        let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(86400))
        let card = try XCTUnwrap(LibraryPremieres.card(for: series(date), now: Date()))
        let resume = ContinueWatchingItem(meta: show, streamUrl: "", position: 12, duration: 100, lastWatchedAt: Date())
        XCTAssertEqual(LibraryPremieres.merging([card], into: [], showUnaired: false), [])
        XCTAssertEqual(LibraryPremieres.merging([card], into: [], showUnaired: true), [card])
        XCTAssertEqual(LibraryPremieres.merging([card], into: [resume], showUnaired: true), [resume])
    }

    func testAiredPremiereSortsByReleaseAndKeepsBadgeThroughEnrichment() throws {
        let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600))
        let card = try XCTUnwrap(LibraryPremieres.card(for: series(date), now: Date()))
        XCTAssertTrue(card.isUpNextEntry)
        XCTAssertEqual(card.position, 0)
        XCTAssertEqual(card.recencySortDate, EpisodeReleasePolicy.releaseDate(for: date))
        XCTAssertEqual(card.upNextBadgeText, L10n.string("cw_premiere", fallback: "PREMIERE"))
        XCTAssertFalse(card.isNewSeasonDrop)
        XCTAssertEqual(card.enrichingMetadata(from: show).isLibraryPremiere, true)
        XCTAssertEqual(try JSONDecoder().decode(ContinueWatchingItem.self, from: JSONEncoder().encode(card)), card)
    }
}
