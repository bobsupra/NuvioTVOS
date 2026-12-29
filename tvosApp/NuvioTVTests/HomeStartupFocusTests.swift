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

    func testAHeroThatTakesFocusKeepsThePageAtItsTop() {
        // The scroll to the row went on after the hero took focus: Play at y 203, not 708.
        XCTAssertFalse(TVHomeStartupFocus.keepsRowUnderHero(coverGivesHeroFocus: true, hadFocus: true, lateHeroTakesFocus: false))
        XCTAssertFalse(TVHomeStartupFocus.keepsRowUnderHero(coverGivesHeroFocus: false, hadFocus: false, lateHeroTakesFocus: false))
        XCTAssertFalse(TVHomeStartupFocus.keepsRowUnderHero(coverGivesHeroFocus: false, hadFocus: true, lateHeroTakesFocus: true))
        // A card was chosen before the titles came: its row was pushed to the bottom of the screen.
        XCTAssertTrue(TVHomeStartupFocus.keepsRowUnderHero(coverGivesHeroFocus: false, hadFocus: true, lateHeroTakesFocus: false))
    }

    func testTheLaunchCoverWaitsWhileAFirstRowIsOnItsWay() {
        // Loaded, nothing to focus: the rows are known and shown as placeholders.
        XCTAssertTrue(TVHomeStartupFocus.waitsForFirstRows(
            placeholderRows: ["a", "b"], firstRows: ["a", "b"], queuedRows: ["b"], fetchingRows: ["a"], fetchedRows: []
        ))
        XCTAssertTrue(TVHomeStartupFocus.waitsForFirstRows(
            placeholderRows: ["a", "b"], firstRows: ["a", "b"], queuedRows: ["b"], fetchingRows: [], fetchedRows: []
        ))
        // "a" came back empty; "b" is still being fetched.
        XCTAssertTrue(TVHomeStartupFocus.waitsForFirstRows(
            placeholderRows: ["b"], firstRows: ["a", "b"], queuedRows: [], fetchingRows: ["b"], fetchedRows: []
        ))
    }

    func testTheLaunchCoverWaitsForAFetchedFirstRowToReachTheScreen() {
        // Fetched, but Home still shows its placeholder: the row is published a moment later.
        XCTAssertTrue(TVHomeStartupFocus.waitsForFirstRows(
            placeholderRows: ["a"], firstRows: ["a"], queuedRows: [], fetchingRows: [], fetchedRows: ["a"]
        ))
    }

    func testTheLaunchCoverDoesNotWaitOnceTheFirstRowsHaveAnswered() {
        // Every first row failed or came back empty: Home is empty and opens at once.
        XCTAssertFalse(TVHomeStartupFocus.waitsForFirstRows(
            placeholderRows: ["a", "b"], firstRows: ["a", "b"], queuedRows: [], fetchingRows: [], fetchedRows: []
        ))
        // The fetched row is on screen with nothing to focus in it (its titles are filtered out).
        XCTAssertFalse(TVHomeStartupFocus.waitsForFirstRows(
            placeholderRows: [], firstRows: ["a"], queuedRows: [], fetchingRows: [], fetchedRows: ["a"]
        ))
    }

    func testTheLaunchCoverDoesNotWaitForRowsThatAreNotFirstOrNotShown() {
        // No add-on, or Grid View and TV App, which load their rows before Home is loaded.
        XCTAssertFalse(TVHomeStartupFocus.waitsForFirstRows(
            placeholderRows: [], firstRows: [], queuedRows: [], fetchingRows: [], fetchedRows: []
        ))
        // A row further down, asked for because it scrolled near.
        XCTAssertFalse(TVHomeStartupFocus.waitsForFirstRows(
            placeholderRows: ["z"], firstRows: ["a"], queuedRows: ["z"], fetchingRows: [], fetchedRows: []
        ))
        // A first row Home does not show (add-on catalogs hidden from Home).
        XCTAssertFalse(TVHomeStartupFocus.waitsForFirstRows(
            placeholderRows: [], firstRows: ["a"], queuedRows: [], fetchingRows: ["a"], fetchedRows: []
        ))
    }
}

/// What Home shows when its catalogs could not load (`TVHomeCatalogErrorPlacement`).
final class HomeCatalogErrorPlacementTests: XCTestCase {
    func testTheErrorGoesAboveTheRowsHomeStillHas() {
        // No network and a resume point: Continue Watching holds focus, and Retry is still offered.
        XCTAssertEqual(TVHomeCatalogErrorPlacement.placement(
            hasError: true, hasFocusTarget: true, isRetrying: false
        ), .aboveRows)
    }

    func testTheErrorIsThePageWhenNothingElseCanTakeFocus() {
        for isRetrying in [false, true] {
            XCTAssertEqual(TVHomeCatalogErrorPlacement.placement(
                hasError: true, hasFocusTarget: false, isRetrying: isRetrying
            ), .page)
        }
    }

    func testTheRowsDoNotMoveBetweenTwoAutomaticAttempts() {
        XCTAssertNil(TVHomeCatalogErrorPlacement.placement(
            hasError: true, hasFocusTarget: true, isRetrying: true
        ))
    }

    func testNoErrorIsShownWhenTheCatalogsLoaded() {
        for hasFocusTarget in [false, true] {
            XCTAssertNil(TVHomeCatalogErrorPlacement.placement(
                hasError: false, hasFocusTarget: hasFocusTarget, isRetrying: false
            ))
        }
    }
}

final class TopBarUpwardScrollPolicyTests: XCTestCase {
    func testBlocksUpwardExitWhenScrolledDown() {
        XCTAssertTrue(TopBarUpwardScrollPolicy.shouldBlockUpwardExit(
            isEnabled: true,
            isUpwardHeading: true,
            previousInScrollView: true,
            nextOutsideScrollView: true,
            isScrollViewVerticallyScrollable: true,
            scrollOffsetFromTop: 240,
            previousMinYInContent: 16
        ))
    }

    func testBlocksUpwardExitBelowTopRowEvenAtZeroOffset() {
        XCTAssertTrue(TopBarUpwardScrollPolicy.shouldBlockUpwardExit(
            isEnabled: true,
            isUpwardHeading: true,
            previousInScrollView: true,
            nextOutsideScrollView: true,
            isScrollViewVerticallyScrollable: true,
            scrollOffsetFromTop: 0,
            previousMinYInContent: 340
        ))
    }

    func testBlocksUpwardExitFromSecondListRowAtZeroOffset() {
        XCTAssertTrue(TopBarUpwardScrollPolicy.shouldBlockUpwardExit(
            isEnabled: true,
            isUpwardHeading: true,
            previousInScrollView: true,
            nextOutsideScrollView: true,
            isScrollViewVerticallyScrollable: true,
            scrollOffsetFromTop: 0,
            previousMinYInContent: 69
        ))
    }

    func testAllowsUpwardExitFromTopRowAtTop() {
        XCTAssertFalse(TopBarUpwardScrollPolicy.shouldBlockUpwardExit(
            isEnabled: true,
            isUpwardHeading: true,
            previousInScrollView: true,
            nextOutsideScrollView: true,
            isScrollViewVerticallyScrollable: true,
            scrollOffsetFromTop: 0,
            previousMinYInContent: 16
        ))
    }

    func testAllowsMoveInsideScrollViewAndNonUpHeadingsAndHorizontalRows() {
        XCTAssertFalse(TopBarUpwardScrollPolicy.shouldBlockUpwardExit(
            isEnabled: true,
            isUpwardHeading: true,
            previousInScrollView: true,
            nextOutsideScrollView: false,
            isScrollViewVerticallyScrollable: true,
            scrollOffsetFromTop: 600,
            previousMinYInContent: 700
        ))
        XCTAssertFalse(TopBarUpwardScrollPolicy.shouldBlockUpwardExit(
            isEnabled: true,
            isUpwardHeading: false,
            previousInScrollView: true,
            nextOutsideScrollView: true,
            isScrollViewVerticallyScrollable: true,
            scrollOffsetFromTop: 600,
            previousMinYInContent: 700
        ))
        XCTAssertFalse(TopBarUpwardScrollPolicy.shouldBlockUpwardExit(
            isEnabled: true,
            isUpwardHeading: true,
            previousInScrollView: true,
            nextOutsideScrollView: true,
            isScrollViewVerticallyScrollable: false,
            scrollOffsetFromTop: 0,
            previousMinYInContent: 120
        ))
        XCTAssertFalse(TopBarUpwardScrollPolicy.shouldBlockUpwardExit(
            isEnabled: false,
            isUpwardHeading: true,
            previousInScrollView: true,
            nextOutsideScrollView: true,
            isScrollViewVerticallyScrollable: true,
            scrollOffsetFromTop: 600,
            previousMinYInContent: 700
        ))
    }
}
