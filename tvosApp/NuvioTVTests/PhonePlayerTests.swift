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
        video.choice = .init(id: UUID(), title: "Show · S1 E2", streams: streams, isLoading: true) { picked.append($0.name) }
        XCTAssertEqual(video.now?["pick"] as? String, "Show · S1 E2")
        let told = video.sources(opened: true), lines = try XCTUnwrap(told["list"] as? [[String: Any]])
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(told["more"] as? Bool, true)
        XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: told), as: UTF8.self).contains("secret-key"))
        let mark = try XCTUnwrap(lines[1]["id"] as? String)
        video.play(source: mark)
        XCTAssertEqual(picked, ["Source 2 1080p"])
        // The list has changed meanwhile: what isn't in it any more isn't played.
        video.choice = .init(id: UUID(), title: "Show · S1 E3", streams: [streams[0]], isLoading: false) { picked.append($0.name) }
        video.play(source: mark)
        XCTAssertEqual(picked.count, 1)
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
}
