import XCTest
@testable import NuvioTV

final class FilmCreditsTests: XCTestCase {
    private typealias Part = FilmCredits.Part

    /// What a made-up film shows. All names are invented.
    private enum Shot {
        case scene, nightScene, black, card, scroll, webPage, subtitles, namesOverScene, colourCard, colourName, otherName, czechCard, sign, shelves

        func picture(at time: Double) -> CreditsPicture {
            switch self {
            case .scene: .init(time: time, rows: 0, count: 0, top: 0, dark: 0.3, flat: 0.35, text: "")
            case .nightScene: .init(time: time, rows: 0, count: 0, top: 0, dark: 0.93, flat: 0.9, text: "")
            case .black: .init(time: time, rows: 0, count: 0, top: 0, dark: 1, flat: 1, text: "")
            case .card: .init(time: time, rows: 2, count: 2, top: 0.55, dark: 0.98, flat: 0.98, text: "Directed by / Ada Example")
            case .scroll: .init(
                time: time, rows: 14, count: 28, top: 0.97, dark: 0.88, flat: 0.88,
                text: "Gaffer / Ben Sample / Best Boy / Cleo Madeup / Location Manager / Dan Invented / Sound Mixer / Eve Nobody"
            )
            case .webPage: .init(
                time: time, rows: 12, count: 20, top: 0.95, dark: 0.02, flat: 0.8, text: "Weather / Sports / Local news / Sign in / Older posts"
            )
            case .subtitles: .init(time: time, rows: 2, count: 2, top: 0.16, dark: 0.3, flat: 0.35, text: "Where were you / the whole evening?")
            // As read from a real film: the letters stand wide apart on a bright plain colour.
            case .colourCard: .init(
                time: time, rows: 3, count: 3, top: 0.44, dark: 0.11, flat: 0.84, text: "PRO DUCTION DE SIGN ER / HANA SAMPLE / RODUCTION DE SIGNER"
            )
            case .colourName: .init(time: time, rows: 1, count: 1, top: 0.5, dark: 0.11, flat: 0.65, text: "IVO MADEUP")
            case .otherName: .init(time: time, rows: 1, count: 1, top: 0.5, dark: 0.11, flat: 0.65, text: "RUTH PRETEND")
            case .czechCard: .init(time: time, rows: 2, count: 2, top: 0.5, dark: 0.2, flat: 0.4, text: "Střih / Jana Vymyšlená")
            case .sign: .init(time: time, rows: 1, count: 1, top: 0.5, dark: 0.02, flat: 0.95, text: "CHAPTER FIVE")
            // Packets in a shop: as much to read as in a list, and here and there two words look like a name.
            case .shelves: .init(
                time: time, rows: 9, count: 9, top: 0.9, dark: 0.2, flat: 0.3,
                text: "CEREAL / Honey Not. / 3 / OATMEAL / LOWER CHOLESTEROL / GF / the best start / AWNY / 439"
            )
            case .namesOverScene: .init(
                time: time, rows: 4, count: 4, top: 0.7, dark: 0.02, flat: 0.3, text: "Music by / Finn Pretend / Costumes / Gia Fiction"
            )
            }
        }
    }

    /// Gives the nearest keyframe before the asked time, as the player does.
    private actor Film {
        let duration: Double
        private let keyframes: [CreditsPicture]
        private let failing: @Sendable (Int) -> Bool
        private(set) var asked: [Double] = []

        /// `shots` are the film's parts with the time each begins at. `failing` tells which looks (from 0) give nothing.
        init(
            _ duration: Double, every gap: Double = 2, _ shots: [(from: Double, shot: Shot)],
            failing: @escaping @Sendable (Int) -> Bool = { _ in false }
        ) {
            self.duration = duration
            self.failing = failing
            keyframes = stride(from: 0, to: duration, by: gap).map { time in
                (shots.last { $0.from <= time }?.shot ?? .scene).picture(at: time)
            }
        }

        func look(at time: Double) -> CreditsPicture? {
            asked.append(time)
            return failing(asked.count - 1) ? nil : keyframes.last { $0.time <= time }
        }

        func parts() -> [Part] { FilmCredits.parts(in: keyframes, duration: duration) }
    }

    private func search(_ film: Film, earliest: Double = 0) async -> FilmCredits.Result? {
        await FilmCredits.search(duration: film.duration, earliest: earliest) { await film.look(at: $0) }
    }

    /// Finds them with few pictures, and never asks twice for the same time.
    private func assertFinds(
        _ expected: [Part], in film: Film, within accuracy: Double = 4, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let found = await search(film)
        let result = try XCTUnwrap(found, file: file, line: line)
        XCTAssertEqual(result.parts.count, expected.count, "\(result.parts)", file: file, line: line)
        for (part, expected) in zip(result.parts, expected) {
            XCTAssertEqual(part.start, expected.start, accuracy: accuracy, file: file, line: line)
            XCTAssertEqual(part.end, expected.end, accuracy: accuracy, file: file, line: line)
        }
        let asked = await film.asked
        XCTAssertEqual(Set(asked).count, asked.count, file: file, line: line)
        XCTAssertLessThanOrEqual(result.looked, asked.count, file: file, line: line)
    }

    // MARK: Finding them

    func testCardsOnBlackAndTheScrollAfterThemAreOnePart() async throws {
        let film = Film(1200, [(0, .scene), (1000, .card), (1040, .scroll)])
        try await assertFinds([Part(start: 1000, end: 1200)], in: film)
        let looks = await film.asked.count
        XCTAssertLessThan(looks, 45)
    }

    func testASceneAfterTheCreditsIsNotPartOfThem() async throws {
        try await assertFinds(
            [Part(start: 900, end: 1160)], in: Film(1200, [(0, .scene), (900, .card), (930, .scroll), (1160, .scene)])
        )
    }

    func testNamesOverALightMovingPictureAreFound() async throws {
        try await assertFinds([Part(start: 1080, end: 1200)], in: Film(1200, [(0, .scene), (1080, .namesOverScene)]))
    }

    func testColouredCardsBeforeTheScrollBelongToTheCredits() async throws {
        let film = Film(1200, [
            (0, .scene), (1000, .colourCard), (1012, .colourName), (1030, .scene), (1036, .colourCard), (1050, .colourName),
            (1066, .colourCard), (1080, .scroll),
        ])
        try await assertFinds([Part(start: 1000, end: 1200)], in: film)
    }

    func testNamesAloneBeforeTheFirstSureCardBelongToTheCredits() async throws {
        // Two of the actors, then who did what. One name alone may be a sign in the last scene.
        let film = Film(1200, [(0, .scene), (1000, .colourName), (1012, .otherName), (1024, .colourCard), (1040, .scroll)])
        try await assertFinds([Part(start: 1000, end: 1200)], in: film)
        try await assertFinds([Part(start: 1024, end: 1200)], in: Film(1200, [(0, .scene), (1012, .sign), (1024, .colourCard), (1040, .scroll)]))
    }

    // MARK: A chapter that stands too late

    private func crew(_ time: Double) -> CreditsPicture {
        let cards = ["Unit Production Manager / Ada Example", "First Assistant Director / Ben Sample", "Second Assistant Director / Cleo Madeup", "Sound Mixer / Eve Nobody"]
        return .init(time: time, rows: 2, count: 2, top: 0.55, dark: 0.99, flat: 0.99, text: cards[Int(time / 4) % cards.count])
    }

    private func beginning(ofChapter told: Double, every gap: Double = 2, isExact: Bool = false, _ film: @escaping @Sendable (Double) -> CreditsPicture?) async -> Double? {
        let between: (@Sendable (Double) async -> CreditsPicture?)? = isExact ? { film($0) } : nil
        return await FilmCredits.beginning(ofChapter: told, between: between) { film(($0 / gap).rounded(.down) * gap) }
    }

    func testAChapterAFewCardsLateBeginsWithTheFirstCard() async throws {
        let crew = crew
        let film: @Sendable (Double) -> CreditsPicture? = { $0 < 1895 ? Shot.scene.picture(at: $0) : Int($0) % 7 == 0 ? Shot.black.picture(at: $0) : crew($0) }
        let found = await beginning(ofChapter: 1903.5, film)
        XCTAssertEqual(try XCTUnwrap(found), 1895, accuracy: 3)
        // Only every ten seconds a picture stands alone.
        let sparse = await beginning(ofChapter: 1903.5, every: 10, isExact: true, film)
        XCTAssertEqual(try XCTUnwrap(sparse), 1895, accuracy: 4)
        // Nobody knows what is between those without the exact ones.
        let unsure = await beginning(ofChapter: 1903.5, every: 10, film)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(unsure), 1895)
    }

    func testAChapterStaysWhereNoCardLeadsUpToIt() async {
        let crew = crew
        func stays(_ before: @escaping @Sendable (Double) -> CreditsPicture, line: UInt = #line) async {
            let found = await beginning(ofChapter: 1900) { $0 < 1900 ? before($0) : crew($0) }
            XCTAssertEqual(found, 1900, line: line)
        }
        await stays { Shot.scene.picture(at: $0) }
        // The last words may be said on black, and names stand in a scene as well.
        await stays { $0 < 1888 ? Shot.scene.picture(at: $0) : Shot.black.picture(at: $0) }
        await stays { Shot.nightScene.picture(at: $0) }
        await stays { $0 < 1880 ? Shot.scene.picture(at: $0) : Shot.namesOverScene.picture(at: $0) }
        // What became of everybody.
        await stays {
            $0 < 1880 ? Shot.scene.picture(at: $0)
                : .init(time: $0, rows: 3, count: 3, top: 0.6, dark: 0.98, flat: 0.98, text: "Ada Example was released in 1981. / She lives in a small town / and never spoke of it again.")
        }
        // An anime's ending is drawn.
        let drawn = await beginning(ofChapter: 1300) { $0 < 1298 ? Shot.scene.picture(at: $0) : $0 < 1300 ? Shot.black.picture(at: $0) : Shot.namesOverScene.picture(at: $0) }
        XCTAssertEqual(drawn, 1300)
    }

    func testAChapterNeedsFewPictures() async {
        let film = Film(2000, [(0, .scene), (1900, .card), (1930, .scroll)])
        let found = await FilmCredits.beginning(ofChapter: 1900) { await film.look(at: $0) }
        XCTAssertEqual(found, 1900)
        let looks = await film.asked.count
        XCTAssertLessThan(looks, 6)
        let none = Film(2000, [(0, .scene)], failing: { _ in true })
        let nothing = await FilmCredits.beginning(ofChapter: 1900) { await none.look(at: $0) }
        XCTAssertNil(nothing)
    }

    func testAnotherViewersTimeIsTakenForTheSameChapterOnly() {
        XCTAssertEqual(FilmCredits.chapter(1903.45, from: 1895.9), .init(told: 1903.45, start: 1895.9))
        XCTAssertEqual(FilmCredits.chapter(1903.45, from: 1902.5), .init(told: 1903.45, start: 1903.45), "the chapter is right")
        XCTAssertEqual(FilmCredits.chapter(1903.45, from: 1904), .init(told: 1903.45, start: 1903.45))
        XCTAssertNil(FilmCredits.chapter(1903.45, from: 1750))
        XCTAssertNil(FilmCredits.chapter(1903.45, from: 1950))
    }

    // MARK: Cards of the stars before the long list

    /// What a film shows at a second: its last three minutes are a list that begins with the crew, at 5800.
    private func beforeTheList(_ time: Double, _ card: (Double) -> CreditsPicture?) -> CreditsPicture {
        if time >= 5800 {
            return .init(time: time, rows: 9, count: 12, top: 0.9, dark: 0.98, flat: 0.98,
                         text: "Unit Production Manager / Ben Sample / First Assistant Director / Cleo Madeup / Sound Mixer / Eve Nobody")
        }
        return card(time) ?? Shot.scene.picture(at: time)
    }

    private static let stars = [
        "ADA / EXAMPLE", "BRUNO / SAMPLE", "CLEO / MADEUP", "DOROTA / INVENTED", "EMIL / PRETEND", "FLORA / FICTION",
        "GUSTAV / NOBODY", "HANNA / UNREAL", "IGOR / IMAGINED", "JUDITH / SUPPOSED",
    ]

    /// Each star for four seconds, then the picture alone for three.
    private func star(at time: Double, from start: Double, until end: Double) -> CreditsPicture? {
        guard time >= start, time < end, (time - start).truncatingRemainder(dividingBy: 7) < 4 else { return nil }
        let text = Self.stars[Int((time - start) / 7) % Self.stars.count]
        return .init(time: time, rows: 2, count: 2, top: 0.55, dark: 0.2, flat: 0.3, text: text)
    }

    func testTheStarsBeforeASceneAndTheListAreAPartOfTheirOwn() async throws {
        let film: @Sendable (Double) -> CreditsPicture = { time in self.beforeTheList(time) { self.star(at: $0, from: 5670, until: 5738) } }
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { film(($0 / 2).rounded(.down) * 2) }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 2, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5670, accuracy: 5)
        XCTAssertEqual(try XCTUnwrap(parts.first).end, 5738, accuracy: 6)
        XCTAssertEqual(try XCTUnwrap(parts.last).start, 5800, accuracy: 4)
    }

    func testTheStarsRightBeforeTheListBelongToIt() async throws {
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            return self.beforeTheList(time) { self.star(at: $0, from: 5730, until: 5800) }
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5730, accuracy: 5)
    }

    func testACardWithAJobIsNoStray() async throws {
        // Twenty seconds between the last star and the editor, who comes right before the list, and between the writer
        // and the first star.
        let cards: [(Double, String)] = [
            (5700, "SCREENPLAY BY / ADA EXAMPLE"), (5724, "BRUNO / SAMPLE"), (5732, "CLEO / MADEUP"), (5740, "DOROTA / INVENTED"),
            (5748, "EMIL / PRETEND"), (5770, "EDITED BY / FLORA FICTION"),
        ]
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            if time >= 5780, time < 5800 { return Shot.colourCard.picture(at: time) }
            return self.beforeTheList(time) { time in
                cards.first { time >= $0.0 && time < $0.0 + 4 }.map { .init(time: time, rows: 2, count: 2, top: 0.55, dark: 0.2, flat: 0.3, text: $0.1) }
            }
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5700, accuracy: 5)
    }

    func testDrawingsWithoutANameBetweenTwoRowsOfCardsAreNoScene() async throws {
        // Who made it, the same person twice, one of them in one piece with the job. Then drawings alone, then the stars.
        let makers = ["DIRECTED BY / ADA EXAMPLE", "STORY BY / ADA EXAMPLE & BRUNO SAMPLE", "PRODUCED BY CLEO MADEUP", "EXECUTIVE PRODUCERS / DOROTA INVENTED"]
        func starts(rest: Double) async throws -> [Double] {
            let first = 5680 - rest - 36
            let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
                let time = (second / 2).rounded(.down) * 2
                return self.beforeTheList(time) { time in
                    let turn = Int(((time - first) / 9).rounded(.down))
                    guard makers.indices.contains(turn), time - first < Double(turn) * 9 + 7 else { return self.star(at: time, from: 5680, until: 5750) }
                    return .init(time: time, rows: 2, count: 2, top: 0.5, dark: 0.3, flat: 0.3, text: makers[turn])
                }
            }
            return try XCTUnwrap(result?.parts).map(\.start)
        }
        let short = try await starts(rest: 40)
        XCTAssertEqual(short.count, 2, "\(short)")
        XCTAssertEqual(try XCTUnwrap(short.first), 5604, accuracy: 5)
        // Something else may lie between them: the stars are still found.
        let long = try await starts(rest: 70)
        XCTAssertTrue(long.contains { abs($0 - 5680) <= 5 }, "\(long)")
    }

    func testPicturesBetweenAreOnlyAskedForAroundCardsAndBorders() async throws {
        // A picture stands alone every 15 seconds, and only two of them have a star on them.
        final class Asked: @unchecked Sendable { let lock = NSLock(); var times: [Double] = [] }
        func search(_ start: Double, _ asked: Asked) async -> FilmCredits.Result? {
            let film: @Sendable (Double) -> CreditsPicture = { time in self.beforeTheList(time) { self.star(at: $0, from: start, until: start + 68) } }
            return await FilmCredits.search(duration: 6000, earliest: 3600, between: { time in
                asked.lock.withLock { asked.times.append(time) }
                return film(time)
            }, look: { film(($0 / 15).rounded(.down) * 15) })
        }
        let asked = Asked()
        let found = await search(5670, asked)
        let parts = try XCTUnwrap(found?.parts)
        XCTAssertEqual(parts.count, 2, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5670, accuracy: 5)
        XCTAssertFalse(asked.times.isEmpty)
        XCTAssertLessThan(asked.times.count, 45)
        XCTAssertTrue(asked.times.allSatisfy { $0 > 5640 && $0 < 5806 }, "\(asked.times.sorted())")

        let none = Asked()
        let without = await search(0, none)
        XCTAssertEqual(without?.parts.count, 1)
        XCTAssertTrue(none.times.count <= FilmCredits.mostHalvings && none.times.allSatisfy { abs($0 - 5800) < 15 }, "\(none.times)")
    }

    func testBordersBetweenTwoPicturesFarApartAreFoundExactly() async throws {
        // A picture stands alone every 20 seconds; the credits begin at 5688 and a scene follows them at 5931.
        let film: @Sendable (Double) -> CreditsPicture = { (($0 >= 5688 && $0 < 5700 ? Shot.card : $0 >= 5700 && $0 < 5931 ? .scroll : .scene)).picture(at: $0) }
        let result = await FilmCredits.search(duration: 6000, earliest: 3600, between: { film($0) }, look: { film(($0 / 20).rounded(.down) * 20) })
        let part = try XCTUnwrap(result?.parts.first)
        XCTAssertEqual(part.start, 5688, accuracy: 4)
        XCTAssertEqual(part.end, 5931, accuracy: 4)
        // Without them it is as good as the file's own pictures.
        let rough = await FilmCredits.search(duration: 6000, earliest: 3600) { film(($0 / 20).rounded(.down) * 20) }
        XCTAssertEqual(rough?.parts.first?.start, 5700)
    }

    func testSignsInTheLastScenesAreNotTheStars() async throws {
        // A grave, a door, the name of a town, with half a minute between them.
        let signs: [(Double, String)] = [(5600, "ADA EXAMPLE / 1931"), (5630, "Bruno Sample / Doctor"), (5662, "New Madeup City"), (5690, "ADA EXAMPLE / 1931"), (5720, "Two Years Later"), (5752, "Cleo Madeup"), (5776, "Hotel Invented")]
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            return self.beforeTheList(time) { time in
                signs.first { time >= $0.0 && time < $0.0 + 6 }.map { .init(time: time, rows: 2, count: 2, top: 0.55, dark: 0.2, flat: 0.3, text: $0.1) }
            }
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4)
    }

    func testAShopFrontBeforeTheCreditsIsNoPartOfThem() async throws {
        // Ten rows, for twelve seconds, forty seconds before the list.
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            if time >= 5700, time < 5748 { return Shot.black.picture(at: time) }
            return self.beforeTheList(time) { time in
                time < 5748 || time >= 5760 ? nil : .init(
                    time: time, rows: 10, count: 10, top: 0.9, dark: 0.42, flat: 0.5,
                    text: "13 / MADEUP / INVENTED GROCERY / FRESH BREAD * CAKES / HOT COFFEE * COLD DRINKS / OPEN ALL NIGHT / MADEUP CITY / FRUIT / FLOWERS / ICE"
                )
            }
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4)
    }

    func testWhatBecameOfThemStillBelongsToTheFilm() async throws {
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            return self.beforeTheList(time) { time in
                time < 5776 ? nil : .init(
                    time: time, rows: 3, count: 3, top: 0.6, dark: 1, flat: 1,
                    text: "Ada Example still lives in the same house / and says that she has never been on a boat / since that summer."
                )
            }
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4)
    }

    /// The parts of a film with a picture every `gap` seconds and the list from 5800 on. `exact` gives those between as well.
    private func parts(every gap: Double = 2, exact: Bool = false, _ card: @escaping (Double) -> CreditsPicture?) async throws -> [Part] {
        let film: @Sendable (Double) -> CreditsPicture = { self.beforeTheList($0, card) }
        let between: (@Sendable (Double) async -> CreditsPicture?)? = exact ? { film($0) } : nil
        let result = await FilmCredits.search(duration: 6000, earliest: 3600, between: between) { film(($0 / gap).rounded(.down) * gap) }
        return try XCTUnwrap(result?.parts)
    }

    func testALongEpilogueStillBelongsToTheFilm() async throws {
        let sentences = [
            "The money that her neighbours had collected / paid for all of it.", "In the end he sold the house / and moved to the coast.",
            "Two years later she learned to swim.", "The boat was never found / and nobody asked for it.",
        ]
        let parts = try await parts { time in
            guard time >= 5664, (time - 5664).truncatingRemainder(dividingBy: 12) < 8 else { return time >= 5664 ? Shot.black.picture(at: time) : nil }
            return .init(time: time, rows: 2, count: 2, top: 0.5, dark: 1, flat: 1, text: sentences[Int((time - 5664) / 12) % 4])
        }
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4)
    }

    func testAForeignCardOfTheDirectorBeforeALongerOneIsTheStart() async throws {
        let parts = try await parts { time in
            time < 5764 ? nil : .init(time: time, rows: 2, count: 2, top: 0.5, dark: time < 5772 ? 1 : 0.95, flat: 1,
                                      text: time < 5772 ? "Un film de Ada Example" : "Écrit par / Ada Example et Bruno de Sample")
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5764, accuracy: 4, "\(parts)")
    }

    func testCardsWithTheJobAndTheNameInOneLineBelongToTheCredits() async throws {
        let lines = [
            "escrita y dirigida por ADA EXAMPLE", "dirección de fotografía BRUNO SAMPLE", "producida por CLEO MADEUP",
            "sonido directo DOROTA INVENTED", "vestuario EMIL PRETEND", "montaje de FLORA FICTION",
        ]
        let parts = try await parts { time in
            time < 5764 ? nil : .init(time: time, rows: 1, count: 1, top: 0.5, dark: 0.11, flat: 0.86, text: lines[Int((time - 5764) / 6) % 6])
        }
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5764, accuracy: 5)
    }

    func testALineOfAPoemStillBelongsToTheFilm() async throws {
        // The second one is where a sentence over several pictures begins.
        for line in ["Leave the door open for us", "During the long winter,", "In 1994, she left her old home. / QUEEN"] {
            let parts = try await parts { time in
                time < 5764 ? nil : time < 5776 ? .init(time: time, rows: 1, count: 1, top: 0.5, dark: 1, flat: 1, text: line) : Shot.black.picture(at: time)
            }
            XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(line): \(parts)")
        }
    }

    func testAListThatBeginsOverTheLastSceneIsFoundFromItsBeginning() async throws {
        // Most of them in one piece with the part in small letters: hardly anything there looks like a name.
        let who = ["baker", "miller", "sailor", "neighbour", "teacher", "gardener", "driver", "doctor", "singer", "painter"]
        let lines = zip(who, Self.stars).map { "\($0)\($0 == "driver" ? " / " : " ")\($1.replacingOccurrences(of: " / ", with: " "))" }
        let parts = try await parts { time in
            guard time >= 5780 else { return nil }
            let first = Int((time - 5780) / 4)
            return .init(time: time, rows: 10, count: 10, top: 0.93, dark: time < 5788 ? 0.15 : 0.95, flat: 0.5,
                         text: (first..<first + 10).map { lines[$0 % lines.count] }.joined(separator: CreditsPicture.between))
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5780, accuracy: 4, "\(parts)")
    }

    func testPostersInTheLastSceneAreNotTheStars() async throws {
        let posters = ["KRAM / PRENTIS / NEWS", "DOVGLA / SANSE / ODIS / 24 / NEWS", "PUNNE / OXFO / LWATSW / 1", "KRAMPL / PRESI / DENT / 4 / MORE", "TWENS / UGLAS / OLD / 7", "BRIDG / ONWA / SPAZ / 11"]
        let parts = try await parts { time in
            guard time >= 5690, time < 5732, (time - 5690).truncatingRemainder(dividingBy: 7) < 4 else { return nil }
            return .init(time: time, rows: 4, count: 4, top: 0.7, dark: 0.2, flat: 0.3, text: posters[Int((time - 5690) / 7)])
        }
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4)
    }

    func testTheStarsOverDrawingsBetweenTwoPartsAreNoScene() async throws {
        let parts = try await parts { time in
            if time >= 5650, time < 5690 { return Shot.namesOverScene.picture(at: time) }
            // Each of them for three seconds of fourteen.
            let turn = Int((time - 5696) / 14)
            guard time >= 5696, time < 5794, time - 5696 - Double(turn) * 14 < 3 else { return nil }
            return .init(time: time, rows: 1, count: 1, top: 0.5, dark: 0.2, flat: 0.3, text: Self.stars[turn].replacingOccurrences(of: " / ", with: " "))
        }
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5650, accuracy: 4)
    }

    func testSeveralStarsAtOnceBetweenTwoPartsAreNoScene() async throws {
        // Like at the end of an animated film: two to five of them next to each other over the dancing crowd.
        let cast = ["ADA / EXAMPLE / BRUNO / SAMPLE", "CLEO / MADEUP / Partnerships / DOROTA / INVENTED", "EMIL / PRETEND / FLORA",
                    "GUSTAV / NOBODY / HANNA / UNREAL / IGOR / IMAGINED", "ADAM / FAKED / BELA / UNTRUE / CYRIL / DREAMT / DITA / NOVEL / EDA / LEGEND"]
        let parts = try await parts { time in
            if time >= 5650, time < 5738 { return Shot.namesOverScene.picture(at: time) }
            // Each for five seconds of nine.
            let turn = Int((time - 5742) / 9)
            guard time >= 5742, cast.indices.contains(turn), time - 5742 - Double(turn) * 9 < 5 else { return nil }
            let text = cast[turn], count = text.components(separatedBy: " / ").count
            return .init(time: time, rows: 4, count: count, top: 0.6, dark: 0.4, flat: 0.3, text: text)
        }
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5650, accuracy: 4)
    }

    func testClosingWordsAmongTheTitleInManyLanguagesAreTheFilm() async throws {
        // The title stands around the sentences in every language, so most of the picture looks like names.
        let told = ["Their courage helped to start a movement,", "and changes in the law came the year after.", "The two of them still work for the same paper."]
        let parts = try await parts { time in
            let turn = Int((time - 5752) / 12)
            guard time >= 5752 else { return nil }
            guard told.indices.contains(turn) else { return Shot.black.picture(at: time) }
            let titles = ["WE TOLD", "WIR SAGTEN", "NOI DICEMMO", "WE TOLD", "MY RIEKLI", "VI SAGDE", "NOSOTRAS DIJIMOS", "NOUS DISIONS", "WE TOLD"]
            return .init(time: time, rows: 9, count: 10, top: 0.9, dark: 0.95, flat: 0.97, text: (titles + [told[turn]]).joined(separator: " / "))
        }
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertGreaterThan(try XCTUnwrap(parts.first).start, 5784, "\(parts)")
    }

    func testCardsBetweenBlackPicturesAreFound() async throws {
        // The file's own pictures, every eight seconds, are black where one card has gone and the next one isn't there yet.
        // With two short cards in that time it is black halfway as well.
        let makers = ["EDITED BY / ADA EXAMPLE", "MUSIC BY / BRUNO SAMPLE", "COSTUMES BY / CLEO MADEUP", "CASTING BY / DOROTA INVENTED", "PRODUCED BY / EMIL PRETEND"]
        for turn in [8.0, 4] {
            let card: (Double) -> CreditsPicture? = { time in
                guard time >= 5752 else { return nil }
                let within = (time - 5752).truncatingRemainder(dividingBy: turn)
                guard within > 1, within < turn - 1 else { return Shot.black.picture(at: time) }
                return .init(time: time, rows: 2, count: 2, top: 0.5, dark: 0.98, flat: 0.98, text: makers[Int((time - 5752) / turn) % 5])
            }
            let rough = try await parts(every: 8, card), exact = try await parts(every: 8, exact: true, card)
            XCTAssertEqual(try XCTUnwrap(rough.first).start, 5800, accuracy: 4)
            XCTAssertEqual(try XCTUnwrap(exact.first).start, 5752, accuracy: 6, "\(turn) \(exact)")
        }
    }

    func testAChineseStreetIsNotCredits() async throws {
        let signs = ["一不 / 有保保電呢 / 網綠參", "採網呢 / 影像走油", "對布妳琢網呢 / 永張", "綢美華元 / 多士 / YUAN", "行當典通寶"]
        let parts = try await parts { time in
            guard time >= 5700, time < 5740 else { return nil }
            return .init(time: time, rows: 3, count: 3, top: 0.7, dark: 0.2, flat: 0.3, text: signs[Int((time - 5700) / 8)])
        }
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4)
    }

    func testATextThatComesBackIsNoCard() async throws {
        // A shirt, seen now and then for half a minute, right before the first card.
        let shirt = ["SOMEBODY / ATE MY / LUNCH TODAY", "SOMEBODY / ATE NY / LUNCH TOD", "SOMEBODY / ATE MY / LUNCH TODAX"]
        let parts = try await parts { time in
            guard time >= 5764, time < 5796 else { return nil }
            let turn = Int((time - 5764) / 10)
            return time - 5764 - Double(turn) * 10 < 3 ? .init(time: time, rows: 3, count: 3, top: 0.6, dark: 0.08, flat: 0.2, text: shirt[turn % 3]) : nil
        }
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4)
    }

    func testAShortStatementBeforeTheSentencesBelongsToThem() async throws {
        let parts = try await parts { time in
            guard time >= 5768 else { return nil }
            let text = time < 5776 ? "Ada Example died aged 90" : "After that summer nobody went to the island / and the boats stayed in the harbour."
            return .init(time: time, rows: 2, count: 2, top: 0.6, dark: 0.96, flat: 1, text: text)
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testChineseSentencesStillBelongToTheFilm() async throws {
        let parts = try await parts { time in
            time < 5764 ? nil : .init(
                time: time, rows: 3, count: 3, top: 0.65, dark: 0.25, flat: 0.4, text: time < 5782 ? "那年夏天以後， / 島上再也沒有人居住， / 只剩下幾條舊船。" : "很多年以後， / 他們回到了那個小港口。"
            )
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testASignRightBeforeTheDirectorIsNotTheStart() async throws {
        // A van can be read for fourteen seconds. Then cards over pictures, and a scene before the list.
        let cards = ["DIRECTED BY / ADA EXAMPLE", "WRITTEN BY / BRUNO SAMPLE", "PRODUCED BY / CLEO MADEUP", "EDITED BY / DOROTA INVENTED", "MUSIC BY / EMIL PRETEND"]
        let parts = try await parts { time in
            let turn = Int(((time - 5704) / 9).rounded(.down))
            guard time >= 5690, turn < 5, turn < 0 || time - 5704 - Double(turn) * 9 < 6 else { return nil }
            return .init(time: time, rows: 2, count: 2, top: 0.5, dark: 0.4, flat: 0.3, text: turn < 0 ? "MADEUP CITY / FIRE BRIGADE" : cards[turn])
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5704, accuracy: 4, "\(parts)")
    }

    func testABannerBehindTheLastSpeechIsNotTheStart() async throws {
        // Every shot shows it somewhere else, then the picture goes dark. A title stands still, and is the start.
        for (moves, starts) in [(true, 5790.0...5804), (false, 5768...5780)] {
            let parts = try await parts { time in
                guard time >= 5768 else { return nil }
                guard time < 5790 else { return .init(time: time, rows: 0, count: 0, top: 0, dark: 0.95, flat: 0.9, text: "") }
                // Half hidden behind the speaker it is read a little differently.
                let isOther = Int(time / 4) % 2 == 0, top = moves && isOther ? 0.86 : 0.95
                return .init(time: time, rows: 2, count: 2, top: top, dark: 0.5, flat: 0.4, text: isOther ? "Nadeup City / SWIMMING TEACHERS" : "Madeup City / SWIMMING TEACHERS")
            }
            XCTAssertTrue(starts.contains(try XCTUnwrap(parts.first).start), "\(parts)")
        }
    }

    func testMinutesInTheDarkBeforeTheCreditsAreTheStory() async throws {
        // A gravestone, then six minutes of a night without a word, as black as between two cards.
        let parts = try await parts { time in
            guard time >= 5400 else { return nil }
            return time < 5410 ? .init(time: time, rows: 2, count: 2, top: 0.5, dark: 0.97, flat: 0.9, text: "ADA EXAMPLE / BELOVED WIFE") : Shot.black.picture(at: time)
        }
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(parts.first).start, 5790, "\(parts)")
    }

    func testAMenuOnATelevisionInTheLastSceneIsNotTheStart() async throws {
        let parts = try await parts { time in
            guard time >= 5760 else { return nil }
            if time < 5772 {
                return .init(time: time, rows: 7, count: 9, top: 0.8, dark: 0.35, flat: 0.5,
                             text: "Season One / Episode 1 / Episode 2 / Episode 3 / Play all / Set up / Languages / Extras / Back")
            }
            return time < 5784 ? nil : .init(time: time, rows: 2, count: 2, top: 0.5, dark: 0.98, flat: 0.98, text: "Written for the screen and directed by / Ada Example")
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5784, accuracy: 4, "\(parts)")
    }

    func testAMessageOnAPhoneIsNoName() async throws {
        // In capitals it looks like a list of names, and it is the point of the film.
        let parts = try await parts { time in
            time < 5764 ? nil : time < 5784 ? .init(
                time: time, rows: 5, count: 5, top: 0.8, dark: time < 5772 ? 0.2 : 0.96, flat: 0.9,
                text: "IF YOU'RE READING THIS / YOU'VE BEEN ASLEEP / FOR ALMOST TEN YEARS / WE ARE ALL HERE / PLEASE WAKE UP"
            ) : Shot.black.picture(at: time)
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 16, "\(parts)")
    }

    func testWhatUniformsAndCarsSayIsNoName() async throws {
        for sign in ["U.S. ARMY", "UNITED STATES OF AMERICA", "STATE POLICE"] {
            let parts = try await parts { time in
                time < 5770 || time > 5782 ? nil : .init(time: time, rows: 1, count: 1, top: 0.3, dark: 0.75, flat: 0.5, text: sign)
            }
            XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(sign): \(parts)")
        }
    }

    func testSomethingToReadBeforeASentenceBelongsToTheFilmToo() async throws {
        let parts = try await parts { time in
            guard time >= 5760 else { return nil }
            if time < 5764 { return .init(time: time, rows: 1, count: 1, top: 0.4, dark: 0.94, flat: 0.8, text: "ENKIK. IBSEAL GT1") }
            guard (5776..<5788).contains(time) else { return Shot.black.picture(at: time) }
            return .init(time: time, rows: 2, count: 2, top: 0.5, dark: 0.98, flat: 0.98, text: "A copy of the letter is kept in the town's museum. / Her family never asked for it.")
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testLookingCanWaitForTheMoviesEnd() throws {
        let name = "looking-can-wait-\(UUID().uuidString)", settings = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        XCTAssertFalse(FilmCredits.mayLook(at: 40, of: 7200, settings: settings))
        XCTAssertFalse(FilmCredits.mayLook(at: 7200 - FilmCredits.lateStart - 1, of: 7200, settings: settings))
        XCTAssertTrue(FilmCredits.mayLook(at: 7200 - FilmCredits.lateStart, of: 7200, settings: settings))
        settings.set(true, forKey: SettingsKey.creditsAhead)
        XCTAssertTrue(FilmCredits.mayLook(at: 40, of: 7200, settings: settings))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.creditsAhead))
    }

    func testAnEpisodesCreditsAreItsEnding() throws {
        let credits = SharedCredits(rule: FilmCredits.rule, parts: [.init(start: 2_700, end: 2_760), .init(start: 2_800, end: 2_841)], duration: 2_840)
        let segments = FilmCredits.segments(of: credits, duration: 2_840, isEpisode: true)
        // The scene between them stays, and the next episode comes only after the last ones.
        XCTAssertEqual(segments.map(\.isEnding), [false, true])
        XCTAssertEqual(segments.map(\.label), ["Skip Credits", "Skip Ending"])
        XCTAssertEqual(segments.map(\.endTime), [2_760, 2_840])
        XCTAssertNil(segments[1].followingPostCreditsScene(intervals: segments, duration: 2_840))
        XCTAssertEqual(FilmCredits.segments(of: credits, duration: 2_840, isEpisode: false).filter(\.isMovieCredits).count, 2)
        // They go to the database as the credits they are, with the rule that found them.
        XCTAssertEqual(OpeningContribution.Refusal(segments[1], at: 2_810, engine: "aether").kind, "credits")
        XCTAssertNil(OpeningContribution.times(segments[1], duration: 2_840), "not as an ending somebody measured")
    }

    func testAnEpisodeIsLookedAtInItsSecondHalf() throws {
        let settings = try XCTUnwrap(UserDefaults(suiteName: "FilmCreditsTests.episode"))
        defer { settings.removePersistentDomain(forName: "FilmCreditsTests.episode") }
        XCTAssertFalse(FilmCredits.mayLook(at: 1_400, of: 3_000, isEpisode: true, settings: settings))
        XCTAssertTrue(FilmCredits.mayLook(at: 1_800, of: 3_000, isEpisode: true, settings: settings))
        XCTAssertFalse(FilmCredits.mayLook(at: 600, of: 1_320, isEpisode: true, settings: settings), "a short one's story isn't half over")
        // The switch of the shows counts, not the movies' one.
        settings.set(true, forKey: SettingsKey.creditsAhead)
        XCTAssertFalse(FilmCredits.mayLook(at: 60, of: 3_000, isEpisode: true, settings: settings))
        settings.set(true, forKey: SettingsKey.openingAhead)
        XCTAssertTrue(FilmCredits.mayLook(at: 60, of: 3_000, isEpisode: true, settings: settings))
        XCTAssertEqual(FilmCredits.earliest(in: 1_320, isEpisode: true), 924, accuracy: 0.1)
        XCTAssertEqual(FilmCredits.earliest(in: 3_600, isEpisode: true), 2_700)
        XCTAssertEqual(FilmCredits.earliest(in: 7_200), 4_500)
    }

    func testClosingSentencesInCapitalsStillBelongToTheFilm() async throws {
        // "The ship was never found." is as short as a name, and "as" is between an actor and a part, too.
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            return self.beforeTheList(time) { time in
                guard time >= 5760 else { return nil }
                let text = time < 5776 ? "TWO YEARS LATER, WITH NOBODY LEFT ON THE ISLAND, / EVERYBODY WENT HOME." : "ADA EXAMPLE AS THE WOMAN / BRUNO SAMPLE AS THE DOORMAN / CLEO MADEUP AS DOROTA INVENTED"
                return .init(time: time, rows: 4, count: 4, top: 0.8, dark: 0.97, flat: 1, text: text)
            }
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5776, accuracy: 4)
    }

    func testANameInAClosingSentenceDoesNotMakeItACard() async throws {
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            return self.beforeTheList(time) { time in
                guard time >= 5760 else { return nil }
                // While it fades in, the end of it is not read yet.
                let text = switch time {
                case ..<5764: "ADA EXAMPLE NEVER LEFT THE ISLAND"
                case ..<5768: "ADA EXAMPLE NEVER LEFT THE ISLAND / UNTIL THE WAR WAS OVER"
                case ..<5776: "BRUNO SAMPLE / CAME HOME IN THE SUMMER OF THE NEXT YEAR"
                default: "ADA EXAMPLE / BRUNO SAMPLE / CLEO MADEUP"
                }
                return .init(time: time, rows: 3, count: 3, top: 0.8, dark: 0.97, flat: 1, text: text)
            }
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5776, accuracy: 4)
    }

    func testNamesAloneOverTheLastPicturesAreFoundWithoutAnyList() async throws {
        // An old film: a card every ten seconds in its last minute, no job that is known and nothing on black.
        let cards = ["ADA EXAMPLE", "BRUNO SAMPLE / DOMAREK", "CLEO MADEUP", "DOROTA INVENTED / KLEMPA", "EMIL PRETEND", "FLORA FICTION"]
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            // Numbers on boxes shortly before are no names.
            if (5916...5920).contains(time) { return .init(time: time, rows: 2, count: 2, top: 0.6, dark: 0.3, flat: 0.2, text: "1 JOVTS / B SZW") }
            guard time >= 5940 else { return .init(time: time, rows: 0, count: 0, top: 0, dark: 0.2, flat: 0.1, text: "") }
            let text = cards[min(5, Int(time - 5940) / 10)], rows = text.components(separatedBy: CreditsPicture.between).count
            return .init(time: time, rows: rows, count: rows, top: 0.6, dark: 0.3, flat: 0.2, text: text)
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5940, accuracy: 6)
        XCTAssertEqual(try XCTUnwrap(parts.first).end, 6000, accuracy: 2)
    }

    func testAPhotoWithALotWrittenOnItBeforeTheCardsIsNotTheirs() async throws {
        let letter = ["Emil Pretend", "20 Madeup Street", "Dear Emil,", "we are happy to tell you", "that you may start on", "the first of", "november and", "that we"]
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            return self.beforeTheList(time) { time in
                time < 5784 ? nil : .init(time: time, rows: 8, count: 8, top: 0.8, dark: 0.15, flat: 0.2, text: letter.joined(separator: CreditsPicture.between))
            }
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4)
    }

    func testNamesLowInThePictureAreFoundWhenTheyAreInCapitals() async throws {
        let cards = ["STARRING / ADA EXAMPLE", "BRUNO SAMPLE", "CLEO MADEUP", "DOROTA INVENTED"]
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            return self.beforeTheList(time) { time in
                guard time >= 5760 else { return nil }
                return .init(time: time, rows: 2, count: 2, top: 0.2, dark: 0.3, flat: 0.3, text: cards[min(3, Int(time - 5760) / 10)])
            }
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5760, accuracy: 4)
    }

    func testChineseAndJapaneseCardsAreCredits() {
        for text in ["監督 / 山田太郎", "導演 陳大文"] {
            XCTAssertGreaterThanOrEqual(FilmCredits.weight(of: .init(time: 0, rows: 2, count: 2, top: 0.7, dark: 0.3, flat: 0.3, text: text)), 1, text)
        }
    }

    func testNothingIsLookedForBeforeTheDirector() async throws {
        let film = Film(6000, [(0, .scene), (5700, .card), (5740, .scroll)])
        try await assertFinds([Part(start: 5700, end: 6000)], in: film)
        let earliest = await film.asked.min()
        XCTAssertGreaterThan(try XCTUnwrap(earliest), 5700 - FilmCredits.quiet - 2 * FilmCredits.step)
    }

    // MARK: Chapters

    func testAChaptersMarkBetweenTwoPicturesIsTheExactStart() async throws {
        func start(_ chapters: [Double]) async throws -> Double {
            let shots: [(from: Double, shot: Shot)] = [(0, .scene), (5700, .card), (5740, .scroll)], film = Film(6000, every: 8, shots)
            let result = await FilmCredits.search(duration: 6000, earliest: 3600, chapters: chapters) { await film.look(at: $0) }
            return try XCTUnwrap(result?.parts.first).start
        }
        let plain = try await start([]), marked = try await start([1200, 5699.5]), elsewhere = try await start([1200, 5650, 5720])
        XCTAssertEqual(plain, 5704)
        XCTAssertEqual(marked, 5699.5)
        // The pictures decide: a mark in the story or among the cards says nothing.
        XCTAssertEqual(elsewhere, 5704)
    }

    func testAChapterCalledCreditsIsLookedAtFirstAndThePicturesDecide() async throws {
        let shots: [(from: Double, shot: Shot)] = [(0, .scene), (5700, .card), (5740, .scroll)]
        for told in [5700.0, 5690, 5400, 10, 5999, 7000] {
            let film = Film(6000, shots)
            let result = await FilmCredits.search(duration: 6000, earliest: 3600, told: told) { await film.look(at: $0) }
            let parts = try XCTUnwrap(result?.parts)
            XCTAssertEqual(parts.count, 1, "\(told): \(parts)")
            XCTAssertEqual(try XCTUnwrap(parts.first).start, 5700, accuracy: 4, "\(told)")
            XCTAssertEqual(try XCTUnwrap(parts.first).end, 6000, accuracy: 4, "\(told)")
        }
        let told = Film(6000, shots), plain = Film(6000, shots)
        _ = await FilmCredits.search(duration: 6000, earliest: 3600, told: 5700) { await told.look(at: $0) }
        _ = await search(plain, earliest: 3600)
        let (few, many) = (await told.asked.count, await plain.asked.count)
        XCTAssertLessThan(few, many)
    }

    func testASceneInTheMiddleOfTheCreditsIsLeftAlone() async throws {
        let film = Film(6000, [(0, .scene), (5500, .card), (5580, .scene), (5640, .scroll)])
        try await assertFinds([Part(start: 5500, end: 5580), Part(start: 5640, end: 6000)], in: film)
    }

    func testShelvesInAShopDoNotEndThatScene() async throws {
        let film = Film(6000, [
            (0, .scene), (5500, .card), (5580, .scene), (5606, .shelves), (5610, .scene), (5622, .shelves), (5626, .scene), (5640, .scroll)
        ])
        try await assertFinds([Part(start: 5500, end: 5580), Part(start: 5640, end: 6000)], in: film)
    }

    func testAScreenFarFromTheEndIsNotCredits() async throws {
        // The file was cut off before its credits.
        try await assertFinds([], in: Film(1200, [(0, .scene), (950, .webPage), (1010, .scene)]))
    }

    func testAJobAndANameLowInThePictureAreNoSubtitles() {
        func weight(_ text: String) -> Double {
            FilmCredits.weight(of: .init(time: 0, rows: 2, count: 2, top: 0.25, dark: 0.1, flat: 0.4, text: text))
        }
        XCTAssertGreaterThan(weight("HEAD OF CHARACTER ANIMATION / LENA SAMPLE"), 0)
        XCTAssertLessThan(weight("Turn the music down, / the neighbours are asleep."), 0)
        XCTAssertLessThan(weight("Where is Lena Sample? / At the camera shop."), 0)
    }

    func testOneLetterReadWrongDoesNotMatter() {
        func weight(_ text: String) -> Double {
            FilmCredits.weight(of: .init(time: 0, rows: 2, count: 2, top: 0.54, dark: 0.61, flat: 0.49, text: text))
        }
        XCTAssertGreaterThan(weight("Dirccted by / LENA SAMPLE"), 0)
        XCTAssertLessThanOrEqual(weight("Dirccfed by / LENA SAMPLE"), 0)
    }

    func testVeryLongCreditsAreFollowedToTheirBeginning() async throws {
        try await assertFinds([Part(start: 11_900, end: 13_700)], in: Film(13_700, [(0, .scene), (11_900, .scroll)]))
        let without = Film(13_700, [(0, .scene)])
        _ = await search(without)
        let furthest = await without.asked.min() ?? 0
        XCTAssertGreaterThan(furthest, 12_400)
    }

    func testCzechCardsOverAPictureAreFound() async throws {
        try await assertFinds([Part(start: 1100, end: 1200)], in: Film(1200, [(0, .scene), (1100, .czechCard)]))
    }

    func testTheSearchStopsWhereEnoughStoryIsBeforeThem() async {
        let film = Film(6000, [(0, .scene), (5800, .scroll)])
        _ = await search(film)
        let furthest = await film.asked.min() ?? 0
        // The list alone: cards may be a few minutes before it.
        XCTAssertGreaterThanOrEqual(furthest, 5800 - FilmCredits.cardsBack)
    }

    // MARK: What isn't credits

    func testAWebPageInASceneIsNotCredits() async throws {
        // On the way back a picture is taken at 1099, in the middle of the page.
        let film = Film(1200, [(0, .scene), (1094, .webPage), (1104, .scene)])
        try await assertFinds([], in: film)
        let all = await film.parts()
        XCTAssertEqual(all, [])
    }

    func testAChaptersNameOnAColourIsNotCredits() async throws {
        let film = Film(1200, [(0, .scene), (1000, .sign), (1006, .scene), (1090, .sign), (1096, .scene)])
        try await assertFinds([], in: film)
        let all = await film.parts()
        XCTAssertEqual(all, [])
        // Names alone don't make credits either, however long they stand there.
        let names = await Film(1200, [(0, .scene), (1000, .colourName)]).parts()
        XCTAssertEqual(names, [])
    }

    func testSubtitlesInThePictureAreNotCredits() async throws {
        let film = Film(1200, [(0, .subtitles)])
        try await assertFinds([], in: film)
        let all = await film.parts()
        XCTAssertEqual(all, [])
    }

    func testAChannelLogoIsToldFromNames() {
        for logo in [CGRect(x: 0.07, y: 0.9, width: 0.1, height: 0.04), CGRect(x: 0.8, y: 0.88, width: 0.12, height: 0.05)] {
            XCTAssertTrue(CreditsPicture.isChannelLogo(logo))
        }
        // A name in the middle, one at the side of the picture, and a heading over its whole width.
        for name in [CGRect(x: 0.4, y: 0.92, width: 0.2, height: 0.04), CGRect(x: 0.05, y: 0.5, width: 0.15, height: 0.04),
                     CGRect(x: 0.1, y: 0.9, width: 0.8, height: 0.05)] {
            XCTAssertFalse(CreditsPicture.isChannelLogo(name))
        }
        // Under a black bar it stands lower: a logo when nothing else is there, in one piece or in two.
        let lower = CGRect(x: 0.091, y: 0.775, width: 0.159, height: 0.069), half = CGRect(x: 0.19, y: 0.78, width: 0.06, height: 0.05)
        XCTAssertTrue(CreditsPicture.isLowerChannelLogo([lower]))
        XCTAssertTrue(CreditsPicture.isLowerChannelLogo([lower, half]))
        XCTAssertFalse(CreditsPicture.isLowerChannelLogo([]))
        XCTAssertFalse(CreditsPicture.isLowerChannelLogo([lower, CGRect(x: 0.4, y: 0.5, width: 0.2, height: 0.04)]), "a page of names has more")
        XCTAssertFalse(CreditsPicture.isLowerChannelLogo([lower, CGRect(x: 0.09, y: 0.7, width: 0.15, height: 0.05)]), "a job and a name below it")
        // Two lines in small letters, the whole film long.
        let remembered = [CGRect(x: 0.817, y: 0.825, width: 0.12, height: 0.028), CGRect(x: 0.779, y: 0.79, width: 0.16, height: 0.03)]
        XCTAssertTrue(CreditsPicture.isLowerChannelLogo(remembered))
    }

    func testAChannelLogoIsLeftOutBesideSubtitles() {
        // Two lines in the corner of a wide film, and what is said in the scene below them.
        let logo: [(place: CGRect, text: String, confidence: Float)] = [
            (CGRect(x: 0.831, y: 0.772, width: 0.1, height: 0.042), "CHANNEL HD", 1),
            (CGRect(x: 0.831, y: 0.753, width: 0.056, height: 0.017), "PREMIERE", 1)
        ]
        let said: [(place: CGRect, text: String, confidence: Float)] = [
            (CGRect(x: 0.336, y: 0.128, width: 0.331, height: 0.075), "What he did was wrong.", 1),
            (CGRect(x: 0.304, y: 0.037, width: 0.405, height: 0.09), "He should be punished.", 1)
        ]
        func text(_ pieces: [(place: CGRect, text: String, confidence: Float)]) -> String {
            CreditsPicture(time: 0, pieces: pieces, dark: 0.95, flat: 0.8).text
        }
        XCTAssertEqual(text(logo), "")
        XCTAssertEqual(text([logo[1]]), "")
        XCTAssertEqual(text(logo + said), text(said))
        // A page of names keeps the ones in its corner.
        let names = (0..<6).map { (place: CGRect(x: 0.4, y: 0.1 * Double($0) + 0.1, width: 0.2, height: 0.03), text: "Name \($0)", confidence: Float(1)) }
        XCTAssertTrue(text(logo + names).contains("PREMIERE"))
    }

    func testADarkSceneAroundTheCreditsIsntTheirs() async throws {
        // Darkness without a word between a scene and the first card, and again after the last one.
        let film = Film(6000, [(0, .scene), (5500, .black), (5540, .scroll), (5800, .black), (5840, .scene)])
        try await assertFinds([Part(start: 5540, end: 5800)], in: film)
    }

    func testAFilmWithoutCreditsHasNone() async throws {
        try await assertFinds([], in: Film(1200, [(0, .scene), (700, .nightScene), (760, .scene), (1192, .black)]))
    }

    func testTheSearchGoesNoFurtherBackThanItMay() async {
        let film = Film(1200, [(0, .scene)])
        let result = await search(film, earliest: 900)
        XCTAssertEqual(result?.parts, [])
        let furthest = await film.asked.min() ?? 0
        XCTAssertGreaterThanOrEqual(furthest, 900)
    }

    // MARK: Pictures

    func testAPictureThatCameTwiceCountsOnce() async throws {
        let film = Film(1200, every: 40, [(0, .scene), (1000, .scroll)])
        try await assertFinds([Part(start: 1000, end: 1200)], in: film)
        let result = await search(film)
        // Every 40 seconds from 1160 back to 760, where no cards can come any more.
        XCTAssertLessThanOrEqual(result?.looked ?? .max, 11)
    }

    func testAnOnlyPictureEndsTheSearch() async {
        for shot in [Shot.scroll, .scene] {
            let result = await FilmCredits.search(duration: 100, earliest: 0) { _ in shot.picture(at: 50) }
            XCTAssertEqual(result?.looked, 1)
        }
    }

    /// The end of the file was never uploaded, and each look gives the film's first picture.
    /// Without an index the picture is the first one after a place up to five seconds before the asked time.
    func testAFileWithoutAnIndexIsSearchedAsClosely() async throws {
        for shift in [0.0, 1, 2, 3, 4] {
            let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
                let time = min(5999, max(0, ((second + shift) / 5).rounded(.down) * 5 - shift))
                var picture = (time < 5500 ? Shot.scene : time < 5503 ? .black : time < 5560 ? .card : .scroll).picture(at: time)
                picture.isNearby = true
                return picture
            }
            let part = try XCTUnwrap(result?.parts.last)
            XCTAssertEqual(part.start, 5503, accuracy: 6, "clusters shifted by \(shift) s")
        }
    }

    func testPicturesFromAnotherPlaceAreNotTaken() async {
        let result = await FilmCredits.search(duration: 1200, earliest: 0) { _ in Shot.scroll.picture(at: 0) }
        XCTAssertNil(result)
    }

    func testTheSearchGoesOnWithoutPicturesItCouldNotHave() async throws {
        let shots: [(from: Double, shot: Shot)] = [(0, .scene), (1000, .card), (1040, .scroll)]
        try await assertFinds([Part(start: 1000, end: 1200)], in: Film(1200, shots, failing: { $0 % 3 == 1 }), within: 8)
        // Five in a row are still fine.
        try await assertFinds([Part(start: 1000, end: 1200)], in: Film(1200, shots, failing: { $0 < 5 }), within: 8)
    }

    func testTheSoundMayGoOnForMinutesAfterTheLastPicture() async throws {
        let film = Film(7_170, [(0, .scene), (6_470, .card), (6_600, .scroll)])
        for (duration, isNearby) in [(7_327.0, true), (7_327, false), (7_440, true), (7_190, true)] {
            let found = await FilmCredits.search(duration: duration, earliest: 5_000) { time in
                // Without an index nothing comes after the last picture, with one it is the last picture again.
                guard !isNearby || time < 7_170 else { return nil }
                return await film.look(at: time)
            }
            let part = try XCTUnwrap(found?.parts.first, "\(duration)")
            XCTAssertEqual(found?.parts.count, 1)
            XCTAssertEqual(part.start, 6_470, accuracy: 4)
            XCTAssertEqual(part.end, duration)
        }
    }

    func testTheSearchGivesUpWhenNoPictureComes() async {
        let film = Film(1200, [(0, .scroll)], failing: { $0 >= 3 })
        let result = await search(film)
        XCTAssertNil(result)
        let looks = await film.asked.count
        XCTAssertEqual(looks, 9)
    }

    func testACancelledSearchEndsWithoutAResult() async {
        let film = Film(1200, [(0, .scene), (1000, .scroll)])
        let task = Task {
            await FilmCredits.search(duration: 1200, earliest: 0) { time in
                // The film is closed while the third picture is on its way.
                if await film.asked.count == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return await film.look(at: time)
            }
        }
        let result = await task.value
        XCTAssertNil(result)
        let looks = await film.asked.count
        XCTAssertEqual(looks, 3)
    }

    func testAShortSceneInTheListAndOneAfterItStayOut() async throws {
        // A dark one for seventeen seconds in the middle, and fifteen seconds of story at the very end.
        let film = Film(6000, [(0, .scene), (5600, .card), (5608, .scroll), (5700, .nightScene), (5717, .scroll), (5985, .scene)])
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { await film.look(at: $0) }
        let parts = try XCTUnwrap(result).parts
        XCTAssertEqual(parts.count, 2, "\(parts)")
        XCTAssertEqual(parts[0].start, 5600, accuracy: 4)
        XCTAssertEqual(parts[0].end, 5700, accuracy: 4)
        XCTAssertEqual(parts[1].start, 5717, accuracy: 4)
        XCTAssertEqual(parts[1].end, 5985, accuracy: 4)
    }

    func testAFilmThatGoesOnForMinutesAfterTheList() async throws {
        let names = ["Ada", "Ben", "Cleo", "Dan", "Eve", "Finn"].map { "Sound Mixer / \($0) Example" }.joined(separator: " / ")
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            return time >= 5500 && time < 5660 ? .init(time: time, rows: 12, count: 12, top: 0.95, dark: 0.85, flat: 0.9, text: names)
                : .init(time: time, rows: 0, count: 0, top: 0, dark: 0.3, flat: 0.35, text: "")
        }
        let parts = try XCTUnwrap(result).parts
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5500, accuracy: 4)
        XCTAssertEqual(try XCTUnwrap(parts.first).end, 5660, accuracy: 4)
    }

    /// Two and a half minutes on how the episode was made, after a minute of credits.
    func testAnEpisodeThatGoesOnAfterItsShortCredits() async throws {
        let result = await FilmCredits.search(duration: 3810, earliest: 2910) { second in
            let time = (second / 4).rounded(.down) * 4
            return time >= 3592 && time < 3660 ? .init(time: time, rows: 2, count: 2, top: 0.55, dark: 0.98, flat: 0.97, text: "Casting by / \(["Ada", "Ben", "Cleo", "Dan"][Int(time / 4) % 4]) Example")
                : .init(time: time, rows: 0, count: 0, top: 0, dark: 0.3, flat: 0.35, text: "")
        }
        let parts = try XCTUnwrap(result).parts
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 3592, accuracy: 4)
        XCTAssertEqual(try XCTUnwrap(parts.first).end, 3660, accuracy: 4)
    }

    func testTheDirectorReadWronglyBeginsTheCredits() async throws {
        let parts = try await parts { time in
            guard time >= 5740, time < 5746 else { return nil }
            return .init(time: time, rows: 2, count: 2, top: 0.5, dark: 0.4, flat: 0.3, text: "DFRECTEAD BY / ADA EXAMPLE")
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5740, accuracy: 4, "\(parts)")
    }

    func testSentencesBeforeTheCreditsBelongToTheFilm() async throws {
        let parts = try await parts { time in
            guard time >= 5770 else { return nil }
            return .init(time: time, rows: 2, count: 2, top: 0.6, dark: 0.98, flat: 1, text: "ADA NEVER CAME BACK TO THE ISLAND. / THE HOUSE STANDS EMPTY TODAY.")
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testNamesInSmallLettersAreNames() async throws {
        let names = ["ada example", "ben sample", "cleo madeup", "dan invented", "eve nobody", "finn pretend"]
        let parts = try await parts { time in
            guard time >= 5740, time < 5794 else { return nil }
            return .init(time: time, rows: 1, count: 1, top: 0.5, dark: 0.1, flat: 0.3, text: names[Int((time - 5740) / 9)])
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5740, accuracy: 4, "\(parts)")
    }

    func testTheRoleNextToItsActorLowInAScene() async throws {
        let cards = ["Geppetto / ADA EXAMPLE", "il Grillo / BRUNO SAMPLE", "CLEO MADEUP / the Fairy", "the Innkeeper / DAN INVENTED", "the Judge / EVE NOBODY", "Remigio / FINN PRETEND"]
        let parts = try await parts { time in
            guard time >= 5740, time < 5794 else { return nil }
            return .init(time: time, rows: 2, count: 2, top: 0.2, dark: 0.1, flat: 0.3, text: cards[Int((time - 5740) / 9)])
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5740, accuracy: 4, "\(parts)")
    }

    func testSubtitlesThatSayWhoSpeaksAreNoCards() async throws {
        let said = ["ADA EXAMPLE / Where is he?", "BRUNO SAMPLE / I don't know.", "CLEO MADEUP / Nobody does, Ada.", "ADA EXAMPLE / So we go home.", "BRUNO SAMPLE / At last!", "CLEO MADEUP / It's late, isn't it?"]
        let parts = try await parts { time in
            guard time >= 5740, time < 5794 else { return nil }
            return .init(time: time, rows: 3, count: 3, top: 0.2, dark: 0.1, flat: 0.3, text: "Hey! / " + said[Int((time - 5740) / 9)])
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testRolesAndActorsDividedByDotsAreCredits() async throws {
        // The cast over the last picture, several of them in one row, and nothing else until the film ends.
        let rows = ["Jack Sample ADA EXAMPLE • Mrs. Madeup BEN SAMPLE", "Old Example CLEO MADEUP • Historian DAN INVENTED", "Sergeant EVE NOBODY • Lieutenant FINN PRETEND"]
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            guard time >= 5960 else { return .init(time: time, rows: 0, count: 0, top: 0, dark: 0.5, flat: 0.1, text: "") }
            guard time < 5992 else { return .init(time: time, rows: 0, count: 0, top: 0, dark: 1, flat: 1, text: "") }
            let pieces = rows.enumerated().map { (place: CGRect(x: 0.2, y: 0.7 - 0.1 * Double($0.offset), width: 0.6, height: 0.04), text: $0.element, confidence: Float(1)) }
            return .init(time: time, pieces: pieces, dark: 0.9, flat: 0.8)
        }
        let parts = try XCTUnwrap(result?.parts)
        XCTAssertEqual(parts.count, 1, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5960, accuracy: 4)
    }

    func testAFilmByBeforeASceneBeginsTheCredits() async throws {
        let parts = try await parts { time in
            guard time >= 5720, time < 5735 else { return nil }
            let text = ["UN FILM DE / ADA EXAMPLE", "PRODUIT PAR / BRUNO SAMPLE", "SCENARIO / CLEO MADEUP"][Int((time - 5720) / 5)]
            return .init(time: time, rows: 2, count: 2, top: 0.5, dark: 0.98, flat: 1, text: text)
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5720, accuracy: 4, "\(parts)")
        XCTAssertGreaterThan(try XCTUnwrap(parts.last).start, try XCTUnwrap(parts.first).start, "the scene after them stays")
    }

    func testAWholeSentenceInCapitalsIsNoName() async throws {
        let parts = try await parts { time in
            guard time >= 5776, time < 5780 else { return nil }
            return .init(time: time, rows: 1, count: 1, top: 0.5, dark: 1, flat: 1, text: "JUST LIKE ADA PREDICTED.")
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testClosingSentencesMaySpeakOfProducersAndDirectors() async throws {
        let sentences = [
            "Ada Example became a successful / film producer with such hits as The Island. / She still lives by the sea.",
            "Bruno Sample was the director / of the museum for almost fifty years. / He never spoke of the island again.",
            "Cleo Madeup went home and wrote / the music for a hundred films. / Nobody knows where she is."
        ]
        let parts = try await parts { time in
            guard time >= 5740 else { return nil }
            return .init(time: time, rows: 3, count: 3, top: 0.6, dark: 0.92, flat: 0.8, text: sentences[min(2, Int((time - 5740) / 20))])
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testAWholePageOfNamesBeforeTheFirstCardBelongsToTheCredits() async throws {
        // The cast over the last dance, a few pictures of it, and then the list.
        let cast = ["Featuring", "Ada Example", "Ben Sample", "Cleo Madeup", "Dan Invented", "Eve Nobody", "Finn Pretend", "Gil Nowhere"].joined(separator: CreditsPicture.between)
        let parts = try await parts { time in
            guard time >= 5778, time < 5784 else { return nil }
            return .init(time: time, rows: 8, count: 8, top: 0.83, dark: 0.48, flat: 0.4, text: cast)
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5778, accuracy: 4, "\(parts)")
    }

    func testNamesBeforeAChineseSentenceAreTheFilms() async throws {
        // Written over the last scene, a piece at a time: what was read so far looks like names.
        let said = ["紀念陳大文 / 咏春", "陳大文弟子人才輩出", "弟子人才輩出", "當中就包括了一代武打巨星一王小明。"]
        let parts = try await parts { time in
            guard time >= 5780, time < 5796 else { return nil }
            let text = said[Int((time - 5780) / 4)], rows = text.components(separatedBy: CreditsPicture.between).count
            return .init(time: time, rows: rows, count: rows, top: 0.63, dark: 0.45, flat: 0.5, text: text)
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testClosingSentencesInCapitalsBelongToTheFilm() async throws {
        let text = "YOUTHFUL OFFENDERS. / LENA MADEUP GRADUATED WITH / HONORS FROM THE UNIVERSITY OF / TORONTO. SHE COMPLETED HER / MASTERS DEGREE IN NOVA / SCOTIA AND NOW WORKS / IN VANCOUVER."
        let parts = try await parts(exact: true) { time in
            guard time >= 5782, time < 5786 else { return nil }
            return .init(time: time, rows: 7, count: 7, top: 0.95, dark: 0.93, flat: 0.9, text: text)
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testARoleAndItsActorInSmallLettersAreNames() async throws {
        let cards = ["ada example / beatrice", "ben sample / the elder brother", "cleo madeup / miss hanley", "dan invented / chris burns"]
        let parts = try await parts { time in
            guard time >= 5764 else { return nil }
            return .init(time: time, rows: 2, count: 2, top: 0.38, dark: 0.85, flat: 0.6, text: cards[min(3, Int((time - 5764) / 9))])
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5764, accuracy: 4, "\(parts)")
    }

    func testInOrderOfAppearanceIsSaidOnlyByCredits() {
        let text = "(In Order of Appearance) / Teacher / Man at the Door"
        XCTAssertGreaterThanOrEqual(FilmCredits.weight(of: .init(time: 0, rows: 3, count: 3, top: 0.5, dark: 0.3, flat: 0.3, text: text)), 1)
    }

    func testTheDirectorInOtherLanguagesBeginsTheCredits() async throws {
        for job in ["regia di", "Réalisé par", "Režie", "РЕЖИССЁР", "Dirigida por", "Instruktør"] {
            let parts = try await parts { time in
                guard time >= 5720, time < 5735 else { return nil }
                let text = ["\(job) / ADA EXAMPLE", "BRUNO SAMPLE", "CLEO MADEUP"][Int((time - 5720) / 5)]
                return .init(time: time, rows: 2, count: 2, top: 0.5, dark: 0.98, flat: 1, text: text)
            }
            XCTAssertEqual(try XCTUnwrap(parts.first).start, 5720, accuracy: 4, "\(job): \(parts)")
        }
    }

    func testAssistantsInOtherLanguagesAreNoDirectors() async throws {
        let parts = try await parts { time in
            guard time >= 5690, time < 5695 else { return nil }
            return .init(time: time, rows: 3, count: 3, top: 0.5, dark: 0.98, flat: 1, text: "Regie / des Theaters / ADA EXAMPLE")
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testListsBeforeMinutesOfTheFilmAreAPartOfTheirOwn() async throws {
        let parts = try await parts { time in
            guard time >= 5650, time < 5682 else { return nil }
            return .init(time: time, rows: 8, count: 8, top: 0.8, dark: 0.5, flat: 0.5, text: Self.lists[Int((time - 5650) / 8)])
        }
        XCTAssertEqual(parts.count, 2, "\(parts)")
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5650, accuracy: 4)
        XCTAssertEqual(try XCTUnwrap(parts.first).end, 5682, accuracy: 4)
        XCTAssertEqual(try XCTUnwrap(parts.last).start, 5800, accuracy: 4)
    }

    func testListsBetweenPicturesWithoutAWordFollowEachOther() async throws {
        // A small picture goes on beside them while there is no list.
        let parts = try await parts { time in
            guard time >= 5740, time < 5800, Int(time - 5740) % 15 < 6 else { return nil }
            return .init(time: time, rows: 8, count: 8, top: 0.8, dark: 0.6, flat: 0.5, text: Self.lists[Int((time - 5740) / 15)])
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5740, accuracy: 4, "\(parts)")
    }

    private static let lists = [
        "Gaffer / Ada Example / Key Grip / Ben Sample / Dolly Grip / Cleo Madeup / Electrician / Dan Invented",
        "Sound Mixer / Eve Nobody / Boom Operator / Finn Pretend / Foley Artist / Gia Fiction / Music Editor / Hal Nowhere",
        "Costume Designer / Ida Phantom / Wardrobe / Jon Mirage / Makeup Artist / Kay Dummy / Hair Stylist / Leo Pseudo",
        "Casting / Mia Figment / Stunt Coordinator / Ned Chimera / Script Supervisor / Ola Unreal / Film Editor / Pam Illusion",
    ]

    /// The actors next to the real people, over bright pictures, and what became of them in capitals.
    func testNamesBetweenSentencesInCapitalsOverBrightPicturesAreCredits() async throws {
        let about = ["BEN", "CLEO", "DAN"].map { "\($0) HAS BEGUN A HUNDRED CLUBS / THROUGHOUT THE COUNTRY. / \($0) IS THE DIRECTOR OF SPORTS / AT THE SCHOOL OF THE TOWN." }
        let cards = ["JOHN COACH / BEN SAMPLE", about[0], "ANNA HELPER / CLEO MADEUP", about[1], "MARK TEACHER / DAN INVENTED", about[2], "EVE NOBODY", "SARA PUPIL / EVE NOBODY"]
        let parts = try await parts { time in
            guard time >= 5760 else { return nil }
            let text = cards[min(7, Int((time - 5760) / 5))], rows = text.components(separatedBy: CreditsPicture.between).count
            return .init(time: time, rows: rows, count: rows, top: rows > 2 ? 0.77 : 0.2, dark: 0.08, flat: 0.3, text: text)
        }
        // The first of them may be a caption of the last scene.
        XCTAssertLessThanOrEqual(try XCTUnwrap(parts.first).start, 5772, "\(parts)")
    }

    /// The name of the club on the riders' backs, in the last scene.
    func testWhatIsWrittenOnJacketsIsNoName() async throws {
        let parts = try await parts { time in
            guard time >= 5740, time < 5794 else { return nil }
            return .init(time: time, rows: 1, count: 1, top: 0.5, dark: 0.6, flat: 0.3, text: ["SONS OF ANARCH", "SONS OF EXAMPLE", "RIDERS OF ADA"][Int(time / 3) % 3])
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    /// The glass door of a restaurant from inside, in the last scene.
    func testMirroredWritingIsNoName() async throws {
        let parts = try await parts { time in
            guard time >= 5770, time < 5796 else { return nil }
            return .init(time: time, rows: 1, count: 1, top: 0.6, dark: 0.4, flat: 0.35, text: ["FЬ ПУС", "ЛOY WEИ", "ИЕМ JОВК"][Int(time / 4) % 3])
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    /// What became of everybody, in a narrow column that stays when the picture is gone.
    func testASentenceOnShortLinesBelongsToTheFilm() async throws {
        let parts = try await parts { time in
            guard time >= 5760, time < 5798 else { return nil }
            return .init(time: time, rows: 6, count: 6, top: 0.5, dark: time < 5770 ? 0.2 : 0.95, flat: time < 5770 ? 0.3 : 0.93,
                         text: "Since 1950 / no other / Sampletown / rider has / been carried / around the field.")
        }
        XCTAssertEqual(try XCTUnwrap(parts.first).start, 5800, accuracy: 4, "\(parts)")
    }

    func testTwoChineseCharactersOnBlackAreAName() {
        func picture(_ text: String, dark: Double) -> CreditsPicture {
            .init(time: 0, pieces: [(CGRect(x: 0.45, y: 0.45, width: 0.1, height: 0.05), text, 1)], dark: dark, flat: dark)
        }
        XCTAssertEqual(picture("王伟", dark: 1).count, 1)
        XCTAssertGreaterThan(FilmCredits.weight(of: picture("王伟", dark: 1)), FilmCredits.black)
        // On a wall, and leaves that look like a letter or two.
        XCTAssertEqual(picture("王伟", dark: 0.4).count, 0)
        XCTAssertEqual(picture("il", dark: 1).count, 0)
    }

    func testAFileCutBeforeItsCreditsHasNone() async throws {
        let result = await FilmCredits.search(duration: 6000, earliest: 3600) { second in
            let time = (second / 2).rounded(.down) * 2
            return time < 5960 ? .init(time: time, rows: 0, count: 0, top: 0, dark: 0.3, flat: 0.35, text: "")
                : .init(time: time, rows: 2, count: 2, top: 0.6, dark: 0.98, flat: 1, text: "After that summer nobody went to the island / and the boats stayed in the harbour.")
        }
        XCTAssertEqual(try XCTUnwrap(result).parts, [])
    }

    func testOddLengthsEndTheSearch() async {
        for duration in [0, -5, 0.5, .nan, .infinity, 1e300] {
            let result = await FilmCredits.search(duration: duration, earliest: 0) { Shot.scroll.picture(at: $0) }
            XCTAssertEqual(result, .init(parts: [], looked: 0), "\(duration)")
        }
        for earliest in [Double.nan, .infinity, 1200, 5000] {
            let result = await FilmCredits.search(duration: 1200, earliest: earliest) { Shot.scroll.picture(at: $0) }
            XCTAssertEqual(result, .init(parts: [], looked: 0), "\(earliest)")
        }
        // Shorter than one step, and a time before the film.
        let short = await FilmCredits.search(duration: 8, earliest: -100) { Shot.scroll.picture(at: $0) }
        XCTAssertGreaterThan(short?.looked ?? 0, 0)
        let little = await FilmCredits.search(duration: 60, earliest: -100) { Shot.scroll.picture(at: $0) }
        XCTAssertEqual(little?.parts, [Part(start: 0, end: 60)])
        // Pictures from behind the end belong to no part.
        let behind = await FilmCredits.search(duration: 100, earliest: 0) { _ in Shot.scroll.picture(at: 110) }
        XCTAssertEqual(behind, .init(parts: [], looked: 1))
    }

    /// What goes with credits that don't fit is all the rule saw, or what is near them when that is too long.
    func testWhatTheRuleSawCanBeReadAgain() throws {
        func rows(_ text: String?) throws -> [[Any]] {
            let data = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(text)))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: (data as NSData).decompressed(using: .zlib) as Data) as? [[Any]])
        }
        var looks: [Double: CreditsPicture] = [:]
        for second in stride(from: 5000.0, to: 7000, by: 10) {
            looks[second] = CreditsPicture(time: second + 0.12345, rows: 2, count: 3, top: 0.5, dark: 0.98765, flat: 0.9, text: "Directed by\nA \"B\" Č/D \(second * 7919)")
        }
        looks[-5004] = CreditsPicture(time: 5004, rows: 0, count: 0, top: 0, dark: 1, flat: 1, text: "")
        let all = try rows(FilmCreditsPictures.summary(of: looks, near: 6000))
        XCTAssertEqual(all.count, 201)
        XCTAssertEqual(all.map { $0[0] as? Double }, looks.values.map { ($0.time * 1000).rounded() / 1000 }.sorted())
        XCTAssertEqual(all[1][1] as? Int, 1, "the exact one")
        XCTAssertEqual(all[0][6] as? Double, 0.988)
        XCTAssertEqual(all[0][8] as? String, looks[5000]?.text)
        let near = try rows(FilmCreditsPictures.summary(of: looks, near: 6000, atMost: 1500))
        XCTAssertTrue(near.allSatisfy { abs(($0[0] as? Double ?? 0) - 6000) <= 300 })
        XCTAssertGreaterThan(near.count, 5)
        XCTAssertNil(FilmCreditsPictures.summary(of: looks, near: 6000, atMost: 10))
        XCTAssertNil(FilmCreditsPictures.summary(of: [:], near: 0))
    }

    func testWhatWasFoundIsKeptForTheNextTime() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("credits-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: file) }
        let credits = SharedCredits(rule: FilmCredits.rule, parts: [.init(start: 5400, end: 5640), .init(start: 5700, end: 6000)], duration: 6000)
        FilmCreditsStore.change(film: "tt1", duration: 6000, in: file) { $0.found = credits }
        FilmCreditsStore.change(film: "tt1", duration: 6000.4, in: file) { $0.refused = credits }
        // Another release of the same film.
        FilmCreditsStore.change(film: "tt1", duration: 6200, in: file) { $0.found = credits }
        let entry = try XCTUnwrap(FilmCreditsStore.load(from: file).entry(film: "tt1", duration: 6000))
        XCTAssertEqual(entry.found, credits)
        XCTAssertEqual(entry.refused, credits)
        XCTAssertNil(FilmCreditsStore.load(from: file).entry(film: "tt1", duration: 6200)?.refused)
        XCTAssertNil(FilmCreditsStore.load(from: file).entry(film: "tt2", duration: 6000))

        FilmCreditsStore.change(film: "tt1", duration: 6000, in: file) { ($0.found, $0.refused) = (nil, nil) }
        XCTAssertNil(FilmCreditsStore.load(from: file).entry(film: "tt1", duration: 6000))
        let chapter = FilmCredits.Chapter(told: 1903.45, start: 1895.9)
        FilmCreditsStore.change(film: "tt1:1:6", duration: 2084, in: file) { $0.chapter = chapter }
        XCTAssertEqual(FilmCreditsStore.load(from: file).entry(film: "tt1:1:6", duration: 2084)?.chapter, chapter)
        for number in 0..<(FilmCreditsStore.maxFilms + 5) {
            FilmCreditsStore.change(film: "tt\(100 + number)", duration: 6000, in: file) { $0.found = credits }
        }
        XCTAssertEqual(FilmCreditsStore.load(from: file).entries.count, FilmCreditsStore.maxFilms)
        XCTAssertNil(FilmCreditsStore.load(from: file).entry(film: "tt1", duration: 6200))
    }

}
