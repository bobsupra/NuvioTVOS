import XCTest
@testable import NuvioTV

/// Home's first focus at launch in Grid View with the hero on (`TVHomeStartupFocus`).
final class HomeStartupFocusTests: XCTestCase {
    func testTheLaunchCoverWaitsForAHeroWhoseTitlesAreOnTheirWay() {
        XCTAssertTrue(TVHomeStartupFocus.waitsForHero(
            heroShown: true, heroHasTitles: false, heroTitlesPending: true, waitExpired: false
        ))
    }

    func testTheLaunchCoverDoesNotWaitWithoutAHeroToWaitFor() {
        XCTAssertFalse(TVHomeStartupFocus.waitsForHero(
            heroShown: false, heroHasTitles: false, heroTitlesPending: true, waitExpired: false
        ))
        XCTAssertFalse(TVHomeStartupFocus.waitsForHero(
            heroShown: true, heroHasTitles: true, heroTitlesPending: true, waitExpired: false
        ))
        XCTAssertFalse(TVHomeStartupFocus.waitsForHero(
            heroShown: true, heroHasTitles: false, heroTitlesPending: false, waitExpired: false
        ))
    }

    func testTheLaunchCoverStopsWaitingForTheHeroWhenTheWaitRunsOut() {
        XCTAssertFalse(TVHomeStartupFocus.waitsForHero(
            heroShown: true, heroHasTitles: false, heroTitlesPending: true, waitExpired: true
        ))
        XCTAssertEqual(TVHomeStartupFocus.heroWaitLimit, .seconds(2))
    }

    func testALateHeroTakesFocusWhileTheFirstCardStillHasIt() {
        XCTAssertTrue(TVHomeStartupFocus.movesToLateHero(
            coverLifted: true, firstFocusCard: "a", focusedCard: "a", homeInFront: true, sinceHomeAppeared: .seconds(3)
        ))
        XCTAssertTrue(TVHomeStartupFocus.movesToLateHero(
            coverLifted: true, firstFocusCard: "a", focusedCard: "a", homeInFront: true,
            sinceHomeAppeared: TVHomeStartupFocus.lateHeroLimit
        ))
    }

    func testALateHeroLeavesFocusAloneOnceFocusMoved() {
        XCTAssertFalse(TVHomeStartupFocus.movesToLateHero(
            coverLifted: true, firstFocusCard: "a", focusedCard: "b", homeInFront: true, sinceHomeAppeared: .seconds(3)
        ))
        XCTAssertFalse(TVHomeStartupFocus.movesToLateHero(
            coverLifted: true, firstFocusCard: nil, focusedCard: "a", homeInFront: true, sinceHomeAppeared: .seconds(3)
        ))
    }

    func testALateHeroLeavesFocusAloneBehindAnotherScreenOrTooLate() {
        XCTAssertFalse(TVHomeStartupFocus.movesToLateHero(
            coverLifted: true, firstFocusCard: "a", focusedCard: "a", homeInFront: false, sinceHomeAppeared: .seconds(3)
        ))
        XCTAssertFalse(TVHomeStartupFocus.movesToLateHero(
            coverLifted: true, firstFocusCard: "a", focusedCard: "a", homeInFront: true, sinceHomeAppeared: .seconds(9)
        ))
    }

    func testALateHeroWaitsForTheLaunchCoverToLift() {
        // Behind the cover the gate's own focus loop gives the hero focus.
        XCTAssertFalse(TVHomeStartupFocus.movesToLateHero(
            coverLifted: false, firstFocusCard: "a", focusedCard: "a", homeInFront: true, sinceHomeAppeared: .seconds(3)
        ))
    }
}
