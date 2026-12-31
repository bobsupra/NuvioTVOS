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

    /// Standing still, the badges past the edge could not be read at all: they are shown a part at a time.
    func testUnderReduceMotionEveryBadgeIsShownInTurn() {
        func parts(content: CGFloat) -> [CGFloat] {
            stride(from: 0, through: 12, by: 4).map {
                TvStreamImportedBadgeRow.stillOffset(elapsed: $0, contentWidth: content, width: 400)
            }
        }
        XCTAssertEqual(parts(content: 1_000), [0, 200, 400, 600], "the last part ends with the last badge")
        XCTAssertEqual(parts(content: 500), [0, 100, 0, 100])
        XCTAssertEqual(parts(content: 400), [0, 0, 0, 0], "everything fits")
        XCTAssertEqual(TvStreamImportedBadgeRow.stillOffset(elapsed: 8, contentWidth: 500, width: 0), 0, "not laid out yet")
        XCTAssertEqual(TvStreamImportedBadgeRow.stillOffset(elapsed: 3.9, contentWidth: 1_000, width: 400), 0, "no movement in between")
    }
}
