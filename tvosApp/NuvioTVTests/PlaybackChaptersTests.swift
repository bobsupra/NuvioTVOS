import XCTest
@testable import NuvioTV

final class PlaybackChaptersTests: XCTestCase {
    private func chapter(_ id: Int, _ name: String, _ start: Double, _ end: Double) -> PlaybackChapter {
        PlaybackChapter(id: id, name: name, startSeconds: start, endSeconds: end)
    }

    func testChaptersAreSortedAndEndWhereTheNextStarts() {
        let chapters = PlaybackChapters.chapters(
            from: [
                (id: 2, name: "Part B", start: 600, duration: 0),
                (id: 0, name: "Opening", start: 0, duration: 90),
                (id: 1, name: "Part A", start: 90, duration: 0),
            ],
            totalDuration: 1420
        )
        XCTAssertEqual(chapters.map(\.id), [0, 1, 2])
        XCTAssertEqual(chapters.map(\.endSeconds), [90, 600, 1420])
        // A length past the next chapter is cut at it.
        let overlapping = PlaybackChapters.chapters(
            from: [(id: 0, name: "", start: 0, duration: 200), (id: 1, name: "", start: 120, duration: 0)],
            totalDuration: 300
        )
        XCTAssertEqual(overlapping.map(\.endSeconds), [120, 300])
    }

    func testASingleChapterIsNoChapterList() {
        XCTAssertTrue(PlaybackChapters.chapters(from: [(id: 0, name: "Movie", start: 0, duration: 0)], totalDuration: 5400).isEmpty)
        XCTAssertTrue(PlaybackChapters.chapters(from: [], totalDuration: 5400).isEmpty)
        XCTAssertEqual(
            PlaybackChapters.chapters(
                from: [(id: 0, name: "A", start: 0, duration: 0), (id: 1, name: "B", start: 600, duration: 0)],
                totalDuration: 5400
            ).count,
            2
        )
    }

    func testGenericNamesBecomeChapterNumbers() {
        XCTAssertEqual(PlaybackChapters.displayName(chapter(0, "Opening", 0, 90), index: 0), "Opening")
        XCTAssertEqual(PlaybackChapters.displayName(chapter(1, "Chapter 03", 90, 200), index: 2), "Chapter 3")
        XCTAssertEqual(PlaybackChapters.displayName(chapter(2, "  ", 90, 200), index: 4), "Chapter 5")
        XCTAssertEqual(PlaybackChapters.displayName(chapter(3, "00:12:30.000", 750, 900), index: 1), "Chapter 2")
    }

    func testChapterAtThePlayhead() {
        let chapters = [chapter(0, "A", 0, 90), chapter(1, "B", 90, 600), chapter(2, "C", 600, 1420)]
        XCTAssertEqual(PlaybackChapters.index(at: 0, in: chapters), 0)
        XCTAssertEqual(PlaybackChapters.index(at: 89.5, in: chapters), 0)
        XCTAssertEqual(PlaybackChapters.index(at: 300, in: chapters), 1)
        XCTAssertEqual(PlaybackChapters.index(at: 1500, in: chapters), 2)
        XCTAssertNil(PlaybackChapters.index(at: 10, in: []))
    }

    func testMarkersLeaveOutTheFirstChapter() {
        let chapters = [chapter(0, "A", 0, 90), chapter(1, "B", 90, 600), chapter(2, "C", 600, 1200)]
        XCTAssertEqual(PlaybackChapters.markers(chapters, duration: 1200), [0.075, 0.5])
        XCTAssertEqual(PlaybackChapters.markers([chapter(0, "A", 0, 1200)], duration: 1200), [])
        XCTAssertEqual(PlaybackChapters.markers(chapters, duration: 0), [])
    }

    func testChapterNamesForOpeningAndEnding() {
        let openings = [
            "Opening", "OP", "OP2", "op 2", "Intro", "Opening Credits", "Opening Song", "OP - 1", "OPENING", "[OP]",
            "OP_1", "OP1a", "OP 1v2", "ＯＰ", "NCOP", "NCOP1", "NC OP", "Creditless Opening", "2nd Opening",
            "Opening Theme", "Opening Theme 2", "Opening - Koi Kaze", "OP: Black & White", "Opening Song (\"YES!\")",
            "Opening (Song)", "Koi Kaze (OP)", "Koi Kaze - Opening Theme", "01. OP", "01 Intro", "Chapter 2: Opening",
            "Episode 3 - OP", "♪ OP", "Opening Start", "Intro Start", "Intro:", "Introduction", "Opening Sequence",
            "Main Titles", "1. Main Title", "Title Sequence", "Theme Song", "Abertura", "オープニング", "ｵｰﾌﾟﾆﾝｸﾞ",
            "OP/Opening", "OP Theme", "Titles", "オープニング // Opening", "オーぺニング // Opening", "片头", "片頭曲", "오프닝", "Опенинг", "Vorspann",
            "Générique de début", "Sigla iniziale", "Czołówka", "Úvodní znělka",
        ]
        for name in openings { XCTAssertEqual(PlaybackChapters.kind(ofName: name), .opening, name) }
        let endings = [
            "Ending", "ED", "ED1", "Credits", "End Credits", "Outro", "Ending Song", "ED2v2", "NCED", "Creditless Ending",
            "Ending Theme", "Ending - Futari Dakara", "ED - Insert", "Ending Start", "Credits Start", "Credits:", "Credit",
            "The Credits", "Closing", "Closing Credits", "End Titles", "Staff Roll", "エンディング", "スタッフ・クレジット",
            "エンディング // Ending", "Ending/Credits", "片尾曲", "Эндинг", "Титры", "Encerramento", "Abspann", "Générique de fin",
            "Titoli di coda", "Napisy końcowe", "Závěrečné titulky",
        ]
        for name in endings { XCTAssertEqual(PlaybackChapters.kind(ofName: name), .ending, name) }
        let others = [
            "Part A", "Prologue", "Preview", "Chapter 3", "Opera", "Edge", "Intro Scene", "Avant", "", "Cold Open", "Teaser",
            "Epilogue", "Episode", "Title", "Title Card", "End Card", "End", "THE END", "PV", "Eyecatch", "Recap",
            // The part after the song, not the song.
            "Opening End", "Opening: End", "Intro End", "Ending End", "Credits End",
            // A part of the episode in the same chapter.
            "Part B + ED", "Part I/ED", "ED & Preview", "Opening - Part A", "Epilogue/End Credits", "Finale & Credits",
            "Part B (ED)", "Opening & Welcome", "Intro/OP", "Opening/Ending", "2024 - Ending",
            // Scenes that carry the word.
            "Opening Night", "Grand Opening", "Opening Scene", "Proclamation of a meeting opening", "Photo Op", "Open air bath",
            "Introduction to Tosca", "Intro - What Is the Drama About?", "Happy Ending", "Reunion - Ending", "Ed Gein",
            "ED-209", "Credit Card", "Introdução", "00:01:30.000",
        ]
        for name in others { XCTAssertNil(PlaybackChapters.kind(ofName: name), name) }
    }

    /// The names of the chapters taken for the opening and the ending, in a file with
    /// chapters at these starts (seconds).
    private func skipped(_ chapters: [(String, Double)], total: Double, introDB: [SkipInterval] = []) -> [String] {
        let list = PlaybackChapters.chapters(
            from: chapters.enumerated().map { (id: $0.offset, name: $0.element.0, start: $0.element.1, duration: 0) },
            totalDuration: total
        )
        let intervals = PlaybackChapters.merged(
            introDB: introDB, chapters: PlaybackChapters.skipIntervals(from: list), chapterList: list
        )
        let kinds = PlaybackChapters.kinds(of: list, segments: intervals)
        let names = intervals.filter { $0.isIntro || $0.isEnding }.map { interval in
            (interval.isIntro ? "opening: " : "ending: ") + (list.first { $0.startSeconds == interval.startTime }?.name ?? "?")
        }
        // The badges say the same as the skip buttons.
        XCTAssertEqual(list.compactMap { chapter in
            kinds[chapter.id].map { ($0 == .opening ? "opening: " : "ending: ") + chapter.name }
        }, names)
        return names
    }

    func testIntroBeforeAnOpeningIsAScene() {
        // Layouts of anime releases.
        XCTAssertEqual(skipped([("Intro", 0), ("OP", 109), ("Part A", 198), ("Part B", 694), ("ED", 1174), ("Outro", 1263),
                                ("End Card", 1414)], total: 1420), ["opening: OP", "ending: ED"])
        XCTAssertEqual(skipped([("Intro", 0), ("Opening", 46), ("Part A", 136), ("Ending", 1352), ("Preview", 1442)],
                               total: 1472), ["opening: Opening", "ending: Ending"])
        XCTAssertEqual(skipped([("Avant", 0), ("OP", 209), ("Part A", 298), ("Part B", 720), ("ED", 1325), ("Part C", 1415)],
                               total: 1480), ["opening: OP", "ending: ED"])
        XCTAssertEqual(skipped([("Introdução", 0), ("Abertura", 131), ("Parte A", 221), ("Parte B", 697),
                                ("Encerramento", 1276), ("Epílogo", 1365)], total: 1420),
                       ["opening: Abertura", "ending: Encerramento"])
        // The first episode often has its opening at the end.
        XCTAssertEqual(skipped([("Intro", 0), ("Part A", 43), ("Part B", 695), ("OP", 1324), ("PV", 1414)], total: 1440),
                       ["opening: OP"])
        // The opening and a part in one long "OP" chapter: nothing to skip, least of all the scene.
        XCTAssertEqual(skipped([("Intro", 0), ("OP", 60), ("ED", 1290)], total: 1380), ["ending: ED"])
        XCTAssertEqual(skipped([("Opening", 0), ("Opening Credits", 100), ("Chapter 3", 160), ("Ending", 5400),
                                ("End Credits", 5500)], total: 5700), ["opening: Opening Credits", "ending: End Credits"])
    }

    func testIntroWithoutAnOpening() {
        // Where "Intro" is the only name for it, it is the opening, wherever it is.
        XCTAssertEqual(skipped([("Cold Open", 0), ("Intro", 120), ("Act 1", 165), ("Credits", 2500)], total: 2560),
                       ["opening: Intro", "ending: Credits"])
        XCTAssertEqual(skipped([("Episode", 0), ("Intro", 95), ("Episode", 185), ("Credits", 1330), ("Preview", 1420)],
                               total: 1440), ["opening: Intro", "ending: Credits"])
        XCTAssertEqual(skipped([("Intro", 0), ("Episode", 60), ("Credits", 1330)], total: 1420),
                       ["opening: Intro", "ending: Credits"])
        // An episode without an opening in a release that would call it "OP".
        XCTAssertEqual(skipped([("Intro", 0), ("Part A", 156), ("Part B", 781), ("ED", 1325), ("End Card", 1415)],
                               total: 1420), ["ending: ED"])
        // As long as a song, it is one.
        XCTAssertEqual(skipped([("Intro", 0), ("Part A", 90), ("Part B", 781), ("ED", 1325)], total: 1415),
                       ["opening: Intro", "ending: ED"])
    }

    func testIntroDBTellsTheSceneFromTheOpening() {
        let chapters: [(String, Double)] = [("Intro", 0), ("Chapter 2", 60), ("Chapter 3", 150), ("Credits", 1330)]
        func opening(_ start: Double, _ end: Double, _ provider: String = "introdb") -> [SkipInterval] {
            [SkipInterval(startTime: start, endTime: end, type: "intro", provider: provider)]
        }
        // The opening is the unnamed chapter after "Intro".
        XCTAssertEqual(skipped(chapters, total: 1420, introDB: opening(63, 152)), ["opening: Chapter 2", "ending: Credits"])
        // IntroDB means the "Intro" itself, a few seconds off.
        XCTAssertEqual(skipped(chapters, total: 1420, introDB: opening(8, 66)), ["opening: Intro", "ending: Credits"])
        // Times from other episodes of the season prove nothing about this one.
        XCTAssertEqual(skipped(chapters, total: 1420, introDB: opening(63, 152, "introdb-season")),
                       ["opening: Intro", "ending: Credits"])
        // Nor do they beat an "Intro" after a cold open, or a real "OP".
        XCTAssertEqual(skipped([("Cold Open", 0), ("Intro", 120), ("Act 1", 165)], total: 2560, introDB: opening(60, 105)),
                       ["opening: Intro"])
        XCTAssertEqual(skipped([("OP", 0), ("Part A", 90), ("Part B", 700)], total: 1420, introDB: opening(200, 290)),
                       ["opening: OP"])
    }

    func testCreditsAtTheStartAreNotTheEnding() {
        XCTAssertEqual(skipped([("Credit", 0), ("Prologue", 33), ("OP", 61), ("Episode", 151), ("ED", 1336), ("Next", 1427)],
                               total: 1450), ["opening: OP", "ending: ED"])
        XCTAssertEqual(skipped([("Credits", 0), ("Part 1", 60), ("Part 2", 700)], total: 1420), [])
    }

    // MARK: Recap and preview

    func testRecapAndPreviewByName() {
        for name in ["Recap", "recap 1", "Recap - Episode 4", "Episode Recap", "Previously on Lost", "Last Time on Dragon Ball", "Previously",
                     "The Story So Far: Water Tribe", "Lost - Recap", "前回のあらすじ", "Was bisher geschah …", "V minulých dílech", "Ранее", "Résumé"] {
            XCTAssertEqual(ChapterName.extra(name), .recap, name)
        }
        for name in ["Preview", "PV", "Next Episode", "Next Time", "Next Episode Preview", "Preview: The Next Day", "次回予告", "予告",
                     "次回予告 // Preview", "Vorschau", "Próximo episódio", "Zapowiedź", "Ukázka z příštího dílu"] {
            XCTAssertEqual(ChapterName.extra(name), .preview, name)
        }
        // Something else is in there too, or it is a part of the story or a title.
        for name in ["Recap & Opening", "ED/Preview", "Ending + Preview", "Part A - Recap", "Recap End", "Preview End", "Teaser", "Extra", "Avant",
                     "Next Door", "The Last Time We Met", "Previously Unknown", "Chapter 5", "Intro", "Part A", ""] {
            XCTAssertNil(ChapterName.extra(name), name)
        }
    }

    func testRecapAndPreviewAreSkipped() {
        func types(_ chapters: [(String, Double)], total: Double, isEpisode: Bool = true) -> [String] {
            let list = PlaybackChapters.chapters(
                from: chapters.enumerated().map { (id: $0.offset, name: $0.element.0, start: $0.element.1, duration: 0) }, totalDuration: total
            )
            return PlaybackChapters.skipIntervals(from: list, isEpisode: isEpisode).map { "\($0.type) \(Int($0.startTime))-\(Int($0.endTime))" }
        }
        let episode = [("Recap", 0.0), ("Opening", 60), ("Part A", 150), ("Part B", 700), ("Ending", 1290), ("Preview", 1380)]
        XCTAssertEqual(types(episode, total: 1410), ["recap 0-60", "intro 60-150", "outro 1290-1380", "preview 1380-1410"])
        // A film's or a concert's chapter of that name is a scene or a song.
        XCTAssertEqual(types(episode, total: 1410, isEpisode: false), ["intro 60-150", "outro 1290-1380"])
        // A whole recap episode, a "Next" at the beginning, a moment.
        XCTAssertEqual(types([("Recap", 0), ("Ending", 1290)], total: 1380), ["outro 1290-1380"])
        XCTAssertEqual(types([("Next", 0), ("Opening", 60), ("Part A", 150), ("Recap", 1200), ("Preview", 1400)], total: 1405), ["intro 60-150"])
    }

    func testTheFilesOwnRecapGoesFirst() {
        let list = [chapter(0, "Recap", 0, 60), chapter(1, "Part A", 60, 1400)]
        let introDB = [SkipInterval(startTime: 5, endTime: 70, type: "recap", provider: "introdb")]
        let merged = PlaybackChapters.merged(introDB: introDB, chapters: PlaybackChapters.skipIntervals(from: list), chapterList: list)
        XCTAssertEqual(merged.map(\.provider), ["chapters"])
        XCTAssertEqual(merged.first?.endTime, 60)
        XCTAssertEqual(PlaybackChapters.merged(introDB: introDB, chapters: [], chapterList: list), introDB)
    }

    func testAfterTheEndingComesThePreviewNotAScene() {
        let ending = SkipInterval(startTime: 1290, endTime: 1380, type: "outro", provider: "chapters")
        let preview = SkipInterval(startTime: 1380, endTime: 1410, type: "preview", provider: "chapters")
        XCTAssertEqual(ending.followingPostCreditsScene(intervals: [ending, preview], duration: 1410), preview)
        XCTAssertEqual(ending.label(), "Skip Ending")
        XCTAssertTrue(preview.reachesEnd(of: 1410))
        XCTAssertFalse(preview.isEnding)
        // A scene in between, or after the preview, is still one.
        XCTAssertEqual(ending.followingPostCreditsScene(intervals: [ending, preview], duration: 1500)?.isPreview, false)
        let late = SkipInterval(startTime: 1440, endTime: 1470, type: "preview", provider: "chapters")
        XCTAssertEqual(ending.followingPostCreditsScene(intervals: [ending, late], duration: 1470)?.isPreview, false)
    }

    func testSkipOnlyFromShortNamedChapters() {
        let anime = [
            chapter(0, "Prologue", 0, 75),
            chapter(1, "Opening", 75, 165),
            chapter(2, "Part A", 165, 700),
            chapter(3, "Ending", 1290, 1380),
            chapter(4, "Preview", 1380, 1420),
        ]
        let intervals = PlaybackChapters.skipIntervals(from: anime)
        XCTAssertEqual(intervals.map(\.type), ["intro", "outro", "preview"])
        XCTAssertTrue(intervals[0].isIntro)
        XCTAssertEqual(intervals[0].startTime, 75)
        XCTAssertEqual(intervals[0].endTime, 165)
        XCTAssertTrue(intervals[1].isEnding)
        XCTAssertEqual(intervals[1].startTime, 1290)
        XCTAssertEqual(intervals[1].provider, "chapters")

        // Too long to be an opening, or too short to be one: no button.
        XCTAssertTrue(PlaybackChapters.skipIntervals(from: [chapter(0, "Intro", 0, 600)]).isEmpty)
        XCTAssertTrue(PlaybackChapters.skipIntervals(from: [chapter(0, "OP", 0, 5)]).isEmpty)
    }

    func testOpeningAndEndingOnTheTimeline() {
        let segments = PlaybackChapters.timelineSegments([
            SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: "introdb"),
            SkipInterval(startTime: 0, endTime: 30, type: "recap", provider: "introdb"),
            SkipInterval(startTime: 1290, endTime: 1500, type: "outro", provider: "chapters"),
        ], duration: 1400)
        XCTAssertEqual(segments.map(\.kind), [.opening, .ending])
        XCTAssertEqual(segments[0].start, 60.0 / 1400, accuracy: 0.0001)
        XCTAssertEqual(segments[0].end, 150.0 / 1400, accuracy: 0.0001)
        // Past the end of the video: cut at the end.
        XCTAssertEqual(segments[1].end, 1)
        XCTAssertTrue(PlaybackChapters.timelineSegments(
            [SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: "introdb")], duration: 0
        ).isEmpty)
    }

    func testAFilmsCreditsOnTheTimeline() {
        let credits = [
            SkipInterval(startTime: 6000, endTime: 6100, type: "movie-credits", provider: "picture"),
            SkipInterval(startTime: 6160, endTime: 6500, type: "movie-credits", provider: "picture"),
        ]
        let segments = PlaybackChapters.timelineSegments(credits, duration: 6500)
        XCTAssertEqual(segments.map(\.kind), [.ending, .ending])
        XCTAssertEqual(segments[1].end, 1)
        XCTAssertEqual(PlaybackChapters.snapEdges(chapters: [], segments: credits, duration: 6500), [6000, 6100, 6160])
    }

    func testChapterBadgeFromNameOrFromTheMatchingSegment() {
        let introDB = [SkipInterval(startTime: 61, endTime: 151, type: "intro", provider: "introdb")]
        XCTAssertEqual(PlaybackChapters.kinds(of: [chapter(0, "Opening", 300, 390)], segments: []), [0: .opening])
        let unnamed = [chapter(1, "Chapter 2", 60, 150), chapter(2, "Chapter 3", 150, 600)]
        XCTAssertEqual(PlaybackChapters.kinds(of: unnamed, segments: introDB), [1: .opening])
    }

    func testThumbnailIsAFewSecondsIntoTheChapter() {
        XCTAssertEqual(PlaybackChapters.thumbnailTime(for: chapter(0, "A", 100, 400)), 105)
        XCTAssertEqual(PlaybackChapters.thumbnailTime(for: chapter(1, "B", 100, 108)), 102)
        XCTAssertEqual(PlaybackChapters.thumbnailTime(for: chapter(2, "C", 100, 100)), 100)
    }

    func testALengthThatMovesSlightlyKeepsTheSameChapterList() {
        let items: [(id: Int, name: String, start: Double, duration: Double)] = [
            (id: 0, name: "Opening", start: 0, duration: 0),
            (id: 1, name: "Part A", start: 90, duration: 0),
        ]
        let first = PlaybackChapters.chapters(from: items, totalDuration: 1420.0)
        let moved = PlaybackChapters.chapters(from: items, totalDuration: 1420.4)
        XCTAssertNotEqual(first, moved)
        XCTAssertTrue(PlaybackChapters.isSameList(first, moved))
        let renamed = PlaybackChapters.chapters(
            from: [(id: 0, name: "OP", start: 0, duration: 0), (id: 1, name: "Part A", start: 90, duration: 0)],
            totalDuration: 1420.0)
        XCTAssertFalse(PlaybackChapters.isSameList(first, renamed))
        XCTAssertFalse(PlaybackChapters.isSameList(first, Array(first.prefix(1))))
    }

    func testTheFocusedChapterLoadsNextThenTheClosest() {
        XCTAssertEqual(PlaybackChapters.nextThumbnailIndex(missing: [0, 3, 7, 12], anchor: 7), 7)
        XCTAssertEqual(PlaybackChapters.nextThumbnailIndex(missing: [0, 5, 9, 12], anchor: 7), 9, "a tie goes to the later chapter")
        XCTAssertEqual(PlaybackChapters.nextThumbnailIndex(missing: [0, 2, 30], anchor: 20), 30)
        XCTAssertNil(PlaybackChapters.nextThumbnailIndex(missing: [], anchor: 4))
    }

    func testThumbnailsLoadFromThePlayingChapterOutward() {
        XCTAssertEqual(PlaybackChapters.thumbnailOrder(count: 6, from: 2), [2, 3, 1, 4, 0, 5])
        XCTAssertEqual(PlaybackChapters.thumbnailOrder(count: 4, from: 0), [0, 1, 2, 3])
        XCTAssertEqual(PlaybackChapters.thumbnailOrder(count: 3, from: 9), [2, 1, 0])
        XCTAssertEqual(PlaybackChapters.thumbnailOrder(count: 0, from: 0), [])
    }

    func testNamedChaptersTakeThePlaceOfIntroDB() {
        let introDB = [
            SkipInterval(startTime: 80, endTime: 168, type: "intro", provider: "introdb"),
            SkipInterval(startTime: 1300, endTime: 1385, type: "outro", provider: "introdb"),
        ]
        let fromChapters = [SkipInterval(startTime: 75, endTime: 165, type: "intro", provider: "chapters")]
        let merged = PlaybackChapters.merged(introDB: introDB, chapters: fromChapters)
        // The file's "Opening" replaces IntroDB's; IntroDB keeps the ending the names don't have.
        XCTAssertEqual(merged.map(\.provider), ["chapters", "introdb"])
        XCTAssertEqual(merged.map(\.startTime), [75, 1300])
        XCTAssertEqual(PlaybackChapters.merged(introDB: [], chapters: fromChapters), fromChapters)
        XCTAssertEqual(PlaybackChapters.merged(introDB: introDB, chapters: []), introDB)
    }

    func testIntroDBLinesUpWithTheFileChapters() {
        let chapters = [
            chapter(0, "Chapter 1", 0, 92),
            chapter(1, "Chapter 2", 92, 182),     // the opening, unnamed
            chapter(2, "Chapter 3", 182, 1290),
            chapter(3, "Chapter 4", 1290, 1380),  // the ending, unnamed
            chapter(4, "Chapter 5", 1380, 1420),
        ]
        // IntroDB from another release: the opening 20 s late, the ending a few seconds off.
        let introDB = [
            SkipInterval(startTime: 112, endTime: 182, type: "intro", provider: "introdb"),
            SkipInterval(startTime: 1286, endTime: 1377, type: "outro", provider: "introdb"),
        ]
        let merged = PlaybackChapters.merged(introDB: introDB, chapters: [], chapterList: chapters)
        XCTAssertEqual(merged.map(\.startTime), [92, 1290])
        XCTAssertEqual(merged.map(\.endTime), [182, 1380])
        XCTAssertEqual(merged.map(\.provider), ["introdb", "introdb"])
        XCTAssertEqual(merged.map(\.type), ["intro", "outro"])
    }

    func testIntroDBKeepsItsTimesWithoutAMatchingChapter() {
        // The opening sits inside a long part: no chapter to line it up with.
        let long = [chapter(0, "Part A", 0, 600), chapter(1, "Part B", 600, 1400)]
        let opening = SkipInterval(startTime: 90, endTime: 180, type: "intro", provider: "introdb")
        XCTAssertEqual(PlaybackChapters.aligned(opening, to: long), opening)
        // A chapter of the right length that covers too little of it.
        let shifted = [chapter(0, "Chapter 1", 0, 150), chapter(1, "Chapter 2", 150, 240), chapter(2, "Chapter 3", 240, 1400)]
        XCTAssertEqual(PlaybackChapters.aligned(opening, to: shifted), opening)
        // Recaps and other kinds are left alone.
        let recap = SkipInterval(startTime: 0, endTime: 90, type: "recap", provider: "introdb")
        XCTAssertEqual(PlaybackChapters.aligned(recap, to: [chapter(0, "Chapter 1", 0, 92), chapter(1, "Chapter 2", 92, 900)]), recap)
    }

    func testTheTimelineIsCutWhereChaptersStart() {
        let pieces = PlaybackChapters.timelinePieces(markers: [0.5, 0.25, 0.75], segments: [(start: 0.1, end: 0.2)])
        XCTAssertEqual(pieces.map(\.start), [0, 0.25, 0.5, 0.75])
        XCTAssertEqual(pieces.map(\.end), [0.25, 0.5, 0.75, 1])
    }

    func testWithoutChaptersTheOpeningAndEndingCutTheTimeline() {
        let pieces = PlaybackChapters.timelinePieces(
            markers: [],
            segments: [(start: 0.05, end: 0.12), (start: 0.9, end: 1)]
        )
        // The ending runs to the very end: no piece after it.
        XCTAssertEqual(pieces.map(\.start), [0, 0.05, 0.12, 0.9])
        XCTAssertEqual(pieces.map(\.end), [0.05, 0.12, 0.9, 1])
    }

    func testNothingToCutAtLeavesOneBar() {
        XCTAssertEqual(PlaybackChapters.timelinePieces(markers: [], segments: []), [])
        XCTAssertEqual(PlaybackChapters.timelinePieces(markers: [], segments: [(start: 0, end: 1)]), [])
        // Cuts on top of each other make one cut.
        XCTAssertEqual(PlaybackChapters.timelinePieces(markers: [0.4, 0.4005], segments: []).count, 2)
    }

    func testThePieceUnderThePlayhead() {
        let pieces = PlaybackChapters.timelinePieces(markers: [0.25, 0.5], segments: [])
        XCTAssertEqual(PlaybackChapters.pieceIndex(at: 0, in: pieces), 0)
        XCTAssertEqual(PlaybackChapters.pieceIndex(at: 0.3, in: pieces), 1)
        XCTAssertEqual(PlaybackChapters.pieceIndex(at: 0.5, in: pieces), 2, "a chapter's start belongs to it")
        XCTAssertEqual(PlaybackChapters.pieceIndex(at: 1, in: pieces), 2)
        XCTAssertNil(PlaybackChapters.pieceIndex(at: 0.3, in: []))
    }

    func testOpeningAndEndingColorsFromTheSettings() throws {
        let suite = "PlaybackChaptersTests.colors"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        XCTAssertEqual(PlaybackChapters.colorHex(for: .opening, in: settings), PlaybackChapters.defaultOpeningColor)
        XCTAssertEqual(PlaybackChapters.colorHex(for: .ending, in: settings), PlaybackChapters.defaultEndingColor)
        settings.set("#f78fb3", forKey: SettingsKey.timelineOpeningColor)
        settings.set("blue", forKey: SettingsKey.timelineEndingColor)
        XCTAssertEqual(PlaybackChapters.colorHex(for: .opening, in: settings), "#F78FB3")
        XCTAssertEqual(PlaybackChapters.colorHex(for: .ending, in: settings), PlaybackChapters.defaultEndingColor)
        // Red is the mark of where playback is: no longer offered, so back to the default.
        settings.set("#EB5757", forKey: SettingsKey.timelineEndingColor)
        XCTAssertEqual(PlaybackChapters.colorHex(for: .ending, in: settings), PlaybackChapters.defaultEndingColor)
        XCTAssertFalse(PlaybackChapters.colorChoices.contains("#EB5757"))
        XCTAssertTrue(PlaybackChapters.colorChoices.contains(PlaybackChapters.defaultOpeningColor))
        XCTAssertTrue(PlaybackChapters.colorChoices.contains(PlaybackChapters.defaultEndingColor))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.timelineOpeningColor))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.timelineEndingColor))
    }

    func testBadgeTextReadsOnEveryColor() {
        // Black on the light colors, white on the dark ones.
        let dark = PlaybackChapters.colorChoices.filter { PlaybackChapters.prefersDarkText(on: $0) }
        XCTAssertEqual(dark, ["#F2C94C", "#56CCF2", "#F78FB3", "#6FCF97", "#F2994A"])
    }

    func testSwipeSnapsToChapterAndOpeningEdges() {
        let chapters = [chapter(0, "Prologue", 0, 86), chapter(1, "Opening", 86, 181), chapter(2, "Part A", 181, 1300)]
        let segments = [
            SkipInterval(startTime: 86, endTime: 181, type: "intro", provider: "chapters"),
            SkipInterval(startTime: 1300, endTime: 1440, type: "outro", provider: "introdb"),
            SkipInterval(startTime: 0, endTime: 60, type: "recap", provider: "introdb")
        ]
        // The very start and the end of the video are no edges; the recap is no edge.
        let edges = PlaybackChapters.snapEdges(chapters: chapters, segments: segments, duration: 1440)
        XCTAssertEqual(edges, [86, 181, 1300])
        XCTAssertEqual(PlaybackChapters.snapRadius(duration: 1440), 10)
        XCTAssertEqual(PlaybackChapters.snapRadius(duration: 120), 3)
        XCTAssertEqual(PlaybackChapters.snapRadius(duration: 600), 6)
        XCTAssertEqual(PlaybackChapters.snapPush(duration: 1440), 30)
        XCTAssertEqual(PlaybackChapters.snapEdges(chapters: [], segments: [], duration: 0), [])
    }

    func testASwipeStaysOnAnEdgeUntilItCarriesOnPastIt() {
        var seek = PlaybackChapters.SnappingSeek(from: 150, edges: [181, 1300], radius: 10, push: 30)
        XCTAssertEqual(seek.move(by: 20, upTo: 1439), 170, "out of reach")
        XCTAssertEqual(seek.move(by: 5, upTo: 1439), 181, "6 s before it: on the edge")
        XCTAssertEqual(seek.move(by: 20, upTo: 1439), 181, "14 s past it: still there")
        XCTAssertEqual(seek.move(by: 16, upTo: 1439), 181, "30 s past it: still there")
        XCTAssertEqual(seek.move(by: 6, upTo: 1439), 187, "moves on from the edge, no jump")
        XCTAssertEqual(seek.move(by: -2, upTo: 1439), 185, "the edge just left doesn't catch it again")
        XCTAssertEqual(seek.move(by: 1110, upTo: 1439), 1300, "a long swipe stops on the next edge")
        XCTAssertEqual(seek.move(by: -50, upTo: 1439), 1275, "and leaves it backwards too")
    }

    func testASwipeFromAnEdgeIsNotHeldByIt() {
        var seek = PlaybackChapters.SnappingSeek(from: 181, edges: [181], radius: 10, push: 30)
        XCTAssertEqual(seek.move(by: 5, upTo: 1439), 186)
        // Fine-tuning moved the target: the swipe starts over there.
        seek.reset(to: 150)
        XCTAssertEqual(seek.move(by: 25, upTo: 1439), 181)
        // Never past the end.
        var end = PlaybackChapters.SnappingSeek(from: 1430, edges: [100], radius: 10, push: 30)
        XCTAssertEqual(end.move(by: 50, upTo: 1439), 1439)
    }

    func testTimelineSegmentsDefaultOffAndSeekingSnapStaysOn() throws {
        let suite = "PlaybackChaptersTests.switches"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        XCTAssertFalse(PlaybackChapters.showsSegmentsOnTimeline(in: settings))
        XCTAssertTrue(PlaybackChapters.snapsWhileSeeking(in: settings))
        settings.set(true, forKey: SettingsKey.timelineSegmentsEnabled)
        settings.set(false, forKey: SettingsKey.timelineSnapEnabled)
        XCTAssertTrue(PlaybackChapters.showsSegmentsOnTimeline(in: settings))
        XCTAssertTrue(PlaybackChapters.snapsWhileSeeking(in: settings))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.timelineSegmentsEnabled))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.timelineSnapEnabled))
    }

    func testChaptersAreAnInSightSectionOfTheirOwn() throws {
        let suite = "PlaybackChaptersTests.sections"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        // First by default; after the others in an order saved before Chapters was a section.
        XCTAssertEqual(TVSceneTabOrder.currentOrder(in: settings).first, .chapters)
        settings.set(try JSONEncoder().encode(["info", "scene"]), forKey: SettingsKey.sceneTabOrder)
        XCTAssertEqual(TVSceneTabOrder.currentOrder(in: settings), [.info, .scene, .chapters, .autoSync, .upNext, .watchParty])
        // Switched off and on, and moved, like the other sections.
        TVSceneTabOrder.setTabEnabled(.chapters, isEnabled: false, in: settings)
        XCTAssertTrue(TVSceneTabOrder.disabledTabs(in: settings).contains(.chapters))
        TVSceneTabOrder.saveOrder([.chapters, .info], in: settings)
        XCTAssertEqual(TVSceneTabOrder.currentOrder(in: settings).first, .chapters)
        TVSceneTabOrder.setTabEnabled(.chapters, isEnabled: true, in: settings)
        XCTAssertFalse(TVSceneTabOrder.disabledTabs(in: settings).contains(.chapters))
    }

    @MainActor
    func testTheChaptersTabOnlyForAFileWithChapters() {
        let sceneVM = SceneViewModel(coordinator: SceneCoordinator(frameProvider: UnsupportedSceneFrameProvider()))
        sceneVM.setMetadata(title: "Show", year: nil, overview: nil, runtime: nil, nextEpisode: nil)
        XCTAssertFalse(sceneVM.availableTabs.contains(.chapters))
        sceneVM.setMetadata(title: "Show", year: nil, overview: nil, runtime: nil, nextEpisode: nil, hasChapters: true)
        XCTAssertTrue(sceneVM.availableTabs.contains(.chapters))
    }

    func testThePlayingChapterStandsAboutTwiceAsTallAsTheOthers() {
        // At rest the track is 7 tall, seeking 12; the playing piece is 4 more.
        XCTAssertEqual(PlayerProgressTrack.otherPieceHeight(for: 7), 5)
        XCTAssertEqual(PlayerProgressTrack.otherPieceHeight(for: 12), 8)
        XCTAssertEqual(12 + PlayerProgressTrack.currentPieceLift, 2 * PlayerProgressTrack.otherPieceHeight(for: 12))
        XCTAssertEqual(PlayerProgressTrack.otherPieceHeight(for: 2), 3)
    }
}
