import XCTest
@testable import NuvioTV

final class IPTVCatchupURLBuilderTests: XCTestCase {
    func testParseM3UCatchupAttributesAndImportIntoChannel() throws {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-id="espn" catchup="default" catchup-days="5" catchup-source="https://cdn.example/catchup/{utc}/{duration}/index.m3u8" group-title="Sports",ESPN HD
        https://cdn.example/live/espn.m3u8
        #EXTINF:-1 tvg-id="news" catchup="shift" tvg-rec="3" group-title="News",News 24
        https://cdn.example/live/news.ts
        """
        let playlist = try XCTUnwrap(try IPTVPlaylistParser(string: m3u).parse().first)
        XCTAssertEqual(playlist.streams.count, 2)
        XCTAssertEqual(playlist.streams[0].catchupInfo?.mode, .defaultMode)
        XCTAssertEqual(playlist.streams[0].catchupInfo?.days, 5)
        XCTAssertEqual(playlist.streams[0].catchupInfo?.sourceTemplate, "https://cdn.example/catchup/{utc}/{duration}/index.m3u8")
        XCTAssertEqual(playlist.streams[1].catchupInfo?.mode, .shift)
        XCTAssertEqual(playlist.streams[1].catchupInfo?.days, 3)

        let imported = try IPTVChannelImporter.channels(
            from: [playlist],
            sourceID: "src-1",
            baseURL: URL(string: "https://cdn.example/list.m3u")
        )
        XCTAssertEqual(imported.count, 2)
        XCTAssertEqual(imported[0].catchupInfo?.days, 5)
        XCTAssertEqual(imported[1].catchupInfo?.mode, .shift)
    }

    func testBuildXtreamTimeshiftURLFormatsUTCAndDuration() throws {
        let formatter = ISO8601DateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2026-06-01T14:30:00Z"))
        let end = start.addingTimeInterval(45 * 60)
        let programme = IPTVProgramme(channelID: "espn", title: "SportsCenter", start: start, end: end)
        let creds = IPTVXtreamCredentials(
            server: URL(string: "https://portal.example:8443/sub")!,
            username: "user1",
            password: "pw!",
            output: .hls
        )
        let catchup = IPTVCatchupInfo(mode: .xtream, days: 7, sourceTemplate: nil, xtreamStreamID: "987")
        let built = IPTVCatchupURLBuilder.buildURL(
            channelStreamURL: URL(string: "https://portal.example:8443/sub/live/user1/pw%21/987.m3u8")!,
            catchup: catchup,
            programme: programme,
            xtreamCredentials: creds
        )
        XCTAssertEqual(
            built?.absoluteString,
            "https://portal.example:8443/sub/timeshift/user1/pw!/45/2026-06-01:14-30/987.m3u8"
        )
    }

    func testBuildM3UModesAndEligibilityWindow() throws {
        let formatter = ISO8601DateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2026-06-01T10:00:00Z"))
        let end = start.addingTimeInterval(3600)
        let programme = IPTVProgramme(channelID: "ch1", title: "Show", start: start, end: end)
        let now = end.addingTimeInterval(3600)

        let infoDefault = IPTVCatchupInfo(
            mode: .defaultMode,
            days: 3,
            sourceTemplate: "https://cdn.example/vod/{Y}-{m}-{d}/{H}{M}/{duration}.m3u8"
        )
        XCTAssertTrue(IPTVCatchupURLBuilder.isProgrammeEligible(programme, catchup: infoDefault, now: now))
        XCTAssertFalse(IPTVCatchupURLBuilder.isProgrammeEligible(programme, catchup: infoDefault, now: start.addingTimeInterval(1800)))
        XCTAssertFalse(IPTVCatchupURLBuilder.isProgrammeEligible(programme, catchup: infoDefault, now: start.addingTimeInterval(4 * 86_400)))

        let builtDefault = IPTVCatchupURLBuilder.buildURL(
            channelStreamURL: URL(string: "https://cdn.example/live/1.m3u8")!,
            catchup: infoDefault,
            programme: programme,
            now: now
        )
        XCTAssertEqual(builtDefault?.absoluteString, "https://cdn.example/vod/2026-06-01/1000/3600.m3u8")

        let infoFlussonic = IPTVCatchupInfo(mode: .flussonic, days: 3)
        let builtFlussonic = IPTVCatchupURLBuilder.buildURL(
            channelStreamURL: URL(string: "https://cdn.example/ch1/index.m3u8")!,
            catchup: infoFlussonic,
            programme: programme,
            now: now
        )
        XCTAssertEqual(
            builtFlussonic?.absoluteString,
            "https://cdn.example/ch1/archive-\(Int(start.timeIntervalSince1970))-3600.m3u8"
        )

        let infoShift = IPTVCatchupInfo(mode: .shift, days: 3)
        let builtShift = IPTVCatchupURLBuilder.buildURL(
            channelStreamURL: URL(string: "https://cdn.example/live.ts?token=abc")!,
            catchup: infoShift,
            programme: programme,
            now: now
        )
        let shiftQuery = URLComponents(url: try XCTUnwrap(builtShift), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(shiftQuery?.first(where: { $0.name == "utc" })?.value, "\(Int(start.timeIntervalSince1970))")
        XCTAssertEqual(shiftQuery?.first(where: { $0.name == "lutc" })?.value, "\(Int(now.timeIntervalSince1970))")
    }

    func testBuildTemplateExpandsCurrentTimeAndDividedTokens() throws {
        let formatter = ISO8601DateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2026-06-01T10:00:00Z"))
        let programme = IPTVProgramme(channelID: "ch1", title: "Show", start: start, end: start.addingTimeInterval(5400))
        let now = start.addingTimeInterval(7260)
        let startEpoch = Int(start.timeIntervalSince1970)
        let nowEpoch = Int(now.timeIntervalSince1970)

        let cases: [(template: String, expected: String)] = [
            ("?utc=${start}&lutc=${now}", "?utc=\(startEpoch)&lutc=\(nowEpoch)"),
            ("?utc=${start}&lutc=${timestamp}", "?utc=\(startEpoch)&lutc=\(nowEpoch)"),
            ("?minutes={duration:60}", "?minutes=90"),
            ("?offset={offset:1}", "?offset=7260"),
            ("?offset={offset:60}&hours={duration:3600}&d={duration}", "?offset=121&hours=1&d=5400")
        ]
        for (template, expected) in cases {
            let built = IPTVCatchupURLBuilder.buildURL(
                channelStreamURL: URL(string: "https://cdn.example/live/1.m3u8")!,
                catchup: IPTVCatchupInfo(mode: .append, days: 3, sourceTemplate: template),
                programme: programme,
                now: now
            )
            XCTAssertEqual(built?.absoluteString, "https://cdn.example/live/1.m3u8" + expected, template)
        }

        // A zero divider is not a valid unit: the token is left alone instead of dividing by it.
        let zeroDivider = IPTVCatchupURLBuilder.buildURL(
            channelStreamURL: URL(string: "https://cdn.example/live/1.m3u8")!,
            catchup: IPTVCatchupInfo(mode: .append, days: 3, sourceTemplate: "?d={duration:0}"),
            programme: programme,
            now: now
        )
        XCTAssertEqual(zeroDivider?.absoluteString.contains("duration:0"), true)
    }

    func testBuildTemplateKeepsStartEndAndCalendarTokens() throws {
        let formatter = ISO8601DateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2026-06-01T10:00:00Z"))
        let end = start.addingTimeInterval(5400)
        let programme = IPTVProgramme(channelID: "ch1", title: "Show", start: start, end: end)
        let now = start.addingTimeInterval(7260)
        let startEpoch = Int(start.timeIntervalSince1970)
        let endEpoch = Int(end.timeIntervalSince1970)
        let nowEpoch = Int(now.timeIntervalSince1970)

        let template = "https://cdn.example/vod/{Y}{m}{d}-{H}{M}{S}/{eY}{em}{ed}-{eH}{eM}{eS}.m3u8"
            + "?a=${start}&b={start}&c={utc}&d=${end}&e={end}&f={utcend}"
            + "&g=${duration}&h={duration}&i=${offset}&j={offset}&k={lutc}"
        let built = IPTVCatchupURLBuilder.buildURL(
            channelStreamURL: URL(string: "https://cdn.example/live/1.m3u8")!,
            catchup: IPTVCatchupInfo(mode: .defaultMode, days: 3, sourceTemplate: template),
            programme: programme,
            now: now
        )
        XCTAssertEqual(
            built?.absoluteString,
            "https://cdn.example/vod/20260601-100000/20260601-113000.m3u8"
                + "?a=\(startEpoch)&b=\(startEpoch)&c=\(startEpoch)&d=\(endEpoch)&e=\(endEpoch)&f=\(endEpoch)"
                + "&g=5400&h=5400&i=7260&j=7260&k=\(nowEpoch)"
        )
    }
}
