import XCTest
@testable import NuvioTV

/// TV App's hero buttons follow the Apple TV app's (`TVAppHeroButtonLook`).
final class TVAppHeroButtonTests: XCTestCase {
    func testOnlyTheMainButtonHasAName() {
        XCTAssertTrue(TVAppHeroButtonLook.showsTitle(.main))
        XCTAssertFalse(TVAppHeroButtonLook.showsTitle(.round))
        XCTAssertFalse(TVAppHeroButtonLook.showsTitle(.chevron))
    }

    func testButtonsAre64PointsTallAndTheMainOneAtLeast220Wide() {
        XCTAssertEqual(TVAppHeroButtonLook.side, 64)
        XCTAssertEqual(TVAppHeroButtonLook.mainMinWidth, 220)
    }

    func testGlyphSizes() {
        XCTAssertEqual(TVAppHeroButtonLook.glyphSize(.main), 30)
        XCTAssertEqual(TVAppHeroButtonLook.glyphSize(.round), 28.5)
        XCTAssertEqual(TVAppHeroButtonLook.glyphSize(.chevron), 31)
    }

    func testTheMainButtonGrowsLessThanTheRoundOnes() {
        XCTAssertEqual(TVAppHeroButtonLook.focusScale(.main), 1.06)
        XCTAssertEqual(TVAppHeroButtonLook.focusScale(.round), 1.15)
        XCTAssertEqual(TVAppHeroButtonLook.focusScale(.chevron), 1.15)
    }

    func testOnlyTheChevronHasNoGlassAtRest() {
        XCTAssertTrue(TVAppHeroButtonLook.hasGlassAtRest(.main))
        XCTAssertTrue(TVAppHeroButtonLook.hasGlassAtRest(.round))
        XCTAssertFalse(TVAppHeroButtonLook.hasGlassAtRest(.chevron))
    }

    func testTheChevronRestsNearerTheButtonBeforeItAndSlidesOutWithFocus() {
        XCTAssertEqual(TVAppHeroButtonLook.restOffset(.chevron, isFocused: false), -12)
        XCTAssertEqual(TVAppHeroButtonLook.restOffset(.chevron, isFocused: true), 0)
        XCTAssertEqual(TVAppHeroButtonLook.restOffset(.round, isFocused: false), 0)
        XCTAssertEqual(TVAppHeroButtonLook.restOffset(.main, isFocused: false), 0)
    }

    func testAButtonFillsFasterThanItFadesAndItsGlyphChangesFirst() {
        XCTAssertEqual(TVAppHeroButtonLook.fillDuration(isFilled: true), 0.1)
        XCTAssertEqual(TVAppHeroButtonLook.fillDuration(isFilled: false), 0.5)
        XCTAssertLessThan(TVAppHeroButtonLook.glyphColourDuration, TVAppHeroButtonLook.fillDuration(isFilled: true))
    }
}
