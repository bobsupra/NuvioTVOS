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

    func testHeroTitleStaysShortAcrossEpisodeAndUpcomingLabels() {
        XCTAssertEqual(
            TVAppHeroButtonLook.heroTitle(
                label: nil,
                isPlayable: true,
                playLabel: "Play",
                resumeLabel: "Resume",
                nextLabel: "Next",
                upcomingLabel: "Upcoming"
            ),
            "Play"
        )
        XCTAssertEqual(
            TVAppHeroButtonLook.heroTitle(
                label: "Play S1 E1",
                isPlayable: true,
                playLabel: "Play",
                resumeLabel: "Resume",
                nextLabel: "Next",
                upcomingLabel: "Upcoming"
            ),
            "Play"
        )
        XCTAssertEqual(
            TVAppHeroButtonLook.heroTitle(
                label: "Resume S2 E4",
                isPlayable: true,
                playLabel: "Play",
                resumeLabel: "Resume",
                nextLabel: "Next",
                upcomingLabel: "Upcoming"
            ),
            "Resume"
        )
        XCTAssertEqual(
            TVAppHeroButtonLook.heroTitle(
                label: "Next S2 E5",
                isPlayable: true,
                playLabel: "Play",
                resumeLabel: "Resume",
                nextLabel: "Next",
                upcomingLabel: "Upcoming"
            ),
            "Next"
        )
        XCTAssertEqual(
            TVAppHeroButtonLook.heroTitle(
                label: "Airs Dec 25",
                isPlayable: false,
                playLabel: "Play",
                resumeLabel: "Resume",
                nextLabel: "Next",
                upcomingLabel: "Upcoming"
            ),
            "Upcoming"
        )
    }
}

final class TVHeroTrailerPreviewTests: XCTestCase {
    func testTimingMatchesPosterCardSettleDebounceAndDelayClamp() {
        XCTAssertEqual(TVHeroTrailerPreviewTiming.settleDelay, 0.35, accuracy: 0.0001)
        XCTAssertEqual(TVHeroTrailerPreviewTiming.remainingDelay(trailerDelay: 7), 6.65, accuracy: 0.0001)
        XCTAssertEqual(TVHeroTrailerPreviewTiming.remainingDelay(trailerDelay: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(TVHeroTrailerPreviewTiming.remainingDelay(trailerDelay: -3), 0, accuracy: 0.0001)
        XCTAssertEqual(TVHeroTrailerPreviewTiming.remainingDelay(trailerDelay: 20), 14.65, accuracy: 0.0001)
    }

    func testShouldMountPlayerRequiresEligibilityArmedMatchAndActiveAvailability() {
        let id = "0\u{1f}movie\u{1f}tt123"
        XCTAssertTrue(
            TVHeroTrailerPreviewTiming.shouldMountPlayer(
                isEligible: true,
                previewIdentity: id,
                currentIdentity: id,
                armedIdentity: id,
                finishedIdentity: nil,
                unavailableIdentity: nil
            )
        )
        XCTAssertFalse(
            TVHeroTrailerPreviewTiming.shouldMountPlayer(
                isEligible: false,
                previewIdentity: id,
                currentIdentity: id,
                armedIdentity: id,
                finishedIdentity: nil,
                unavailableIdentity: nil
            )
        )
        XCTAssertFalse(
            TVHeroTrailerPreviewTiming.shouldMountPlayer(
                isEligible: true,
                previewIdentity: id,
                currentIdentity: id,
                armedIdentity: nil,
                finishedIdentity: nil,
                unavailableIdentity: nil
            )
        )
        XCTAssertFalse(
            TVHeroTrailerPreviewTiming.shouldMountPlayer(
                isEligible: true,
                previewIdentity: id,
                currentIdentity: "other",
                armedIdentity: id,
                finishedIdentity: nil,
                unavailableIdentity: nil
            )
        )
        XCTAssertFalse(
            TVHeroTrailerPreviewTiming.shouldMountPlayer(
                isEligible: true,
                previewIdentity: id,
                currentIdentity: id,
                armedIdentity: id,
                finishedIdentity: id,
                unavailableIdentity: nil
            )
        )
        XCTAssertFalse(
            TVHeroTrailerPreviewTiming.shouldMountPlayer(
                isEligible: true,
                previewIdentity: id,
                currentIdentity: id,
                armedIdentity: id,
                finishedIdentity: nil,
                unavailableIdentity: id
            )
        )
    }

    func testSliderProgressModelClampsDeduplicatesAndResets() {
        let model = TVHeroSliderProgressModel()
        model.setTrailerProgress(-0.2)
        XCTAssertEqual(model.trailerProgress, 0)
        model.setTrailerProgress(0.4)
        XCTAssertEqual(model.trailerProgress, 0.4, accuracy: 0.0001)
        model.setTrailerProgress(0.4005)
        XCTAssertEqual(model.trailerProgress, 0.4, accuracy: 0.0001)
        model.setTrailerProgress(1.8)
        XCTAssertEqual(model.trailerProgress, 1)

        model.setCountdownProgress(-1)
        XCTAssertEqual(model.countdownProgress, 0)
        model.setCountdownProgress(0.75)
        XCTAssertEqual(model.countdownProgress, 0.75, accuracy: 0.0001)
        model.setCountdownProgress(2.5)
        XCTAssertEqual(model.countdownProgress, 1)

        model.reset()
        XCTAssertEqual(model.trailerProgress, 0)
        XCTAssertEqual(model.countdownProgress, 0)
    }
}
