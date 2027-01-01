import AetherEngine
import XCTest
@testable import NuvioTV

final class PhonePlayerTests: XCTestCase {
    func testALongMessageGoesInPartsThatJoinAgain() {
        for count in [0, 1, 1100, 1101, 5000] {
            let all = Data((0..<count).map { UInt8($0 % 251) }), parts = PhoneChannel.parts(all)
            XCTAssertEqual(parts.reduce(Data()) { $0 + $1.1 }, all)
            XCTAssertTrue(parts.allSatisfy { $0.1.count <= 1100 && $0.0 & 4 == 4 })
            // Only the first is marked as the beginning, only the last as the end.
            XCTAssertEqual(parts.map { $0.0 & 2 == 2 }, parts.indices.map { $0 == 0 })
            XCTAssertEqual(parts.map { $0.0 & 1 == 1 }, parts.indices.map { $0 == parts.count - 1 })
        }
    }

    func testANewPageNeverShutsOutOneSomebodyIsAt() {
        XCTAssertNil(PhoneLink.surplus([10, 11, 12], now: 100), "There is room for more")
        XCTAssertNil(PhoneLink.surplus([98, 99, 97, 96, 99, 98, 97, 99], now: 100), "All of them are in use")
        XCTAssertEqual(PhoneLink.surplus([98, 40, 97, 20, 99, 98, 97, 99], now: 100), 3, "The one silent the longest goes, wherever it stands")
    }

    func testNoAddressOfAStreamGoesToThePhone() throws {
        let stream = NuvioStream(url: "https://example.com/secret-key/film.mkv", name: "Add-on\n4K", description: "Film 2160p HDR\nmore", addonName: "Add-on", videoSize: 5_000_000_000)
        let line = PhonePlayer.line(for: stream), mark = PhonePlayer.mark(stream.id)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: line), as: UTF8.self) + mark
        XCTAssertFalse(text.contains("secret-key") || text.contains("example.com"))
        XCTAssertEqual(mark.count, 12)
        XCTAssertEqual((line["tags"] as? [String])?.first, "4K")
        XCTAssertEqual(line["name"] as? String, "Add-on 4K")
    }

    func testNoAddressOfASubtitleGoesToThePhone() throws {
        let subtitle = NuvioSubtitle(url: "https://example.com/secret-key/film.srt", language: "cs", label: "https://example.com/secret-key/film.srt", source: "Add-on")
        let option = SubtitlePanelOption(id: "ext-" + subtitle.url, kind: .external(subtitle), badge: "Add-on", title: "Czech", detail: subtitle.label, language: "Czech", isSelected: true)
        let line = PhonePlayer.line(for: option), text = String(decoding: try JSONSerialization.data(withJSONObject: line), as: UTF8.self)
        XCTAssertFalse(text.contains("secret-key") || text.contains("example.com"), text)
        XCTAssertEqual(line["name"] as? String, "Add-on")
        XCTAssertEqual(line["lang"] as? String, "Czech")
        XCTAssertEqual(line["on"] as? Bool, true)
    }

    @MainActor
    func testNoAddressOfADownloadGoesToThePhone() throws {
        for state in [DownloadItem.State.downloading, .paused, .done, .failed, .removed, .sending, .planned] {
            var item = DownloadItem(
                id: "https://example.com/secret-key/film.mkv", key: "a", meta: NuvioMeta(id: "tt1", name: "Film", type: "movie"), episode: nil, episodes: [], subtitles: [], source: "Add-on",
                filename: "Film.mkv", videoHash: nil, added: Date(), link: "https://example.com/secret-key/film.mkv", headers: ["Authorization": "secret-key"]
            )
            item.state = state
            let row = PhoneDownloads.row(item), text = String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
            XCTAssertFalse(text.contains("secret-key") || text.contains("example.com"), text)
            XCTAssertEqual(row["n"] as? String, "Film")
            XCTAssertEqual(row["done"] as? Bool, state == .done ? true : nil)
            XCTAssertEqual((row["ways"] as? [[String: Any]])?.last?["i"] as? String, state == .sending ? "keep" : "delete")
            XCTAssertLessThan(text.utf8.count, 2_000)
        }
    }

    func testTheOpeningAndTheEndingAreMarkedInTheColorsOfTheTV() throws {
        let name = "phone-marks-test", store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let segments = [("op", 90.0, 180.0), ("recap", 0, 60), ("outro", 1300, 1500), ("intro", 0, 0.5)].map { SkipInterval(startTime: $0.1, endTime: $0.2, type: $0.0, provider: "test") }
        let marks = PhonePlayer.marks(segments, duration: 1440, settings: store)
        XCTAssertEqual(marks.map { $0["t"] as? String }, ["OP", "Credits"])
        XCTAssertEqual(marks.map { $0["a"] as? Int }, [90, 1300])
        XCTAssertEqual(marks.map { $0["z"] as? Int }, [180, 1440])
        XCTAssertEqual(marks.map { $0["c"] as? String }, [PlaybackChapters.defaultOpeningColor, PlaybackChapters.defaultEndingColor])
        XCTAssertTrue(PhonePlayer.marks(segments, duration: 0, settings: store).isEmpty)
    }

    func testWhatIsLoadedIsAlwaysANumberThePageCanUse() {
        XCTAssertEqual([12.9, 0, -3, .nan, .infinity, 1e300].map(PhonePlayer.seconds), [12, 0, 0, 0, 0, 1_000_000])
    }

    func testTheLanguageOfTheSoundHasItsName() {
        let names = [("eng", ""), ("ja", "ja"), ("jpn", "Japanese"), ("pt-BR", ""), ("und", ""), ("", "")].map { PhonePlayer.language(of: AudioTrack(id: "1", name: "Track 1", language: $0.0, isSelected: true, languageName: $0.1)) }
        XCTAssertEqual(names, ["English", "Japanese", "Japanese", "Portuguese (Brazil)", "Track 1", "Track 1"])
    }

    func testTheDetailsNeverHoldAnAddress() throws {
        let stream = NuvioStream(url: "https://example.com/secret-key/film.mkv", name: "Film.2160p.HDR.mkv", description: nil, addonName: "https://example.com/secret-key", videoSize: 5_000_000_000)
        let source = PhonePlayer.source(of: stream), text = String(decoding: try JSONSerialization.data(withJSONObject: source), as: UTF8.self)
        XCTAssertFalse(text.contains("secret-key") || text.contains("example.com") || text.contains(".mkv"), text)
        XCTAssertEqual((source["tags"] as? [String])?.first, "4K")
        XCTAssertEqual(PhonePlayer.source(of: NuvioStream(url: nil, name: nil, description: nil, addonName: "Add-on", videoSize: nil))["src"] as? String, "Add-on")
    }

    func testASimilarTitleGoesToThePhoneAsAMark() throws {
        let title = RelatedTitle(id: "tt0111161", type: "movie", name: "The Shawshank Redemption", posterURL: "https://example.com/key/poster.jpg", year: "1994", rating: 8.67, overview: " Two men. ")
        let line = PhonePlayer.line(for: title)
        XCTAssertEqual(line["name"] as? String, "The Shawshank Redemption")
        XCTAssertEqual(line["year"] as? String, "1994")
        XCTAssertEqual(line["rate"] as? Double, 8.7)
        XCTAssertEqual(line["about"] as? String, "Two men.")
        let sent = String(decoding: try JSONSerialization.data(withJSONObject: line), as: UTF8.self)
        XCTAssertFalse(sent.contains("example.com") || sent.contains("tt0111161"))
        let series = RelatedTitle(id: "tt0111161", type: "series", name: "Another", posterURL: nil, year: nil, rating: 0, overview: "")
        XCTAssertNotEqual(PhonePlayer.line(for: series)["id"] as? String, line["id"] as? String)
        XCTAssertEqual(PhonePlayer.line(for: series).keys.sorted(), ["id", "name"])
    }

    @MainActor
    func testTheListOnScreenIsPickedFromByItsMark() throws {
        let streams = (1...3).map { NuvioStream(url: "https://example.com/secret-key/\($0).mkv", name: "Source \($0) 1080p", description: nil, addonName: "Add-on") }
        let video = PhonePlayer()
        var picked: [String?] = []
        XCTAssertNil(video.now)
        video.choice = .init(id: UUID(), title: "Show · S1 E2", streams: streams, isLoading: true, pick: { picked.append($0.name) }, list: { nil }, isBehindVideo: false)
        XCTAssertEqual(video.now?["pick"] as? String, "Show · S1 E2")
        let told = video.sources(opened: true), lines = try XCTUnwrap(told["list"] as? [[String: Any]])
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(told["more"] as? Bool, true)
        XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: told), as: UTF8.self).contains("secret-key"))
        let mark = try XCTUnwrap(lines[1]["id"] as? String)
        video.play(source: mark)
        XCTAssertEqual(picked, ["Source 2 1080p"])
        // The list has changed meanwhile: what isn't in it any more isn't played.
        video.choice = .init(id: UUID(), title: "Show · S1 E3", streams: [streams[0]], isLoading: false, pick: { picked.append($0.name) }, list: { nil }, isBehindVideo: false)
        video.play(source: mark)
        XCTAssertEqual(picked.count, 1)
    }

    func testATimeIsMarkedToTheVerySecond() {
        var made = SkipMarking(isFilm: false, duration: 1440, place: 100, wasPlaying: true, noticed: 95)
        XCTAssertTrue(made.isOnTV)
        made.isOnPhone = true
        XCTAssertFalse(made.isOnTV)
        made.step = .start
        made.move(to: 1290)
        XCTAssertEqual(made.start, 1290)
        made.move(to: -40)
        XCTAssertEqual(made.start, 0)
        made.move(to: 1290)
        made.step = .end
        // From the end of the video back, and there again.
        XCTAssertNil(made.end)
        made.move(to: 1380)
        XCTAssertEqual(made.end, 1380)
        made.endWithVideo()
        XCTAssertNil(made.end)
        made.move(to: 100)
        XCTAssertEqual(made.end, 1290 + SkipMarking.shortest)
        made.move(to: 5000)
        XCTAssertNil(made.end)
        // What is tried plays on the TV.
        made.step = .trying
        XCTAssertTrue(made.isOnTV)
    }

    func testALongListKeepsThePlayingOne() {
        let all = Array(1...1100)
        for playing in [1, 50, 600, 1100] {
            let part = PhonePlayer.around(all) { $0 == playing }
            XCTAssertEqual(part.count, 400)
            XCTAssertTrue(part.contains(playing))
        }
        XCTAssertEqual(PhonePlayer.around([1, 2]) { $0 == 2 }.count, 2)
    }

    func testEveryPhoneKeepsItsOwnLook() throws {
        let name = "phone-looks-test", store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        PhoneLooks.keep(["look": "B", "off": ["skip"]], of: "aaaaaa11", in: store)
        PhoneLooks.keep(["look": "D"], of: "bbbbbb22", in: store)
        PhoneLooks.keep(["look": "C"], of: "bbbbbb22", in: store)
        // What JSON makes of 1e999 can't be written again, and Foundation doesn't throw then, it raises.
        PhoneLooks.keep(["look": "A", "pace": Double.infinity], of: "aaaaaa11", in: store)
        PhoneLooks.keep(["look": "A"], of: "not a mark", in: store)
        XCTAssertEqual(PhoneLooks.look(of: "aaaaaa11", in: store)?["look"] as? String, "B")
        XCTAssertEqual(PhoneLooks.look(of: "aaaaaa11", in: store)?["off"] as? [String], ["skip"])
        XCTAssertEqual(PhoneLooks.look(of: "bbbbbb22", in: store)?["look"] as? String, "C")
        XCTAssertNil(PhoneLooks.look(of: "not a mark", in: store))
        for n in 10..<30 { PhoneLooks.keep(["look": "A"], of: "phone\(n)", in: store) }
        XCTAssertNil(PhoneLooks.look(of: "aaaaaa11", in: store))
        XCTAssertNotNil(PhoneLooks.look(of: "phone29", in: store))
    }

    func testTheSubtitlesOfThePageKeepTheirStyleAndPlace() throws {
        func cue(_ body: SubtitleCue.Body, _ placement: SubtitleTextPlacement? = nil) -> SubtitleCue {
            SubtitleCue(id: 1, startTime: 1, endTime: 2, body: body, placement: placement)
        }
        func line(_ cue: SubtitleCue, isStyled: Bool = false, strips: Bool = false, translated: String? = nil) -> [String: Any]? {
            PhoneSubtitles.line(cue, isStyled: isStyled, strips: strips, translated: translated)
        }
        XCTAssertEqual(line(cue(.text("Hello")))?["t"] as? String, "Hello")
        XCTAssertNil(line(cue(.text("  \n "))))
        let slanted = cue(.richText([.init(text: "Red ", color: .init(r: 255, g: 0, b: 16)), .init(text: "one", color: nil, isItalic: true)]))
        let runs = try XCTUnwrap(line(slanted)?["r"] as? [[Any]])
        XCTAssertEqual(line(slanted)?["t"] as? String, "Red one")
        XCTAssertEqual(runs.map { $0[2] as? String }, ["#ff0010", ""])
        XCTAssertEqual(runs.map { $0[1] as? Int }, [0, 1])
        // The runs belong to the words before the translation.
        XCTAssertNil(line(slanted, translated: "Other words")?["r"])
        XCTAssertEqual(line(slanted, translated: "Other words")?["t"] as? String, "Other words")
        XCTAssertEqual(line(cue(.text("Up"), .init(alignment: 8, position: nil)))?["n"] as? Int, 8)
        // ASS: plain words, their own place, no signs.
        let styled = line(cue(.text("{\\an8\\i1}Up there")), isStyled: true)
        XCTAssertEqual(styled?["t"] as? String, "Up there")
        XCTAssertEqual(styled?["n"] as? Int, 8)
        XCTAssertNil(line(cue(.text("{\\pos(200,200)}A sign")), isStyled: true))
        XCTAssertNil(line(cue(.text("{\\p1}m 0 0 l 100 0{\\p0}")), isStyled: true))
        XCTAssertNil(line(cue(.text("[DOOR CREAKS]")), strips: true))
    }

    func testTheSubtitlesAroundThePlaceStayTheSameForAWhile() {
        let cues = (0..<1000).map { SubtitleCue(id: $0, startTime: Double($0), endTime: Double($0) + 0.9, body: .text("\($0)")) }
        let now = PhoneSubtitles.around(cues, 301).map(\.id)
        XCTAssertEqual(now, PhoneSubtitles.around(cues, 329).map(\.id))
        XCTAssertNotEqual(now, PhoneSubtitles.around(cues, 331).map(\.id))
        // Always a good while ahead, also just before the next part comes.
        XCTAssertTrue(now.contains(301) && now.contains(329 + 90))
        XCTAssertEqual(PhoneSubtitles.around((0..<5000).map { .init(id: $0, startTime: 1, endTime: 2, body: .text("a")) }, 1).count, 400)
    }

    func testTheLookOfTheSubtitlesIsANumberThePageCanUse() throws {
        var style = SubtitleStyle()
        style.textSize = 100
        style.outlineEnabled = true
        let look = PhoneSubtitles.look(style)
        XCTAssertEqual(look["f"] as? Double, 55)
        XCTAssertNotNil(look["e"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(look))
    }

    // MARK: - The menu

    @MainActor
    func testEverySettingOfTheSearchLeadsToAPageThePhoneHas() {
        L10n.reload(languageTag: "en")
        defer { L10n.reload(languageTag: nil) }
        XCTAssertFalse(SettingsSearchIndex.shared.entries.isEmpty)
        let lost = SettingsSearchIndex.shared.entries.filter { entry in
            guard let place = PhoneSettings.place(of: entry) else { return true }
            return PhoneSettings.leaf(of: place) == nil && SettingsCategory(rawValue: place) == nil
        }
        XCTAssertEqual(lost.map(\.localizedTitle), [])
        XCTAssertFalse(PhoneSettings.found("phone remote").isEmpty)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(PhoneSettings.found("subtitles")))
    }
}
