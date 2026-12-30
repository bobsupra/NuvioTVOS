import XCTest
@testable import NuvioTV

final class VoiceCommandTests: XCTestCase {
    private let today = CalendarDay(year: 2026, month: 12, day: 22)

    private func command(_ said: String, inPlayer: Bool = false, onTitle: Bool = false, onCalendar: Bool = false) -> VoiceCommand {
        VoiceCommand(heard: said, inPlayer: inPlayer, onPage: onTitle, onTitle: onTitle, onCalendar: onCalendar, today: today)
    }

    // MARK: Words

    func testATitleAloneShowsItAndSearchForStaysOnTheResults() {
        guard case .name(let naruto) = command("Naruto") else { return XCTFail("a name") }
        XCTAssertEqual(naruto.title, "Naruto")
        guard case .name(let movie) = command("Shrek movie") else { return XCTFail("a name") }
        XCTAssertEqual(movie.title, "Shrek")
        XCTAssertEqual(movie.kind, .movie)
        guard case .search(let searched) = command("search for Naruto", inPlayer: true) else { return XCTFail("a search, during a video too") }
        XCTAssertEqual(searched.title, "Naruto")
        guard case .name(let many) = command("Shrek movies") else { return XCTFail("a name") }
        XCTAssertTrue(many.isMany)
    }

    func testPlayKnowsWhichFilmAndEpisode() {
        func played(_ said: String) -> VoiceTitleRequest? {
            if case .play(let title) = command(said) { return title } else { return nil }
        }
        XCTAssertEqual(played("play Shrek")?.title, "Shrek")
        XCTAssertEqual(played("play the second Shrek")?.part, .number(2))
        XCTAssertEqual(played("play the latest Mission Impossible")?.part, .latest)
        XCTAssertEqual(played("play Batman 1989")?.year, 1989)
        XCTAssertEqual(played("play Fargo season 2 episode 3")?.episode, .number(season: 2, episode: 3))
        XCTAssertEqual(played("play the latest episode of The Simpsons")?.episode, .latest(season: nil))
        XCTAssertEqual(played("play Shrek from the beginning")?.isFromBeginning, true)
    }

    func testACommandWordInATitleStaysAChoice() {
        guard case .name(let samurai) = command("The Last Samurai") else { return XCTFail("a name") }
        XCTAssertTrue(([samurai.title] + samurai.alternatives).contains { VoiceTitle.key($0) == VoiceTitle.key("The Last Samurai") })
    }

    func testCommandsDuringAVideo() {
        XCTAssertEqual(command("season 2 episode 5", inPlayer: true), .playEpisode(.number(season: 2, episode: 5)))
        guard case .player = command("skip intro", inPlayer: true) else { return XCTFail("the player's") }
        XCTAssertEqual(command("play it", onTitle: true), .playThis)
    }

    func testToTheOpeningAndTheEnding() {
        for said in ["go to the opening", "Play the intro", "don't skip the intro", "go back to the opening song", "watch the op"] {
            XCTAssertEqual(command(said, inPlayer: true), .player(.watch(.opening)), said)
        }
        for said in ["skip to the ending", "jump to the credits", "play the ending song"] {
            XCTAssertEqual(command(said, inPlayer: true), .player(.watch(.ending)), said)
        }
        XCTAssertEqual(command("skip the ending", inPlayer: true), .player(.skipIntro))
        XCTAssertEqual(command("skip the preview", inPlayer: true), .player(.skipIntro))
        // Without a video they are words of a title.
        if case .player = command("play the opening") { XCTFail("nothing plays") }
    }

    func testTheSceneAfterTheCreditsAndTimesThatDoNotFit() {
        for said in ["skip to the post-credits scene", "post credits scene", "go to the scene after the credits", "is there a post-credits scene"] {
            XCTAssertEqual(command(said, inPlayer: true), .player(.scene), said)
        }
        for said in ["the opening doesn't fit", "the intro is wrong", "wrong opening"] {
            XCTAssertEqual(command(said, inPlayer: true), .player(.refuse(.opening)), said)
        }
        for said in ["the credits don't fit", "credits are wrong", "the ending is in the wrong place"] {
            XCTAssertEqual(command(said, inPlayer: true), .player(.refuse(.ending)), said)
        }
        // Movies of these names are still found.
        if case .player = command("the wrong man", inPlayer: true) { XCTFail("a title") }
        if case .player = command("play the scene", inPlayer: true) { XCTFail("no such command") }
    }

    func testTimesSetByHand() {
        for said in ["mark the opening", "mark the intro by hand", "set the opening manually", "adjust the opening by hand"] {
            XCTAssertEqual(command(said, inPlayer: true), .player(.mark(.opening)), said)
        }
        for said in ["mark the credits", "mark ending", "set the end credits by hand"] {
            XCTAssertEqual(command(said, inPlayer: true), .player(.mark(.ending)), said)
        }
        for said in ["mark the scene", "mark a scene in the credits", "mark the post-credits scene"] {
            XCTAssertEqual(command(said, inPlayer: true), .player(.mark(.scene)), said)
        }
        for said in ["mark the recap", "mark recap by hand", "set the recap manually"] {
            XCTAssertEqual(command(said, inPlayer: true), .player(.mark(.recap)), said)
        }
        XCTAssertEqual(command("mark by hand", inPlayer: true), .player(.mark(nil)))
        XCTAssertEqual(command("mark it manually", inPlayer: true), .player(.mark(nil)))
        XCTAssertEqual(command("remove my times", inPlayer: true), .player(.removeMarks))
        // Titles, and what isn't said about a time.
        for said in ["mark of zorro", "the mark", "mark my words", "set the opening", "set it up"] {
            if case .player(.mark) = command(said, inPlayer: true) { XCTFail(said) }
        }
        if case .player = command("mark the opening") { XCTFail("nothing plays") }
    }

    /// `Double` reads "infinity", "nan" and "1e30" as numbers, which no season, episode or part is.
    func testInfinityIsAWordOfTheTitle() {
        func title(_ said: String) -> String? {
            switch command(said) {
            case .play(let title), .name(let title): return title.title
            default: return nil
            }
        }
        XCTAssertEqual(title("Watch the series Infinity Train"), "Infinity Train")
        for (said, kept) in [("the series Infinity Train", "Infinity Train"), ("Demon Slayer episode Infinity Castle", "Infinity Castle"),
                             ("play season infinity of Naruto", "infinity"), ("play part 1e30 of shrek", "1e30"), ("play part nan of shrek", "nan")] {
            XCTAssertEqual(title(said)?.contains(kept), true, said)
        }
        XCTAssertEqual(title("play Fargo season twenty five episode 3"), "Fargo")
    }

    func testInfinityIsNoPlaceInAVideo() {
        if case .player = command("go to infinity", inPlayer: true) { XCTFail("a seek to infinity") }
        XCTAssertEqual(command("go to ninety seconds", inPlayer: true), .player(.seek(seconds: 90)))
        guard case .name = command("season infinity", inPlayer: true) else { return XCTFail("a name") }
    }

    /// The player turns the seconds into an `Int`: a time below zero or that no `Int` holds, from a link, is no time.
    func testATimeNoIntHoldsIsNoTime() {
        for said in ["1:nan", "nan:30", "1:inf", "1:infinity", "1:1e30", "9000000000000000000:00", "0:-9223372036854774784", "0:-5",
                     "9000000000000000000 hours", "hour 9000000000000000000"] {
            XCTAssertNil(VoiceNumber.seconds(said.split(separator: " ").map(String.init)), said)
            for start in ["go to", "skip back"] {
                if case .player = command("\(start) \(said)", inPlayer: true) { XCTFail("\(start) \(said)") }
            }
        }
        for (said, seconds) in [("0:00", 0.0), ("1:30", 90), ("1:05:00", 3900), ("2 hours", 7200), ("minute twenty", 1200)] {
            XCTAssertEqual(command("go to \(said)", inPlayer: true), .player(.seek(seconds: seconds)), said)
        }
    }

    /// Some files don't tell their length: the player then has no end to hold a time to, and seeks in milliseconds.
    @MainActor
    func testATimeWhoseMillisecondsNoInt64HoldsDoesNotMoveAVideoOfUnknownLength() {
        let player = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(aetherControllerFactory: { nil }))
        defer { player.shutdown() }
        player.time = PlayerTime(current: 62, duration: 0)
        guard case .player(let far) = command("go to 9300000000000000", inPlayer: true) else { return XCTFail("a time") }

        for action in [far, .skip(seconds: 9_300_000_000_000_000, forward: true)] {
            player.performVoice(action)
            XCTAssertEqual(player.time.current, 62)
            XCTAssertEqual(player.playerToast?.message, "The video is not that long")
        }
        player.seek(to: 9_300_000_000_000_000)
        XCTAssertEqual(player.time.current, 62)

        player.performVoice(.seek(seconds: 90))
        XCTAssertEqual(player.time.current, 90)

        player.time = PlayerTime(current: 62, duration: 600)
        player.performVoice(.seek(seconds: 700))
        XCTAssertEqual(player.time.current, 62)
        XCTAssertEqual(player.playerToast?.message, "The video is not that long")
    }

    func testDownloads() {
        // During a video too, which goes on.
        for inPlayer in [false, true] {
            XCTAssertEqual(command("Pause the download, please", inPlayer: inPlayer), .downloads(.pause))
            XCTAssertEqual(command("resume downloads", inPlayer: inPlayer), .downloads(.resume))
            XCTAssertEqual(command("cancel all downloads", inPlayer: inPlayer), .downloads(.stop))
        }
        guard case .player(.pause) = command("pause", inPlayer: true) else { return XCTFail("the video") }
        XCTAssertEqual(command("open my downloads"), .open(.downloads))
        XCTAssertEqual(command("delete downloads"), .open(.downloads), "nothing is deleted by a word")
        XCTAssertEqual(command("download this movie", onTitle: true), .download(nil))
        guard case .download(let film?) = command("download the movie Shrek") else { return XCTFail("a title") }
        XCTAssertEqual(film.title, "Shrek")
        XCTAssertEqual(film.kind, .movie)
    }

    func testWhatCanISay() {
        XCTAssertEqual(command("What can I say?"), .commands(""))
        XCTAssertEqual(command("what can I say about movies"), .commands("movies"))
    }

    // MARK: Films

    private func film(_ name: String, _ released: String, popularity: Double = 1, genres: [String] = ["Comedy"]) -> VoiceTitle.Film {
        VoiceTitle.Film(names: [name], popularity: popularity, released: released, minutes: 95, genres: genres)
    }

    func testTheFirstTheSecondAndTheLatestFilm() {
        let films = [
            film("Shrek the Third", "2007-05-18"), film("Shrek", "2001-05-18"), film("Shrek 5", "2027-06-30"), film("Shrek 2", "2004-05-19"),
            film("Shrek Forever After", "2010-05-21"), film("The Making of Shrek", "2001-06-01", genres: ["Documentary"]),
        ]
        func name(_ part: VoiceTitleRequest.Part) -> String? {
            VoiceTitle.film(part, of: "shrek", in: films, today: "2026-12-22").map { films[$0].names[0] }
        }
        XCTAssertEqual(name(.number(1)), "Shrek")
        XCTAssertEqual(name(.number(2)), "Shrek 2")
        XCTAssertEqual(name(.number(3)), "Shrek the Third")
        XCTAssertEqual(name(.latest), "Shrek Forever After", "Shrek 5 isn't out yet")
        XCTAssertNil(name(.number(9)))
    }

    func testAnEpisodeThatIsOut() {
        let all: [(season: Int, episode: Int, released: String?)] = [
            (0, 1, "2020-01-01"), (1, 1, "2024-01-01"), (1, 2, "2024-01-08"), (2, 1, "2026-12-20"), (2, 2, "2026-12-27"),
        ]
        func episode(_ wanted: VoiceTitleRequest.Episode, watching: Int? = nil) -> Int? {
            VoiceTitle.episode(wanted, in: all, watching: watching, today: "2026-12-22")
        }
        XCTAssertEqual(episode(.number(season: 1, episode: 2)), 2)
        XCTAssertEqual(episode(.number(season: nil, episode: 2), watching: 1), 2)
        XCTAssertEqual(episode(.latest(season: nil)), 3)
        XCTAssertNil(episode(.number(season: 9, episode: 1)))
    }

    // MARK: The guide's list

    private func guide() throws -> SettingsGuide {
        let folder = try XCTUnwrap(Bundle(for: SettingsSearchNavigator.self).url(forResource: SettingsGuideFiles.folderName, withExtension: nil))
        return try XCTUnwrap(SettingsGuideFiles.read(folder)?.guides.first { $0.id == VoiceCommandList.guideID })
    }

    /// What the guide tells people to say is a command, not a search for a title of that name.
    func testEveryPhraseInTheGuideIsUnderstood() throws {
        let list = VoiceCommandList(try guide())
        XCTAssertGreaterThan(list.chapters.flatMap(\.commands).count, 50)
        XCTAssertTrue(list.chapters.contains { $0.title == VoiceCommandList.videoChapter })
        XCTAssertTrue(list.chapters.contains { $0.title == VoiceCommandList.pageChapter })
        for chapter in list.chapters where !["Find a Movie or a Series", "Which Movie of Several", "Seasons and Episodes"].contains(chapter.title) {
            for phrase in chapter.commands.flatMap(\.phrases) {
                let understood = command(phrase, inPlayer: chapter.title == VoiceCommandList.videoChapter, onTitle: chapter.title == VoiceCommandList.pageChapter,
                                         onCalendar: chapter.title == "Calendar")
                if case .name = understood { XCTFail("“\(phrase)” (\(chapter.title)) is only searched for") }
            }
        }
    }

    func testAWordFindsItsCommands() throws {
        let list = VoiceCommandList(try guide())
        let movies = list.chapters(matching: "movies").flatMap(\.commands)
        XCTAssertGreaterThan(movies.count, 5)
        XCTAssertLessThan(movies.count, list.chapters.flatMap(\.commands).count)
        // A chapter's own name shows all of it.
        let calendar = try XCTUnwrap(list.chapters.first { $0.title == "Calendar" })
        XCTAssertEqual(list.chapters(matching: "calendar").first { $0.title == "Calendar" }?.commands.count, calendar.commands.count)
        XCTAssertEqual(list.chapters(matching: "", in: "Play").map(\.title), ["Play"])
        XCTAssertTrue(list.chapters(matching: "xyzzy").isEmpty)
    }

    // MARK: Settings

    /// A profile whose voice settings were all changed.
    private func changedProfile() -> (id: String, settings: UserDefaults) {
        let id = "voice-settings-\(UUID().uuidString)"
        let settings = ProfileSettings.store(for: id)
        addTeardownBlock { settings.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(id)") }
        settings.set(VoiceSettings.searchOnly, forKey: VoiceSettings.modeKey)
        settings.set(VoiceSettings.chooseInSearch, forKey: VoiceSettings.sameNameKey)
        VoiceShortcut.save([VoiceShortcut(phrase: "movie night", action: .resume)], in: settings)
        settings.set("Modern", forKey: SettingsKey.homeLayout)
        return (id, settings)
    }

    func testResetSettingsResetsTheVoiceSettingsToo() {
        let settings = changedProfile().settings
        settings.set("https://example.com/manifest.json", forKey: SettingsKey.streamAddonManifestURL)

        SettingsKey.reset(in: settings)

        XCTAssertNil(settings.string(forKey: VoiceSettings.modeKey))
        XCTAssertNil(settings.string(forKey: VoiceSettings.sameNameKey))
        XCTAssertTrue(VoiceShortcut.all(in: settings).isEmpty)
        XCTAssertNil(settings.string(forKey: SettingsKey.homeLayout))
        XCTAssertNotNil(settings.string(forKey: SettingsKey.streamAddonManifestURL), "installed add-ons stay")
    }

    @MainActor
    func testVoiceSettingsStayOnThisAppleTV() {
        let (id, settings) = changedProfile()
        let synced = [
            NuvioAPIClient().exportSettings(localProfileId: id),
            ProfileSettingsSnapshot.capture(for: id),
            ICloudSettingsSyncManager.shared.extractSettingsPayload(from: settings),
        ]
        for payload in synced {
            XCTAssertNotNil(payload[SettingsKey.homeLayout])
            for key in [VoiceSettings.modeKey, VoiceSettings.sameNameKey, VoiceShortcut.key] { XCTAssertNil(payload[key], key) }
        }
    }
}
