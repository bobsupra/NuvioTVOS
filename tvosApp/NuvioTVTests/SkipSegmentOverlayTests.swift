import SwiftUI
import XCTest
@testable import NuvioTV

/// The player's skip card is as wide as its icon and text, with the label on one line.
final class SkipSegmentOverlayTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.reload(languageTag: "en")
    }

    override func tearDown() {
        L10n.reload(languageTag: nil)
        super.tearDown()
    }

    @MainActor
    func testCardIsNarrowerForAShorterLabel() {
        let skipIntro = cardSize(type: "intro")
        let skipToPostCredits = cardSize(type: "movie-credits", targetsPostCredits: true)

        XCTAssertLessThan(
            skipIntro.width,
            skipToPostCredits.width,
            "\"Skip Intro\" should make a narrower card than \"Skip to Post-Credits\""
        )
    }

    @MainActor
    func testLongLabelStaysOnOneLine() {
        let skipIntro = cardSize(type: "intro")
        let skipToPostCredits = cardSize(type: "movie-credits", targetsPostCredits: true)

        XCTAssertEqual(
            skipToPostCredits.height,
            skipIntro.height,
            accuracy: 0.5,
            "\"Skip to Post-Credits\" should widen the card, not wrap onto a second line"
        )
    }

    @MainActor
    private func cardSize(type: String, targetsPostCredits: Bool = false) -> CGSize {
        let card = SkipSegmentOverlay(
            interval: SkipInterval(startTime: 60, endTime: 150, type: type, provider: "introdb"),
            countdown: nil,
            isFocused: false,
            targetsPostCredits: targetsPostCredits
        )
        return UIHostingController(rootView: card).sizeThatFits(in: CGSize(width: 1920, height: 1080))
    }
}
