import UIKit
import XCTest
@testable import NuvioTV

/// A Home row moves itself through its UIKit scroll view, and holds the offset it set for a
/// moment, because SwiftUI's scroll view could put its own older offset back.
@MainActor
final class TVScrollViewBoxHoldTests: XCTestCase {
    /// A 1000-point-wide row with 5000 points of cards, so offsets run from 0 to 4000.
    private func makeRow() -> (TVScrollViewBox, UIScrollView) {
        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 1_000, height: 300))
        scrollView.contentSize = CGSize(width: 5_000, height: 300)
        let box = TVScrollViewBox()
        box.scrollView = scrollView
        return (box, scrollView)
    }

    func testHeldOffsetIsPutBackWhenSomethingElseMovesTheRow() {
        let (box, scrollView) = makeRow()
        box.hold(714, for: 1)
        scrollView.contentOffset.x = 714

        scrollView.contentOffset.x = 476

        XCTAssertEqual(scrollView.contentOffset.x, 714)
    }

    func testANewHoldLetsTheRowMoveOn() {
        let (box, scrollView) = makeRow()
        box.hold(714, for: 1)
        scrollView.contentOffset.x = 714

        box.hold(952, for: 1)
        scrollView.contentOffset.x = 952

        XCTAssertEqual(scrollView.contentOffset.x, 952)
    }

    func testOffsetIsNoLongerHeldOnceTheHoldEnds() {
        let (box, scrollView) = makeRow()
        box.hold(714, for: 0)
        scrollView.contentOffset.x = 714

        scrollView.contentOffset.x = 476

        XCTAssertEqual(scrollView.contentOffset.x, 476)
    }

    func testHeldOffsetStaysInsideContentThatShrank() {
        let (box, scrollView) = makeRow()
        box.hold(4_000, for: 1)
        scrollView.contentOffset.x = 4_000

        scrollView.contentSize.width = 4_800
        scrollView.contentOffset.x = 3_000

        XCTAssertEqual(scrollView.contentOffset.x, 3_800)
    }

    func testAnotherScrollViewIsNotHeld() {
        let (box, scrollView) = makeRow()
        box.hold(714, for: 1)
        scrollView.contentOffset.x = 714

        let replacement = UIScrollView(frame: scrollView.frame)
        replacement.contentSize = scrollView.contentSize
        box.scrollView = replacement
        scrollView.contentOffset.x = 476
        replacement.contentOffset.x = 238

        XCTAssertEqual(scrollView.contentOffset.x, 476)
        XCTAssertEqual(replacement.contentOffset.x, 238)
    }

    func testVerticalHeldOffsetIsPutBackAndReleasedOnDemand() {
        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 1_920, height: 1_080))
        scrollView.contentSize = CGSize(width: 1_920, height: 5_000)
        let box = TVScrollViewBox()
        box.scrollView = scrollView

        box.hold(1_400, axis: .vertical, for: 1)
        scrollView.contentOffset.y = 1_400
        XCTAssertTrue(box.isHolding)

        scrollView.contentOffset.y = 0
        XCTAssertEqual(scrollView.contentOffset.y, 1_400)

        box.releaseHold()
        XCTAssertFalse(box.isHolding)

        scrollView.contentOffset.y = 900
        XCTAssertEqual(scrollView.contentOffset.y, 900)
    }

    func testHorizontalOffsetXForLeadingDistanceInLTRAndRTL() {
        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 1_920, height: 400))
        scrollView.contentSize = CGSize(width: 5_000, height: 400)
        // minX = 0, maxX = 3080
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: 0, in: scrollView, isRTL: false), 0)
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: 476, in: scrollView, isRTL: false), 476)
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: 9_999, in: scrollView, isRTL: false), 3_080)
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: -200, in: scrollView, isRTL: false), 0)

        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: 0, in: scrollView, isRTL: true), 3_080)
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: 476, in: scrollView, isRTL: true), 2_604)
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: 9_999, in: scrollView, isRTL: true), 0)
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: -200, in: scrollView, isRTL: true), 3_080)

        // Non-zero adjustedContentInset via contentInset
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.contentInset = UIEdgeInsets(top: 0, left: 80, bottom: 0, right: 40)
        // minX = -80, maxX = 5000 + 40 - 1920 = 3120
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: 0, in: scrollView, isRTL: false), -80)
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: 476, in: scrollView, isRTL: false), 396)
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: 0, in: scrollView, isRTL: true), 3_120)
        XCTAssertEqual(TVScrollMove.horizontalOffsetX(forLeadingDistance: 476, in: scrollView, isRTL: true), 2_644)
    }

    func testRTLHeldOffsetRestoresAndTracksContentSizeGrowthAndShrink() {
        let (box, scrollView) = makeRow() // width 1000, contentSize 5000 -> maxX = 4000
        let distance: CGFloat = 476
        box.pinRTLLeadingDistance(distance)
        box.hold(distance, axis: .horizontal, isRTL: true, for: 1)
        scrollView.contentOffset.x = 4_000 - distance // 3524

        // External overwrite gets snapped back to maxX - distance.
        scrollView.contentOffset.x = 200
        XCTAssertEqual(scrollView.contentOffset.x, 3_524)

        // Modern backdrop expansion grows contentSize by +350 -> maxX = 4350 -> offset = 3874.
        scrollView.contentSize.width = 5_350
        XCTAssertEqual(scrollView.contentOffset.x, 3_874)

        // Collapse shrinks contentSize by -350 -> maxX = 4000 -> offset = 3524.
        scrollView.contentSize.width = 5_000
        XCTAssertEqual(scrollView.contentOffset.x, 3_524)
    }

    func testPinRTLLeadingDistanceTracksContentSizeWithoutActiveHold() {
        let (box, scrollView) = makeRow() // width 1000, contentSize 5000 -> maxX = 4000
        let distance: CGFloat = 714
        box.pinRTLLeadingDistance(distance)
        scrollView.contentOffset.x = 4_000 - distance // 3286

        // No hold active, yet contentSize changes still shift offset by deltaW to keep leading card anchored.
        XCTAssertFalse(box.isHolding)
        scrollView.contentSize.width = 5_350
        XCTAssertEqual(scrollView.contentOffset.x, 3_636)

        scrollView.contentSize.width = 4_800
        XCTAssertEqual(scrollView.contentOffset.x, 3_086)

        // Unpinning stops tracking.
        box.pinRTLLeadingDistance(nil)
        scrollView.contentSize.width = 6_000
        XCTAssertEqual(scrollView.contentOffset.x, 3_086)
    }
}
