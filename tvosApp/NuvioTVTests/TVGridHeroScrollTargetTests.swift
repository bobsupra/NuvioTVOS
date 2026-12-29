import XCTest
@testable import NuvioTV

/// Where Home stops when a scroll would leave the hero slideshow cut by the top of the screen.
/// The offsets are the ones tvOS asks for on a 1920x1080 screen.
final class TVGridHeroScrollTargetTests: XCTestCase {
    /// The hero's text, from its logo (386) to its description; the first row starts at 884.
    private var text = CGRect(x: 80, y: 386, width: 960, height: 288)
    private var rowsTop: CGFloat = 884

    private func stop(_ asked: CGFloat, from current: CGFloat, rowHeight: CGFloat, heroHasFocus: Bool = false) -> CGFloat {
        TVGridHeroScrollTarget(heroText: { nil }, rowsTop: { nil }, heroHasFocus: heroHasFocus, firstRowHeight: rowHeight)
            .offset(asked, from: current, heroText: text, rowsTop: rowsTop, viewHeight: 1080)
    }

    func testFirstRowKeepsTheLogoInsideTheScreen() {
        XCTAssertEqual(stop(428.5, from: 0, rowHeight: 530), 326, "TV App")
        XCTAssertEqual(stop(353.5, from: 0, rowHeight: 443), 326, "Grid View")
        // The largest cards leave less room above the logo, but do not cut it.
        XCTAssertEqual(stop(503, from: 0, rowHeight: 610), 354, "TV App, Large cards")
        XCTAssertEqual(stop(503, from: 0, rowHeight: 658), 386, "TV App, Large cards with labels")
        text = CGRect(x: 80, y: 376, width: 960, height: 298)
        XCTAssertEqual(stop(503, from: 0, rowHeight: 658), 376, "the same, under a taller text")
    }

    func testAShortSlideLeavesRoomForTheNextOne() {
        text = CGRect(x: 80, y: 471, width: 960, height: 203)
        XCTAssertEqual(stop(428.5, from: 0, rowHeight: 530), 326)
    }

    func testBackToTheFirstRowLeavesNoSliverOfTheHero() {
        XCTAssertEqual(stop(758.5, from: 1473.5, rowHeight: 530), 326, "TV App")
        XCTAssertEqual(stop(758.5, from: 884, rowHeight: 443), 326, "Grid View")
    }

    /// The Sign In banner, or the catalogs' error, sits between the hero and the first row:
    /// 144 pt with its spacing. tvOS's scroll to the row goes that much further.
    func testABannerAboveTheFirstRowKeepsTheLogoInsideTheScreen() {
        rowsTop = 1028
        XCTAssertEqual(stop(572.5, from: 0, rowHeight: 530), 386, "TV App, the logo right at the edge")
        XCTAssertEqual(stop(497.5, from: 0, rowHeight: 443), 331, "Grid View")
        XCTAssertEqual(stop(902.5, from: 1617.5, rowHeight: 530), 386, "TV App, back from a lower row")
        // Desktop: the logo, the banner, the row and the edge of the next one do not all fit. The
        // page goes on to 824, past the hero, and shows the other three.
        XCTAssertEqual(shown(1028...1421.5, isPlaced: true), 824...1904, "Desktop")
        XCTAssertEqual(shown(1028...1421.5, isPlaced: false), 824...1904, "Desktop")
        rowsTop = 1172
        XCTAssertEqual(stop(716.5, from: 0, rowHeight: 530), 824, "TV App, the same with both banners")
        XCTAssertEqual(stop(1046.5, from: 1761.5, rowHeight: 530), 824, "and back from a lower row")
    }

    func testBackToTheHeroReachesTheTop() {
        // Two quick presses of Back: the hero takes focus while the page is still on its way.
        XCTAssertEqual(stop(538, from: 900, rowHeight: 530, heroHasFocus: true), 0)
        XCTAssertEqual(stop(326, from: 326, rowHeight: 530, heroHasFocus: true), 0)
        // Down from the hero is asked for before Home knows that a row has focus.
        XCTAssertEqual(stop(428.5, from: 0, rowHeight: 530, heroHasFocus: true), 326)
    }

    func testOtherScrollsAreLeftAlone() {
        XCTAssertEqual(stop(0, from: 326, rowHeight: 443), 0, "the hero")
        XCTAssertEqual(stop(696.5, from: 326, rowHeight: 443), 696.5, "Grid View, the catalog's second row of cards")
        XCTAssertEqual(stop(951, from: 326, rowHeight: 530), 951, "TV App, the second row")
        XCTAssertEqual(stop(700, from: 0, rowHeight: 836), 700, "a card too tall to fit under the hero's text")
    }

    /// Desktop: Home scrolls to a row's frame, and the first row starts at 884.
    private func shown(_ row: ClosedRange<CGFloat>, isPlaced: Bool) -> ClosedRange<CGFloat>? {
        TVGridHeroScrollTarget(heroText: { nil }, rowsTop: { nil }, heroHasFocus: false, firstRowHeight: 393.5, homePlacesRows: true)
            .rowTarget(
                CGRect(x: 0, y: row.lowerBound, width: 1920, height: row.upperBound - row.lowerBound),
                isPlaced: isPlaced, heroText: text, rowsTop: rowsTop, viewHeight: 1080
            )
            .map { $0.minY...$0.maxY }
    }

    func testDesktopFirstRowKeepsTheLogoInsideTheScreen() {
        XCTAssertEqual(shown(884...1277.5, isPlaced: true), 326...1406)
        XCTAssertEqual(shown(884...1277.5, isPlaced: false), 326...1406)
        // tvOS's own scroll, for Down from the hero and Up from the second row.
        let rule = TVGridHeroScrollTarget(heroText: { nil }, rowsTop: { nil }, heroHasFocus: false, firstRowHeight: 393.5, homePlacesRows: true)
        XCTAssertEqual(rule.offset(353.5, from: 0, heroText: text, rowsTop: rowsTop, viewHeight: 1080), 326)
        XCTAssertEqual(rule.offset(758.5, from: 801, heroText: text, rowsTop: rowsTop, viewHeight: 1080), 326)
    }

    /// Desktop builds a row once it is on screen: with the next one below the edge, Down did nothing.
    func testDesktopKeepsTheNextRowOnScreen() {
        XCTAssertEqual(shown(884...1394.5, isPlaced: true), 378.5...1458.5, "Large cards with labels: the next row is at 1448.5")
        XCTAssertNil(shown(884...1420, isPlaced: true), "a row too tall for both")
    }

    func testDesktopLowerRowsLeaveNothingOfTheHero() {
        XCTAssertEqual(shown(1331.5...1725, isPlaced: false), 1271.5...1904, "the second row")
        XCTAssertEqual(shown(1779...2172.5, isPlaced: false), 1719...2236.5, "the third row, and the edge of the next")
        XCTAssertNil(shown(1331.5...1725, isPlaced: true), "Up, placed by its anchor")
    }

    /// Two quick presses of Down with Large cards and labels: the page stopped with the third row
    /// below the edge, never built, and the next Down did nothing.
    func testDesktopKeepsTheRowBelowALowerRowOnScreen() {
        XCTAssertEqual(shown(1448.5...1959, isPlaced: false), 1388.5...2023, "the third row is at 2013")
    }

    func testDesktopOtherScrollsAreNotOnesToARow() {
        XCTAssertNil(shown(0...830, isPlaced: true), "the hero")
        XCTAssertNil(shown(884...1964, isPlaced: false), "tvOS's own scroll")
    }
}
