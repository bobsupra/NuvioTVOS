import XCTest
@testable import NuvioTV

final class OpeningDatabaseTests: XCTestCase {
    private var folder: URL!
    private let site = URL(string: "https://openings.test")!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A website that counts what it was asked for. Nil is a file it doesn't have.
    private actor Site {
        var files: [String: Data]
        var isDown = false
        private(set) var asked: [String] = []

        init(_ files: [String: Data] = [:]) { self.files = files }

        func answer(_ url: URL) throws -> Data? {
            asked.append(url.path)
            if isDown { throw URLError(.cannotConnectToHost) }
            return files[url.path]
        }

        func goDown() { isDown = true }
        func put(_ path: String, _ data: Data) { files[path] = data }
    }

    private func database(_ web: Site) -> OpeningDatabase {
        OpeningDatabase(site: site, folder: folder.appendingPathComponent("database"), fetch: { try await web.answer($0) })
    }

    // MARK: Numbers of other sites

    /// The viewer took back an opening set by hand, and this file's own times were learned from it.
    func testTimesTakenBackAreForgottenForThatEpisodeOnly() {
        let mark = HeardOpening(start: 126, end: 216)
        var kept = SharedOpenings(files: [1, 2].map { SharedOpenings.File(season: 1, episode: $0, size: 5, duration: 1420) }, openings: [])
        for index in kept.files.indices { kept.files[index].opening = HeardOpening(start: 126.01, end: 216.01) }
        kept.forgetOpening(like: HeardOpening(start: 30, end: 120), season: 1, episode: 1)
        XCTAssertNotNil(kept.files[0].opening)
        kept.forgetOpening(like: mark, season: 1, episode: 1)
        XCTAssertNil(kept.files[0].opening)
        XCTAssertNotNil(kept.files[1].opening)
    }

    func testAnotherSitesNumberIsToldByTheDatabase() async throws {
        let list = Data(#"{"anilist":{"154587":52991},"kitsu":{"46474":52991},"anidb":{"17617":52991}}"#.utf8)
        let web = Site(["/data/ids.json": list]), database = database(web)
        for id in ["anilist:154587:3", "KITSU:46474:3", "anidb:17617:3"] {
            let target = await database.malEpisode(of: id)
            XCTAssertEqual(target, MALEpisodeRatings.Target(malID: 52991, episode: 3), id)
        }
        for id in ["anilist:1:3", "anilist:154587", "kitsu:154587:3", "anilist:154587:0", "mal:52991:3", "tt22248376:1:3"] {
            let target = await database.malEpisode(of: id)
            XCTAssertNil(target, id)
        }
        // Once, and not again after a restart.
        await web.goDown()
        let restarted = self.database(web)
        let again = await restarted.malEpisode(of: "anilist:154587:4")
        XCTAssertEqual(again?.malID, 52991)
        let asked = await web.asked
        XCTAssertEqual(asked, ["/data/ids.json"])
    }

    func testADatabaseWithoutTheNumbersIsNotAskedForEveryEpisode() async {
        let web = Site(), database = database(web)
        for episode in 1...3 {
            let target = await database.malEpisode(of: "anilist:154587:\(episode)")
            XCTAssertNil(target)
        }
        let asked = await web.asked
        XCTAssertEqual(asked.count, 1)
    }

    // MARK: Ready-made fingerprints

    private func link(_ name: String) -> String { "https://a.animethemes.moe/\(name).ogg" }

    private func theme(_ type: String, _ episodes: String, _ sounds: [(Int, String)]) -> [String: Any] {
        ["type": type, "group": NSNull(), "entries": [[
            "episodes": episodes,
            "videos": ["nodes": sounds.map { ["audio": ["id": $0.0, "link": link($0.1)]] }]
        ]]]
    }

    private func file(_ themes: [[String: Any]], sounds: [String: String], seconds: Double = 90, format: Int = 2) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "format": format, "source": "AnimeThemes.moe", "anime": ["name": "Anime", "themes": themes],
            "sounds": sounds.mapValues { ["seconds": seconds, "signature": Data($0.utf8).base64EncodedString()] }
        ])
    }

    private func list(_ themes: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["data": ["filterAnimeByExternalSite": [["themes": themes]]]])
    }

    func testTheDatabasesFileIsRead() throws {
        let data = try file([theme("OP", "1-12", [(1, "NCOP1"), (2, "OP1")]), theme("ED", "1-", [(3, "ED1")])], sounds: ["2": "op"])
        let ready = try AnimeThemes.ready(from: data)
        // The sound that has a fingerprint stands for the theme, not simply the first.
        XCTAssertEqual(ready.themes.map(\.link.lastPathComponent), ["OP1.ogg", "ED1.ogg"])
        XCTAssertEqual(ready.sounds, [link("OP1"): .init(seconds: 90, signature: Data("op".utf8))])
        XCTAssertThrowsError(try AnimeThemes.ready(from: file([], sounds: [:], format: 3)))
    }

    /// A film ends with a whole song, a series only with a part of one.
    func testASongTooLongForASkipIsLeftOut() throws {
        func themes(_ type: String, seconds: Double) throws -> Int {
            let ready = try AnimeThemes.ready(from: file([theme(type, "1-", [(1, type)])], sounds: ["1": "song"], seconds: seconds))
            XCTAssertEqual(ready.themes.count, ready.sounds.count)
            return ready.themes.count
        }
        XCTAssertEqual(try themes("OP", seconds: 170), 1)
        XCTAssertEqual(try themes("OP", seconds: 200), 0)
        XCTAssertEqual(try themes("ED", seconds: 200), 1)
        XCTAssertEqual(try themes("ED", seconds: 270), 1)
        XCTAssertEqual(try themes("ED", seconds: 500), 0)
        XCTAssertEqual(try themes("OP", seconds: 3), 0)
    }

    /// Nobody checks what others sent, and automatic skipping acts on it.
    func testToldTimesHaveToFitAnOpeningOrAnEnding() {
        func isTaken(_ start: Double, _ end: Double, isIntro: Bool) -> Bool {
            OpeningSound.told(.init(start: start, end: end), isIntro: isIntro, duration: 1440, by: OpeningSound.sharedProvider) != nil
        }
        XCTAssertTrue(isTaken(0, 90, isIntro: true))
        XCTAssertTrue(isTaken(600, 690, isIntro: true))
        XCTAssertFalse(isTaken(0, 1438, isIntro: true))
        XCTAssertFalse(isTaken(1300, 1390, isIntro: true))
        XCTAssertFalse(isTaken(-20, 70, isIntro: true))
        XCTAssertFalse(isTaken(60, 62, isIntro: true))
        XCTAssertTrue(isTaken(1300, 1390, isIntro: false))
        XCTAssertFalse(isTaken(10, 100, isIntro: false))
        XCTAssertFalse(isTaken(800, 1440, isIntro: false))
        XCTAssertFalse(isTaken(1380, 1500, isIntro: false))
        XCTAssertNil(OpeningSound.told(nil, isIntro: true, duration: 1440, by: OpeningSound.sharedProvider))
        XCTAssertNotNil(OpeningSound.told(.init(start: 6200, end: 6470), isIntro: false, duration: 6500, by: OpeningSound.sharedProvider))
        var known = SharedOpenings()
        var long = learned(1)
        long.opening = HeardOpening(start: 0, end: 400)
        known.openings = [.init(season: 1, sound: long)]
        XCTAssertEqual(known.sounds(season: 1), [])
    }

    func testAnimeThemesIsNotAskedForWhatTheDatabaseHas() async throws {
        let web = Site(["/data/mal/5.json": try file([theme("OP", "1-", [(1, "OP1")])], sounds: ["1": "op"])])
        let asked = Asked()
        let themes = AnimeThemes(folder: folder.appendingPathComponent("saved"), database: database(web)) { request in
            await asked.add(request)
            throw URLError(.badServerResponse)
        }
        let openings = await themes.references(malID: 5, episode: 3, kind: .opening)
        XCTAssertEqual(openings.map { $0.pieces.map(\.signature) }, [[Data("op".utf8)]])
        let requests = await asked.requests
        XCTAssertEqual(requests, [])
        let made = await themes.madeHere(malID: 5, episode: 3)
        XCTAssertTrue(made.isEmpty)
        _ = await themes.references(malID: 5, episode: 4, kind: .opening)
        let files = await web.asked
        XCTAssertEqual(files, ["/data/mal/5.json"], "the second episode is on the disk")
    }

    /// Three reasons to ask AnimeThemes: no such file, no theme for this episode yet, no connection.
    func testAnimeThemesIsAskedForWhatTheDatabaseLacks() async throws {
        let older = try file([theme("OP", "1-12", [(1, "OP1")])], sounds: ["1": "op"])
        let down = Site()
        await down.goDown()
        for (index, web) in [Site(), Site(["/data/mal/5.json": older]), down].enumerated() {
            let answer = try list([theme("OP", "1-12", [(1, "OP1")]), theme("OP", "13-", [(2, "OP2")])])
            let asked = Asked()
            let themes = AnimeThemes(folder: folder.appendingPathComponent("saved\(index)"), database: database(web)) { request in
                await asked.add(request)
                guard request.url == AnimeThemes.endpoint else { throw URLError(.badServerResponse) }
                return answer
            }
            _ = await themes.references(malID: 5, episode: 13, kind: .opening)
            let requests = await asked.requests
            XCTAssertEqual(requests, ["graphql", "OP2.ogg"])
            let knows = await themes.knowsOpening(malID: 5, episode: 13)
            XCTAssertTrue(knows)
        }
    }

    private actor Asked {
        private(set) var requests: [String] = []
        func add(_ request: URLRequest) { requests.append(request.url == AnimeThemes.endpoint ? "graphql" : request.url?.lastPathComponent ?? "") }
    }

    // MARK: Shared times

    private func learned(_ episode: Int) -> HeardEpisode {
        HeardEpisode(
            episode: episode, pieces: [.init(start: 60, duration: 90, signature: Data([1, 2, 3]))],
            opening: HeardOpening(start: 60, end: 150)
        )
    }

    func testTheShowIsTheSameWhateverNumbersTheAddOnUses() throws {
        XCTAssertEqual(OpeningEpisode(malID: 52991, episode: 4).show, "mal-52991")
        XCTAssertEqual(OpeningEpisode(malID: 52991, episode: 4).malID, 52991)
        let series = try XCTUnwrap(OpeningEpisode(imdbID: " TT0903747 ", season: 2, episode: 4))
        XCTAssertEqual(series.show, "tt0903747")
        XCTAssertNil(series.malID)
        // It becomes a file's name.
        for bad in ["tt", "../tt1", "tt1/2", "kitsu:1", ""] {
            XCTAssertNil(OpeningEpisode(imdbID: bad, season: 1, episode: 1), bad)
        }
        XCTAssertNil(OpeningEpisode(imdbID: "tt1", season: 0, episode: 1))
    }

    func testOnlyTheSameFileHasTheSameTimes() throws {
        let tracks = FileTracks(audio: ["ja", "EN "], subtitles: ["cs", ""])
        XCTAssertEqual(tracks, FileTracks(audio: ["ja", "en"], subtitles: ["cs", "und"]))
        let file = SharedOpenings.File(season: 1, episode: 2, size: 1000, duration: 1440.2, tracks: tracks, opening: HeardOpening(start: 60, end: 150))
        let shared = SharedOpenings(files: [file])
        func found(_ size: Int64?, _ duration: Double, _ tracks: FileTracks? = nil, episode: Int = 2, in shared: SharedOpenings = shared) -> SharedOpenings.File? {
            shared.file(season: 1, episode: episode, size: size, duration: duration, tracks: tracks)
        }
        XCTAssertEqual(found(1000, 1440.9), file)
        XCTAssertNil(found(1001, 1440.2))
        XCTAssertNil(found(1001, 1440.2, tracks), "another size is another file, whatever its tracks")
        XCTAssertNil(found(1000, 1440.2, FileTracks(audio: ["ja"], subtitles: ["cs", "und"])), "a size rounded by the add-on")
        XCTAssertEqual(found(1000, 1440.2, FileTracks(audio: ["ja", "en"], subtitles: [])), file)
        XCTAssertNil(found(1000, 1445))
        XCTAssertNil(found(1000, 1440.2, episode: 3))
        // Without the size: the very same length and the same tracks.
        XCTAssertEqual(found(nil, 1440.21, tracks), file)
        XCTAssertEqual(found(0, 1440.21, tracks), file)
        XCTAssertNil(found(nil, 1440.21))
        XCTAssertNil(found(nil, 1440.9, tracks))
        XCTAssertNil(found(nil, 1440.2, FileTracks(audio: ["ja"], subtitles: ["cs", "und"])))
        XCTAssertNil(found(nil, 1440.2, FileTracks(audio: [], subtitles: []), in: SharedOpenings(files: [
            .init(season: 1, episode: 2, duration: 1440.2, tracks: FileTracks(audio: [], subtitles: []))
        ])))
    }

    func testSharedTimesAreKeptAndAMissingFileIsAnAnswer() async throws {
        let shared = SharedOpenings(files: [], openings: [.init(season: 1, sound: learned(1)), .init(season: 2, sound: learned(9))])
        let web = Site(["/data/shared/tt1.json": try JSONEncoder().encode(shared)])
        let first = await database(web).shared("tt1"), second = await database(web).shared("tt1")
        XCTAssertEqual(first, shared)
        XCTAssertEqual(second, shared)
        XCTAssertEqual(first?.sounds(season: 1), [learned(1)])
        let nothing = await database(web).shared("tt2")
        XCTAssertEqual(nothing, SharedOpenings())
        await web.goDown()
        let kept = await database(web).shared("tt2"), unknown = await database(web).shared("tt3")
        XCTAssertEqual(kept, SharedOpenings())
        XCTAssertNil(unknown)
        let asked = await web.asked
        XCTAssertEqual(asked, ["/data/shared/tt1.json", "/data/shared/tt2.json", "/data/shared/tt3.json"])
    }

    func testANewSeasonIsAnsweredWithTheOnesBeforeIt() async throws {
        let site = Site([
            "/data/shared/tt1.json": try JSONEncoder().encode(SharedOpenings(openings: [.init(season: 1, sound: learned(4)), .init(season: 2, sound: learned(5))])),
            "/data/anonymous/tt2.json": try JSONEncoder().encode(SharedOpenings(openings: [.init(season: 1, sound: learned(6))])),
        ])
        let web = database(site)
        let own = await web.sounds("tt1", season: 3), others = await web.sounds("tt1", otherSeasons: [2, 1])
        XCTAssertEqual(own, [])
        XCTAssertEqual(others.map(\.episode), [5, 4])
        XCTAssertTrue(others.allSatisfy { $0.isOfAnotherSeason == true })
        let anonymous = await web.sounds("tt2", otherSeasons: [1]), none = await web.sounds("tt1", otherSeasons: [])
        XCTAssertEqual(anonymous.map(\.episode), [6])
        XCTAssertEqual(none, [])
        let asked = await site.asked
        XCTAssertEqual(asked.filter { $0 == "/data/shared/tt1.json" }.count, 1, "the file is there already")
    }

    /// What isn't there may be there the next time: somebody has shared it since.
    func testAnAnswerWithoutTheEpisodeIsAskedForAgain() async throws {
        let web = Site(), hasOpening = { @Sendable (shared: SharedOpenings) in !shared.openings.isEmpty }
        _ = await database(web).shared("tt1", enough: hasOpening)
        _ = await database(web).shared("tt1", enough: hasOpening)
        var asked = await web.asked
        XCTAssertEqual(asked.count, 1, "the same moment")

        let file = folder.appendingPathComponent("database/tt1.json")
        func age(_ seconds: TimeInterval) throws {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -seconds)], ofItemAtPath: file.path)
        }
        let shared = SharedOpenings(openings: [.init(season: 1, sound: learned(1))])
        await web.put("/data/shared/tt1.json", try JSONEncoder().encode(shared))
        try age(OpeningDatabase.maxAgeOfNothing + 5)
        let anything = await database(web).shared("tt1")
        XCTAssertEqual(anything, SharedOpenings(), "good for a day to whoever needs nothing else")
        let found = await database(web).shared("tt1", enough: hasOpening)
        XCTAssertEqual(found, shared)

        // Now it has it, and that is kept for a day.
        try age(OpeningDatabase.maxAge - 60)
        _ = await database(web).shared("tt1", enough: hasOpening)
        asked = await web.asked
        XCTAssertEqual(asked.count, 2)

        // The times and the fingerprints are looked up at once: one question.
        let one = database(web)
        async let first = one.shared("tt5", enough: hasOpening), second = one.shared("tt5")
        _ = await (first, second)
        asked = await web.asked
        XCTAssertEqual(asked.count, 3)
    }

    /// The whole name, as a hash: add-ons don't always tell a file's exact size.
    func testAFileIsToldByItsName() throws {
        let name = "[SubsPlease] Dandadan S2 - 01 (1080p) [ABCD1234].mkv", hash = try XCTUnwrap(SharedOpenings.nameHash(name))
        XCTAssertEqual(hash.count, 64)
        XCTAssertEqual(SharedOpenings.nameHash(" \(name)\n"), hash)
        XCTAssertNotEqual(SharedOpenings.nameHash(name.replacingOccurrences(of: "01", with: "02")), hash)
        for general in [nil, "", "video.mkv", "stream.mp4"] { XCTAssertNil(SharedOpenings.nameHash(general)) }

        let tracks = FileTracks(audio: ["jpn"], subtitles: ["eng"])
        let shared = SharedOpenings(files: [.init(season: 1, episode: 1, size: 1000, duration: 1447.09, tracks: tracks, names: [hash])])
        func isFound(size: Int64?, duration: Double = 1447.09, audio: String = "jpn", episode: Int = 1, name: String?) -> Bool {
            let other = FileTracks(audio: [audio], subtitles: [])
            return shared.file(season: 1, episode: episode, size: size, duration: duration, tracks: other, name: name) != nil
        }
        XCTAssertTrue(isFound(size: 1024, name: hash))
        XCTAssertTrue(isFound(size: nil, name: hash))
        XCTAssertFalse(isFound(size: 1024, name: nil))
        XCTAssertFalse(isFound(size: 1024, name: SharedOpenings.nameHash("Another name.mkv")))
        XCTAssertFalse(isFound(size: 1024, duration: 1460, name: hash), "cut in another way")
        XCTAssertFalse(isFound(size: 1024, audio: "eng", name: hash), "a dub")
        XCTAssertFalse(isFound(size: 1024, episode: 2, name: hash))
    }

    func testWithoutAPlaceNothingIsAsked() async {
        let web = Site()
        let database = OpeningDatabase(site: nil, folder: folder, fetch: { try await web.answer($0) })
        let anime = await database.anime(malID: 1), shared = await database.shared("tt1")
        XCTAssertNil(anime)
        XCTAssertNil(shared)
        let asked = await web.asked
        XCTAssertEqual(asked, [])
    }

    /// Times of the very same file go before IntroDB's, never before the file's own chapters.
    func testSharedTimesAmongTheOthers() {
        func segment(_ provider: String, _ start: Double) -> SkipInterval {
            SkipInterval(startTime: start, endTime: start + 90, type: "intro", provider: provider)
        }
        let shared = segment(OpeningSound.sharedProvider, 60), sound = segment(OpeningSound.provider, 61)
        XCTAssertEqual(OpeningSound.merged(sound: [shared], others: [segment("introdb", 40)]), [shared])
        XCTAssertEqual(OpeningSound.merged(sound: [shared], others: [segment("chapters", 40)]), [segment("chapters", 40)])
        XCTAssertEqual(OpeningSound.merged(sound: [sound], others: [segment("introdb", 40)]), [sound])
    }

    // MARK: Sharing

    private func finding(size: Int64? = 1000, learned: HeardEpisode? = nil) -> OpeningContribution {
        OpeningContribution(
            app: "3.7", show: "tt1", season: 1, episode: 2, ids: ["imdb": "tt1"], title: "Show", size: size, duration: 1440,
            opening: .init(start: 60, end: 150, source: "sound"), learned: learned
        )
    }

    func testOnlyTimesMeasuredOnTheFileAreShared() {
        func times(_ provider: String, _ start: Double = 60.1234, _ end: Double = 150) -> OpeningContribution.Times? {
            OpeningContribution.times(SkipInterval(startTime: start, endTime: end, type: "intro", provider: provider), duration: 1440)
        }
        XCTAssertEqual(times("sound"), .init(start: 60.12, end: 150, source: "sound"))
        XCTAssertNotNil(times("chapters"))
        XCTAssertNotNil(times("plex"))
        for provider in ["introdb", "introdb-season", OpeningSound.sharedProvider, "heuristic"] { XCTAssertNil(times(provider), provider) }
        XCTAssertNil(times("sound", 60, 62))
        XCTAssertNil(times("sound", 1400, 1500))
        XCTAssertNil(OpeningContribution.times(nil, duration: 1440))
    }

    /// What was found is there at once when the file plays again, whether it is shared or not.
    func testAFilePlayedAgainKnowsWhatWasFoundInIt() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: folder.appendingPathExtension("own"))
        }
        let tracks = FileTracks(audio: ["jpn"], subtitles: ["eng"])
        func file(_ episode: Int, size: Int64?, opening: HeardOpening? = nil, ending: HeardOpening? = nil) -> SharedOpenings.File {
            .init(season: 2, episode: episode, size: size, duration: 1447.09, tracks: tracks, opening: opening, ending: ending)
        }
        let opening = HeardOpening(start: 229.1, end: 318.9), ending = HeardOpening(start: 1342, end: 1430.3)
        let database = OpeningDatabase(site: nil, folder: folder) { _ in XCTFail("nothing is asked"); return nil }
        await database.keep(file(1, size: 1000, opening: opening), of: "kitsu:1")
        // Watched to the end another time.
        await database.keep(file(1, size: 1000, ending: ending), of: "kitsu:1")
        await database.keep(file(1, size: nil, opening: HeardOpening(start: 10, end: 100)), of: "kitsu:2")

        // Another start of the app.
        let again = OpeningDatabase(site: nil, folder: folder) { _ in nil }
        let own = await again.own("kitsu:1"), other = await again.own("kitsu:2"), never = await again.own("../kitsu:3")
        XCTAssertEqual(own.files, [file(1, size: 1000, opening: opening, ending: ending)])
        XCTAssertNil(own.file(season: 2, episode: 1, size: 2000, duration: 1447.09, tracks: tracks))
        XCTAssertNil(own.file(season: 2, episode: 2, size: 1000, duration: 1447.09, tracks: tracks))
        XCTAssertEqual(other.file(season: 2, episode: 1, size: nil, duration: 1447.09, tracks: tracks)?.opening?.start, 10)
        XCTAssertEqual(never, SharedOpenings())

        // A later measuring replaces the older one, and the oldest file goes first.
        var many = SharedOpenings()
        for episode in 1...4 { many.keep(file(episode, size: 5, opening: opening), atMost: 3) }
        many.keep(file(3, size: 5, opening: ending), atMost: 3)
        XCTAssertEqual(many.files.map(\.episode), [2, 4, 3])
        XCTAssertEqual(many.files.last?.opening, ending)
    }

    func testOnlyAWholeOpeningIsGoodForOthers() {
        XCTAssertTrue(learned(1).hasWholeOpening)
        var part = learned(1)
        part.pieces = [.init(start: 60, duration: 70, signature: Data([1]))]
        XCTAssertFalse(part.hasWholeOpening)
        part.pieces.append(.init(start: 130, duration: 60, signature: Data([1])))
        XCTAssertTrue(part.hasWholeOpening)
        part.opening = nil
        XCTAssertFalse(part.hasWholeOpening)
    }

    func testWhatIsKnownIsNotSharedAgain() {
        XCTAssertEqual(finding().adding(to: nil), finding())
        XCTAssertNil(finding(size: nil).adding(to: nil), "times say nothing without the file")
        var byTracks = finding(size: nil)
        byTracks.tracks = FileTracks(audio: ["ja"], subtitles: [])
        XCTAssertNotNil(byTracks.adding(to: nil))
        XCTAssertNotNil(finding(size: nil, learned: learned(2)).adding(to: nil))
        let known = SharedOpenings(
            files: [.init(season: 1, episode: 2, size: 1000, duration: 1440.3, opening: HeardOpening(start: 60, end: 150))],
            openings: (1...4).map { .init(season: 1, sound: learned($0)) }
        )
        XCTAssertNil(finding(learned: learned(2)).adding(to: known))
        XCTAssertNotNil(finding(size: 2000).adding(to: known), "another file")
    }

    /// A time that doesn't fit is put right in the database: by another one, or by saying so.
    func testACorrectionIsShared() {
        var known = SharedOpenings()
        known.keep(.init(season: 1, episode: 2, size: 1000, duration: 1440, opening: .init(start: 60, end: 150)), atMost: 10)
        XCTAssertNil(finding().adding(to: known))
        var other = finding()
        other.opening = .init(start: 90, end: 180, source: "sound")
        XCTAssertEqual(other.adding(to: known)?.opening?.start, 90)
        XCTAssertNotEqual(other.key, finding().key)

        var wrong = finding()
        (wrong.opening, wrong.wrong) = (nil, ["opening", "ending"])
        XCTAssertEqual(wrong.adding(to: known)?.wrong, ["opening"], "it has no ending")
        XCTAssertNil(wrong.adding(to: nil), "somebody has put it right")
        XCTAssertEqual(wrong.parts.count, 1)
    }

    /// Once somebody's Nuvio looked at the pictures before a chapter, nobody else has to.
    func testAnEndingSeenBeforeItsChapterIsShared() throws {
        let data = Data(#"{"format":1,"files":[{"season":1,"episode":2,"size":1000,"duration":1440,"ending":{"start":1301,"end":1400},"endingSeen":true}],"openings":[]}"#.utf8)
        let seen = try JSONDecoder().decode(SharedOpenings.self, from: data)
        XCTAssertEqual(seen.files[0].endingSeen, true)
        var told = finding()
        (told.opening, told.ending, told.endingSeen) = (nil, .init(start: 1301, end: 1400, source: "chapters"), true)
        XCTAssertNil(told.adding(to: seen))
        var read = seen
        read.files[0].endingSeen = nil
        XCTAssertEqual(told.adding(to: read)?.endingSeen, true, "the same time, but nobody had looked")
        read.files[0].ending = .init(start: 1310, end: 1400)
        XCTAssertEqual(told.adding(to: read)?.ending?.start, 1301)
        var unseen = told
        unseen.endingSeen = nil
        XCTAssertNil(unseen.adding(to: seen))
        XCTAssertNotEqual(told.key, unseen.key)
        told.opening = .init(start: 60, end: 150, source: "sound")
        XCTAssertNil(told.adding(to: seen)?.endingSeen, "the opening alone")
    }

    /// What the viewer said doesn't fit is told as it was, whoever told it, so the mistake can be looked into.
    func testARefusalSaysWhatWasWrong() throws {
        var told = finding()
        (told.opening, told.ending) = (nil, nil)
        let recap = OpeningContribution.Refusal(
            .init(startTime: -0.4, endTime: 41.238, type: "recap", provider: "introdb"), at: 12.345, engine: "Aether"
        )
        XCTAssertEqual([recap.kind, recap.source, recap.engine], ["recap", "introdb", "Aether"])
        XCTAssertEqual([recap.start, recap.end, recap.at], [0, 41.24, 12.35])
        told.refused = [recap, .init(.init(startTime: 60, endTime: 150, type: "op", provider: "sound"), basis: "known", at: 70, engine: "MPV")]
        XCTAssertFalse(told.isEmpty)
        XCTAssertNotEqual(told.key, finding().key)
        XCTAssertEqual(told.adding(to: nil)?.refused?.count, 2)
        XCTAssertEqual(try JSONDecoder().decode(OpeningContribution.self, from: JSONEncoder().encode(told)).refused, told.refused)
        // The songs go on their own, without it.
        let link = try XCTUnwrap(URL(string: "https://a.animethemes.moe/One-OP1.ogg"))
        told.themes = [.init(kind: .opening, link: link, episodes: [], seconds: 90, signature: Data([1]))]
        XCTAssertEqual(told.parts.map { $0.refused?.count ?? 0 }, [2, 0])
        XCTAssertNil(told.onlyOpening.refused)
        (told.themes, told.size, told.nameHash, told.tracks) = ([], nil, nil, nil)
        XCTAssertTrue(told.isEmpty, "nobody knows which file")
    }

    // MARK: Recaps

    func testARecapsTimesAndSoundAreShared() throws {
        let sound = HeardEpisode(episode: 2, pieces: [.init(start: 0, duration: 60, signature: Data([1]))], opening: .init(start: 4, end: 58))
        var told = finding()
        (told.opening, told.audioLanguage) = (nil, "eng")
        (told.recap, told.recapSound) = (.init(start: 4, end: 58, source: "chapters"), sound)
        XCTAssertFalse(told.isEmpty)
        XCTAssertNotEqual(told.key, finding().key)
        XCTAssertEqual(try JSONDecoder().decode(OpeningContribution.self, from: JSONEncoder().encode(told)), told)
        // Together with an opening's sound it could be too long.
        XCTAssertEqual(told.parts.map { [$0.recap != nil, $0.recapSound != nil] }, [[true, false], [false, true]])
        XCTAssertTrue(told.onlyOpening.isEmpty)

        var known = SharedOpenings(files: [.init(season: 1, episode: 2, size: 1000, duration: 1440, recap: .init(start: 5, end: 57))])
        XCTAssertNil(told.adding(to: known)?.recap)
        XCTAssertEqual(told.adding(to: known)?.recapSound, sound)
        known.recaps = [.init(season: 1, episode: 2, language: "jpn")]
        XCTAssertNotNil(told.adding(to: known), "another language sounds different")
        known.recaps?.append(.init(season: 1, episode: 2, language: "eng"))
        XCTAssertNil(told.adding(to: known))

        (told.recap, told.recapSound, told.wrong) = (nil, nil, ["recap"])
        XCTAssertEqual(told.adding(to: known)?.wrong, ["recap"])
        XCTAssertNil(told.adding(to: SharedOpenings()))
    }

    func testOnlyAnEpisodeWithARecapsSoundIsAskedForIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let show = Data(#"{"format":1,"files":[],"openings":[],"recaps":[{"season":1,"episode":2,"language":"eng"}]}"#.utf8)
        let recap = Data(#"{"format":1,"sounds":[{"language":"eng","sound":{"episode":2,"pieces":[{"start":0,"duration":60,"signature":"AQ=="}],"opening":{"start":4,"end":58}}}]}"#.utf8)
        let asked = AskedPaths()
        let database = OpeningDatabase(site: URL(string: "https://example.com"), folder: folder) { url in
            asked.add(url.path)
            return url.path == "/data/anonymous/tt1.json" ? show : url.path == "/data/recaps/anonymous/tt1-1-2.json" ? recap : nil
        }
        let none = await database.recaps("tt1", season: 1, episode: 3)
        XCTAssertEqual(none, [])
        let found = await database.recaps("tt1", season: 1, episode: 2)
        XCTAssertEqual(found.map(\.opening), [.init(start: 4, end: 58)])
        XCTAssertEqual(asked.all, ["/data/shared/tt1.json", "/data/anonymous/tt1.json", "/data/recaps/anonymous/tt1-1-2.json"])
    }

    private final class AskedPaths: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        var all: [String] { lock.withLock { paths } }
        func add(_ path: String) { lock.withLock { paths.append(path) } }
    }

    /// A dub's own song has its place next to the original's.
    func testEachLanguageHasItsOpenings() {
        var known = SharedOpenings(openings: (1...OpeningSoundStore.maxKnown).map { .init(season: 1, sound: learned($0), language: "ja") })
        var dub = finding(learned: learned(2))
        dub.opening = nil
        dub.audioLanguage = "ja"
        XCTAssertNil(dub.adding(to: known))
        dub.audioLanguage = "de"
        XCTAssertNotNil(dub.adding(to: known)?.learned)
        known.openings[0].language = nil
        XCTAssertEqual(known.sounds(season: 1).count, 4)
    }

    /// ShazamKit's fingerprints stay for those who can read no other, and the same ones are there as Themeprint reads them.
    func testEachProgramTakesItsOwnFingerprints() {
        let both = SharedOpenings(openings: [.init(season: 1, sound: learned(2))], prints: [2, 3].map { .init(season: 1, sound: learned($0)) })
        XCTAssertEqual(both.known(to: .themeprint).map(\.sound.episode), [2, 3])
        XCTAssertEqual(both.known(to: .shazam).map(\.sound.episode), [2])
        let old = SharedOpenings(openings: both.openings)
        XCTAssertEqual(old.known(to: .themeprint), old.openings, "a file from before")
    }

    /// Refused times stay with the file until they are taken back.
    func testARefusedTimeIsRemembered() {
        let wrong = HeardOpening(start: 60, end: 150), right = HeardOpening(start: 90, end: 180)
        func file(_ opening: HeardOpening?, wrong: [HeardOpening]? = nil) -> SharedOpenings.File {
            .init(season: 1, episode: 2, size: 1000, duration: 1440, opening: opening, wrongOpenings: wrong)
        }
        var own = SharedOpenings()
        own.keep(file(wrong), atMost: 10)
        own.keep(file(nil, wrong: [wrong]), atMost: 10)
        XCTAssertEqual(own.files, [file(nil, wrong: [wrong])])
        own.keep(file(right), atMost: 10)
        XCTAssertEqual(own.files, [file(right, wrong: [wrong])])
        own.keep(file(nil, wrong: []), atMost: 10)
        XCTAssertEqual(own.files, [file(right, wrong: [])])
    }

    // MARK: A film's credits

    private func film(_ credits: SharedCredits?, wrong: SharedCredits? = nil) -> OpeningContribution {
        OpeningContribution(
            app: "1.0", show: "tt0371746", season: 1, episode: 1, ids: ["imdb": "tt0371746"], title: "A film", size: 9000, duration: 7561.2,
            credits: credits, wrong: wrong == nil ? nil : ["credits"], refusedCredits: wrong
        )
    }

    private func credits(_ parts: ClosedRange<Double>..., rule: Int = 6) -> SharedCredits {
        SharedCredits(rule: rule, parts: parts.map { .init(start: $0.lowerBound, end: $0.upperBound) }, duration: 7561.2)
    }

    func testAFilmsCreditsAreReadFromTheDatabase() throws {
        let json = """
        {"format":1,"files":[{"season":1,"episode":1,"size":9000,"duration":7561.2,"credits":{"rule":6,"parts":[{"start":7042,"end":7513.5},{"start":7550,"end":7561.2}]}},
        {"season":1,"episode":1,"size":5000,"duration":7561.2,"wrongCredits":{"rule":6,"parts":[]}}],"openings":[]}
        """
        let shared = try JSONDecoder().decode(SharedOpenings.self, from: Data(json.utf8))
        let file = shared.file(season: 1, episode: 1, size: 9000, duration: 7561.2, tracks: nil)
        XCTAssertEqual(file?.credits, credits(7042...7513.5, 7550...7561.2))
        XCTAssertNil(file?.wrongCredits)
        XCTAssertEqual(shared.file(season: 1, episode: 1, size: 5000, duration: 7561.2, tracks: nil)?.wrongCredits?.parts, [])
    }

    func testOnlyNewCreditsAreShared() {
        let found = credits(7042...7513)
        func known(_ credits: SharedCredits?, wrong: SharedCredits? = nil) -> SharedOpenings {
            SharedOpenings(files: [.init(season: 1, episode: 1, size: 9000, duration: 7561.2, credits: credits, wrongCredits: wrong)])
        }
        XCTAssertEqual(film(found).adding(to: nil), film(found))
        XCTAssertNil(film(found).adding(to: known(credits(7044...7511))), "found on other pictures of the same file")
        XCTAssertNotNil(film(found).adding(to: known(credits(7000...7513))))
        XCTAssertNotNil(film(credits(7042...7513, rule: 7)).adding(to: known(found)), "a newer rule says it, too")
        XCTAssertNotNil(film(credits()).adding(to: nil), "a film without any is worth knowing")
        XCTAssertEqual(film(nil, wrong: found).adding(to: known(found)), film(nil, wrong: found))
        XCTAssertEqual(film(nil, wrong: found).adding(to: nil), film(nil, wrong: found), "found here and refused at once")
        XCTAssertNil(film(nil, wrong: found).adding(to: known(nil, wrong: found)))
    }

    func testMoviesAndShowsAreTurnedOffOnTheirOwn() throws {
        let settings = try XCTUnwrap(UserDefaults(suiteName: "credits-\(UUID().uuidString)"))
        settings.set(true, forKey: SettingsKey.shareOpenings)
        XCTAssertTrue(FilmCredits.isEnabled(in: settings) && OpeningSound.isEnabled(in: settings) && OpeningShare.isEnabled(in: settings))
        settings.set(false, forKey: SettingsKey.creditsByPicture)
        XCTAssertFalse(FilmCredits.isEnabled(in: settings))
        XCTAssertTrue(OpeningSound.isEnabled(in: settings) && OpeningShare.isEnabled(in: settings))
        settings.set(false, forKey: SettingsKey.openingBySound)
        XCTAssertFalse(OpeningShare.isEnabled(in: settings), "nothing is looked for")
        settings.set(true, forKey: SettingsKey.creditsByPicture)
        XCTAssertTrue(FilmCredits.isEnabled(in: settings) && OpeningShare.isEnabled(in: settings))
        settings.set(false, forKey: SettingsKey.skipIntroEnabled)
        XCTAssertFalse(FilmCredits.isEnabled(in: settings) || OpeningShare.isEnabled(in: settings))
    }

    func testCreditsCanBeRefusedAndTakenBackMoreThanOnce() async {
        let inbox = Inbox(.accepted), found = credits(7042...7513)
        let share = OpeningShare(folder: folder, send: { await inbox.take($0) })
        for finding in [film(found), film(found), film(nil, wrong: found), film(nil, wrong: found), film(found), film(nil, wrong: found)] { await share.add(finding) }
        let got = await inbox.got
        XCTAssertEqual(got.map { $0.credits != nil }, [true, false, true, false])
        XCTAssertEqual(got.map(\.wrong), [nil, ["credits"], nil, ["credits"]])
    }

    /// Whatever is added here one day: the names are the whole list of what leaves the Apple TV.
    func testNothingPrivateIsShared() throws {
        var full = finding(learned: learned(2))
        full.audioLanguage = "ja"
        full.nameHash = SharedOpenings.nameHash("A file with a long name.mkv")
        full.tracks = FileTracks(audio: ["ja"], subtitles: ["en"])
        full.ending = full.opening
        full.wrong = ["opening"]
        full.credits = credits(7042...7513)
        full.refusedCredits = full.credits
        full.themes = [.init(kind: .opening, link: URL(string: link("OP1"))!, episodes: ["1-"], seconds: 90, signature: Data([1]))]
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(full)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), [
            "format", "app", "platform", "show", "season", "episode", "ids", "title", "size", "duration", "tracks", "nameHash", "audioLanguage",
            "opening", "ending", "wrong", "learned", "themes", "credits", "refusedCredits"
        ])
    }

    /// The database tells by it whose times and fingerprints are whose, and each part is sent on its own.
    func testEveryPartSaysItComesFromAnAppleTV() throws {
        var full = finding(learned: learned(2))
        full.recapSound = learned(2)
        full.themes = [.init(kind: .opening, link: URL(string: link("OP1"))!, episodes: ["1-"], seconds: 90, signature: Data([1]))]
        let parts = full.parts + [full.onlyOpening]
        XCTAssertEqual(parts.count, 4)
        XCTAssertEqual(parts.map(\.platform), Array(repeating: "tvos", count: 4))

        // What waits from before doesn't say it, and is sent all the same, once.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(full)) as? [String: Any])
        object["platform"] = nil
        let old = try JSONDecoder().decode(OpeningContribution.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.platform)
        XCTAssertEqual(old.key, full.key)
    }

    private actor Inbox {
        var answer: OpeningShare.Answer
        private(set) var got: [OpeningContribution] = []

        init(_ answer: OpeningShare.Answer) { self.answer = answer }

        func take(_ data: Data) -> OpeningShare.Answer {
            if let one = try? JSONDecoder().decode(OpeningContribution.self, from: data) { got.append(one) }
            return answer
        }

        func set(_ answer: OpeningShare.Answer) { self.answer = answer }
    }

    func testWhatCannotBeSentWaitsAndIsSentOnce() async {
        let inbox = Inbox(.notNow)
        let share = OpeningShare(folder: folder, send: { await inbox.take($0) })
        await share.add(finding())
        var waiting = await share.waiting
        XCTAssertEqual(waiting.count, 1)
        await inbox.set(.accepted)
        let next = OpeningShare(folder: folder, send: { await inbox.take($0) })
        await next.flush()
        waiting = await next.waiting
        XCTAssertEqual(waiting, [])
        await next.add(finding())
        await next.add(finding(size: 2000))
        let got = await inbox.got
        XCTAssertEqual(got.map(\.size), [1000, 1000, 2000], "tried, sent, not sent again")
    }

    func testWhatWaitsIsTriedAgainByAnEpisodeWithNothingNew() async {
        let inbox = Inbox(.notNow)
        let share = OpeningShare(folder: folder, send: { await inbox.take($0) })
        await share.add(finding())
        await inbox.set(.accepted)
        await share.add(nil)
        let waiting = await share.waiting
        XCTAssertEqual(waiting, [])
    }

    func testEachProfileHasItsOwn() {
        XCTAssertTrue(OpeningShare.of("test-a") === OpeningShare.of("test-a"))
        XCTAssertFalse(OpeningShare.of("test-a") === OpeningShare.of("test-b"))
    }

    func testAThemeIsSentWithOneEpisodeOnly() async {
        let inbox = Inbox(.accepted)
        let share = OpeningShare(folder: folder, send: { await inbox.take($0) })
        for episode in 1...3 {
            var one = finding(size: Int64(1000 * episode))
            one.episode = episode
            one.opening = episode < 3 ? one.opening : nil
            one.themes = [.init(kind: .opening, link: URL(string: link("OP1"))!, episodes: ["1-"], seconds: 90, signature: Data([1]))]
            await share.add(one)
        }
        let got = await inbox.got
        XCTAssertEqual(got.map(\.themes.count).sorted(), [0, 0, 1], "and the third had nothing else")
        XCTAssertEqual(got.map(\.episode).sorted(), [1, 1, 2])
    }

    func testARefusedOneIsNotKeptAndTurningOffThrowsTheRestAway() async {
        let inbox = Inbox(.refused)
        let share = OpeningShare(folder: folder, send: { await inbox.take($0) })
        await share.add(finding())
        var waiting = await share.waiting
        XCTAssertEqual(waiting, [])
        await inbox.set(.notNow)
        await share.add(finding(size: 2000))
        await share.forget()
        waiting = await share.waiting
        XCTAssertEqual(waiting, [])
    }

    func testWhatTwoEpisodesToldWaitsForAThird() async throws {
        let inbox = Inbox(.accepted)
        let share = OpeningShare(folder: folder, send: { await inbox.take($0) })
        await share.hold(finding(), of: "tt1", season: 1, episode: 2, toldBy: [1, 2])
        await share.hold(finding(size: 2000), of: "tt1", season: 2, episode: 2, toldBy: [1, 2])
        await share.flush()
        await share.release(show: "tt1", season: 1, proven: [1, 3, 4]) { $0.adding(to: nil) }
        var got = await inbox.got
        XCTAssertEqual(got.count, 0, "nothing goes, and another pair proves nothing")
        // Later, with Nuvio started again.
        let next = OpeningShare(folder: folder, send: { await inbox.take($0) })
        await next.release(show: "tt1", season: 1, proven: [1, 2, 3]) { $0.adding(to: nil) }
        await next.release(show: "tt1", season: 1, proven: [1, 2, 3]) { $0.adding(to: nil) }
        got = await inbox.got
        XCTAssertEqual(got.map(\.size), [1000], "once, and not the other season's")
        // The viewer said it isn't the opening.
        await next.drop(show: "tt1", season: 2, episode: 1)
        await next.drop(show: "tt1", season: 2, episode: nil)
        await next.release(show: "tt1", season: 2, proven: [1, 2, 3]) { $0.adding(to: nil) }
        // Sharing was turned off.
        await next.hold(finding(size: 3000), of: "tt1", season: 3, episode: 2, toldBy: [1, 2])
        await next.forget()
        await next.release(show: "tt1", season: 3, proven: [1, 2, 3]) { $0.adding(to: nil) }
        got = await inbox.got
        XCTAssertEqual(got.count, 1)
    }

    func testOnlyTheOpeningWaits() {
        var one = finding(learned: HeardEpisode(episode: 2))
        one.ending = .init(start: 1300, end: 1390, source: "sound")
        one.wrong = ["ending"]
        XCTAssertNotNil(one.onlyOpening.opening)
        XCTAssertNotNil(one.onlyOpening.learned)
        XCTAssertNil(one.onlyOpening.ending)
        XCTAssertNil(one.onlyOpening.wrong)
    }

    func testSharingIsOffUntilTurnedOn() throws {
        let settings = try XCTUnwrap(UserDefaults(suiteName: folder.lastPathComponent))
        defer { settings.removePersistentDomain(forName: folder.lastPathComponent) }
        XCTAssertFalse(OpeningShare.isEnabled(in: settings))
        settings.set(true, forKey: SettingsKey.shareOpenings)
        XCTAssertTrue(OpeningShare.isEnabled(in: settings))
        // The switch isn't shown then, so it can't stay on behind the viewer's back.
        settings.set(false, forKey: SettingsKey.openingBySound)
        settings.set(false, forKey: SettingsKey.creditsByPicture)
        XCTAssertFalse(OpeningShare.isEnabled(in: settings))
    }

    // MARK: Set by hand

    func testWhatIsSetByHandIsSentAndCanBeTakenBack() throws {
        var one = finding()
        one.opening = nil
        XCTAssertTrue(one.isEmpty)
        one.byHand = ["ending": [.init(start: 1300, end: 1310), .init(start: 1340, end: 1440)]]
        XCTAssertFalse(one.isEmpty)
        let said = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(one)) as? [String: Any])
        XCTAssertEqual(said["byHand"] as? [String: [[String: Double]]], ["ending": [["start": 1300, "end": 1310], ["start": 1340, "end": 1440]]])
        var back = one
        back.byHand = ["ending": []]
        XCTAssertFalse(back.isEmpty)
        XCTAssertNotEqual(back.key, one.key)
        XCTAssertNil(one.onlyOpening.byHand, "it doesn't wait for a third episode")
    }

    func testTheSameTimeSetAgainIsSentAgain() async {
        let inbox = Inbox(.accepted), share = OpeningShare(folder: folder, send: { await inbox.take($0) })
        var one = finding(), back = finding()
        (one.opening, back.opening) = (nil, nil)
        (one.byHand, back.byHand) = (["opening": [.init(start: 30, end: 120)]], ["opening": []])
        await share.add(one)
        await share.add(back)
        await share.add(one)
        let got = await inbox.got
        XCTAssertEqual(got.map(\.byHand), [one.byHand, back.byHand, one.byHand])
    }

    // MARK: A season without an opening

    func testASeasonWithoutAnOpeningIsSentAsOftenAsItChanges() async throws {
        let inbox = Inbox(.accepted), share = OpeningShare(folder: folder, send: { await inbox.take($0) })
        // Nothing about the file: it is about the season.
        let one = OpeningContribution(app: "1", show: "mal-1", season: 1, episode: 1, ids: [:], title: "A", duration: 1440, without: ["opening"])
        var back = one
        back.without = []
        XCTAssertFalse(one.isEmpty)
        XCTAssertFalse(back.isEmpty)
        XCTAssertNil(one.onlyOpening.without, "it doesn't wait for a third episode")
        let said = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(back)) as? [String: Any])
        XCTAssertEqual(said["without"] as? [String], [])
        await share.add(one)
        await share.add(back)
        await share.add(one)
        let got = await inbox.got
        XCTAssertEqual(got.map(\.without), [["opening"], [], ["opening"]])
    }

    func testAnEpisodeWithoutAnOpeningIsNotSentAsASeason() async throws {
        let inbox = Inbox(.accepted), share = OpeningShare(folder: folder, send: { await inbox.take($0) })
        var one = OpeningContribution(app: "1", show: "mal-1", season: 1, episode: 1, ids: [:], title: "A", duration: 1440)
        one.withoutEpisode = ["opening"]
        var back = one, season = one
        back.withoutEpisode = []
        (season.without, season.withoutEpisode) = (["opening"], nil)
        XCTAssertFalse(back.isEmpty)
        XCTAssertEqual(Set([one, back, season].map(\.key)).count, 3)
        await share.add(one)
        await share.add(back)
        await share.add(one)
        let got = await inbox.got
        XCTAssertEqual(got.map(\.withoutEpisode), [["opening"], [], ["opening"]])
        XCTAssertEqual(got.map(\.without), [nil, nil, nil])
    }

    func testOneViewerIsNotEnoughToStopAskingForAnOpening() throws {
        let read = { (json: String) in try JSONDecoder().decode(SharedOpenings.self, from: Data(json.utf8)) }
        let one = try read(#"{"format":1,"files":[],"openings":[],"without":{"1":1}}"#), nobody = try read(#"{"format":1,"files":[],"openings":[]}"#)
        XCTAssertFalse(SharedOpenings.isWithoutOpening(season: 1, episode: 1, in: [one, nobody]))
        XCTAssertTrue(SharedOpenings.isWithoutOpening(season: 1, episode: 1, in: [one, one]), "one with an account and one without")
        XCTAssertFalse(SharedOpenings.isWithoutOpening(season: 2, episode: 1, in: [one, one]))
        let known = try read(#"{"format":1,"files":[{"season":1,"episode":4,"duration":1440,"opening":{"start":30,"end":120}}],"openings":[]}"#)
        XCTAssertFalse(SharedOpenings.isWithoutOpening(season: 1, episode: 1, in: [one, one, known]), "somebody's episode has one")
    }

    func testAnEpisodeWithoutAnOpeningSaysNothingAboutTheOthers() throws {
        let read = { (json: String) in try JSONDecoder().decode(SharedOpenings.self, from: Data(json.utf8)) }
        let two = try read(#"{"format":1,"files":[],"openings":[],"without":{"1:1":2,"1:2":1,"1":1}}"#)
        let without = { (episode: Int, shared: [SharedOpenings]) in SharedOpenings.isWithoutOpening(season: 1, episode: episode, in: shared) }
        XCTAssertTrue(without(1, [two]))
        XCTAssertFalse(without(2, [two]), "one voice for the season and one for the episode can be the same viewer's")
        XCTAssertFalse(without(11, [two]))
        XCTAssertFalse(SharedOpenings.isWithoutOpening(season: 11, episode: 1, in: [two]))
        // The first episode often has none in a season with an opening.
        var others = SharedOpenings(openings: [.init(season: 1, sound: learned(4))])
        XCTAssertTrue(without(1, [two, others]))
        others.files = try read(#"{"format":1,"files":[{"season":1,"episode":1,"duration":1440,"opening":{"start":30,"end":120}}],"openings":[]}"#).files
        XCTAssertFalse(without(1, [two, others]))
    }

    /// The answers from before the others said so aren't good for a day, unless the season has its opening.
    func testWhatOthersSaidSinceIsHeardTheNextTime() async throws {
        let web = Site()
        _ = await database(web).both("tt1", season: 1)
        func age() throws {
            for name in ["tt1", "tt1.anonymous"] {
                let file = folder.appendingPathComponent("database/\(name).json").path
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -OpeningDatabase.maxAgeOfNothing - 5)], ofItemAtPath: file)
            }
        }
        try age()
        await web.put("/data/anonymous/tt1.json", Data(#"{"format":1,"files":[],"openings":[],"without":{"1":2}}"#.utf8))
        let film = await database(web).both("tt1", season: nil)
        XCTAssertFalse(SharedOpenings.isWithoutOpening(season: 1, episode: 1, in: film.map(\.shared)))
        let show = await database(web).both("tt1", season: 1)
        XCTAssertEqual(show.map(\.kind), [.accounts, .anonymous])
        XCTAssertTrue(SharedOpenings.isWithoutOpening(season: 1, episode: 1, in: show.map(\.shared)))
        var asked = await web.asked
        XCTAssertEqual(asked.count, 4)

        try age()
        await web.put("/data/shared/tt1.json", try JSONEncoder().encode(SharedOpenings(openings: [.init(season: 1, sound: learned(1))])))
        _ = await database(web).both("tt1", season: 1)
        asked = await web.asked
        XCTAssertEqual(asked.count, 5, "with an opening the other answer will do")
    }

    func testASeasonWithoutAnOpeningIsRemembered() throws {
        let settings = try XCTUnwrap(UserDefaults(suiteName: #function))
        settings.removePersistentDomain(forName: #function)
        WithoutOpening.set(true, for: "tt1:1", in: settings)
        WithoutOpening.set(true, for: "tt1:1", in: settings)
        WithoutOpening.set(true, for: "tt1:2", in: settings)
        XCTAssertEqual(WithoutOpening.load(from: settings), ["tt1:1", "tt1:2"])
        WithoutOpening.set(true, for: "tt1:1:1", in: settings)
        WithoutOpening.set(false, for: "tt1:1", in: settings)
        XCTAssertEqual(WithoutOpening.load(from: settings), ["tt1:2", "tt1:1:1"])
    }

    func testWhatOthersSetByHandIsReadWithItsScene() throws {
        let read = { (json: String) in try JSONDecoder().decode(SharedOpenings.File.self, from: Data(json.utf8)) }
        let episode = try read(#"{"season":1,"episode":2,"duration":1440,"opening":{"start":30,"end":120},"credits":{"rule":8,"parts":[{"start":1300,"end":1310},{"start":1340,"end":1440}]},"byHand":{"opening":1,"ending":2}}"#)
        let marks = episode.marks(isFilm: false, by: .anonymous)
        XCTAssertEqual(marks.map(\.type), ["intro", SkipInterval.creditsBeforeSceneType, "outro"])
        XCTAssertEqual(marks.map(\.startTime), [30, 1300, 1340])
        XCTAssertTrue(marks.allSatisfy(\.isByHand))
        XCTAssertEqual(marks.first?.sourceLabel, "By Hand")
        let recap = try read(#"{"season":1,"episode":2,"duration":1440,"opening":{"start":90,"end":180},"recap":{"start":5,"end":65},"byHand":{"recap":1}}"#).marks(isFilm: false, by: .accounts)
        XCTAssertEqual(recap.map(\.type), ["recap"])
        XCTAssertEqual(recap.map(\.endTime), [65])
        XCTAssertFalse(marks.contains { $0.isSameSong(as: recap[0]) }, "neither the opening nor the ending")
        XCTAssertTrue(recap[0].isSameSong(as: recap[0]))
        let film = try read(#"{"season":1,"episode":1,"duration":7000,"credits":{"rule":3,"parts":[{"start":6500,"end":7000}]},"byHand":{"credits":1}}"#)
        XCTAssertEqual(film.marks(isFilm: true, by: .accounts).map(\.type), ["movie-credits"])
        // Measured ones aren't, and neither is what can't be in the file.
        XCTAssertEqual(try read(#"{"season":1,"episode":2,"duration":1440,"opening":{"start":30,"end":120}}"#).marks(isFilm: false, by: .accounts), [])
        XCTAssertEqual(try read(#"{"season":1,"episode":2,"duration":100,"opening":{"start":30,"end":120},"byHand":{"opening":1}}"#).marks(isFilm: false, by: .accounts), [])
    }
}
