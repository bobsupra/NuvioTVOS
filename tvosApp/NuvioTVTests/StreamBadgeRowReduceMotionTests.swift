import XCTest
@testable import NuvioTV

/// A focused source row scrolls its badges when they do not fit. Under the system's Reduce
/// Motion they stand still, as a long title does (`MarqueeText`).
final class StreamBadgeRowReduceMotionTests: XCTestCase {
    func testFocusedRowHoldsItsBadgesStillUnderReduceMotion() {
        XCTAssertFalse(
            TvStreamImportedBadgeRow.scrollsOverflow(isScrolling: true, reduceMotion: true),
            "badges that do not fit must not scroll under Reduce Motion"
        )
    }

    func testWithoutReduceMotionOnlyAFocusedRowScrollsItsBadges() {
        XCTAssertTrue(TvStreamImportedBadgeRow.scrollsOverflow(isScrolling: true, reduceMotion: false))
        XCTAssertFalse(TvStreamImportedBadgeRow.scrollsOverflow(isScrolling: false, reduceMotion: false))
        XCTAssertFalse(TvStreamImportedBadgeRow.scrollsOverflow(isScrolling: false, reduceMotion: true))
    }
}
