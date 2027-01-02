import AVFAudio
import AetherEngine
import XCTest
@testable import NuvioTV

final class AnimeThemesTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func theme(_ kind: AnimeTheme.Kind, _ name: String, _ episodes: [String]) -> AnimeTheme {
        AnimeTheme(kind: kind, link: URL(string: "https://a.animethemes.moe/\(name).ogg")!, episodes: episodes)
    }

    // MARK: Which episodes

    func testTheEpisodesOfATheme() {
        XCTAssertTrue(theme(.opening, "a", []).plays(in: 7))
        let halves = theme(.opening, "a", ["1-3, 5-6", "14-"])
        XCTAssertEqual((1...20).filter(halves.plays), [1, 2, 3, 5, 6] + Array(14...20))
        XCTAssertEqual((1...20).filter(theme(.ending, "a", ["8"]).plays), [8])
        XCTAssertFalse(theme(.ending, "a", ["?"]).plays(in: 1))
    }

    func testOnlyTheThemesOfTheEpisodeAreWanted() {
        let themes = [
            theme(.opening, "OP1", ["2-12"]), theme(.opening, "OP2", ["13-"]), theme(.ending, "ED1", ["1-"])
        ]
        XCTAssertEqual(AnimeThemes.wanted(themes, episode: 5, kind: .opening), [themes[0]])
        XCTAssertEqual(AnimeThemes.wanted(themes, episode: 13, kind: .opening), [themes[1]])
        XCTAssertEqual(AnimeThemes.wanted(themes, episode: 1, kind: .opening), [themes[0]])
        XCTAssertEqual(AnimeThemes.wanted(themes, episode: 1, kind: .ending), [themes[2]])
    }

    func testTheListIsAskedForAgainForANewOpeningSoonerThanOtherwise() {
        let now = Date(), saved = { (hours: Double) in
            AnimeThemes.Saved(asked: now.addingTimeInterval(-hours * 3600), themes: [self.theme(.opening, "OP1", ["1-12"])])
        }
        XCTAssertFalse(saved(24).isOutdated(for: 12, now: now))
        XCTAssertFalse(saved(1).isOutdated(for: 13, now: now))
        XCTAssertTrue(saved(24).isOutdated(for: 13, now: now))
        XCTAssertTrue(saved(24 * 8).isOutdated(for: 12, now: now))
        XCTAssertTrue(saved(-24).isOutdated(for: 12, now: now))
    }

    // MARK: The list

    private func entry(_ episodes: String?, _ link: String?) -> [String: Any] {
        let audio: Any = link.map { ["link": $0] as Any } ?? NSNull()
        return ["episodes": episodes ?? NSNull(), "videos": ["nodes": [["audio": audio]]]]
    }

    private func reply(_ themes: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["data": ["filterAnimeByExternalSite": [["themes": themes]]]])
    }

    func testTheListIsRead() throws {
        let one = "https://a.animethemes.moe/OP1.ogg", two = "https://a.animethemes.moe/ED1.ogg"
        let data = try reply([
            ["type": "OP", "group": NSNull(), "entries": [entry("1-6", one), entry("8", one), entry("9", nil)]],
            ["type": "OP", "group": ["name": "English dub"], "entries": [entry("1-", "https://a.animethemes.moe/Dub.ogg")]],
            ["type": "ED", "group": NSNull(), "entries": [entry(nil, two), entry("3", two)]],
            ["type": "IN", "group": NSNull(), "entries": [entry("1", one)]],
            ["type": "OP", "group": NSNull(), "entries": [entry("1", "https://example.com/OP.ogg"), entry("1", "http://a.animethemes.moe/OP.ogg")]]
        ])
        XCTAssertEqual(try AnimeThemes.themes(from: data), [theme(.opening, "OP1", ["1-6", "8"]), theme(.ending, "ED1", [])])
        XCTAssertEqual(try AnimeThemes.themes(from: reply([])), [])
        XCTAssertThrowsError(try AnimeThemes.themes(from: Data(#"{"errors":[]}"#.utf8)))
    }

    // MARK: With real sound

    private func melody(seconds: Double, seed: UInt64) -> [Float] {
        var state = seed
        func next(_ limit: UInt64) -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((state >> 33) % limit)
        }
        let rate = 48_000.0, note = Int(rate / 8)
        var samples = [Float](repeating: 0, count: Int(seconds * rate))
        for start in stride(from: 0, to: samples.count, by: note) {
            for _ in 0..<4 {
                let frequency = 200 * pow(2, next(4_800) / 1_200)
                for index in start..<min(start + note, samples.count) {
                    let time = Double(index - start) / rate
                    samples[index] += Float(0.15 * exp(-6 * time) * sin(2 * .pi * frequency * time))
                }
            }
        }
        return samples
    }

    private func buffer(_ samples: ArraySlice<Float>, channels: AVAudioChannelCount = 1) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: channels))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<Int(channels) {
            samples.withUnsafeBufferPointer { buffer.floatChannelData![channel].update(from: $0.baseAddress!, count: samples.count) }
        }
        return buffer
    }

    /// A sound file in stereo; what it is packed in makes no difference to the reading.
    private func file(_ samples: [Float]) throws -> Data {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(UUID().uuidString + ".caf")
        do {
            let sound = try buffer(samples[...], channels: 2)
            var settings = sound.format.settings
            settings[AVLinearPCMBitDepthKey] = 16
            settings[AVLinearPCMIsFloatKey] = false
            try AVAudioFile(forWriting: url, settings: settings).write(from: sound)
        }
        return try Data(contentsOf: url)
    }

    /// Answers like AnimeThemes and counts what it was asked for.
    private actor Server {
        var list: Data
        var sounds: [String: Data]
        private(set) var asked: [String] = []

        init(list: Data, sounds: [String: Data]) {
            self.list = list
            self.sounds = sounds
        }

        func answer(_ request: URLRequest) throws -> Data {
            let name = request.url == AnimeThemes.endpoint ? "graphql" : request.url?.lastPathComponent ?? ""
            asked.append(name)
            if name == "graphql" { return list }
            guard let sound = sounds[name] else { throw URLError(.badServerResponse) }
            return sound
        }
    }

    func testAnOpeningIsRecognizedInTheFirstEpisodeEvenFromItsMiddle() async throws {
        let opening = melody(seconds: 40, seed: 7), ending = melody(seconds: 30, seed: 8)
        let server = Server(
            list: try reply([
                ["type": "OP", "group": NSNull(), "entries": [entry("1-", "https://a.animethemes.moe/OP1.caf")]],
                ["type": "OP", "group": NSNull(), "entries": [entry("13-", "https://a.animethemes.moe/OP2.caf")]],
                ["type": "ED", "group": NSNull(), "entries": [entry("1-", "https://a.animethemes.moe/ED1.caf")]]
            ]),
            sounds: ["OP1.caf": try file(opening), "ED1.caf": try file(ending)]
        )
        let themes = AnimeThemes(folder: folder.appendingPathComponent("saved"), database: OpeningDatabase(site: nil), fetch: { try await server.answer($0) })
        let openings = await themes.references(malID: 1, episode: 1, kind: .opening)
        XCTAssertEqual(openings.count, 1)
        XCTAssertEqual(try XCTUnwrap(openings.first?.opening).end, 40, accuracy: 0.05)
        var asked = await server.asked
        XCTAssertEqual(asked, ["graphql", "OP1.caf"], "only what the episode needs")

        // Everything after that comes from the disk; the ending brings its own sound and the opening's.
        let again = AnimeThemes(folder: folder.appendingPathComponent("saved"), database: OpeningDatabase(site: nil), fetch: { try await server.answer($0) })
        let same = await again.references(malID: 1, episode: 2, kind: .opening)
        XCTAssertEqual(same, openings)
        let endings = await again.references(malID: 1, episode: 2, kind: .ending)
        XCTAssertEqual(endings.count, 2)
        asked = await server.asked
        XCTAssertEqual(asked, ["graphql", "OP1.caf", "ED1.caf"])

        // The listening began before the download was here, and with the opening's fifteenth second.
        let found = expectation(description: "found")
        let listener = OpeningListener(episode: 1, others: []) { opening, _ in
            XCTAssertEqual(opening.start, 5, accuracy: 0.5)
            XCTAssertEqual(opening.end, 45, accuracy: 0.5)
            found.fulfill()
        }
        let episode = melody(seconds: 5, seed: 1) + opening + melody(seconds: 10, seed: 2)
        for start in stride(from: 15 * 48_000, to: 40 * 48_000, by: 4_800) {
            if start == 20 * 48_000 { await listener.add(openings) }
            await listener.hear(AudioTapBuffer(buffer: try buffer(episode[start..<start + 4_800]), sourceTime: Double(start) / 48_000))
        }
        await fulfillment(of: [found], timeout: 5)
    }

    func testWithoutAnAnswerNothingIsCompared() async {
        let themes = AnimeThemes(folder: folder, database: OpeningDatabase(site: nil), fetch: { _ in throw URLError(.notConnectedToInternet) })
        let none = await themes.references(malID: 1, episode: 1, kind: .opening)
        XCTAssertEqual(none, [])
    }

    func testDistanceAndFallbackThemesOrderNearestFirstAndRespectLimit() {
        let op1 = theme(.opening, "OP1", ["1-12"])
        let op2 = theme(.opening, "OP2", ["13-24"])
        let op3 = theme(.opening, "OP3", ["25-36"])
        let op4 = theme(.opening, "OP4", ["37-48"])
        let op5 = theme(.opening, "OP5", ["49-60"])
        let op6 = theme(.opening, "OP6", ["61-72"])
        let ed1 = theme(.ending, "ED1", ["1-72"])
        let all = [op1, op2, op3, op4, op5, op6, ed1]

        XCTAssertEqual(op2.distance(to: 15), 0)
        XCTAssertEqual(op2.distance(to: 10), 3)
        XCTAssertEqual(op2.distance(to: 30), 6)
        XCTAssertEqual(theme(.opening, "open", []).distance(to: 99), 0)
        XCTAssertEqual(theme(.opening, "bad", ["?"]).distance(to: 5), .max)

        let wanted = AnimeThemes.wanted(all, episode: 26, kind: .opening)
        XCTAssertEqual(wanted, [op3])
        let fallbacks = AnimeThemes.fallbacks(all, episode: 26, kind: .opening, excluding: wanted)
        XCTAssertEqual(fallbacks, [op2, op4, op1, op5])
        XCTAssertEqual(fallbacks.count, AnimeThemes.maxFallbackThemes)
    }

    func testCachedOtherEpisodeThemesAreReturnedAsFallbacksWithoutDownloading() async throws {
        let op1 = melody(seconds: 30, seed: 11)
        let op2 = melody(seconds: 30, seed: 22)
        let server = Server(
            list: try reply([
                ["type": "OP", "group": NSNull(), "entries": [entry("1-12", "https://a.animethemes.moe/OP1.caf")]],
                ["type": "OP", "group": NSNull(), "entries": [entry("13-24", "https://a.animethemes.moe/OP2.caf")]],
                ["type": "OP", "group": NSNull(), "entries": [entry("25-36", "https://a.animethemes.moe/OP3.caf")]]
            ]),
            sounds: ["OP1.caf": try file(op1), "OP2.caf": try file(op2)]
        )
        let themes = AnimeThemes(folder: folder.appendingPathComponent("saved"), database: OpeningDatabase(site: nil), fetch: { try await server.answer($0) })
        // Cache OP1 via episode 1; OP2 and OP3 are not downloaded.
        let ep1 = await themes.references(malID: 9, episode: 1, kind: .opening)
        XCTAssertEqual(ep1.count, 1)
        XCTAssertNil(ep1.first?.isOtherEpisodeTheme)
        var asked = await server.asked
        XCTAssertEqual(asked, ["graphql", "OP1.caf"])

        // Episode 14 downloads OP2 (wanted), returns cached OP1 as fallback, and does NOT download OP3.
        let ep14 = await themes.references(malID: 9, episode: 14, kind: .opening)
        XCTAssertEqual(ep14.count, 2)
        XCTAssertNil(ep14[0].isOtherEpisodeTheme)
        XCTAssertEqual(ep14[1].isOtherEpisodeTheme, true)
        asked = await server.asked
        XCTAssertEqual(asked, ["graphql", "OP1.caf", "OP2.caf"])
    }
}
