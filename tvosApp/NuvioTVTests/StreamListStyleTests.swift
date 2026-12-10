import XCTest
@testable import NuvioTV

final class StreamListStyleTests: XCTestCase {
    func testTheDefaultsAreTheListAsItWas() {
        let style = StreamListStyle()
        let layout = style.layout(width: 1920, height: 1080)
        XCTAssertEqual(layout.summaryWidth, 620)
        XCTAssertEqual(layout.panelWidth, 1920 * 0.56, accuracy: 0.001)
        XCTAssertEqual(layout.panelHeight, 720)
        XCTAssertEqual(layout.stackHeight, 838)
        XCTAssertTrue(layout.showsSummary)
        XCTAssertFalse(layout.showsHeader)
        XCTAssertEqual(style.font(34), 34)
        XCTAssertEqual(style.nameLines, 2)
        XCTAssertEqual(style.descriptionLines, 6)
        XCTAssertEqual(style.metrics.minHeight, 250)
        XCTAssertEqual(style.metrics.cardSpacing, 28)
    }

    func testWideNarrowsTheSummary() {
        var style = StreamListStyle()
        style.width = .wide
        let layout = style.layout(width: 1920, height: 1080)
        XCTAssertEqual(layout.panelWidth, 1344)
        XCTAssertEqual(layout.summaryWidth, 376)
        XCTAssertTrue(layout.showsSummary)
    }

    func testFullPutsTheEpisodeAboveTheList() {
        var style = StreamListStyle()
        style.width = .full
        let layout = style.layout(width: 1920, height: 1080)
        XCTAssertEqual(layout.panelWidth, 1792)
        XCTAssertFalse(layout.showsSummary)
        XCTAssertTrue(layout.showsHeader)
        XCTAssertEqual(layout.panelHeight, 720)
        XCTAssertEqual(layout.stackHeight, 90 + 112 + 720 + 40)

        style.height = .full
        let tall = style.layout(width: 1920, height: 1080)
        XCTAssertEqual(tall.panelHeight, 750)
        XCTAssertEqual(tall.stackHeight, 1080 - 88)
        style.height = .standard

        style.episodeHeader = false
        let plain = style.layout(width: 1920, height: 1080)
        XCTAssertFalse(plain.showsHeader)
        XCTAssertFalse(plain.showsSummary)
        XCTAssertEqual(plain.panelHeight, 720)
    }

    func testTheTextScales() {
        var style = StreamListStyle()
        style.textScale = 60
        XCTAssertEqual(style.font(34), 20)
        style.textScale = 130
        XCTAssertEqual(style.font(34), 44)
        style.textScale = 50
        XCTAssertEqual(style.font(34), 17)
        style.textScale = 150
        XCTAssertEqual(style.font(34), 51)
        XCTAssertEqual(StreamListStyle.textScales.first, 50)
        XCTAssertEqual(StreamListStyle.textScales.last, 150)
    }

    func testTallAndFullHeightsUseMoreOfTheScreen() {
        var style = StreamListStyle()
        style.height = .tall
        let tall = style.layout(width: 1920, height: 1080)
        XCTAssertEqual(tall.panelHeight, 820)
        XCTAssertTrue(tall.showsSummary)

        style.height = .full
        let full = style.layout(width: 1920, height: 1080)
        XCTAssertEqual(full.panelHeight, 874)
        XCTAssertEqual(full.stackHeight, 1080 - 88)

        // A short screen never pushes the list off it.
        let short = style.layout(width: 1280, height: 720)
        XCTAssertEqual(short.panelHeight, 720 - 88 - 118)
    }

    func testDetailsBadgesAndLogoHaveTheirOwnSize() {
        var style = StreamListStyle()
        XCTAssertEqual(style.detailFont(26), 26)
        XCTAssertEqual(style.badgeScale, 1)
        XCTAssertEqual(style.metrics.logoSize, 96)

        style.detailSize = .small
        style.badgeSize = .large
        style.logoSize = .large
        XCTAssertEqual(style.detailFont(26), 22)
        XCTAssertEqual(style.badgeScale, 1.25, accuracy: 0.001)
        XCTAssertEqual(style.metrics.logoSize, 130)

        // They follow the text size too.
        style.textScale = 80
        style.detailSize = .large
        style.badgeSize = .small
        style.logoSize = .small
        XCTAssertEqual(style.detailFont(26), 24)
        XCTAssertEqual(style.badgeScale, 0.64, accuracy: 0.001)
        XCTAssertEqual(style.metrics.logoSize, 67)
        XCTAssertEqual(style.font(34), 27)
    }

    func testSpacingChangesTheLinesNotTheCards() {
        var style = StreamListStyle()
        XCTAssertEqual(style.metrics.lineSpacing, 14)
        XCTAssertEqual(style.detailLineSpacing, 5)
        style.spacing = .tight
        XCTAssertEqual(style.metrics.lineSpacing, 7)
        XCTAssertEqual(style.detailLineSpacing, 2.5, accuracy: 0.001)
        style.spacing = .loose
        XCTAssertEqual(style.metrics.lineSpacing, 22)
        XCTAssertEqual(style.detailLineSpacing, 8, accuracy: 0.001)
        XCTAssertEqual(style.metrics.cardSpacing, 28)
    }

    func testTheSummaryLine() {
        var style = StreamListStyle()
        XCTAssertEqual(style.summary, "Text 100 % · Default cards · Default width")
        style.textScale = 90
        style.cardSize = .compact
        style.width = .full
        style.height = .tall
        XCTAssertEqual(style.summary, "Text 90 % · Compact cards · Full width · Tall height")
    }

    func testStoredValuesOutsideTheChoicesFallBack() {
        let style = StreamListStyle(
            textScale: 75, cardSize: "huge", width: "giant",
            nameLines: 0, descriptionLines: 0, episodeHeader: false, expandFocused: true,
            titleSize: "huge", titleWeight: "heavy",
            detailSize: "tiny", badgeSize: "", logoSize: "xl", spacing: "wide", height: "max")
        XCTAssertEqual(style.textScale, 100)
        XCTAssertEqual(style.titleSize, .standard)
        XCTAssertEqual(style.titleWeight, .standard)
        XCTAssertEqual(style.detailSize, .standard)
        XCTAssertEqual(style.badgeSize, .standard)
        XCTAssertEqual(style.logoSize, .standard)
        XCTAssertEqual(style.spacing, .standard)
        XCTAssertEqual(style.height, .standard)
        XCTAssertEqual(style.cardSize, .standard)
        XCTAssertEqual(style.width, .standard)
        XCTAssertNil(style.nameLines)
        XCTAssertNil(style.descriptionLines)
        XCTAssertTrue(style.expandFocused)
    }

    func testCompactCardsHaveNoMinimumHeight() {
        var style = StreamListStyle()
        style.cardSize = .compact
        XCTAssertEqual(style.metrics.minHeight, 0)
        XCTAssertLessThan(style.metrics.cardSpacing, StreamListStyle().metrics.cardSpacing)
    }

    func testTheSettingsLabelsGoBothWays() {
        XCTAssertEqual(StreamListStyle.textScaleLabel(115), "115 %")
        XCTAssertEqual(StreamListStyle.textScale(fromLabel: "115 %"), 115)
        XCTAssertEqual(StreamListStyle.linesLabel(0), "All")
        XCTAssertEqual(StreamListStyle.linesLabel(10), "10")
        XCTAssertEqual(StreamListStyle.lines(fromLabel: "All"), 0)
        XCTAssertEqual(StreamListStyle.lines(fromLabel: "3"), 3)
    }

    func testTheStyleIsReadFromTheProfileSettings() throws {
        let name = "StreamListStyleTests"
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        XCTAssertEqual(StreamListStyle.current(in: settings), StreamListStyle())

        settings.set(80, forKey: SettingsKey.streamListTextScale)
        settings.set("compact", forKey: SettingsKey.streamListCardSize)
        settings.set("full", forKey: SettingsKey.streamListWidth)
        settings.set(0, forKey: SettingsKey.streamListDescriptionLines)
        settings.set(false, forKey: SettingsKey.streamListEpisodeHeader)
        settings.set("large", forKey: SettingsKey.streamListDetailSize)
        settings.set("small", forKey: SettingsKey.streamListBadgeSize)
        settings.set("large", forKey: SettingsKey.streamListLogoSize)
        settings.set("loose", forKey: SettingsKey.streamListSpacing)
        settings.set("tall", forKey: SettingsKey.streamListHeight)
        settings.set(true, forKey: SettingsKey.streamListHideAddonName)
        settings.set(true, forKey: SettingsKey.streamListHideTitle)
        settings.set(true, forKey: SettingsKey.streamListHideDescription)
        settings.set("details", forKey: SettingsKey.streamListTitleSize)
        settings.set("regular", forKey: SettingsKey.streamListTitleWeight)
        let style = StreamListStyle.current(in: settings)
        XCTAssertEqual(style.textScale, 80)
        XCTAssertEqual(style.cardSize, .compact)
        XCTAssertEqual(style.width, .full)
        XCTAssertEqual(style.nameLines, 2)
        XCTAssertNil(style.descriptionLines)
        XCTAssertFalse(style.episodeHeader)
        XCTAssertTrue(style.hideAddonName)
        XCTAssertTrue(style.hideTitle)
        XCTAssertTrue(style.hideDescription)
        XCTAssertEqual(style.titleSize, .matchDetails)
        XCTAssertEqual(style.titleWeight, .regular)
        XCTAssertEqual(style.detailSize, .large)
        XCTAssertEqual(style.badgeSize, .small)
        XCTAssertEqual(style.logoSize, .large)
        XCTAssertEqual(style.spacing, .loose)
        XCTAssertEqual(style.height, .tall)
    }

    func testHidingAddonNameStripsAddonFromText() {
        let input = "Torrentio\n1080p"
        let output = StreamListStyle.displayText(input, hidingAddonName: "Torrentio")
        XCTAssertEqual(output, "1080p")

        let bracketInput = "[RD+] Torrentio\n1080p"
        let bracketOutput = StreamListStyle.displayText(bracketInput, hidingAddonName: "Torrentio")
        XCTAssertEqual(bracketOutput, "[RD+]\n1080p")
    }

    func testTitleSizeMatchesDetailsAndScalesCleanly() {
        var style = StreamListStyle()
        XCTAssertEqual(style.primaryTitleFontSize, 34)
        XCTAssertEqual(style.secondaryTitleFontSize, 38)

        style.titleSize = .matchDetails
        XCTAssertEqual(style.primaryTitleFontSize, style.detailFont(26))
        XCTAssertEqual(style.secondaryTitleFontSize, style.detailFont(26))

        style.detailSize = .large
        style.textScale = 80
        XCTAssertEqual(style.primaryTitleFontSize, style.detailFont(26))
        XCTAssertEqual(style.secondaryTitleFontSize, style.detailFont(26))

        style.textScale = 100
        style.titleSize = .small
        XCTAssertEqual(style.primaryTitleFontSize, 29)
        XCTAssertEqual(style.secondaryTitleFontSize, 32)

        style.titleSize = .large
        XCTAssertEqual(style.primaryTitleFontSize, 39)
        XCTAssertEqual(style.secondaryTitleFontSize, 44)
    }

    func testBlankAndHiddenTitlesOmitStreamFallbackWhenDetailsExist() {
        let style = StreamListStyle()

        let blankTitleWithDescription = NuvioStream(
            url: "https://example.com/1.mkv",
            name: nil,
            description: "4K REMUX · 42.1 GB",
            addonName: "AIOStreams"
        )
        let resolvedBlank = style.resolvedCardText(for: blankTitleWithDescription)
        XCTAssertNil(resolvedBlank.primaryName)
        XCTAssertNil(resolvedBlank.secondaryName)
        XCTAssertEqual(resolvedBlank.descriptionText, "4K REMUX · 42.1 GB")

        let zeroWidthTitle = NuvioStream(
            url: "https://example.com/2.mkv",
            name: "\u{200B}\u{FEFF}",
            description: "1080p WEB-DL",
            addonName: "AIOStreams"
        )
        let resolvedZeroWidth = style.resolvedCardText(for: zeroWidthTitle)
        XCTAssertNil(resolvedZeroWidth.primaryName)
        XCTAssertEqual(resolvedZeroWidth.descriptionText, "1080p WEB-DL")

        let blankTitleWithoutDescription = NuvioStream(
            url: "https://example.com/3.mkv",
            name: nil,
            description: nil,
            addonName: "AIOStreams"
        )
        let resolvedFallback = style.resolvedCardText(for: blankTitleWithoutDescription)
        XCTAssertEqual(resolvedFallback.primaryName, "Stream")
        XCTAssertNil(resolvedFallback.descriptionText)

        var hiddenTitleStyle = StreamListStyle()
        hiddenTitleStyle.hideTitle = true
        let namedWithDescription = NuvioStream(
            url: "https://example.com/4.mkv",
            name: "Torrentio\n4K HDR",
            description: "Movie.2025.2160p.mkv",
            addonName: "Torrentio"
        )
        let resolvedHidden = hiddenTitleStyle.resolvedCardText(for: namedWithDescription)
        XCTAssertNil(resolvedHidden.primaryName)
        XCTAssertNil(resolvedHidden.secondaryName)
        XCTAssertEqual(resolvedHidden.descriptionText, "Movie.2025.2160p.mkv")

        var hideBothStyle = hiddenTitleStyle
        hideBothStyle.hideDescription = true
        let resolvedBothHidden = hideBothStyle.resolvedCardText(for: namedWithDescription)
        XCTAssertEqual(resolvedBothHidden.primaryName, "Stream")
        XCTAssertNil(resolvedBothHidden.descriptionText)

        let resolvedBadgesOnly = hideBothStyle.resolvedCardText(for: namedWithDescription, hasOtherContent: true)
        XCTAssertNil(resolvedBadgesOnly.primaryName)
        XCTAssertNil(resolvedBadgesOnly.secondaryName)
        XCTAssertNil(resolvedBadgesOnly.descriptionText)

        var hideAddonStyle = StreamListStyle()
        hideAddonStyle.hideAddonName = true
        let addonOnlyTitle = NuvioStream(
            url: "https://example.com/5.mkv",
            name: "Torrentio",
            description: "Movie.2025.1080p.mkv",
            addonName: "Torrentio"
        )
        let resolvedAddonStripped = hideAddonStyle.resolvedCardText(for: addonOnlyTitle)
        XCTAssertNil(resolvedAddonStripped.primaryName)
        XCTAssertEqual(resolvedAddonStripped.descriptionText, "Movie.2025.1080p.mkv")
    }

    @MainActor
    func testLastPlayedDisplayStartsAtZeroMinutesAndOmitsSeconds() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        // Seconds < 60 must start with 0 min (never seconds or "just now")
        XCTAssertEqual(NuvioLastPlayedDisplay.formatted(from: base, relativeTo: base), "0 min")
        XCTAssertEqual(NuvioLastPlayedDisplay.formatted(from: base, relativeTo: base.addingTimeInterval(15)), "0 min")
        XCTAssertEqual(NuvioLastPlayedDisplay.formatted(from: base, relativeTo: base.addingTimeInterval(59)), "0 min")

        // Increments on the minute boundary without seconds
        XCTAssertEqual(NuvioLastPlayedDisplay.formatted(from: base, relativeTo: base.addingTimeInterval(60)), "1 min")
        XCTAssertEqual(NuvioLastPlayedDisplay.formatted(from: base, relativeTo: base.addingTimeInterval(119)), "1 min")
        XCTAssertEqual(NuvioLastPlayedDisplay.formatted(from: base, relativeTo: base.addingTimeInterval(120)), "2 min")
        XCTAssertEqual(NuvioLastPlayedDisplay.formatted(from: base, relativeTo: base.addingTimeInterval(3599)), "59 min")

        // Multi-hour and clock skew
        XCTAssertEqual(NuvioLastPlayedDisplay.formatted(from: base, relativeTo: base.addingTimeInterval(3600)), "1 hr")
        XCTAssertEqual(NuvioLastPlayedDisplay.formatted(from: base, relativeTo: base.addingTimeInterval(3660)), "1 hr, 1 min")
        XCTAssertEqual(NuvioLastPlayedDisplay.formatted(from: base, relativeTo: base.addingTimeInterval(-10)), "0 min")
    }
}
