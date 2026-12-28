import XCTest
@testable import NuvioTV

/// The hand-written reader for addon air dates gives what the system's date formatters give.
final class EpisodeReleaseDateParsingTests: XCTestCase {
    private func iso(_ value: String, fractional: Bool) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = fractional
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return formatter.date(from: value)
    }

    func testTimestampsMatchTheSystemFormatters() throws {
        for value in ["2008-01-20T19:00:00Z", "1999-12-31T23:59:59Z", "2024-02-29T05:06:07Z", "1970-01-01T00:00:00Z"] {
            let expected = try XCTUnwrap(iso(value, fractional: false), value)
            XCTAssertEqual(EpisodeReleasePolicy.fastUTCDate(value), expected, value)
        }
        for value in ["2008-01-20T19:00:00.000Z", "2026-11-11T20:34:05.250Z", "2001-03-01T00:00:00.5Z"] {
            let expected = try XCTUnwrap(iso(value, fractional: true), value)
            let parsed = try XCTUnwrap(EpisodeReleasePolicy.fastUTCDate(value), value)
            XCTAssertEqual(parsed.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.0005, value)
        }
    }

    func testADayAloneIsMidnightUTC() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let expected = try XCTUnwrap(calendar.date(from: DateComponents(year: 2015, month: 7, day: 4)))
        XCTAssertEqual(EpisodeReleasePolicy.fastUTCDate("2015-07-04"), expected)
    }

    func testOtherShapesAreLeftToTheFormatters() {
        XCTAssertNil(EpisodeReleasePolicy.fastUTCDate("2008-01-20T19:00:00+02:00"))
        XCTAssertNil(EpisodeReleasePolicy.fastUTCDate("2008-01-20 19:00"))
        XCTAssertNil(EpisodeReleasePolicy.fastUTCDate("2008-1-20"))
        XCTAssertNil(EpisodeReleasePolicy.fastUTCDate("2008-13-01"))
        XCTAssertNil(EpisodeReleasePolicy.fastUTCDate("2008-01-20T19:00:00.Z"))
        XCTAssertNil(EpisodeReleasePolicy.fastUTCDate("TBA"))
    }

    func testReleaseDateStillReadsOffsets() throws {
        let expected = try XCTUnwrap(iso("2008-01-20T17:00:00Z", fractional: false))
        XCTAssertEqual(EpisodeReleasePolicy.releaseDate(for: "2008-01-20T19:00:00+02:00"), expected)
    }

    func testFirstValidReleaseSkipsInvalidGuideValue() {
        XCTAssertEqual(
            EpisodeReleasePolicy.firstValidRelease("TBA", " 2020-12-23 ", "2021-01-01"),
            "2020-12-23"
        )
        XCTAssertNil(EpisodeReleasePolicy.firstValidRelease("TBA", " "))
    }

    func testReleaseOrderSortUsesChronologicalDatesAcrossOffsets() {
        func item(_ id: String, _ released: String?, year: Int? = nil, watchedAt: TimeInterval = 1) -> ContinueWatchingItem {
            let meta = NuvioMeta(
                id: id,
                name: id,
                type: "movie",
                year: year ?? released.flatMap { Int($0.prefix(4)) },
                released: released
            )
            return ContinueWatchingItem(
                meta: meta,
                streamUrl: "",
                position: 1,
                duration: 10,
                lastWatchedAt: Date(timeIntervalSince1970: watchedAt)
            )
        }
        let earlier = item("earlier", "2020-01-01T00:00:00+14:00")
        let later = item("later", "2019-12-31T23:00:00-10:00")
        let yearOnly = item("year-only", nil, year: 2025)
        let sameDateOlderYear = item("same-date-older-year", "2020-01-01", year: 1990, watchedAt: 3)
        let sameDateNewerYear = item("same-date-newer-year", "2020-01-01", year: 2030, watchedAt: 2)

        XCTAssertEqual(
            ContinueWatchingSortPolicy.sorted(
                [earlier, later, yearOnly, sameDateOlderYear, sameDateNewerYear],
                preference: "Release order"
            ).map(\.meta.id),
            ["year-only", "later", "same-date-older-year", "same-date-newer-year", "earlier"]
        )
    }

    func testTimestampUsesLocalCalendarDayBehindUTC() throws {
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let released = "2026-12-07T04:00:00.000Z" // Dec 6 23:00 EST

        let dec5 = try XCTUnwrap(iso("2026-12-05T20:00:00Z", fractional: false)) // Dec 5 15:00 EST
        XCTAssertFalse(EpisodeReleasePolicy.hasAired(released, now: dec5, timeZone: newYork))
        XCTAssertFalse(EpisodeReleasePolicy.isAiringToday(released, now: dec5, timeZone: newYork))
        XCTAssertEqual(EpisodeReleasePolicy.airDateText(for: released, now: dec5, timeZone: newYork), "December 6, 2026")
        XCTAssertEqual(NuvioDateDisplay.formattedDate(released, fullDates: true, timeZone: newYork), "December 6, 2026")

        let dec6 = try XCTUnwrap(iso("2026-12-06T20:00:00Z", fractional: false)) // Dec 6 15:00 EST
        XCTAssertFalse(EpisodeReleasePolicy.hasAired(released, now: dec6, timeZone: newYork))
        XCTAssertTrue(EpisodeReleasePolicy.isAiringToday(released, now: dec6, timeZone: newYork))
        XCTAssertEqual(EpisodeReleasePolicy.airDateText(for: released, now: dec6, timeZone: newYork), "Today")

        let afterRelease = try XCTUnwrap(iso("2026-12-07T04:01:00Z", fractional: false)) // Dec 6 23:01 EST
        XCTAssertTrue(EpisodeReleasePolicy.hasAired(released, now: afterRelease, timeZone: newYork))
        XCTAssertTrue(EpisodeReleasePolicy.isAiringToday(released, now: afterRelease, timeZone: newYork))
        XCTAssertNil(EpisodeReleasePolicy.airDateText(for: released, now: afterRelease, timeZone: newYork))
    }

    func testMidnightUTCTimestampRollsBackOneDayBehindUTC() throws {
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let released = "2026-12-07T00:00:00.000Z" // Dec 6 19:00 EST

        let dec5 = try XCTUnwrap(iso("2026-12-05T20:00:00Z", fractional: false)) // Dec 5 15:00 EST
        XCTAssertEqual(EpisodeReleasePolicy.airDateText(for: released, now: dec5, timeZone: newYork), "December 6, 2026")
        XCTAssertEqual(NuvioDateDisplay.formattedDate(released, fullDates: true, timeZone: newYork), "December 6, 2026")

        let dec6Evening = try XCTUnwrap(iso("2026-12-06T23:00:00Z", fractional: false)) // Dec 6 18:00 EST
        XCTAssertFalse(EpisodeReleasePolicy.hasAired(released, now: dec6Evening, timeZone: newYork))
        XCTAssertTrue(EpisodeReleasePolicy.isAiringToday(released, now: dec6Evening, timeZone: newYork))
        XCTAssertEqual(EpisodeReleasePolicy.airDateText(for: released, now: dec6Evening, timeZone: newYork), "Today")

        let afterRelease = try XCTUnwrap(iso("2026-12-07T00:01:00Z", fractional: false)) // Dec 6 19:01 EST
        XCTAssertTrue(EpisodeReleasePolicy.hasAired(released, now: afterRelease, timeZone: newYork))
        XCTAssertNil(EpisodeReleasePolicy.airDateText(for: released, now: afterRelease, timeZone: newYork))
    }

    func testTimestampUsesLocalCalendarDayAheadOfUTC() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let released = "2026-12-06T20:00:00.000Z" // Dec 7 05:00 JST

        let dec6Night = try XCTUnwrap(iso("2026-12-06T14:00:00Z", fractional: false)) // Dec 6 23:00 JST
        XCTAssertFalse(EpisodeReleasePolicy.hasAired(released, now: dec6Night, timeZone: tokyo))
        XCTAssertFalse(EpisodeReleasePolicy.isAiringToday(released, now: dec6Night, timeZone: tokyo))
        XCTAssertEqual(EpisodeReleasePolicy.airDateText(for: released, now: dec6Night, timeZone: tokyo), "December 7, 2026")

        let dec7BeforeRelease = try XCTUnwrap(iso("2026-12-06T16:00:00Z", fractional: false)) // Dec 7 01:00 JST
        XCTAssertFalse(EpisodeReleasePolicy.hasAired(released, now: dec7BeforeRelease, timeZone: tokyo))
        XCTAssertTrue(EpisodeReleasePolicy.isAiringToday(released, now: dec7BeforeRelease, timeZone: tokyo))
        XCTAssertEqual(EpisodeReleasePolicy.airDateText(for: released, now: dec7BeforeRelease, timeZone: tokyo), "Today")

        let dec7AtRelease = try XCTUnwrap(iso("2026-12-06T20:00:00Z", fractional: false)) // Dec 7 05:00 JST
        XCTAssertTrue(EpisodeReleasePolicy.hasAired(released, now: dec7AtRelease, timeZone: tokyo))
        XCTAssertNil(EpisodeReleasePolicy.airDateText(for: released, now: dec7AtRelease, timeZone: tokyo))
    }

    func testOffsetTimestampConvertsToTargetTimeZone() throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let released = "2026-12-07T01:00:00+02:00" // 2026-12-06T23:00:00Z -> Dec 7 00:00 CET

        XCTAssertEqual(NuvioDateDisplay.formattedDate(released, fullDates: true, timeZone: utc), "December 6, 2026")
        XCTAssertEqual(NuvioDateDisplay.formattedDate(released, fullDates: true, timeZone: newYork), "December 6, 2026")
        XCTAssertEqual(NuvioDateDisplay.formattedDate(released, fullDates: true, timeZone: berlin), "December 7, 2026")
    }

    func testYearBoundaryRolloverAndCacheIsolationPerTimeZone() throws {
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let utc = TimeZone(secondsFromGMT: 0)!
        let released = "2026-01-01T02:00:00.000Z" // Dec 31, 2025 21:00 EST

        XCTAssertEqual(NuvioDateDisplay.formattedDate(released, fullDates: true, timeZone: newYork), "December 31, 2025")
        XCTAssertEqual(NuvioDateDisplay.formattedDate(released, fullDates: false, timeZone: newYork), "2025")
        XCTAssertEqual(NuvioDateDisplay.formattedDate(released, fullDates: true, timeZone: utc), "January 1, 2026")
        XCTAssertEqual(NuvioDateDisplay.formattedDate(released, fullDates: false, timeZone: utc), "2026")
    }

    func testDateOnlyValuePreservesCalendarDayAcrossTimeZones() throws {
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let utc = TimeZone(secondsFromGMT: 0)!
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))

        XCTAssertNil(EpisodeReleasePolicy.timestampDate(for: "2026-12-07"))
        XCTAssertNil(EpisodeReleasePolicy.timestampDate(for: " 2026-12-07 "))

        for tz in [newYork, utc, tokyo] {
            XCTAssertEqual(NuvioDateDisplay.formattedDate("2026-12-07", fullDates: true, timeZone: tz), "December 7, 2026")
            XCTAssertEqual(NuvioDateDisplay.formattedDate(" 2026-12-07 ", fullDates: true, timeZone: tz), "December 7, 2026")
        }

        let dec6 = try XCTUnwrap(iso("2026-12-07T04:00:00Z", fractional: false)) // Dec 6 23:00 EST
        XCTAssertFalse(EpisodeReleasePolicy.hasAired("2026-12-07", now: dec6, timeZone: newYork))
        XCTAssertFalse(EpisodeReleasePolicy.isAiringToday("2026-12-07", now: dec6, timeZone: newYork))
        XCTAssertEqual(EpisodeReleasePolicy.airDateText(for: "2026-12-07", now: dec6, timeZone: newYork), "December 7, 2026")

        let dec7 = try XCTUnwrap(iso("2026-12-07T15:00:00Z", fractional: false)) // Dec 7 10:00 EST
        XCTAssertFalse(EpisodeReleasePolicy.hasAired("2026-12-07", now: dec7, timeZone: newYork))
        XCTAssertTrue(EpisodeReleasePolicy.isAiringToday("2026-12-07", now: dec7, timeZone: newYork))
        XCTAssertEqual(EpisodeReleasePolicy.airDateText(for: "2026-12-07", now: dec7, timeZone: newYork), "Today")

        let dec8 = try XCTUnwrap(iso("2026-12-08T05:01:00Z", fractional: false)) // Dec 8 00:01 EST
        XCTAssertTrue(EpisodeReleasePolicy.hasAired("2026-12-07", now: dec8, timeZone: newYork))
        XCTAssertNil(EpisodeReleasePolicy.airDateText(for: "2026-12-07", now: dec8, timeZone: newYork))
    }

    func testNuvioDateDisplayHandlesSpecialAndInvalidStrings() {
        let utc = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(NuvioDateDisplay.formattedDate("TBA", fullDates: true, timeZone: utc), "TBD")
        XCTAssertEqual(NuvioDateDisplay.formattedDate("2026", fullDates: true, timeZone: utc), "2026")
        XCTAssertEqual(NuvioDateDisplay.formattedDate("2020-2024", fullDates: true, timeZone: utc), "2020-2024")
        XCTAssertEqual(NuvioDateDisplay.formattedDate("2020-2024", fullDates: false, timeZone: utc), "2020")
        XCTAssertEqual(NuvioDateDisplay.formattedDate("2026-02-29", fullDates: true, timeZone: utc), "2026-02-29")
        XCTAssertEqual(NuvioDateDisplay.formattedDate("2024-02-29", fullDates: true, timeZone: utc), "February 29, 2024")
    }

    func testSeasonRolloverWindowUsesLocalCalendarDayForTimestamps() throws {
        let settings = ProfileSettings.current
        let previousValue = settings.object(forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
        settings.set(true, forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
        defer {
            if let previousValue {
                settings.set(previousValue, forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
            } else {
                settings.removeObject(forKey: EpisodeReleasePolicy.showUnairedNextUpKey)
            }
        }

        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let utc = TimeZone(secondsFromGMT: 0)!
        let now = try XCTUnwrap(iso("2026-12-06T20:00:00Z", fractional: false)) // Dec 6 15:00 EST
        let released = "2026-12-14T04:00:00.000Z" // Dec 13 23:00 EST (7 days from Dec 6 in NY, 8 days in UTC)

        XCTAssertTrue(
            EpisodeReleasePolicy.shouldSurfaceNextEpisode(
                watchedSeason: 1,
                candidateSeason: 2,
                released: released,
                now: now,
                timeZone: newYork
            )
        )
        XCTAssertFalse(
            EpisodeReleasePolicy.shouldSurfaceNextEpisode(
                watchedSeason: 1,
                candidateSeason: 2,
                released: released,
                now: now,
                timeZone: utc
            )
        )
    }

    func testAiredRegularEpisodesExcludesUndatedPlaceholderInDatedSeries() {
        let datedSeries = [
            NuvioVideo(id: "tt:1:1", title: "Ep 1", season: 1, episode: 1, released: "2020-01-01"),
            NuvioVideo(id: "tt:2:1", title: "TBA", season: 2, episode: 1, released: nil)
        ]
        XCTAssertEqual(CatalogWatchedPolicy.airedRegularEpisodes(datedSeries).map(\.id), ["tt:1:1"])

        let undatedSeries = [
            NuvioVideo(id: "tt:1:1", title: "Ep 1", season: 1, episode: 1, released: nil),
            NuvioVideo(id: "tt:1:2", title: "Ep 2", season: 1, episode: 2, released: nil)
        ]
        XCTAssertEqual(CatalogWatchedPolicy.airedRegularEpisodes(undatedSeries).map(\.id), ["tt:1:1", "tt:1:2"])
    }

    func testUpdatingEpisodeReleaseDateUpdatesContinueWatchingEffectiveDate() {
        let baseMeta = NuvioMeta(
            id: "tt121212",
            name: "12 12 12",
            type: "series",
            videos: [
                NuvioVideo(id: "tt121212:1:8", title: "The Banks Must Pay", season: 1, episode: 8, released: "2999-12-25")
            ]
        )
        let updatedMeta = baseMeta.updatingEpisodeReleaseDate(season: 1, episode: 8, released: "2020-12-23")
        let item = ContinueWatchingItem(
            meta: updatedMeta,
            streamUrl: "",
            position: 1,
            duration: 1800,
            lastWatchedAt: Date(timeIntervalSince1970: 1),
            season: 1,
            episode: 8,
            released: "2020-12-23",
            isUpNext: true
        )

        XCTAssertTrue(item.hasAired)
        XCTAssertNil(item.airDateText)
        XCTAssertEqual(updatedMeta.videos?.first?.released, "2020-12-23")
    }
}
