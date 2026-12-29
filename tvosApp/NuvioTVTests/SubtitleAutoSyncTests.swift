import Compression
import XCTest
@testable import NuvioTV

final class SubtitleAutoSyncTests: XCTestCase {
    // MARK: Reading subtitles

    func testSRTAndWebVTTTimes() {
        let srt = """
        1
        00:00:01,500 --> 00:00:03,000
        Ahoj.

        2
        00:01:02.250 --> 00:01:04,000
        Druhá replika.
        """
        let cues = SubtitleTiming.cues(in: srt, format: SubtitleTiming.format(of: srt)!)
        XCTAssertEqual(SubtitleTiming.format(of: srt), .srt)
        XCTAssertEqual(cues.map(\.start), [1.5, 62.25])
        XCTAssertEqual(cues.map(\.end), [3, 64])

        let vtt = "WEBVTT\n\n00:05.000 --> 00:07.500\nHi\n\n01:00:00.100 --> 01:00:01.000 align:start\nLate"
        XCTAssertEqual(SubtitleTiming.format(of: vtt), .vtt)
        let vttCues = SubtitleTiming.cues(in: vtt, format: .vtt)
        XCTAssertEqual(vttCues.map(\.start), [5, 3600.1])
        XCTAssertEqual(vttCues.map(\.end), [7.5, 3601])
    }

    func testASSDialogueAndTypesetting() {
        let ass = """
        [Script Info]
        Title: Test

        [V4+ Styles]
        Format: Name, Fontname
        Style: Default,Arial

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:01.00,0:00:03.50,Default,,0,0,0,,Ahoj, jak se máš?
        Dialogue: 1,0:00:01.00,0:00:03.50,Default,,0,0,0,,Ahoj, jak se máš?
        Dialogue: 0,0:00:05.00,0:00:06.00,Signs,,0,0,0,,{\\an8}Nápis
        Dialogue: 0,0:00:07.00,0:00:08.00,Default,,0,0,0,,{\\pos(10,20)}Cedule
        Dialogue: 0,0:00:09.00,0:00:10.00,OP,,0,0,0,,{\\k20}La {\\k30}la
        Comment: 0,0:00:11.00,0:00:12.00,Default,,0,0,0,,poznámka
        Dialogue: 0,1:02:03.45,1:02:05.00,Default,,0,0,0,,Konec
        """
        XCTAssertEqual(SubtitleTiming.format(of: ass), .ass)
        let cues = SubtitleTiming.cues(in: ass, format: .ass)
        XCTAssertEqual(cues.count, 5, "the line drawn twice counts once, the comment not at all")
        XCTAssertEqual(cues.filter(\.isDialogue).map(\.start), [1, 3723.45])
        XCTAssertEqual(cues.filter { !$0.isDialogue }.map(\.start), [5, 7, 9])
    }

    func testCzechTextInWindows1250AndGzip() throws {
        let text = "1\n00:00:01,000 --> 00:00:02,000\nŽluťoučký kůň\n"
        let windows1250 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.windowsLatin2.rawValue)))
        let legacy = try XCTUnwrap(text.data(using: windows1250))
        XCTAssertNil(String(data: legacy, encoding: .utf8), "not valid UTF-8, so the fallback is exercised")
        XCTAssertEqual(SubtitleTiming.decodeText(legacy), text)

        let gzipped = try XCTUnwrap(Self.gzip(Data(text.utf8)))
        XCTAssertEqual(SubtitleTiming.decodeText(gzipped), text)
    }

    func testArabicTextInWindows1256AndRetiming() throws {
        let text = "1\n00:00:05,000 --> 00:00:07,500\nمرحبا بكم في هذا الفيلم الرائع\n\n2\n00:00:10,000 --> 00:00:12,000\nالموجة تقترب بسرعة\n"
        let windows1256 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.windowsArabic.rawValue)))
        let legacy = try XCTUnwrap(text.data(using: windows1256))
        XCTAssertNil(String(data: legacy, encoding: .utf8), "not valid UTF-8, so legacy decoding is exercised")
        XCTAssertEqual(SubtitleTiming.decodeText(legacy, language: "ara"), text)
        XCTAssertEqual(SubtitleTiming.decodeText(legacy), text, "auto-detects Arabic bytes even without a language hint")

        let retimed = try XCTUnwrap(SubtitleRetimer.retime(
            text, format: .srt, mapping: SubtitleSyncMapping(scale: 1, offset: -2.0)))
        XCTAssertTrue(retimed.contains("00:00:03,000 --> 00:00:05,500"))
        XCTAssertTrue(retimed.contains("مرحبا بكم في هذا الفيلم الرائع"))
    }

    private static func codePage(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    /// A subtitle in a legacy code page reads back unchanged for each way add-ons name its language.
    private func assertLegacyText(
        _ words: String, in encoding: String.Encoding, languages: [String], line: UInt = #line
    ) throws {
        let text = "1\n00:00:01,000 --> 00:00:02,000\n\(words)\n"
        let legacy = try XCTUnwrap(text.data(using: encoding), line: line)
        XCTAssertNil(String(data: legacy, encoding: .utf8), "not valid UTF-8, so legacy decoding is exercised", line: line)
        for language in languages {
            XCTAssertEqual(SubtitleTiming.decodeText(legacy, language: language), text, language, line: line)
        }
    }

    func testFrenchTextInWindows1252() throws {
        try assertLegacyText("Très bien, garçon, à bientôt", in: .windowsCP1252,
                             languages: ["fre", "fr", "French", "fr-CA", "French (Canada)"])
    }

    func testRussianTextInWindows1251() throws {
        try assertLegacyText("Привет, как дела? Всё хорошо, спасибо.", in: .windowsCP1251,
                             languages: ["rus", "ru", "Russian"])
    }

    func testGreekTextInWindows1253() throws {
        try assertLegacyText("Καλησπέρα, τι κάνεις; Όλα καλά, ευχαριστώ.", in: .windowsCP1253,
                             languages: ["gre", "ell", "el", "Greek"])
    }

    func testTurkishTextInWindows1254() throws {
        try assertLegacyText("Günaydın, nasılsın? Çok teşekkür ederim, iyiyim.", in: .windowsCP1254,
                             languages: ["tur", "tr", "Turkish"])
    }

    func testHebrewTextInWindows1255() throws {
        try assertLegacyText("שלום, מה שלומך היום? הכול בסדר, תודה רבה.", in: Self.codePage(.windowsHebrew),
                             languages: ["heb", "he", "Hebrew"])
    }

    func testLithuanianTextInWindows1257() throws {
        try assertLegacyText("Ačiū, viskas gerai. Žiūrėk į mane.", in: Self.codePage(.windowsBalticRim),
                             languages: ["lit", "lt", "Lithuanian"])
    }

    func testLanguageHintLeavesUnicodeAndWindows1250Alone() throws {
        let text = "1\n00:00:01,000 --> 00:00:02,000\nŽluťoučký kůň\n"
        XCTAssertEqual(SubtitleTiming.decodeText(Data(text.utf8), language: "fre"), text)
        XCTAssertEqual(SubtitleTiming.decodeText(try XCTUnwrap(text.data(using: .utf16)), language: "rus"), text)
        try assertLegacyText("Žluťoučký kůň", in: .windowsCP1250, languages: ["cze", "Czech", "Unknown", ""])
        try assertLegacyText("Dziękuję bardzo, wszystko w porządku.", in: .windowsCP1250, languages: ["pol", "Unknown"])
    }

    // MARK: Rewriting times

    func testRetimedSRTKeepsItsText() throws {
        let srt = "1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>Ahoj</i>\r\n\r\n2\r\n00:00:10,000 --> 00:00:11,000\r\nSvět\r\n"
        let retimed = try XCTUnwrap(SubtitleRetimer.retime(srt, format: .srt, mapping: SubtitleSyncMapping(scale: 1, offset: -1.5)))
        XCTAssertEqual(retimed, "1\r\n00:00:00,000 --> 00:00:01,000\r\n<i>Ahoj</i>\r\n\r\n2\r\n00:00:08,500 --> 00:00:09,500\r\nSvět\r\n")
    }

    func testRetimedASSKeepsStylesAndEffects() throws {
        let ass = """
        [Script Info]
        PlayResX: 1920

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:10.00,0:00:12.00,Default,,0,0,0,,{\\pos(10,20)\\t(0,500,\\fscx120)}Text, s čárkou
        Comment: 0,0:00:20.00,0:00:21.00,Default,,0,0,0,,note
        """
        let mapping = SubtitleSyncMapping(scale: 25 / 23.976, offset: 2)
        let retimed = try XCTUnwrap(SubtitleRetimer.retime(ass, format: .ass, mapping: mapping))
        let lines = retimed.components(separatedBy: "\n")
        XCTAssertEqual(lines[0...4].joined(separator: "\n"), ass.components(separatedBy: "\n")[0...4].joined(separator: "\n"))
        XCTAssertEqual(lines[5], "Dialogue: 0,0:00:12.43,0:00:14.51,Default,,0,0,0,,{\\pos(10,20)\\t(0,500,\\fscx120)}Text, s čárkou")
        XCTAssertEqual(lines[6], "Comment: 0,0:00:22.85,0:00:23.90,Default,,0,0,0,,note")
    }

    // MARK: The video's subtitle index

    func testMatroskaIndexReadsTheSubtitleTracksAndTheirTiming() async throws {
        let file = Self.matroska(cuesInSeekHead: true)
        let source = MemorySource(bytes: file)
        let index = try await MatroskaSubtitleIndex.load(from: source)
        XCTAssertEqual(index.tracks.map(\.number), [2, 3, 4], "subtitle tracks only")
        let ass = try XCTUnwrap(index.tracks.first { $0.number == 2 })
        XCTAssertEqual(ass.codecID, "S_TEXT/ASS")
        XCTAssertEqual(ass.language, "cze")
        XCTAssertEqual(ass.events.count, 40)
        XCTAssertEqual(ass.events[1].start, 6, accuracy: 0.0001)
        XCTAssertEqual(ass.events[1].duration ?? 0, 2, accuracy: 0.0001)
        XCTAssertEqual(ass.summary, "ASS cze Dialogue")
        XCTAssertTrue(index.tracks.first { $0.number == 4 }?.isForced ?? false)
        XCTAssertLessThanOrEqual(index.requests, 4, "the head, then the Cues past it")
        XCTAssertLessThan(index.bytes, Int64(file.count), "never the whole file")
    }

    func testCuesWrittenAfterTheClustersAreFoundWithoutTheSeekHead() async throws {
        let index = try await MatroskaSubtitleIndex.load(from: MemorySource(bytes: Self.matroska(cuesInSeekHead: false)))
        XCTAssertEqual(index.tracks.first { $0.number == 2 }?.events.count, 40)
    }

    func testAnythingElseIsNotMatroska() async {
        do {
            _ = try await MatroskaSubtitleIndex.load(from: MemorySource(bytes: Data("not a video".utf8)))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SubtitleIndexError, .notMatroska)
        }
    }

    func testTheReferenceSkipsSignsForcedAndKaraokeTracks() {
        func track(_ number: UInt64, _ codec: String, name: String?, forced: Bool = false, events: Int, step: Double = 3) -> MatroskaSubtitleTrack {
            MatroskaSubtitleTrack(
                number: number, codecID: codec, language: "eng", name: name, isDefault: number == 2,
                isForced: forced, isHearingImpaired: false, isCommentary: false,
                events: (0..<events).map { (start: 10 + Double($0) * step, duration: 2) })
        }
        let index = MatroskaSubtitleIndex(tracks: [
            track(2, "S_TEXT/UTF8", name: "English", events: 300),
            track(3, "S_TEXT/ASS", name: "English", events: 310),
            track(4, "S_TEXT/ASS", name: "Signs & Songs", events: 2000, step: 0.4),
            track(5, "S_TEXT/ASS", name: nil, forced: true, events: 50),
            track(6, "S_TEXT/ASS", name: "Karaoke FX", events: 8000, step: 0.1),
            track(7, "S_HDMV/PGS", name: nil, events: 600),
        ])
        let candidates = SubtitleSyncReference.candidates(in: index, targetLineCount: 305)
        XCTAssertEqual(candidates.map(\.track.number), [3, 2], "ASS before SRT; no signs, forced, karaoke; PGS only without text")

        let onlyPGS = MatroskaSubtitleIndex(tracks: [track(7, "S_HDMV/PGS", name: nil, events: 600)])
        let pgs = SubtitleSyncReference.candidates(in: onlyPGS, targetLineCount: 300)
        XCTAssertEqual(pgs.map(\.track.number), [7])
        XCTAssertEqual(pgs[0].cues.count, 300, "shown and cleared pictures pair into lines")
        XCTAssertEqual(pgs[0].cues[0].start, 10)
        XCTAssertEqual(pgs[0].cues[0].end, 13)
    }

    func testTheDiagnosticsSayWhyATrackIsLeftOut() {
        func track(_ number: UInt64, _ codec: String, name: String?, forced: Bool = false, events: Int) -> MatroskaSubtitleTrack {
            MatroskaSubtitleTrack(
                number: number, codecID: codec, language: "eng", name: name, isDefault: false,
                isForced: forced, isHearingImpaired: false, isCommentary: false,
                events: (0..<events).map { (start: 10 + Double($0) * 3, duration: 2) })
        }
        let index = MatroskaSubtitleIndex(tracks: [
            track(2, "S_TEXT/UTF8", name: "English", events: 300),
            track(3, "S_TEXT/ASS", name: "English", events: 310),
            track(4, "S_TEXT/ASS", name: "Dialogue + Signs", events: 320),
            track(5, "S_TEXT/ASS", name: nil, forced: true, events: 50),
            track(7, "S_HDMV/PGS", name: nil, events: 600),
            track(8, "S_VOBSUB", name: nil, events: 400),
            track(9, "S_TEXT/ASS", name: "Full", events: 5),
            track(11, "S_TEXT/UTF8", name: "English SRT", events: 300),
        ])
        let review = SubtitleSyncReference.review(in: index, targetLineCount: 305)
        XCTAssertEqual(review.candidates.map(\.track.number), [3, 2])
        XCTAssertEqual(review.skipped, [
            4: "name (signs, songs…)",
            5: "forced",
            7: "PGS, text tracks first",
            8: "picture subtitles (S_VOBSUB)",
            9: "only 5 lines in the index",
            11: "same timing as another track",
        ])
    }

    func testAForcedTrackIsTriedWhenItIsTheOnlyOne() {
        func track(_ number: UInt64, name: String?, forced: Bool, events: Int) -> MatroskaSubtitleTrack {
            MatroskaSubtitleTrack(
                number: number, codecID: "S_TEXT/ASS", language: "eng", name: name, isDefault: true,
                isForced: forced, isHearingImpaired: false, isCommentary: false,
                events: (0..<events).map { (start: 10 + Double($0) * 3, duration: 2) })
        }
        // One English track, marked forced by the release, with the whole dialogue.
        let only = MatroskaSubtitleIndex(tracks: [track(2, name: nil, forced: true, events: 300)])
        let review = SubtitleSyncReference.review(in: only, targetLineCount: 320)
        XCTAssertEqual(review.candidates.map(\.track.number), [2])
        XCTAssertNil(review.skipped[2])

        // Signs marked forced stay out even then, by their name.
        let signs = MatroskaSubtitleIndex(tracks: [track(2, name: "Signs & Songs", forced: true, events: 40)])
        XCTAssertEqual(SubtitleSyncReference.review(in: signs, targetLineCount: 320).candidates.count, 0)

        // With a full track that isn't forced, the forced one is left out.
        let both = MatroskaSubtitleIndex(tracks: [
            track(2, name: nil, forced: true, events: 300),
            track(3, name: "Full", forced: false, events: 310),
        ])
        let picked = SubtitleSyncReference.review(in: both, targetLineCount: 320)
        XCTAssertEqual(picked.candidates.map(\.track.number), [3])
        XCTAssertEqual(picked.skipped[2], "forced")
    }

    func testTheChanceOfALineStartOnAReferenceStart() {
        // Windows of ±0.5 s: 9.5…10.9 (two that overlap) and 19.5…20.5, of 100 s.
        XCTAssertEqual(SubtitleSyncAligner.startWindowShare([10, 10.4, 20], from: 0, to: 100), 0.024, accuracy: 0.0001)
        XCTAssertEqual(SubtitleSyncAligner.startWindowShare([0.2], from: 0, to: 10), 0.07, accuracy: 0.0001, "cut at the span's edge")
        XCTAssertEqual(SubtitleSyncAligner.startWindowShare([], from: 0, to: 10), 0)
    }

    // MARK: Lining up

    func testAConstantShiftIsFoundAndMeasured() {
        let reference = Self.dialogue(seed: 1, count: 400)
        var target = reference.enumerated().compactMap { index, cue -> SubtitleTimingCue? in
            guard index % 10 != 3 else { return nil } // lines the translation dropped
            return SubtitleTimingCue(start: cue.start - 2.43, end: cue.end - 2.43)
        }
        // Two lines merged into one, as translations do.
        target[20] = SubtitleTimingCue(start: target[20].start, end: target[21].end)
        target.remove(at: 21)
        let alignment = SubtitleSyncAligner.align(target: target, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident)
        let fit = try! XCTUnwrap(alignment.fit)
        XCTAssertEqual(fit.mapping.scale, 1)
        XCTAssertEqual(fit.mapping.offset, 2.43, accuracy: 0.03)
        XCTAssertGreaterThan(fit.coverage, 0.95)
        XCTAssertEqual(alignment.plan?.parts.count, 1, "one shift for the whole subtitle")
        XCTAssertFalse(alignment.remarks.contains { $0.isWarning })
    }

    func testAFrameRateChangeIsFound() {
        let target = Self.dialogue(seed: 7, count: 350)
        let scale = 25 / 23.976
        let reference = target.map { SubtitleTimingCue(start: $0.start * scale + 1, end: $0.end * scale + 1) }
        let alignment = SubtitleSyncAligner.align(target: target, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident)
        XCTAssertEqual(alignment.fit?.mapping.scale ?? 0, scale, accuracy: 0.00001)
        XCTAssertEqual(alignment.fit?.mapping.offset ?? 0, 1, accuracy: 0.05)
    }

    func testAnotherFilmsSubtitleIsNotUsed() {
        let alignment = SubtitleSyncAligner.align(
            target: Self.dialogue(seed: 3, count: 400),
            reference: Self.dialogue(seed: 11, count: 400))
        XCTAssertNotEqual(alignment.verdict, .confident)
    }

    func testTooFewLinesAreNotJudged() {
        let few = Self.dialogue(seed: 5, count: 10)
        XCTAssertEqual(SubtitleSyncAligner.align(target: few, reference: Self.dialogue(seed: 5, count: 400)).verdict, .tooFewLines)
    }

    func testTheLargestShiftOfAMapping() {
        let mapping = SubtitleSyncMapping(scale: 1.001, offset: -0.5)
        XCTAssertEqual(mapping.largestShift(over: 0...1000), 0.5, accuracy: 0.0001)
        XCTAssertEqual(SubtitleSyncMapping(scale: 1.04, offset: 0).largestShift(over: 0...100), 4, accuracy: 0.0001)
    }

    // MARK: Parts

    func testPGSEventsPairEvenWithALoneEventAndReplacements() {
        // A lone event at 0:00, then lines shown and cleared; every 7th is replaced without a clear.
        var times: [Double] = [0]
        var starts: [Double] = []
        var time = 5.0
        for index in 0..<200 {
            time += index % 2 == 0 ? 0.2 : 3
            starts.append(time)
            times.append(time)
            time += 2.5
            if index % 7 != 3 { times.append(time) }
        }
        let lines = SubtitleSyncReference.pgsLines(times)
        let right = lines.filter { line in starts.contains { abs($0 - line.start) < 0.001 } }.count
        XCTAssertGreaterThanOrEqual(Double(right) / Double(starts.count), 0.9)
    }

    func testSongsAreLeftOutOfMatching() {
        var cues = (0..<40).map { SubtitleTimingCue(start: 200 + Double($0) * 5, end: 202 + Double($0) * 5) }
        for k in 0..<30 {
            let start = 54 + Double(k) * 3
            cues.append(SubtitleTimingCue(start: start, end: start + 3, isDialogue: false, isSongLike: true))
            // The translation of the lyrics, in the dialogue style.
            if k % 2 == 0 { cues.append(SubtitleTimingCue(start: start + 0.1, end: start + 3)) }
        }
        let target = SubtitleSyncParts.Target(cues)
        XCTAssertEqual(target.songs.count, 1)
        XCTAssertEqual(target.songs.first?.lowerBound ?? 0, 54, accuracy: 0.001)
        XCTAssertEqual(target.lines.count, 40, "the song and its translation are left out")
        XCTAssertEqual(target.excluded, 45)
    }

    func testADifferentIntroGetsAShiftOfItsOwn() throws {
        for srt in [false, true] {
            let scenario = Self.introCase(srt: srt)
            let alignment = SubtitleSyncAligner.align(target: scenario.target, reference: scenario.reference)
            let name = srt ? "SRT (lyrics as dialogue)" : "ASS (song styles)"
            XCTAssertEqual(alignment.verdict, .confident, name)
            let plan = try XCTUnwrap(alignment.plan, name)
            XCTAssertEqual(plan.parts.count, 2, name)
            XCTAssertEqual(plan(1) - 1, -0.9, accuracy: 0.15, name)
            XCTAssertEqual(plan(40) - 40, -0.9, accuracy: 0.15, name)
            XCTAssertEqual(plan(60) - 60, -0.9, accuracy: 0.15, "\(name): the opening goes with the intro")
            XCTAssertEqual(plan(500) - 500, -9.3, accuracy: 0.15, name)
            XCTAssertTrue(alignment.remarks.contains { $0.isPart }, name)
        }
    }

    func testACutSceneSplitsTheSubtitle() throws {
        let lines = Self.lines(seed: 31, from: 5, to: 1400)
        let target = lines.map { SubtitleTimingCue(start: $0.start, end: $0.end) }
        // The TV version has a 5.2 s scene at 12:00 the video doesn't.
        let reference = lines.filter { !(719 < $0.start && $0.start < 725.2) }.map { line -> SubtitleTimingCue in
            let shift = line.start < 720 ? 2.0 : -3.2
            return SubtitleTimingCue(start: line.start + shift, end: line.end + shift)
        }
        let alignment = SubtitleSyncAligner.align(target: target, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident, "the other half's mapping is a part, not a rival")
        let plan = try XCTUnwrap(alignment.plan)
        XCTAssertEqual(plan(100) - 100, 2.0, accuracy: 0.15)
        XCTAssertEqual(plan(700) - 700, 2.0, accuracy: 0.15)
        XCTAssertEqual(plan(1300) - 1300, -3.2, accuracy: 0.15)
    }

    func testATrailerTheVideoLacksKeepsTheShiftAroundIt() throws {
        let lines = Self.lines(seed: 41, from: 5, to: 1300)
        var target = lines.map { SubtitleTimingCue(start: $0.start, end: $0.end) }
        for k in 0..<20 {
            let start = 1310 + Double(k) * 3
            target.append(SubtitleTimingCue(start: start, end: start + 3, isDialogue: false, isSongLike: true))
        }
        target += (0..<6).map { SubtitleTimingCue(start: 1463 + Double($0) * 2.5, end: 1465 + Double($0) * 2.5) }
        let reference = lines.map { SubtitleTimingCue(start: $0.start - 1.2, end: $0.end - 1.2) }
        let alignment = SubtitleSyncAligner.align(target: target, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident)
        let plan = try XCTUnwrap(alignment.plan)
        XCTAssertEqual(plan(1465) - 1465, -1.2, accuracy: 0.15)
        XCTAssertTrue(alignment.remarks.contains { remark in
            if case .noReference = remark { return true }
            return false
        })
    }

    func testEachPartMovesByItsOwnShift() throws {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nÚvod\n\n2\n00:01:00,000 --> 00:01:02,000\nOpening\n\n3\n00:02:40,000 --> 00:02:42,000\nPo openingu\n"
        let plan = SubtitleSyncPlan(parts: [
            SubtitleSyncPart(from: 1, mapping: SubtitleSyncMapping(scale: 1, offset: -0.9), lines: 8),
            SubtitleSyncPart(from: 150, mapping: SubtitleSyncMapping(scale: 1, offset: -9.3), lines: 300),
        ])
        let retimed = try XCTUnwrap(SubtitleRetimer.retime(srt, format: .srt, plan: plan))
        XCTAssertEqual(retimed, "1\n00:00:00,100 --> 00:00:01,100\nÚvod\n\n2\n00:00:59,100 --> 00:01:01,100\nOpening\n\n3\n00:02:30,700 --> 00:02:32,700\nPo openingu\n")
        XCTAssertEqual(plan.main, SubtitleSyncMapping(scale: 1, offset: -9.3))
        XCTAssertEqual(plan.largestShift(over: 0...200), 9.3, accuracy: 0.0001)
        XCTAssertEqual(plan.largestShift(over: 0...100), 0.9, accuracy: 0.0001)
        XCTAssertNotEqual(plan.signature, SubtitleSyncPlan.single(SubtitleSyncMapping(scale: 1, offset: -9.3)).signature)
    }

    // MARK: The player

    func testTheSyncedCopyTakesItsOriginalsPlace() {
        let tracks = [
            SubtitleTrack(id: "1", name: "Built in", language: "eng", isSelected: false),
            SubtitleTrack(id: "2", name: "CZ", language: "cze", isSelected: false, externalFilename: "https://addon/sub.srt"),
            SubtitleTrack(id: "3", name: "CZ", language: "cze", isSelected: true, externalFilename: "file:///cache/a.srt"),
        ]
        let copies = ["file:///cache/a.srt": "https://addon/sub.srt"]
        let synced = SubtitleAutoSyncTracks.present(tracks, copies: copies, originals: [])
        XCTAssertEqual(synced.map(\.id), ["1", "3"])
        XCTAssertEqual(synced[1].externalFilename, "https://addon/sub.srt")
        XCTAssertTrue(synced[1].isSelected)

        let original = SubtitleAutoSyncTracks.present(tracks, copies: copies, originals: ["https://addon/sub.srt"])
        XCTAssertEqual(original.map(\.id), ["1", "2"])
    }

    func testSettingsAreOffUntilTurnedOnAndSync() throws {
        let suite = "SubtitleAutoSyncTests.settings"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        XCTAssertFalse(SubtitleAutoSyncSettings.isEnabled(in: settings))
        XCTAssertFalse(SubtitleAutoSyncSettings.isAudioFallbackEnabled(in: settings))
        XCTAssertEqual(SubtitleAutoSyncSettings.toleranceMs(in: settings), 0)
        settings.set(true, forKey: SettingsKey.subtitleAutoSync)
        settings.set(true, forKey: SettingsKey.subtitleAutoSyncAudioFallback)
        settings.set(250, forKey: SettingsKey.subtitleAutoSyncToleranceMs)
        XCTAssertTrue(SubtitleAutoSyncSettings.isEnabled(in: settings))
        XCTAssertTrue(SubtitleAutoSyncSettings.isAudioFallbackEnabled(in: settings))
        XCTAssertEqual(SubtitleAutoSyncSettings.toleranceMs(in: settings), 0, "only the offered choices")
        settings.set(200, forKey: SettingsKey.subtitleAutoSyncToleranceMs)
        XCTAssertEqual(SubtitleAutoSyncSettings.toleranceMs(in: settings), 200)
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.subtitleAutoSync))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.subtitleAutoSyncAudioFallback))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.subtitleAutoSyncToleranceMs))

        // Auto-fallback eligibility.
        XCTAssertTrue(PlayerViewModel.shouldFallbackToAudioSync(for: .noEmbeddedSubtitles))
        XCTAssertTrue(PlayerViewModel.shouldFallbackToAudioSync(for: .noIndex))
        XCTAssertTrue(PlayerViewModel.shouldFallbackToAudioSync(for: .notMatroska))
        XCTAssertTrue(PlayerViewModel.shouldFallbackToAudioSync(for: .noMatch))
        XCTAssertTrue(PlayerViewModel.shouldFallbackToAudioSync(for: .ambiguous))
        XCTAssertTrue(PlayerViewModel.shouldFallbackToAudioSync(for: .unsupportedSource))
        XCTAssertFalse(PlayerViewModel.shouldFallbackToAudioSync(for: .inSync))
        XCTAssertFalse(PlayerViewModel.shouldFallbackToAudioSync(for: .unsupportedFormat))
        XCTAssertFalse(PlayerViewModel.shouldFallbackToAudioSync(for: .downloadFailed))
        XCTAssertFalse(PlayerViewModel.shouldFallbackToAudioSync(for: .tooFewLines))
        XCTAssertEqual(
            SubtitleAutoSync.cacheKey(fileKey: "file", subtitleURL: "https://a"),
            SubtitleAutoSync.cacheKey(fileKey: "file", subtitleURL: "https://a"))
        XCTAssertNotEqual(
            SubtitleAutoSync.cacheKey(fileKey: "file", subtitleURL: "https://a"),
            SubtitleAutoSync.cacheKey(fileKey: "other", subtitleURL: "https://a"))
    }

    // MARK: Helpers

    struct MemorySource: SubtitleIndexByteSource {
        let bytes: Data

        func read(offset: Int64, length: Int) async throws -> (data: Data, totalSize: Int64?) {
            let start = Int(offset)
            guard start < bytes.count else { return (Data(), Int64(bytes.count)) }
            return (bytes.subdata(in: start..<min(bytes.count, start + length)), Int64(bytes.count))
        }
    }

    /// Dialogue-like lines between `start` and `end` (same generator as `dialogue`).
    static func lines(seed: UInt64, from start: Double, to end: Double) -> [(start: Double, end: Double)] {
        var state = seed
        func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
        var result: [(start: Double, end: Double)] = []
        var time = start
        while true {
            time += 0.3 + next() * 4
            let lineStart = time
            time += 1 + next() * 3
            if time > end { break }
            result.append((lineStart, time))
        }
        return result
    }

    static let introStarts: [Double] = [0.9, 4.7, 6.9, 9.5, 28.4, 32.9, 39.7, 42.0]

    /// Ladies versus Butlers E7 (anime-titulky) as a test: the intro needs −0.9 s, everything
    /// after the opening −9.3 s (the TV sponsor card is gone from the Blu-ray).
    static func introCase(srt: Bool) -> (target: [SubtitleTimingCue], reference: [SubtitleTimingCue]) {
        let rest = lines(seed: 21, from: 150, to: 1380)
        var target = introStarts.map { SubtitleTimingCue(start: $0, end: $0 + 2) }
            + rest.map { SubtitleTimingCue(start: $0.start, end: $0.end) }
        for k in 0..<30 {
            let start = 54 + Double(k) * 3
            target.append(SubtitleTimingCue(start: start, end: start + 3, isDialogue: srt, isSongLike: !srt))
            if k % 2 == 0 { target.append(SubtitleTimingCue(start: start + 0.1, end: start + 3)) }
        }
        for k in 0..<20 {
            let start = 1390 + Double(k) * 3
            target.append(SubtitleTimingCue(start: start, end: start + 3, isDialogue: srt, isSongLike: !srt))
        }
        let reference = introStarts.map { SubtitleTimingCue(start: $0 - 0.9, end: $0 + 1.1) }
            + rest.map { SubtitleTimingCue(start: $0.start - 9.3, end: $0.end - 9.3) }
        return (target, reference)
    }

    /// Dialogue-like lines: a gap of 0.3 to 4.3 s, then 1 to 4 s of speech.
    static func dialogue(seed: UInt64, count: Int) -> [SubtitleTimingCue] {
        var state = seed
        func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
        var time = 5.0
        return (0..<count).map { _ in
            time += 0.3 + next() * 4
            let start = time
            time += 1 + next() * 3
            return SubtitleTimingCue(start: start, end: time)
        }
    }

    static func gzip(_ data: Data) -> Data? {
        let input = [UInt8](data)
        let capacity = input.count + 1024
        var output = [UInt8](repeating: 0, count: capacity)
        let written = compression_encode_buffer(&output, capacity, input, input.count, nil, COMPRESSION_ZLIB)
        guard written > 0 else { return nil }
        var gzip: [UInt8] = [0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3]
        gzip += output.prefix(written)
        gzip += [0, 0, 0, 0] // CRC, not checked
        let size = UInt32(input.count)
        gzip += [UInt8(size & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 24)]
        return Data(gzip)
    }

    // A small Matroska file: header, SeekHead, Info, Tracks (video, two ASS, one PGS), a large
    // Cluster, then the Cues.
    static func matroska(cuesInSeekHead: Bool) -> Data {
        func size(_ count: Int) -> [UInt8] { [0x01] + (0..<7).reversed().map { UInt8(truncatingIfNeeded: count >> ($0 * 8)) } }
        func element(_ id: [UInt8], _ body: [UInt8]) -> [UInt8] { id + size(body.count) + body }
        func uint(_ value: UInt64, bytes: Int = 8) -> [UInt8] { (0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> (UInt64($0) * 8)) } }
        func text(_ value: String) -> [UInt8] { Array(value.utf8) }

        let ebml = element([0x1A, 0x45, 0xDF, 0xA3], element([0x42, 0x82], text("matroska")))
        let info = element([0x15, 0x49, 0xA9, 0x66], element([0x2A, 0xD7, 0xB1], uint(1_000_000, bytes: 3)))
        func track(_ number: UInt64, type: UInt64, codec: String, language: String, name: String?, forced: Bool = false) -> [UInt8] {
            var body = element([0xD7], uint(number, bytes: 1)) + element([0x83], uint(type, bytes: 1))
                + element([0x86], text(codec)) + element([0x22, 0xB5, 0x9C], text(language))
            if let name { body += element([0x53, 0x6E], text(name)) }
            if forced { body += element([0x55, 0xAA], uint(1, bytes: 1)) }
            return element([0xAE], body)
        }
        let tracks = element([0x16, 0x54, 0xAE, 0x6B],
            track(1, type: 1, codec: "V_MPEG4/ISO/AVC", language: "und", name: nil)
            + track(2, type: 0x11, codec: "S_TEXT/ASS", language: "cze", name: "Dialogue")
            + track(3, type: 0x11, codec: "S_HDMV/PGS", language: "eng", name: nil)
            + track(4, type: 0x11, codec: "S_TEXT/ASS", language: "eng", name: "Signs", forced: true))
        let cluster = element([0x1F, 0x43, 0xB6, 0x75], [UInt8](repeating: 0, count: 300 * 1024))
        var points: [UInt8] = []
        for index in 0..<40 {
            let time = UInt64(1000 + index * 5000)
            points += element([0xBB], element([0xB3], uint(time, bytes: 4))
                + element([0xB7], element([0xF7], uint(2, bytes: 1)) + element([0xF1], uint(100, bytes: 4)) + element([0xB2], uint(2000, bytes: 2)))
                + element([0xB7], element([0xF7], uint(3, bytes: 1)) + element([0xF1], uint(100, bytes: 4))))
            points += element([0xBB], element([0xB3], uint(time + 2500, bytes: 4))
                + element([0xB7], element([0xF7], uint(3, bytes: 1)) + element([0xF1], uint(100, bytes: 4))))
            points += element([0xBB], element([0xB3], uint(time, bytes: 4))
                + element([0xB7], element([0xF7], uint(1, bytes: 1)) + element([0xF1], uint(100, bytes: 4))))
        }
        let cues = element([0x1C, 0x53, 0xBB, 0x6B], points)

        func seekHead(info: Int, tracks: Int, cues: Int?) -> [UInt8] {
            func seek(_ id: [UInt8], _ position: Int) -> [UInt8] {
                element([0x4D, 0xBB], element([0x53, 0xAB], id) + element([0x53, 0xAC], uint(UInt64(position))))
            }
            var body = seek([0x15, 0x49, 0xA9, 0x66], info) + seek([0x16, 0x54, 0xAE, 0x6B], tracks)
            if let cues { body += seek([0x1C, 0x53, 0xBB, 0x6B], cues) }
            return element([0x11, 0x4D, 0x9B, 0x74], body)
        }
        let placeholder = seekHead(info: 0, tracks: 0, cues: cuesInSeekHead ? 0 : nil)
        let infoAt = placeholder.count
        let tracksAt = infoAt + info.count
        let cuesAt = tracksAt + tracks.count + cluster.count
        let head = seekHead(info: infoAt, tracks: tracksAt, cues: cuesInSeekHead ? cuesAt : nil)
        let segmentBody = head + info + tracks + cluster + cues
        let segment = [0x18, 0x53, 0x80, 0x67] + [0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + segmentBody
        return Data(ebml + segment)
    }

    // MARK: - Candidate Alternative Hunting

    func testLanguageMatchingForAlternatives() {
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("en", "eng"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("eng", "en"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("en-US", "en"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("en_GB", "eng"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("English", "en"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("spa", "es"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("Spanish", "spa"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("fre", "fr"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("cze", "ces"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("pt-BR", "por"))

        XCTAssertFalse(PlayerViewModel.isSameSubtitleLanguage("en", "fr"))
        XCTAssertFalse(PlayerViewModel.isSameSubtitleLanguage("spa", "deu"))
        XCTAssertFalse(PlayerViewModel.isSameSubtitleLanguage("", "en"))
        XCTAssertFalse(PlayerViewModel.isSameSubtitleLanguage("   ", "eng"))
    }

    func testCanHuntAlternativesForIssue() {
        XCTAssertTrue(PlayerViewModel.canHuntAlternatives(for: .noMatch))
        XCTAssertTrue(PlayerViewModel.canHuntAlternatives(for: .ambiguous))
        XCTAssertTrue(PlayerViewModel.canHuntAlternatives(for: .tooFewLines))
        XCTAssertTrue(PlayerViewModel.canHuntAlternatives(for: .downloadFailed))

        XCTAssertFalse(PlayerViewModel.canHuntAlternatives(for: .inSync))
        XCTAssertFalse(PlayerViewModel.canHuntAlternatives(for: .unsupportedSource))
        XCTAssertFalse(PlayerViewModel.canHuntAlternatives(for: .unsupportedFormat))
        XCTAssertFalse(PlayerViewModel.canHuntAlternatives(for: .notMatroska))
        XCTAssertFalse(PlayerViewModel.canHuntAlternatives(for: .noIndex))
        XCTAssertFalse(PlayerViewModel.canHuntAlternatives(for: .noEmbeddedSubtitles))
        XCTAssertFalse(PlayerViewModel.canHuntAlternatives(for: .indexFailed))
    }

    func testFindBestAlternativeEmptyCandidates() async {
        guard let url = URL(string: "https://example.com/video.mkv") else { return }
        let source = SubtitleAutoSyncSource(url: url, headers: [:], fileKey: "test", description: "test")
        let result = await SubtitleAutoSync.shared.findBestAlternative(candidates: [], source: source, toleranceMs: 0)
        XCTAssertNil(result)
    }

    // MARK: - Reference Outlier Rejection

    func testOutlierReferenceIsRejectedWhenOthersConfirmEachOther() {
        func track(_ number: UInt64, _ codec: String, name: String?, events: [(start: Double, duration: Double?)]) -> MatroskaSubtitleTrack {
            MatroskaSubtitleTrack(
                number: number, codecID: codec, language: "eng", name: name, isDefault: false,
                isForced: false, isHearingImpaired: false, isCommentary: false, events: events)
        }
        // Tracks 2 and 3 share dialogue timing
        let dialogueEvents = (0..<100).map { (start: 10 + Double($0) * 3, duration: Optional(2.0)) }
        let confirmedEvents = (0..<100).map { (start: 10.1 + Double($0) * 3, duration: Optional(2.0)) }
        // Track 4 is a commentary track with arbitrary spoken timing during pauses
        let commentaryEvents = (0..<80).map { (start: 25 + Double($0) * 7.5, duration: Optional(4.0)) }

        let index = MatroskaSubtitleIndex(tracks: [
            track(2, "S_TEXT/UTF8", name: "English", events: dialogueEvents),
            track(3, "S_TEXT/ASS", name: "Dialogue", events: confirmedEvents),
            track(4, "S_TEXT/UTF8", name: "Director Track", events: commentaryEvents),
        ])

        let review = SubtitleSyncReference.review(in: index, targetLineCount: 100)
        XCTAssertEqual(review.candidates.map(\.track.number).sorted(), [2, 3])
        XCTAssertEqual(review.skipped[4], "timing differs from other embedded tracks (outlier or commentary)")
    }

    func testSparseTextTrackFallsBackToFullPGSTrack() {
        let sparseText = MatroskaSubtitleTrack(
            number: 2, codecID: "S_TEXT/UTF8", language: "eng", name: "English", isDefault: false,
            isForced: false, isHearingImpaired: false, isCommentary: false,
            events: (0..<25).map { (start: 20 + Double($0) * 60, duration: Optional(2.0)) })
        let fullPGS = MatroskaSubtitleTrack(
            number: 3, codecID: "S_HDMV/PGS", language: "eng", name: nil, isDefault: false,
            isForced: false, isHearingImpaired: false, isCommentary: false,
            events: (0..<600).flatMap { index -> [(start: Double, duration: Double?)] in
                let start = 10 + Double(index) * 3
                return [(start, nil), (start + 2, nil)]
            })

        let review = SubtitleSyncReference.review(
            in: MatroskaSubtitleIndex(tracks: [sparseText, fullPGS]),
            targetLineCount: 300)
        XCTAssertEqual(review.candidates.map(\.track.number), [2, 3], "sparse text is tried first, then full PGS")
        XCTAssertNil(review.skipped[3])
    }

    func testTranslatedSubtitleWithSplitLinesAndLongerFilmGapStillMatches() throws {
        // 900-line feature film reference; the translation splits long cues into 2-3 shorter cues
        // (dropping startMatches below 40% while overlap remains strong) and has a 16-line
        // unmatched stretch in the middle.
        let reference = Self.dialogue(seed: 99, count: 900)
        var target: [SubtitleTimingCue] = []
        for (index, cue) in reference.enumerated() {
            if (400..<416).contains(index) {
                target.append(SubtitleTimingCue(start: cue.start + 12.0, end: cue.end + 12.0))
                continue
            }
            let shiftedStart = cue.start - 4.2
            let shiftedEnd = cue.end - 4.2
            let duration = shiftedEnd - shiftedStart
            if duration >= 2.1 {
                let t1 = shiftedStart + duration / 3
                let t2 = shiftedStart + 2 * duration / 3
                target.append(SubtitleTimingCue(start: shiftedStart, end: t1 - 0.05))
                target.append(SubtitleTimingCue(start: t1, end: t2 - 0.05))
                target.append(SubtitleTimingCue(start: t2, end: shiftedEnd))
            } else if duration >= 1.3 {
                let mid = shiftedStart + duration * 0.5
                target.append(SubtitleTimingCue(start: shiftedStart, end: mid - 0.05))
                target.append(SubtitleTimingCue(start: mid, end: shiftedEnd))
            } else {
                target.append(SubtitleTimingCue(start: shiftedStart, end: shiftedEnd))
            }
        }
        let alignment = SubtitleSyncAligner.align(target: target, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident)
        let fit = try XCTUnwrap(alignment.fit)
        XCTAssertLessThan(Double(fit.startMatches) / Double(max(fit.checkable, 1)), 0.45)
        XCTAssertEqual(fit.mapping.offset, 4.2, accuracy: 0.2)
    }

    func testLargeFourMinuteShiftIsFound() throws {
        let reference = Self.dialogue(seed: 77, count: 400)
        let target = reference.map { SubtitleTimingCue(start: $0.start + 240.0, end: $0.end + 240.0) }
        let alignment = SubtitleSyncAligner.align(target: target, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident)
        let fit = try XCTUnwrap(alignment.fit)
        XCTAssertEqual(fit.mapping.offset, -240.0, accuracy: 0.1)
    }

    func testCachedSubtitleAutoSyncRunRestoresSyncedAndInSyncOnly() throws {
        let token = UUID().uuidString
        let fileKey = "SubtitleAutoSyncTests.cache.\(token)"
        let syncedURL = "https://addon.example/\(token)-synced.srt"
        let inSyncURL = "https://addon.example/\(token)-insync.srt"
        let noMatchURL = "https://addon.example/\(token)-nomatch.srt"

        let syncedKey = SubtitleAutoSync.cacheKey(fileKey: fileKey, subtitleURL: syncedURL)
        let inSyncKey = SubtitleAutoSync.cacheKey(fileKey: fileKey, subtitleURL: inSyncURL)
        let noMatchKey = SubtitleAutoSync.cacheKey(fileKey: fileKey, subtitleURL: noMatchURL)

        let plan = SubtitleSyncPlan.single(SubtitleSyncMapping(scale: 1, offset: 2.4))
        let copyURL = try XCTUnwrap(SubtitleAutoSync.writeCopy("1\n00:00:01,000 --> 00:00:02,000\nHi\n", key: syncedKey, plan: plan, format: .srt))
        defer {
            let dir = SubtitleAutoSync.cacheDirectory
            try? FileManager.default.removeItem(at: copyURL)
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(syncedKey).json"))
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(inSyncKey).json"))
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(noMatchKey).json"))
        }

        var syncedResult = SubtitleAutoSyncResult(
            mapping: plan.main,
            coverage: 0.92,
            reference: "SRT eng",
            elapsedMs: 120
        )
        syncedResult.partNotes = ["0:00–1:00: +2.4 s"]
        syncedResult.notes = ["match 92%"]
        syncedResult.warnings = ["1 line near start"]

        SubtitleAutoSync.store(
            key: syncedKey,
            entry: SubtitleAutoSync.CacheEntry(issue: nil, result: syncedResult, file: copyURL.lastPathComponent, span: [0, 60])
        )
        SubtitleAutoSync.store(
            key: inSyncKey,
            entry: SubtitleAutoSync.CacheEntry(issue: .inSync, result: nil, file: nil, span: nil)
        )
        SubtitleAutoSync.store(
            key: noMatchKey,
            entry: SubtitleAutoSync.CacheEntry(issue: .noMatch, result: nil, file: nil, span: nil)
        )

        let restoredSynced = try XCTUnwrap(PlayerViewModel.cachedSubtitleAutoSyncRun(
            fileKey: fileKey,
            subtitleURL: syncedURL,
            toleranceMs: 0,
            sourceDescription: "cdn.example"
        ))
        guard case .synced(let restoredFileURL, let restoredResult) = restoredSynced.outcome else {
            return XCTFail("Expected .synced outcome, got \(restoredSynced.outcome)")
        }
        XCTAssertEqual(restoredFileURL.lastPathComponent, copyURL.lastPathComponent)
        XCTAssertTrue(restoredResult.fromCache)
        XCTAssertTrue(restoredSynced.report.fromCache)
        XCTAssertEqual(restoredSynced.report.source, "cdn.example")
        XCTAssertEqual(restoredSynced.report.parts, ["0:00–1:00: +2.4 s"])
        XCTAssertEqual(restoredSynced.report.notes, ["match 92%"])
        XCTAssertEqual(restoredSynced.report.warnings, ["1 line near start"])

        let restoredInSync = try XCTUnwrap(PlayerViewModel.cachedSubtitleAutoSyncRun(
            fileKey: fileKey,
            subtitleURL: inSyncURL,
            toleranceMs: 0,
            sourceDescription: "cdn.example"
        ))
        XCTAssertEqual(restoredInSync.outcome, .kept(.inSync))
        XCTAssertTrue(restoredInSync.report.fromCache)

        XCTAssertNil(PlayerViewModel.cachedSubtitleAutoSyncRun(
            fileKey: fileKey,
            subtitleURL: noMatchURL,
            toleranceMs: 0,
            sourceDescription: "cdn.example"
        ))
    }

    func testSavedAudioSyncMatchingUsesFileKeySubtitleAndCopyFilename() {
        let subtitleURL = "https://addon.example/sub.srt"
        let copyURLA = "file:///var/mobile/Containers/OldUUID/Library/Caches/SubtitleAutoSync/abc-123.srt"
        let copyURLB = "file:///var/mobile/Containers/NewUUID/Library/Caches/SubtitleAutoSync/abc-123.srt"
        let otherCopyURL = "file:///var/mobile/Containers/NewUUID/Library/Caches/SubtitleAutoSync/abc-999.srt"

        XCTAssertNil(PlayerViewModel.audioSyncCopyFilename(for: subtitleURL, subtitleURL: subtitleURL))
        XCTAssertNil(PlayerViewModel.audioSyncCopyFilename(for: nil, subtitleURL: subtitleURL))
        XCTAssertEqual(PlayerViewModel.audioSyncCopyFilename(for: copyURLA, subtitleURL: subtitleURL), "abc-123.srt")

        // Matches original subtitle without copy
        XCTAssertTrue(PlayerViewModel.matchesSavedAudioSync(
            savedFileKey: "file-1",
            savedSubtitleURL: subtitleURL,
            savedCopyFilename: nil,
            fileKey: "file-1",
            subtitleURL: subtitleURL,
            loadedURL: subtitleURL
        ))
        // Matches same retimed copy even if sandbox container path changed
        XCTAssertTrue(PlayerViewModel.matchesSavedAudioSync(
            savedFileKey: "file-1",
            savedSubtitleURL: subtitleURL,
            savedCopyFilename: "abc-123.srt",
            fileKey: "file-1",
            subtitleURL: subtitleURL,
            loadedURL: copyURLB
        ))
        // Rejects different file, different subtitle, or different copy
        XCTAssertFalse(PlayerViewModel.matchesSavedAudioSync(
            savedFileKey: "file-1",
            savedSubtitleURL: subtitleURL,
            savedCopyFilename: nil,
            fileKey: "file-2",
            subtitleURL: subtitleURL,
            loadedURL: subtitleURL
        ))
        XCTAssertFalse(PlayerViewModel.matchesSavedAudioSync(
            savedFileKey: "file-1",
            savedSubtitleURL: subtitleURL,
            savedCopyFilename: nil,
            fileKey: "file-1",
            subtitleURL: "https://addon.example/other.srt",
            loadedURL: "https://addon.example/other.srt"
        ))
        XCTAssertFalse(PlayerViewModel.matchesSavedAudioSync(
            savedFileKey: "file-1",
            savedSubtitleURL: subtitleURL,
            savedCopyFilename: "abc-123.srt",
            fileKey: "file-1",
            subtitleURL: subtitleURL,
            loadedURL: otherCopyURL
        ))
        XCTAssertFalse(PlayerViewModel.matchesSavedAudioSync(
            savedFileKey: "file-1",
            savedSubtitleURL: subtitleURL,
            savedCopyFilename: "abc-123.srt",
            fileKey: "file-1",
            subtitleURL: subtitleURL,
            loadedURL: subtitleURL
        ))
    }

    // MARK: - Phase 1 Quick Wins

    func testSDHCuesAreFilteredOnlyForAnalysisWhenSignificant() {
        XCTAssertTrue(SubtitleTiming.isPureSDHCueText("[door slams]"))
        XCTAssertTrue(SubtitleTiming.isPureSDHCueText("- (sighs)"))
        XCTAssertTrue(SubtitleTiming.isPureSDHCueText("♪ upbeat music ♪"))
        XCTAssertTrue(SubtitleTiming.isPureSDHCueText("<i>[glass shatters]</i>\n(groans)"))
        XCTAssertFalse(SubtitleTiming.isPureSDHCueText("(whispering) Come here."))
        XCTAssertFalse(SubtitleTiming.isPureSDHCueText("Hello world"))

        var srt = ""
        for i in 0..<30 {
            let start = i * 4
            srt += "\(i + 1)\n00:\(String(format: "%02d", start / 60)):\(String(format: "%02d", start % 60)),000 --> 00:\(String(format: "%02d", (start + 2) / 60)):\(String(format: "%02d", (start + 2) % 60)),000\nLine \(i)\n\n"
        }
        for i in 0..<12 {
            let start = 150 + i * 4
            srt += "\(31 + i)\n00:\(String(format: "%02d", start / 60)):\(String(format: "%02d", start % 60)),000 --> 00:\(String(format: "%02d", (start + 2) / 60)):\(String(format: "%02d", (start + 2) % 60)),000\n[sound \(i)]\n\n"
        }
        let cues = SubtitleTiming.cues(in: srt, format: .srt)
        XCTAssertEqual(cues.count, 42)
        XCTAssertEqual(cues.filter(\.isSDH).count, 12)
        let target = SubtitleSyncParts.Target(cues)
        XCTAssertEqual(target.lines.count, 30, "pure SDH cues excluded from analysis when significant")
        XCTAssertEqual(target.excluded, 12)

        // Small SDH share stays included.
        let fewSDH = cues.prefix(34) // 30 dialogue + 4 SDH
        XCTAssertEqual(SubtitleSyncParts.Target(Array(fewSDH)).lines.count, 34)
    }

    func testASSFiltersEffectActorAndMiddleAlignment() {
        let ass = """
        [Script Info]
        Title: Test

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,2,10,10,10,1
        Style: CenterBanner,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,5,10,10,10,1

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Spoken line
        Dialogue: 0,0:00:05.00,0:00:07.00,Default,,0,0,0,Scroll up,Credits scroll
        Dialogue: 0,0:00:09.00,0:00:11.00,Default,Sign,0,0,0,,On-screen sign
        Dialogue: 0,0:00:13.00,0:00:15.00,CenterBanner,,0,0,0,,Middle title card
        """
        let cues = SubtitleTiming.cues(in: ass, format: .ass)
        XCTAssertEqual(cues.filter(\.isDialogue).map(\.start), [1.0])
    }

    func testIndexedASSFiltersBurstsAndOutlierDurations() {
        var events: [(cue: SubtitleTimingCue, explicitDuration: Bool)] = (0..<30).map { i in
            let s = 10.0 + Double(i) * 4.0
            return (SubtitleTimingCue(start: s, end: s + 2.0), true)
        }
        // Very short karaoke tick and very long sign.
        events.append((SubtitleTimingCue(start: 200, end: 200.15), true))
        events.append((SubtitleTimingCue(start: 210, end: 228), true))
        // Burst of 6 events within 0.5 s.
        for j in 0..<6 {
            let s = 250.0 + Double(j) * 0.08
            events.append((SubtitleTimingCue(start: s, end: s + 1.0), true))
        }
        events.sort { $0.cue.start < $1.cue.start }
        let filtered = SubtitleSyncReference.indexedASSDialogueCues(events)
        XCTAssertEqual(filtered.count, 30)
    }

    func testWideOffsetFallbackFindsEightMinuteShift() throws {
        let reference = Self.dialogue(seed: 88, count: 400)
        let target = reference.map { SubtitleTimingCue(start: $0.start + 480.0, end: $0.end + 480.0) }
        let alignment = SubtitleSyncAligner.align(target: target, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident)
        let fit = try XCTUnwrap(alignment.fit)
        XCTAssertEqual(fit.mapping.offset, -480.0, accuracy: 0.3)
    }

    func testObservedSpanScaleIsAddedWhenWithinRange() {
        let lines = Self.dialogue(seed: 12, count: 60)
        let customScale = 1.02
        let ref = lines.map { SubtitleTimingCue(start: $0.start * customScale, end: $0.end * customScale) }
        let scales = SubtitleSyncAligner.candidateScales(lines: lines, referenceCues: ref)
        XCTAssertTrue(scales.contains { abs($0 - customScale) < 0.0005 })

        // Far outside [0.94, 1.06] should be ignored.
        let extreme = lines.map { SubtitleTimingCue(start: $0.start * 1.25, end: $0.end * 1.25) }
        XCTAssertEqual(SubtitleSyncAligner.candidateScales(lines: lines, referenceCues: extreme).count,
                       SubtitleSyncAligner.scales.count)
    }

    func testTimingFamilyKeyMatchesConstantShifts() {
        let base = Self.dialogue(seed: 22, count: 40)
        let shifted = base.map { SubtitleTimingCue(start: $0.start + 12.34, end: $0.end + 12.34) }
        var different = base
        different[10] = SubtitleTimingCue(start: different[10].start + 0.5, end: different[10].end + 0.5)

        XCTAssertNotNil(SubtitleAutoSync.timingFamilyKey(for: base))
        XCTAssertEqual(
            SubtitleAutoSync.timingFamilyKey(for: base),
            SubtitleAutoSync.timingFamilyKey(for: shifted))
        XCTAssertNotEqual(
            SubtitleAutoSync.timingFamilyKey(for: base),
            SubtitleAutoSync.timingFamilyKey(for: different))
        XCTAssertNil(SubtitleAutoSync.timingFamilyKey(for: Array(base.prefix(3))))
    }

    func testRegionalLanguageTighteningBlocksConflictingVariants() {
        XCTAssertFalse(PlayerViewModel.isSameSubtitleLanguage("pt-BR", "pt-PT"))
        XCTAssertFalse(PlayerViewModel.isSameSubtitleLanguage("pob", "pt-PT"))
        XCTAssertFalse(PlayerViewModel.isSameSubtitleLanguage("es-419", "es-ES"))
        XCTAssertFalse(PlayerViewModel.isSameSubtitleLanguage("es-MX", "es-ES"))
        XCTAssertFalse(PlayerViewModel.isSameSubtitleLanguage("zh-CN", "zh-TW"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("es-LA", "es-419"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("pt-BR", "por"))
        XCTAssertTrue(PlayerViewModel.isSameSubtitleLanguage("es-ES", "spa"))
    }

    func testPGSSilenceBoundaryKeepsAnomalousEventContained() {
        // Scene 1: normal paired events starting at 10 s; one lone event at 50 s before a >10 s gap.
        var times: [Double] = [10, 12.5, 13.0, 15.5, 16.0, 18.5, 50.0]
        // Scene 2 after >10 s silence: clean pairs starting at 100 s.
        var expectedScene2: [Double] = []
        for i in 0..<25 {
            let start = 100.0 + Double(i) * 4.0
            expectedScene2.append(start)
            times.append(start)
            times.append(start + 2.0)
        }
        let cues = SubtitleSyncReference.pgsLines(times)
        let matched = expectedScene2.filter { s in cues.contains { abs($0.start - s) < 0.001 } }.count
        XCTAssertEqual(matched, expectedScene2.count)
    }

    // MARK: - Phase 2 Core Auto Sync Parity

    func testMP4SubtitleIndexParsesTX3GAndSkipsEmptyGapSamples() async throws {
        let file = Self.mp4WithTextTrack(codec: "tx3g", language: "eng", count: 25, includeEmptyGaps: true)
        let index = try await SubtitleContainerIndex.load(from: MemorySource(bytes: file))
        XCTAssertEqual(index.tracks.count, 1)
        let track = index.tracks[0]
        XCTAssertEqual(track.codecID, "S_TEXT/UTF8")
        XCTAssertEqual(track.language, "eng")
        XCTAssertEqual(track.events.count, 25, "empty 2-byte tx3g gap samples should be skipped")
        XCTAssertEqual(track.events[0].start, 1.0, accuracy: 0.01)
        XCTAssertGreaterThan(track.events.last!.start - track.events.first!.start, 30)
    }

    func testFragmentedMP4WithMVEXIsRejectedForIndexing() async {
        let file = Self.mp4WithTextTrack(codec: "tx3g", language: "eng", count: 25, includeMVEX: true)
        do {
            _ = try await MP4SubtitleIndex.load(from: MemorySource(bytes: file))
            XCTFail("expected fragmented MP4 to fail indexing")
        } catch {
            XCTAssertEqual(error as? SubtitleIndexError, .noIndex)
        }
    }

    func testSparseTargetFallbackAlignsForcedExternalSubtitle() throws {
        let reference = Self.dialogue(seed: 55, count: 300)
        // Pick 12 evenly spaced cues shifted by +3.5 s (like a forced external subtitle).
        let indices = stride(from: 10, to: 290, by: 24).prefix(12)
        let sparse = indices.map { i in
            let cue = reference[i]
            return SubtitleTimingCue(start: cue.start + 3.5, end: cue.end + 3.5)
        }
        let alignment = SubtitleSyncAligner.align(target: sparse, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident)
        let fit = try XCTUnwrap(alignment.fit)
        XCTAssertEqual(fit.mapping.offset, -3.5, accuracy: 0.2)
    }

    func testBandedGroupDPHandlesSplitAndMergedCues() throws {
        let reference = Self.dialogue(seed: 63, count: 120)
        var target: [SubtitleTimingCue] = []
        var i = 0
        while i < reference.count {
            if i % 6 == 0, i + 1 < reference.count {
                // Merge two reference cues into one target cue.
                target.append(SubtitleTimingCue(start: reference[i].start, end: reference[i + 1].end))
                i += 2
            } else if i % 5 == 0 {
                // Split one reference cue into two target cues.
                let mid = (reference[i].start + reference[i].end) * 0.5
                target.append(SubtitleTimingCue(start: reference[i].start, end: mid - 0.02))
                target.append(SubtitleTimingCue(start: mid + 0.02, end: reference[i].end))
                i += 1
            } else {
                target.append(reference[i])
                i += 1
            }
        }
        let group = try XCTUnwrap(SubtitleSyncAligner.alignGroups(target: target, reference: reference, mapping: .identity))
        XCTAssertGreaterThan(group.targetCoverage, 0.90)
        XCTAssertGreaterThan(group.referenceCoverage, 0.90)
        XCTAssertLessThan(group.averageGroupCost, 0.5)
        XCTAssertGreaterThan(group.matchedPairs.count, 80)
    }

    func testQualityScoringPrefersCleanExactMatchAndDetectsUpgrades() {
        let exactFit = SubtitleSyncFit(
            mapping: .identity, coverage: 0.995, startMatches: 99, longestMiss: 0,
            medianError: 0.02, lineCount: 100, checkable: 100, match: 0.98, chance: 0.4, startChance: 0.2)
        let noisyFit = SubtitleSyncFit(
            mapping: .identity, coverage: 0.85, startMatches: 60, longestMiss: 6,
            medianError: 0.35, lineCount: 100, checkable: 100, match: 0.82, chance: 0.4, startChance: 0.2)
        let singlePlan = SubtitleSyncPlan.single(.identity, lines: 100)
        let exactScore = SubtitleSyncQuality.score(fit: exactFit, plan: singlePlan)
        let noisyScore = SubtitleSyncQuality.score(fit: noisyFit, plan: singlePlan)

        XCTAssertGreaterThan(exactScore, noisyScore)
        XCTAssertTrue(SubtitleSyncQuality.isExceptional(score: exactScore, fit: exactFit, plan: singlePlan))
        XCTAssertFalse(SubtitleSyncQuality.isExceptional(score: noisyScore, fit: noisyFit, plan: singlePlan))
        XCTAssertTrue(SubtitleSyncQuality.isMeaningfulUpgrade(
            candidateScore: exactScore, candidateResidual: 0.02,
            currentScore: noisyScore, currentResidual: 0.35))
        XCTAssertFalse(SubtitleSyncQuality.isMeaningfulUpgrade(
            candidateScore: noisyScore + 0.01, candidateResidual: 0.32,
            currentScore: noisyScore, currentResidual: 0.35))
    }

    func testProbeLocalShiftsDetectsUnmarkedMidMovieCut() throws {
        let baseLines = Self.lines(seed: 107, from: 5, to: 2400)
        XCTAssertGreaterThanOrEqual(baseLines.count, 400)
        let target = baseLines.map { SubtitleTimingCue(start: $0.start, end: $0.end) }
        // Mid-movie 6 s cut with no song boundary separating the two halves.
        let reference = baseLines.map { line -> SubtitleTimingCue in
            let shift = line.start < 1200 ? 0.0 : -6.0
            return SubtitleTimingCue(start: line.start + shift, end: line.end + shift)
        }
        let alignment = SubtitleSyncAligner.align(target: target, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident)
        let plan = try XCTUnwrap(alignment.plan)
        XCTAssertGreaterThanOrEqual(plan.parts.count, 2)
        XCTAssertEqual(plan(200) - 200, 0.0, accuracy: 0.25)
        XCTAssertEqual(plan(2000) - 2000, -6.0, accuracy: 0.25)
    }

    func test24vs23976SmallDriftIsKeptInsteadOfDemotedToUnitScale() throws {
        let target = Self.dialogue(seed: 131, count: 600)
        let scale = 24.0 / 23.976
        let offset = 1.5
        let reference = target.map { SubtitleTimingCue(start: $0.start * scale + offset, end: $0.end * scale + offset) }
        let alignment = SubtitleSyncAligner.align(target: target, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident)
        let plan = try XCTUnwrap(alignment.plan)
        XCTAssertEqual(plan.main.scale, scale, accuracy: 0.00015)
        XCTAssertEqual(plan.main.offset, offset, accuracy: 0.15)
        XCTAssertEqual(plan(2000) - (2000 * scale + offset), 0, accuracy: 0.2)
    }

    func testProbeLocalShiftsRecoversNonStandardGradualDrift() throws {
        var target = Self.dialogue(seed: 149, count: 320)
        // 0.25% non-standard drift (not in preset scales) across ~24 minutes, with a +2.0 s offset.
        let scale = 1.0025
        let offset = 2.0
        let reference = target.map { SubtitleTimingCue(start: $0.start * scale + offset, end: $0.end * scale + offset) }
        // Skew target's total span with trailing trailer lines so candidateScales (refSpan / targetSpan)
        // misses the true rate and probeLocalShifts / affine refit must recover it.
        let tailStart = (target.last?.end ?? 1400) + 60
        for i in 0..<6 {
            let s = tailStart + Double(i) * 5
            target.append(SubtitleTimingCue(start: s, end: s + 2))
        }
        let alignment = SubtitleSyncAligner.align(target: target, reference: reference)
        XCTAssertEqual(alignment.verdict, .confident)
        let plan = try XCTUnwrap(alignment.plan)
        XCTAssertEqual(plan.main.scale, scale, accuracy: 0.0003)
        XCTAssertEqual(plan(100) - (100 * scale + offset), 0, accuracy: 0.25)
        XCTAssertEqual(plan(1200) - (1200 * scale + offset), 0, accuracy: 0.25)
    }

    // Minimal MP4 file with ftyp + moov (mvhd + optional mvex + one tx3g/wvtt text track).
    static func mp4WithTextTrack(
        codec: String,
        language: String,
        count: Int,
        includeEmptyGaps: Bool = false,
        includeMVEX: Bool = false
    ) -> Data {
        func be32(_ v: UInt32) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        func be16(_ v: UInt16) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
            be32(UInt32(8 + payload.count)) + Array(type.utf8) + payload
        }
        let ftyp = box("ftyp", Array("isom".utf8) + be32(0) + Array("isommp41".utf8))
        var mvhdBody = [UInt8](repeating: 0, count: 100)
        // timescale = 1000 at offset 12
        let ts = be32(1000)
        mvhdBody.replaceSubrange(12..<16, with: ts)
        let mvhd = box("mvhd", mvhdBody)

        var tkhdBody = [UInt8](repeating: 0, count: 84)
        tkhdBody.replaceSubrange(12..<16, with: be32(1))
        let tkhd = box("tkhd", tkhdBody)

        var mdhdBody = [UInt8](repeating: 0, count: 24)
        mdhdBody.replaceSubrange(12..<16, with: be32(1000))
        mdhdBody.replaceSubrange(16..<20, with: be32(UInt32(count * 5000)))
        let langChars = Array(language.utf8)
        let packed = (UInt16(langChars[0] - 0x60) << 10)
            | (UInt16(langChars[1] - 0x60) << 5)
            | UInt16(langChars[2] - 0x60)
        mdhdBody.replaceSubrange(20..<22, with: be16(packed))
        let mdhd = box("mdhd", mdhdBody)

        let hdlr = box("hdlr", [0, 0, 0, 0] + [0, 0, 0, 0] + Array("sbtl".utf8) + [UInt8](repeating: 0, count: 12))
        let stsd = box("stsd", [0, 0, 0, 0] + be32(1) + box(codec, [UInt8](repeating: 0, count: 16)))

        var sttsPayload: [UInt8] = [0, 0, 0, 0]
        var stszEntries: [UInt8] = []
        var sttsEntries: [UInt8] = []
        var entryCount: UInt32 = 0
        // Initial 1 s empty gap
        if includeEmptyGaps {
            sttsEntries += be32(1) + be32(1000)
            stszEntries += be32(2)
            entryCount += 1
        }
        for _ in 0..<count {
            sttsEntries += be32(1) + be32(2000)
            stszEntries += be32(24)
            entryCount += 1
            if includeEmptyGaps {
                sttsEntries += be32(1) + be32(1500)
                stszEntries += be32(2)
                entryCount += 1
            }
        }
        sttsPayload += be32(entryCount) + sttsEntries
        let stts = box("stts", sttsPayload)
        let stsz = box("stsz", [0, 0, 0, 0] + be32(0) + be32(entryCount) + stszEntries)

        let stbl = box("stbl", stsd + stts + stsz)
        let minf = box("minf", stbl)
        let mdia = box("mdia", mdhd + hdlr + minf)
        let trak = box("trak", tkhd + mdia)
        var moovBody = mvhd + trak
        if includeMVEX {
            moovBody += box("mvex", box("trex", [UInt8](repeating: 0, count: 24)))
        }
        let moov = box("moov", moovBody)
        return Data(ftyp + moov)
    }
}
