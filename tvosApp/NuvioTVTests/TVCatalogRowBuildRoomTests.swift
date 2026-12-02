import XCTest
@testable import NuvioTV

/// How far past the strip a Home row builds its cards (`TVCatalogRow.cardBuildRoom`).
final class TVCatalogRowBuildRoomTests: XCTestCase {
    func testModernPosterRowCoversABackdropShrinkingAndOneMove() {
        // A 210-point poster opens into a 560-point backdrop: 350 more, plus one card and gap.
        let room = TVCatalogRow.cardBuildRoom(layoutMode: "Modern", tileShape: .poster, scale: 1)
        XCTAssertEqual(room, 350 + 210 + 28)
    }

    func testLandscapeRowCardsDoNotGrow() {
        let room = TVCatalogRow.cardBuildRoom(layoutMode: "Modern", tileShape: .landscape, scale: 1)
        XCTAssertEqual(room, 560 + 28)
    }

    func testCompactPostersDoNotOpenIntoBackdrops() {
        let room = TVCatalogRow.cardBuildRoom(layoutMode: "Compact", tileShape: .poster, scale: 1)
        XCTAssertEqual(room, 170 + 22)
    }

    func testRoomFollowsCardSize() {
        // Larger cards: the backdrop's growth and the step to the next card grow with them.
        let room = TVCatalogRow.cardBuildRoom(layoutMode: "Modern", tileShape: .poster, scale: 1.2)
        let poster = TVCollectionFolderCardLayout.cardWidth(shape: .poster, layoutMode: "Modern", scale: 1.2)
        let backdrop = TVCollectionFolderCardLayout.cardWidth(shape: .landscape, layoutMode: "Modern", scale: 1.2)
        XCTAssertEqual(room, (backdrop - poster) + (poster + 28))
    }
}
