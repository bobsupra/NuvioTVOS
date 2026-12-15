import XCTest
@testable import NuvioTV

/// How `SettingsSearchState` changes as the search opens, closes, opens a
/// result and returns to the results. `TVMainTabView` keeps it so that it
/// lasts when tvOS builds the Settings page again; `SettingsSearchUITests`
/// covers that part.
final class SettingsSearchStateTests: XCTestCase {
    func testOpeningAsksForTheKeyboardFocus() {
        var search = SettingsSearchState()

        search.open()

        XCTAssertTrue(search.isOpen)
        XCTAssertTrue(search.keyboardFocusPending)
    }

    /// Back from the search returns to the field, which keeps the query.
    func testClosingKeepsTheQueryAndDropsTheKeyboardFocus() {
        var search = SettingsSearchState()
        search.open()
        search.query = "subtitles"

        search.close()

        XCTAssertFalse(search.isOpen)
        XCTAssertFalse(search.keyboardFocusPending)
        XCTAssertEqual(search.query, "subtitles")
    }

    /// A result opened: the search gives way to its page and remembers the
    /// result for Back.
    func testOpeningAResultClosesTheSearchAndRemembersTheResult() {
        var search = SettingsSearchState()
        search.open()

        search.openResult("playback.subtitles")

        XCTAssertFalse(search.isOpen)
        XCTAssertFalse(search.keyboardFocusPending)
        XCTAssertEqual(search.lastResultID, "playback.subtitles")
    }

    /// Back from a result's page shows the results again with the focus on
    /// that result, so it doesn't ask for the keyboard focus.
    func testReturningToTheResultsKeepsTheKeyboardFocusOnTheResult() {
        var search = SettingsSearchState()
        search.open()
        search.query = "subtitles"
        search.openResult("playback.subtitles")

        search.returnToResults()

        XCTAssertTrue(search.isOpen)
        XCTAssertFalse(search.keyboardFocusPending)
        XCTAssertEqual(search.lastResultID, "playback.subtitles")
        XCTAssertEqual(search.query, "subtitles")
    }
}
