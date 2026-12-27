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

/// The slideshow waits on its slide while Home is scrolled past the hero.
@MainActor
final class TVHeroSlideshowCountdownTests: XCTestCase {
    private let sections = ["row-1", "row-2"].map {
        TVHomeSection(id: $0, title: $0, items: [NuvioMeta(id: "\($0)-item", name: $0, type: "movie")])
    }

    /// Runs the countdown of a hero without focus as its task does, on a clock that only the
    /// countdown's own waits move, and counts what the dots are told and the slide changes.
    private func run(
        seconds: Double, layout: String, holdsPage: Bool, focusedSectionID: String?,
        model: TVHeroSliderProgressModel = TVHeroSliderProgressModel()
    ) async -> (publications: Int, slideChanges: Int) {
        var clock = 0.0, publications = 0, slideChanges = 0
        var published = model.countdownProgress
        let count = {
            if model.countdownProgress != published { publications += 1 }
            published = model.countdownProgress
        }
        let isEligible = TVHeroSlideshowCountdown.isEligible(
            isInView: TVHeroSlideshowCountdown.isHeroInView(
                layout: layout, holdsPage: holdsPage, focusedSectionID: focusedSectionID, in: sections
            ),
            isPlaybackAllowed: true, isSceneActive: true, itemCount: 5,
            trailersEnabled: true, isAnyFocused: false, isTrailerUnavailable: false
        )
        while clock < seconds {
            let startedAt = clock
            await TVHeroSlideshowCountdown.run(
                model: model, isEligible: { isEligible }, now: { clock },
                sleep: { clock += $0; count() }, advance: { count(); slideChanges += 1 }
            )
            // Not eligible: the task ends at once, and nothing runs until Home's state changes.
            if clock == startedAt { break }
        }
        count()
        return (publications, slideChanges)
    }

    func testOutOfViewTheCountdownPublishesNothingAndTheSlideStays() async {
        // Grid View: any focused card. TV App and Desktop: the second row and below.
        for (layout, row) in [("Grid View", "row-1"), (TVAppHome.layout, "row-2"), ("Desktop", "row-2")] {
            let counts = await run(seconds: 30, layout: layout, holdsPage: false, focusedSectionID: row)
            XCTAssertEqual(counts.publications, 0, "\(layout): countdown publications in 30 s out of view")
            XCTAssertEqual(counts.slideChanges, 0, "\(layout): slide changes in 30 s out of view")
        }
    }

    func testInViewWithoutFocusTheSlideshowRunsAsBefore() async {
        // The sidebar opened from the hero; TV App and Desktop also show it above the first row.
        for (layout, holdsPage, row) in [
            ("Grid View", true, nil), (TVAppHome.layout, true, nil), ("Desktop", true, nil),
            (TVAppHome.layout, false, "row-1"), ("Desktop", false, "row-1")
        ] as [(String, Bool, String?)] {
            let counts = await run(seconds: 30, layout: layout, holdsPage: holdsPage, focusedSectionID: row)
            // 40 steps a slide, and the return to zero after the first two.
            XCTAssertEqual(counts.publications, 122, layout)
            XCTAssertEqual(counts.slideChanges, 3, layout)
        }
    }

    func testBackInViewTheCountdownStartsAgainFromZero() async {
        let model = TVHeroSliderProgressModel()
        // Scrolled past 6 s into a slide.
        model.setCountdownProgress(0.6)
        _ = await run(seconds: 30, layout: "Grid View", holdsPage: false, focusedSectionID: "row-1", model: model)
        XCTAssertEqual(model.countdownProgress, 0)

        let back = await run(seconds: 10, layout: "Grid View", holdsPage: true, focusedSectionID: nil, model: model)
        // The slide's whole 10 s, in 40 steps.
        XCTAssertEqual(back.publications, 40)
        XCTAssertEqual(back.slideChanges, 1)
    }
}
