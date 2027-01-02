import AVFAudio
import AetherEngine
import XCTest
@testable import NuvioTV

final class OpeningSoundTests: XCTestCase {
    private typealias Hit = OpeningMatcher.Hit

    private func episode(_ number: Int, heard: ClosedRange<Double> = 0...600, opening: HeardOpening? = nil) -> HeardEpisode {
        HeardEpisode(
            episode: number,
            pieces: [.init(start: heard.lowerBound, duration: heard.upperBound - heard.lowerBound, signature: Data([1]))],
            opening: opening
        )
    }

    /// Feeds windows a second apart; `same` is where this episode sounds like the other one, `shift` later.
    private func findings(
        _ matcher: inout OpeningMatcher, from start: Double = 0, to end: Double, same: ClosedRange<Double>, shift: Double
    ) -> [(at: Double, finding: OpeningMatcher.Finding)] {
        stride(from: start, to: end, by: OpeningMatcher.hop).compactMap { time in
            let hits = same.contains(time) ? [Hit(episode: 0, time: time - shift)] : []
            return matcher.add(at: time, hits: hits).map { (time, $0) }
        }
    }

    // MARK: Telling an opening

    func testAKnownOpeningIsFoundWithinSecondsWithItsWholeLength() {
        var matcher = OpeningMatcher(episodes: [episode(1, opening: .init(start: 100, end: 190))])
        let found = findings(&matcher, to: 400, same: 198...289, shift: 100)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.finding.opening, HeardOpening(start: 200, end: 290))
        XCTAssertLessThanOrEqual(found.first?.at ?? .infinity, 204)
    }

    func testAKnownOpeningIsNotSeenInOtherPartsOfTheEpisodes() {
        var matcher = OpeningMatcher(episodes: [episode(1, opening: .init(start: 100, end: 190))])
        // The same recap in both, before the opening.
        XCTAssertTrue(findings(&matcher, to: 60, same: 10...40, shift: 0).isEmpty)
    }

    func testTwoEpisodesTellTheirOpeningTogether() throws {
        var matcher = OpeningMatcher(episodes: [episode(1)])
        let found = findings(&matcher, to: 400, same: 198...289, shift: 100)
        let finding = try XCTUnwrap(found.first?.finding)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(finding.opening.start, 200, accuracy: 1)
        XCTAssertEqual(finding.opening.end, 290, accuracy: 1)
        let taught = try XCTUnwrap(finding.taught)
        XCTAssertEqual(finding.other, 0)
        XCTAssertEqual(taught.start, 100, accuracy: 1)
        XCTAssertEqual(taught.end, 190, accuracy: 1)
    }

    func testAnOpeningAtTheVeryStartCountsThoughTheSoundArrivesLate() throws {
        // Both begin with it.
        var matcher = OpeningMatcher(episodes: [episode(1, heard: 4...600)])
        var finding = try XCTUnwrap(findings(&matcher, from: 4, to: 200, same: 4...89, shift: 0).first?.finding)
        XCTAssertEqual(finding.opening.start, 0)
        XCTAssertEqual(finding.opening.end, 90, accuracy: 1)

        // Only the other one does; its first seconds were not heard.
        matcher = OpeningMatcher(episodes: [episode(1, heard: 4...600)])
        finding = try XCTUnwrap(findings(&matcher, from: 4, to: 300, same: 52...139, shift: 50).first?.finding)
        XCTAssertEqual(finding.opening.start, 50)
        XCTAssertEqual(finding.taught?.start, 0)

        // Only this one does.
        matcher = OpeningMatcher(episodes: [episode(1, heard: 4...600)])
        finding = try XCTUnwrap(findings(&matcher, from: 4, to: 200, same: 4...89, shift: -100).first?.finding)
        XCTAssertEqual(finding.opening.start, 0)
        XCTAssertEqual(finding.taught?.start, 100)
    }

    /// Feeds windows a second apart; each part of this episode sounds like the other one, its own `shift` later.
    private func findings(
        _ matcher: inout OpeningMatcher, to end: Double, parts: [(same: ClosedRange<Double>, shift: Double)]
    ) -> [OpeningMatcher.Finding] {
        stride(from: 0, to: end, by: OpeningMatcher.hop).compactMap { time in
            matcher.add(at: time, hits: parts.filter { $0.same.contains(time) }.map { Hit(episode: 0, time: time - $0.shift) })
        }
    }

    /// Measured on the Apple TV: a title sequence of 65 s is 3.3 s longer in the middle in the next episode.
    func testAnOpeningWithALongerMiddleEndsLater() {
        let parts: [(same: ClosedRange<Double>, shift: Double)] = [(89...117, 14.5), (126...158, 17.8)]
        var matcher = OpeningMatcher(episodes: [episode(1, opening: .init(start: 75, end: 141))])
        var found = findings(&matcher, to: 400, parts: parts)
        XCTAssertEqual(found.map(\.opening), [.init(start: 89.5, end: 155.5), .init(start: 89.5, end: 158.8)])
        XCTAssertEqual(found.map(\.isCorrection), [false, true])

        // Two episodes told it: both parts together prove it, and it stays where it is.
        var pair = episode(1, opening: .init(start: 75, end: 141))
        pair.sameIn = [1, 2]
        matcher = OpeningMatcher(episodes: [pair])
        found = findings(&matcher, to: 400, parts: parts)
        XCTAssertEqual(found.map(\.basis), [.paired, .paired, .known])
        XCTAssertEqual(found.last?.opening, HeardOpening(start: 89.5, end: 158.8))

        // A shorter middle.
        matcher = OpeningMatcher(episodes: [episode(1, opening: .init(start: 75, end: 141))])
        found = findings(&matcher, to: 400, parts: [(89...117, 14.5), (119...148, 8.5)])
        XCTAssertEqual(found.last?.opening, HeardOpening(start: 89.5, end: 149.5))
    }

    /// Without it, only the second part would be long enough, and the button would come in the middle.
    func testTwoEpisodesTellAnOpeningWithAnotherMiddle() throws {
        var matcher = OpeningMatcher(episodes: [episode(1)])
        var found = findings(&matcher, to: 400, parts: [(89...117, 14.5), (126...158, 17.8)])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(try XCTUnwrap(found.first?.opening).start, 91, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(found.first?.opening).end, 159, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(found.first?.taught).start, 76.5, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(found.first?.taught).end, 141.2, accuracy: 1)

        // The first part is long enough on its own, but its end isn't the opening's: the skip would stop
        // in the middle. The rest is waited for.
        matcher = OpeningMatcher(episodes: [episode(1)])
        found = findings(&matcher, to: 400, parts: [(50...100, 10), (104...160, 14)])
        XCTAssertEqual(found.map(\.opening), [.init(start: 52, end: 161)])
        XCTAssertEqual(found.map(\.isCorrection), [false])

        // Where the middle is so long that nobody can know of the rest, the end is put right.
        matcher = OpeningMatcher(episodes: [episode(1)])
        found = findings(&matcher, to: 400, parts: [(50...100, 10), (112...160, 13)])
        XCTAssertEqual(found.map(\.opening), [.init(start: 52, end: 101), .init(start: 52, end: 161)])
        XCTAssertEqual(found.map(\.isCorrection), [false, true])

        // Music of the story right after it is no part of it, and neither is what makes it too long.
        matcher = OpeningMatcher(episodes: [episode(1)])
        found = findings(&matcher, to: 400, parts: [(50...130, 10), (133...136, 12)])
        XCTAssertEqual(found.map(\.opening), [.init(start: 52, end: 131)])
        matcher = OpeningMatcher(episodes: [episode(1)])
        found = findings(&matcher, to: 500, parts: [(50...140, 10), (143...350, 12)])
        XCTAssertEqual(found.first?.opening, HeardOpening(start: 52, end: 141))

        // A few seconds of a recap before it, or two scenes far apart, are no part of it.
        matcher = OpeningMatcher(episodes: [episode(1)])
        found = findings(&matcher, to: 400, parts: [(20...30, 5), (42...100, 9)])
        XCTAssertEqual(found.map(\.opening), [.init(start: 44, end: 101)])
        matcher = OpeningMatcher(episodes: [episode(1)])
        XCTAssertTrue(findings(&matcher, to: 400, parts: [(20...45, 5), (70...95, 9)]).isEmpty)
    }

    // MARK: Another season's

    private func ofAnotherSeason(_ opening: HeardOpening) -> HeardEpisode {
        var one = episode(1, opening: opening)
        one.isOfAnotherSeason = true
        return one
    }

    func testAnotherSeasonsOpeningIsOfferedAtOnceAndKnownWhenItIsOver() throws {
        var matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        let found = findings(&matcher, to: 400, same: 198...289, shift: 100)
        XCTAssertEqual(found.map(\.finding.basis), [.guessed, .inherited])
        XCTAssertEqual(found.map(\.finding.opening), [HeardOpening(start: 200, end: 290), HeardOpening(start: 200, end: 290)])
        XCTAssertLessThanOrEqual(try XCTUnwrap(found.first).at, 205)
        XCTAssertGreaterThan(try XCTUnwrap(found.last).at, 289)
        XCTAssertTrue(found.allSatisfy { $0.finding.taught == nil })
        // Its last seconds are too quiet to be recognized.
        matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        let quiet = findings(&matcher, to: 400, same: 198...284, shift: 100)
        XCTAssertEqual(quiet.last?.finding, found.last?.finding)
    }

    func testAShorterCutOfAnotherSeasonsOpeningEndsWhereItEndsHere() throws {
        // Its first 50 seconds.
        var matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        var found = findings(&matcher, to: 400, same: 198...249, shift: 100).map(\.finding)
        XCTAssertEqual(found.map(\.basis), [.guessed, .guessed], "not told to others")
        XCTAssertEqual(found.last?.opening.start, 200)
        XCTAssertEqual(try XCTUnwrap(found.last).opening.end, 250, accuracy: 1)
        XCTAssertEqual(found.last?.isCorrection, true)
        // And its last 50.
        matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        found = findings(&matcher, to: 400, same: 238...289, shift: 100).map(\.finding)
        XCTAssertEqual(found.map(\.basis), [.guessed, .guessed])
        XCTAssertEqual(try XCTUnwrap(found.first).opening.start, 240, accuracy: 1)
        XCTAssertEqual(found.last?.opening, found.first?.opening)
        // As short as a title card.
        matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        found = findings(&matcher, to: 400, same: 198...207, shift: 100).map(\.finding)
        XCTAssertEqual(try XCTUnwrap(found.last).opening.end, 208, accuracy: 1)
        // A few bars from its middle only play in a scene.
        matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        XCTAssertTrue(findings(&matcher, to: 400, same: 230...245, shift: 100).isEmpty)
    }

    /// The window that begins at a time, with the parts of the other season's opening heard then.
    private func parts(_ matcher: inout OpeningMatcher, _ part: (Double) -> Double?) -> [OpeningMatcher.Finding] {
        stride(from: 0.0, to: 400, by: OpeningMatcher.hop).compactMap { time in
            matcher.add(at: time, hits: part(time).map { [Hit(episode: 0, time: $0)] } ?? [])
        }
    }

    func testAnotherSeasonsOpeningWithoutItsMiddleEndsWithItsLastPart() {
        var matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        // Its first 20 seconds and its last 20.
        let found = parts(&matcher) { time in
            switch time {
            case 198...218: time - 100
            case 220...239: time - 50
            default: nil
            }
        }
        XCTAssertEqual(found.last?.basis, .inherited)
        XCTAssertEqual(found.last?.opening, HeardOpening(start: 200, end: 240))
    }

    func testAnotherSeasonsOpeningAtAnotherSpeed() throws {
        // The picture runs 4 % faster here, as on European discs.
        var matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        let found = parts(&matcher) { (199...286).contains($0) ? 100 + ($0 - 200) * 1.0427 : nil }
        XCTAssertEqual(found.last?.basis, .inherited)
        XCTAssertEqual(try XCTUnwrap(found.last).opening.start, 200, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(found.last).opening.end, 286.3, accuracy: 0.5)
    }

    func testSomebodyTalksOverAnotherSeasonsOpening() {
        var matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        let found = parts(&matcher) { ((198...230).contains($0) || (240...282).contains($0)) ? $0 - 100 : nil }
        XCTAssertEqual(found.map(\.opening.end), [290, 231, 290, 290], "it seemed over, and then it went on")
        XCTAssertEqual(found.last?.basis, .inherited)
    }

    /// What is hard to hear in the middle is hard to hear at the edges too.
    func testAnotherSeasonsOpeningInNoiseBeginsWhereItBegins() {
        var matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        // Its first seconds aren't recognized, and neither are four in the middle.
        var found = parts(&matcher) { ((206...230).contains($0) || (235...289).contains($0)) ? $0 - 100 : nil }
        XCTAssertEqual(found.first?.opening, HeardOpening(start: 208, end: 290))
        XCTAssertEqual(found.last?.opening, HeardOpening(start: 200, end: 290))
        XCTAssertEqual(found.last?.basis, .inherited)
        // Heard well all the time, those seconds aren't there.
        matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        found = parts(&matcher) { (206...289).contains($0) ? $0 - 100 : nil }
        XCTAssertEqual(found.last?.opening, HeardOpening(start: 208, end: 290))
        XCTAssertEqual(found.last?.basis, .guessed)
    }

    /// A longer piece is recognized for as long as some of the song is in it, so it goes on when the song is over.
    func testALongerPieceBridgesTheNoiseAndMovesNoEnd() throws {
        func hits(at time: Double, until end: Double) -> [Hit] {
            switch time {
            case 198...end where !(220...250).contains(time): [Hit(episode: 0, time: time - 100)]
            case 198...(end + 3): [Hit(episode: 0, time: time - 100, reach: OpeningMatcher.reach)]
            default: []
            }
        }
        // Nobody knows it yet: both edges are as they were heard.
        var matcher = OpeningMatcher(episodes: [episode(1)])
        var found = stride(from: 0.0, to: 400, by: 1).compactMap { matcher.add(at: $0, hits: hits(at: $0, until: 289)) }
        XCTAssertEqual(try XCTUnwrap(found.first).opening.start, 200, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(found.first).opening.end, 290, accuracy: 1)
        // A shorter cut of another season's.
        matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        found = stride(from: 0.0, to: 400, by: 1).compactMap { matcher.add(at: $0, hits: hits(at: $0, until: 259)) }
        XCTAssertEqual(try XCTUnwrap(found.last).opening.end, 260, accuracy: 1)
    }

    func testASeekLeavesAnotherSeasonsOpeningAsItWas() {
        var matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        var found = findings(&matcher, to: 230, same: 198...229, shift: 100).map(\.finding)
        matcher.gap()
        for time in stride(from: 320.0, to: 340, by: 1) { if let more = matcher.add(at: time, hits: []) { found.append(more) } }
        XCTAssertEqual(found.map(\.opening), [HeardOpening(start: 200, end: 290)], "nobody heard where it ends")
    }

    func testTheSeasonThatPlaysMoreOfTheOpeningTellsItsEnd() {
        // One season has only its first 10 seconds.
        var card = episode(2, opening: .init(start: 50, end: 60))
        card.isOfAnotherSeason = true
        var matcher = OpeningMatcher(episodes: [card, ofAnotherSeason(.init(start: 100, end: 190))])
        let found = stride(from: 0.0, to: 400, by: OpeningMatcher.hop).compactMap { time -> OpeningMatcher.Finding? in
            var hits: [Hit] = []
            if (198...209).contains(time) { hits.append(Hit(episode: 0, time: time - 150)) }
            if (198...289).contains(time) { hits.append(Hit(episode: 1, time: time - 100)) }
            return matcher.add(at: time, hits: hits)
        }
        XCTAssertEqual(found.last?.opening, HeardOpening(start: 200, end: 290))
        XCTAssertEqual(found.filter { $0.basis == .inherited }.count, 1)
    }

    func testWhatIsAroundAnotherSeasonsOpeningIsNoPartOfIt() throws {
        // The same logo plays before it, and the same jingle in another place.
        var matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        let found = findings(&matcher, to: 400, same: 180...289, shift: 100)
        XCTAssertEqual(found.map(\.finding.opening), [HeardOpening(start: 200, end: 290), HeardOpening(start: 200, end: 290)])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(found.first).at, 202, "the logo tells nothing")
        matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        XCTAssertTrue(findings(&matcher, to: 400, same: 298...340, shift: 100).isEmpty)
    }

    func testAnotherSeasonsOpeningWithALongerMiddleIsKnown() throws {
        var matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        let found = stride(from: 0.0, to: 400, by: OpeningMatcher.hop).compactMap { time -> OpeningMatcher.Finding? in
            // 40 s, then 5 s more than there, then the rest.
            let hits = switch time {
            case 198...237: [Hit(episode: 0, time: time - 100)]
            case 248...294: [Hit(episode: 0, time: time - 105)]
            default: [Hit]()
            }
            return matcher.add(at: time, hits: hits)
        }
        XCTAssertEqual(found.first?.basis, .guessed)
        XCTAssertEqual(found.last?.basis, .inherited)
        XCTAssertEqual(found.last?.opening, HeardOpening(start: 200, end: 295))
    }

    func testTheNearestSeasonsAreTriedFirst() {
        XCTAssertEqual(OpeningSound.otherSeasons(than: 3, in: [0, 1, 1, 2, 3, 3, 4, 5, 6]), [2, 4, 1, 5, 6])
        XCTAssertEqual(OpeningSound.otherSeasons(than: 1, in: [1, 1]), [])
        // A download lists its own season and the first episode after it.
        XCTAssertEqual(OpeningSound.otherSeasons(than: 3, in: [3, 3, 4]), [2, 4, 1])
        XCTAssertEqual(OpeningSound.otherSeasons(than: 2, in: []), [1])
        XCTAssertEqual(OpeningSound.otherSeasons(than: 0, in: [0]), [])
        XCTAssertEqual(OpeningSound.otherSeasons(than: 2024, in: [2024]), Array((2014...2023).reversed()))

        let opening = HeardOpening(start: 100, end: 190)
        var unsure = episode(9, opening: opening), pair = episode(8, opening: opening)
        (unsure.isUnsure, pair.sameIn) = (true, [7, 8])
        let known = [
            2: [episode(1, opening: opening), episode(2, opening: opening), episode(3, opening: opening), unsure, pair, episode(4)],
            4: [episode(5, heard: 0...120, opening: opening)],
            1: [episode(6, opening: opening)],
        ]
        let found = OpeningSoundStore.ofOtherSeasons([2, 4, 1, 5]) { known[$0] ?? [] }
        XCTAssertEqual(found.map(\.episode), [2, 3, 6], "whole and certain ones only, the last two of a season")
        XCTAssertTrue(found.allSatisfy { $0.isOfAnotherSeason == true })
        let many = OpeningSoundStore.ofOtherSeasons([2, 1, 4, 5]) { _ in known[2]! }
        XCTAssertEqual(many.count, OpeningSoundStore.maxOfOtherSeasons)
    }

    /// The season's first episode had the opening from another season, which plays only its first minute.
    private func inherited(heard: ClosedRange<Double> = 0...600) -> HeardEpisode {
        var one = episode(1, heard: heard, opening: .init(start: 100, end: 160))
        one.isInherited = true
        return one
    }

    func testTheNextEpisodeTellsThatThisSeasonPlaysMoreOfTheOpening() throws {
        var matcher = OpeningMatcher(episodes: [inherited()])
        var found = findings(&matcher, to: 400, same: 198...289, shift: 100)
        XCTAssertEqual(found.map(\.finding.basis), [.inherited, .known])
        XCTAssertLessThanOrEqual(try XCTUnwrap(found.first).at, 204, "the button doesn't wait for it")
        XCTAssertEqual(found.first?.finding.opening, HeardOpening(start: 200, end: 260))
        XCTAssertEqual(found.last?.finding.opening, HeardOpening(start: 200, end: 290))
        XCTAssertEqual(found.last?.finding.taught, HeardOpening(start: 100, end: 190))
        // More before it.
        matcher = OpeningMatcher(episodes: [inherited()])
        found = findings(&matcher, to: 400, same: 178...259, shift: 100)
        XCTAssertEqual(found.last?.finding.opening, HeardOpening(start: 180, end: 260))
        // All of it was heard before the skip or not: the rest plays after it.
        matcher = OpeningMatcher(episodes: [inherited()])
        _ = findings(&matcher, to: 230, same: 198...229, shift: 100)
        matcher.gap()
        found = findings(&matcher, from: 260, to: 400, same: 260...289, shift: 100)
        XCTAssertEqual(found.last?.finding.opening, HeardOpening(start: 200, end: 290))
        XCTAssertEqual(found.last?.finding.basis, .known)
    }

    func testTheNextEpisodeTellsThatAnotherSeasonsOpeningIsAllOfIt() throws {
        var matcher = OpeningMatcher(episodes: [inherited()])
        let found = findings(&matcher, to: 400, same: 198...259, shift: 100).map(\.finding)
        XCTAssertEqual(found.map(\.basis), [.inherited, .known])
        XCTAssertEqual(found.map(\.opening), [HeardOpening(start: 200, end: 260), HeardOpening(start: 200, end: 260)])
        XCTAssertEqual(found.last?.taught, HeardOpening(start: 100, end: 160))
        // Nobody heard how the first episode goes on, or this one was heard only up to the middle.
        matcher = OpeningMatcher(episodes: [inherited(heard: 0...161)])
        XCTAssertEqual(findings(&matcher, to: 400, same: 198...259, shift: 100).map(\.finding.basis), [.inherited])
        matcher = OpeningMatcher(episodes: [inherited()])
        XCTAssertEqual(findings(&matcher, to: 400, same: 198...230, shift: 100).map(\.finding.basis), [.inherited])
        // A scene both episodes play is no opening, and what is right before it in another place no part of it.
        matcher = OpeningMatcher(episodes: [inherited()])
        XCTAssertTrue(findings(&matcher, to: 500, same: 300...380, shift: 20).isEmpty)
        matcher = OpeningMatcher(episodes: [inherited()])
        let recap = findings(&matcher, to: 400, parts: [(180...194, 110), (198...259, 100)])
        XCTAssertTrue(recap.allSatisfy { $0.opening == HeardOpening(start: 200, end: 260) })
        // Nor does it keep the longer end from being heard.
        matcher = OpeningMatcher(episodes: [inherited()])
        let longer = findings(&matcher, to: 400, parts: [(158...194, 95), (198...289, 100)])
        XCTAssertEqual(longer.last?.opening, HeardOpening(start: 200, end: 290))
    }

    func testAnotherSeasonsOpeningIsHeardAsFarAsItGoesHere() throws {
        let opening = HeardOpening(start: 200, end: 290)
        var matcher = OpeningMatcher(episodes: [ofAnotherSeason(.init(start: 100, end: 190))])
        XCTAssertNil(matcher.heardEnd(of: opening))
        _ = findings(&matcher, to: 231, same: 198...249, shift: 100)
        XCTAssertEqual(try XCTUnwrap(matcher.heardEnd(of: opening)), 231, accuracy: 1)
        _ = findings(&matcher, from: 231, to: 255, same: 198...249, shift: 100)
        XCTAssertEqual(try XCTUnwrap(matcher.heardEnd(of: opening)), 250, accuracy: 1, "nothing of it comes any more")
        _ = findings(&matcher, from: 255, to: 260, same: 198...249, shift: 100)
        XCTAssertEqual(matcher.heardEnd(of: opening), .infinity, "it is over, and its end was put right")
    }

    /// The other episode has the refrain twice, so the opening sounds like two places of it at once.
    func testARefrainMovesNoEnd() {
        var matcher = OpeningMatcher(episodes: [episode(1, opening: .init(start: 100, end: 190))])
        let found = findings(&matcher, to: 400, parts: [(198...289, 100), (218...230, 88), (232...245, 112)])
        XCTAssertEqual(found.first?.opening, HeardOpening(start: 200, end: 290))
        XCTAssertFalse(found.contains(where: \.isCorrection))
    }

    /// As a real song was recognized: its motifs come back, and none of them is the part before the middle.
    func testMotifsThatComeBackAreNotThePartBeforeTheMiddle() {
        let parts: [(same: ClosedRange<Double>, shift: Double)] = [
            (65...99, 25), (75...80, -40.91), (86...88, 34.42), (103...155, 28.98), (145...150, 94.9)
        ]
        var matcher = OpeningMatcher(episodes: [episode(1, opening: .init(start: 42, end: 127))])
        var found = findings(&matcher, to: 400, parts: parts).filter { $0.opening.start == 67 }
        XCTAssertEqual(found.map(\.isCorrection), [false, true])
        XCTAssertEqual(found.last?.opening.end ?? 0, 156, accuracy: 0.1)

        matcher = OpeningMatcher(episodes: [episode(1)])
        found = findings(&matcher, to: 400, parts: parts)
        XCTAssertEqual(found.map(\.opening), [.init(start: 67, end: 156)])
    }

    func testAShortSharedSoundIsNoOpening() {
        var matcher = OpeningMatcher(episodes: [episode(1)])
        XCTAssertTrue(findings(&matcher, to: 200, same: 50...70, shift: 0).isEmpty)
    }

    func testAWholeSharedEpisodeIsNoOpening() {
        var matcher = OpeningMatcher(episodes: [episode(1)])
        XCTAssertTrue(findings(&matcher, to: 500, same: 0...400, shift: 0).isEmpty)
    }

    func testAnOpeningWithoutItsBeginningTeachesNothing() {
        var matcher = OpeningMatcher(episodes: [episode(1)])
        // Playback went on from the middle of the opening.
        XCTAssertTrue(findings(&matcher, from: 230, to: 400, same: 230...289, shift: 100).isEmpty)
    }

    func testTheOtherEpisodeHasToGoOnPastTheOpening() {
        // It was skipped by hand after 40 s, so its sound ends inside the opening.
        var matcher = OpeningMatcher(episodes: [episode(1, heard: 0...140)])
        XCTAssertTrue(findings(&matcher, to: 400, same: 198...239, shift: 100).isEmpty)
    }

    /// A beat that is alike, wind, and a scene told again.
    func testWhatAgreesALittleIsNoOpening() {
        func found(_ strength: Double, shift: Double = 100, at same: ClosedRange<Double> = 1200...1260, in other: HeardEpisode? = nil) -> Int {
            var matcher = OpeningMatcher(episodes: [other ?? episode(1, heard: 0...2000)])
            return (0...1300).map(Double.init).compactMap {
                matcher.add(at: $0, hits: same.contains($0) ? [Hit(episode: 0, time: $0 - shift, strength: strength)] : [])
            }.count
        }
        XCTAssertEqual(found(0.5), 1)
        XCTAssertEqual(found(0.06), 0)
        XCTAssertEqual(found(0.06, in: episode(1, heard: 0...2000, opening: .init(start: 1100, end: 1160))), 0, "known, but not here")
        XCTAssertEqual(found(0.5, shift: -780, at: 20...80), 0, "a recap of a later scene")
    }

    /// The edge windows are only partly in it, and agree that much less.
    func testTheEdgesAreToldByHowMuchAgreesThere() throws {
        for off in [0, 0.3, 0.5, 0.8] {
            let start = 200 + off, end = 290 - off
            var matcher = OpeningMatcher(episodes: [episode(1)])
            let found = stride(from: 0.0, through: 400, by: 1).compactMap { time -> OpeningMatcher.Finding? in
                let share = (min(time + OpeningMatcher.window, end) - max(time, start)) / OpeningMatcher.window
                return matcher.add(at: time, hits: share * OpeningMatcher.window < OpeningMatcher.overlap ? [] : [Hit(episode: 0, time: time - 100, strength: share)])
            }
            XCTAssertEqual(found.count, 1)
            XCTAssertEqual(try XCTUnwrap(found.first).opening.start, start, accuracy: 0.35)
            XCTAssertEqual(try XCTUnwrap(found.first).opening.end, end, accuracy: 0.35)
        }
    }

    /// A film plays at 24 frames a second here and at 25 there.
    func testAnOpeningAtAnotherSpeedEndsWhereItDoes() throws {
        let speed = 25 * 1001 / 24_000.0
        var matcher = OpeningMatcher(episodes: [episode(1, opening: .init(start: 100, end: 190))])
        let found = (0...400).map(Double.init).compactMap { time -> OpeningMatcher.Finding? in
            let there = 100 + (time - 200) * speed
            return matcher.add(at: time, hits: (98...189).contains(there) ? [Hit(episode: 0, time: there, strength: 0.8, speed: speed)] : [])
        }
        XCTAssertEqual(try XCTUnwrap(found.last).opening.start, 200, accuracy: 0.3)
        XCTAssertEqual(try XCTUnwrap(found.last).opening.end, 200 + 90 / speed, accuracy: 0.3)
    }

    func testASeekEndsWhatWasGoingOn() {
        var matcher = OpeningMatcher(episodes: [episode(1)])
        XCTAssertTrue(findings(&matcher, to: 240, same: 198...240, shift: 100).isEmpty)
        matcher.gap()
        XCTAssertTrue(findings(&matcher, from: 285, to: 400, same: 285...289, shift: 100).isEmpty)
    }

    // MARK: Which opening counts

    private func intro(_ start: Double, _ end: Double, _ provider: String) -> SkipInterval {
        SkipInterval(startTime: start, endTime: end, type: "intro", provider: provider)
    }

    /// The file's own chapters and Plex's markers stay; IntroDB's times may come from another release.
    func testTheSoundGoesBeforeIntroDBAndNotBeforeTheFilesOwnTimes() {
        let sound = intro(200, 290, OpeningSound.provider)
        let soundEnding = SkipInterval(startTime: 1301, endTime: 1391, type: "outro", provider: OpeningSound.provider)
        let outro = SkipInterval(startTime: 1300, endTime: 1390, type: "outro", provider: "introdb")
        let recap = SkipInterval(startTime: 0, endTime: 60, type: "recap", provider: "introdb")
        XCTAssertEqual(OpeningSound.merged(sound: [sound], others: [outro]), [sound, outro])
        XCTAssertEqual(OpeningSound.merged(sound: [sound], others: [intro(90, 180, "introdb-season"), outro]), [sound, outro])
        XCTAssertEqual(OpeningSound.merged(sound: [sound], others: [intro(90, 180, "introdb"), outro]), [sound, outro])
        // Like an episode that only IntroDB told.
        let unsure = intro(200, 290, OpeningSound.unsureProvider)
        XCTAssertEqual(OpeningSound.merged(sound: [unsure], others: [outro]), [unsure, outro])
        XCTAssertEqual(OpeningSound.merged(sound: [unsure], others: [intro(90, 180, "introdb")]), [intro(90, 180, "introdb")])
        for provider in ["chapters", PlexSkipMarkers.provider] {
            let marked = intro(201, 291, provider)
            XCTAssertEqual(OpeningSound.merged(sound: [sound], others: [marked, outro]), [marked, outro])
        }
        XCTAssertEqual(OpeningSound.merged(sound: [], others: [outro]), [outro])
        XCTAssertEqual(OpeningSound.merged(sound: [soundEnding, sound], others: [recap]), [recap, sound, soundEnding])
        XCTAssertEqual(OpeningSound.merged(sound: [soundEnding, sound], others: [outro]), [sound, soundEnding])
        let guessed = SkipInterval(startTime: 1200, endTime: 1290, type: "outro", provider: "introdb-season")
        XCTAssertEqual(OpeningSound.merged(sound: [soundEnding], others: [guessed]), [soundEnding])
    }

    // MARK: Endings

    func testAnEndingIsLookedForInTheLastMinutesOnly() {
        XCTAssertNil(OpeningSound.endingStretch(ofDuration: 0))
        XCTAssertEqual(OpeningSound.endingStretch(ofDuration: 1440), 960...1440)
        XCTAssertEqual(OpeningSound.endingStretch(ofDuration: 300), 150...300)
    }

    /// Its song plays whole, and the rest of the credits comes after it.
    func testAFilmsEndingIsLongerAndEarlier() {
        XCTAssertEqual(OpeningSound.endingStretch(ofDuration: 6500), 5600...6500)
        XCTAssertNotNil(OpeningSound.ending(start: 6100, end: 6370, duration: 6500))
        XCTAssertNil(OpeningSound.ending(start: 5900, end: 6450, duration: 6500))
        // In an episode a song that long is told by a piece of it, and the rest isn't there.
        XCTAssertNil(OpeningSound.ending(start: 1150, end: 1420, duration: 1440))
    }

    func testAThemeInTheMiddleOfTheStoryIsNoEnding() {
        XCTAssertNil(OpeningSound.ending(start: 960, end: 1050, duration: 1440))
        let ending = OpeningSound.ending(start: 1300, end: 1390, duration: 1440)
        XCTAssertEqual(ending?.isEnding, true)
        XCTAssertEqual(ending?.provider, OpeningSound.provider)
        // A scene after it is played, not skipped.
        XCTAssertEqual(ending?.followingPostCreditsScene(intervals: [], duration: 1440)?.startTime, 1390)
        XCTAssertEqual(OpeningSound.ending(start: 1352, end: 1442, duration: 1440)?.endTime, 1440)
    }

    func testAnEndingMarkedBySomebodyNeedsNoListening() {
        func outro(_ provider: String, _ type: String = "outro") -> SkipInterval {
            SkipInterval(startTime: 1300, endTime: 1390, type: type, provider: provider)
        }
        XCTAssertTrue(OpeningSound.hasMarkedEnding(in: [outro("chapters")]))
        XCTAssertTrue(OpeningSound.hasMarkedEnding(in: [outro(OpeningSound.keptProvider)]))
        // Those are checked: the song may be somewhere else in this file.
        XCTAssertFalse(OpeningSound.hasMarkedEnding(in: [outro("introdb")]))
        XCTAssertFalse(OpeningSound.hasMarkedEnding(in: [outro(OpeningSound.sharedProvider)]))
        XCTAssertTrue(OpeningSound.hasMarkedEnding(in: [outro(PlexSkipMarkers.provider, SkipInterval.creditsBeforeSceneType)]))
        XCTAssertFalse(OpeningSound.hasMarkedEnding(in: [outro("introdb-season"), outro(OpeningSound.provider), intro(1, 91, "introdb")]))
    }

    /// Every episode closes with the same jingle, and the credits before it can be longer or shorter.
    func testAnEndingIsToldByItsBeginningOnly() {
        var known = episode(1, heard: 1300...1340, opening: .init(start: 1300, end: 1340))
        known.isToldByBeginning = true
        var matcher = OpeningMatcher(episodes: [known])
        XCTAssertTrue(findings(&matcher, to: 1500, same: 1430...1440, shift: 100).isEmpty)
        matcher = OpeningMatcher(episodes: [known])
        XCTAssertEqual(findings(&matcher, to: 1500, same: 1405...1440, shift: 100).map(\.finding.opening), [.init(start: 1400, end: 1440)])
    }

    /// The first card comes seven seconds into the song, and the other episode knows the ending from the card.
    func testAnEndingIsFoundWhereItsMusicBeganBeforeTheFirstCard() {
        var known = episode(1, heard: 1280...1390, opening: .init(start: 1300, end: 1385))
        known.isToldByBeginning = true
        func found(_ strength: Double?) -> [OpeningMatcher.Finding] {
            var matcher = OpeningMatcher(episodes: [known])
            return stride(from: 1380, to: 1500, by: OpeningMatcher.hop).compactMap { time in
                matcher.add(at: time, hits: 1393...1485 ~= time ? [Hit(episode: 0, time: time - 100, strength: strength)] : [])
            }
        }
        XCTAssertEqual(found(0.6).map(\.opening), [.init(start: 1400, end: 1485)])
        XCTAssertEqual(found(0.6).first?.basis, .known)
        // The same beat under a scene agrees less, and so could a scene played again.
        XCTAssertTrue(found(0.24).isEmpty)
        XCTAssertTrue(found(nil).isEmpty)
    }

    func testOnlyAWholeEndingMeasuredOnThisFileTeachesTheNextEpisodes() {
        func ending(_ provider: String, _ start: Double = 1300, _ end: Double = 1340, _ type: String = "outro") -> SkipInterval {
            SkipInterval(startTime: start, endTime: end, type: type, provider: provider)
        }
        let measured = { OpeningSound.measuredEnding(in: $0, duration: 1340) }
        XCTAssertEqual(measured([intro(60, 90, "chapters"), ending(FilmCredits.provider, 1300, 1345)]), .init(start: 1300, end: 1340))
        XCTAssertNotNil(measured([ending("chapters")]))
        XCTAssertNil(measured([ending("introdb")]))
        XCTAssertNil(measured([ending(OpeningSound.provider)]))
        XCTAssertNil(measured([]))
        // A scene between them isn't skipped, and the music doesn't know about it.
        XCTAssertNil(measured([ending(FilmCredits.provider, 1200, 1230, SkipInterval.creditsBeforeSceneType), ending(FilmCredits.provider)]))
    }

    func testAnEndingIsListenedToWhereTheOtherEpisodesHadIt() {
        let songs = [episode(1, opening: .init(start: 1300, end: 1340)), episode(2, opening: .init(start: 1262, end: 1300))]
        XCTAssertEqual(OpeningSamples.endingPlaces(like: songs, duration: 2000), [1970, 1978])
        XCTAssertEqual(OpeningSamples.endingPlaces(like: songs + [episode(3, opening: .init(start: 1200, end: 1300))], duration: 2000), [1970, 1978, 1910, 1918])
        XCTAssertEqual(OpeningSamples.endingPlaces(like: [], duration: 2000), [])
        // The closing music repeats every 16 seconds, and it began under the last scene.
        XCTAssertFalse(OpeningSamples.isEndingPlace(1944, like: songs, duration: 2000))
        XCTAssertTrue(OpeningSamples.isEndingPlace(1955, like: songs, duration: 2000))
        XCTAssertFalse(OpeningSamples.isEndingPlace(1960, like: [], duration: 2000))
    }

    /// Beside the closing credits nobody wants to mark an opening. Where there is another episode to compare with, the
    /// offer waits for the end of the listening, so a short episode needs time after that as well.
    func testMarkingTheOpeningIsOfferedOnlyWhereOneCanBe() {
        XCTAssertTrue(SkipMarking.isOpeningNear(at: 600, of: 2895))
        XCTAssertFalse(SkipMarking.isOpeningNear(at: 2828, of: 2895))
        XCTAssertTrue(SkipMarking.isOpeningNear(at: OpeningSound.listenSeconds, of: 1420))
        XCTAssertFalse(SkipMarking.isOpeningNear(at: 1330, of: 1420))
    }

    /// Set by hand once the listening is over, the opening is learned from what was heard of the file before.
    func testAnOpeningSetByHandIsLearnedFromWhatWasHeardBefore() {
        let mark = HeardOpening(start: 126, end: 216), before = episode(1, heard: 0...290)
        let nothing = OpeningSound.learned(HeardEpisode(episode: 1), by: nil, marked: mark, isSure: true)
        XCTAssertLessThan(nothing.heardOpeningSeconds, OpeningListener.shortestPiece)
        let learned = OpeningSound.learned(HeardEpisode(episode: 1).filled(from: before), by: nil, marked: mark, isSure: true)
        XCTAssertEqual(learned.opening, mark)
        XCTAssertTrue(learned.isCertain && learned.hasWholeOpening)
        // What this time heard as well isn't there twice.
        XCTAssertEqual(before.filled(from: episode(1, heard: 60...120)).pieces, before.pieces)
        XCTAssertEqual(before.filled(from: nil), before)
        let both = episode(1, heard: 200...290).filled(from: episode(1, heard: 0...150))
        XCTAssertTrue(both.covers(0, 150) && both.covers(200, 290))
    }

    func testTheEndingsOfAShowStandBesideItsOpenings() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let show = OpeningSoundStore.endings(of: "tt1"), whole = 1300.0...1340.0
        OpeningSoundStore.save(episode(1, opening: .init(start: 60, end: 90)), taught: [:], show: "tt1", season: 2, in: folder)
        for (season, number) in [(1, 10), (2, 1), (2, 2)] {
            OpeningSoundStore.save(episode(number, heard: whole, opening: .init(start: 1300, end: 1340)), taught: [:], show: show, season: season, in: folder)
        }
        var unsure = episode(3, heard: whole, opening: .init(start: 1300, end: 1340))
        unsure.isUnsure = true
        OpeningSoundStore.save(unsure, taught: [:], show: show, season: 2, in: folder)
        let songs = OpeningSoundStore.loadEndings(show: "tt1", season: 2, without: 2, in: folder)
        XCTAssertEqual(songs.map(\.episode), [1, 10])
        XCTAssertTrue(songs.allSatisfy { $0.isToldByBeginning == true })
        XCTAssertEqual(OpeningSoundStore.load(show: "tt1", season: 2, in: folder).count, 1)
    }

    /// Many shows play another song after every episode.
    func testThreeEndingsWithAnotherSongAreEnoughToAskNoMore() {
        var one = episode(1, opening: .init(start: 1300, end: 1340))
        let two = episode(2, opening: .init(start: 1300, end: 1340))
        let three = episode(3, opening: .init(start: 1300, end: 1340))
        XCTAssertTrue(OpeningSoundStore.areEndingsAlike([one, two]))
        XCTAssertFalse(OpeningSoundStore.areEndingsAlike([one, two, three]))
        one.isAlike = true
        XCTAssertTrue(OpeningSoundStore.areEndingsAlike([one, two, three]))
    }

    func testOnlyAnOpeningSomebodyMarkedIsLearned() {
        XCTAssertNil(OpeningSound.marked(in: [intro(200, 290, OpeningSound.provider), intro(200, 290, "introdb-season")]))
        XCTAssertNil(OpeningSound.marked(in: [intro(0, 400, "introdb"), intro(0, 2, "introdb")]))
        XCTAssertEqual(OpeningSound.marked(in: [intro(100, 190, "introdb")])?.startTime, 100)
    }

    func testWhatTheNextEpisodesLearn() {
        let marked = HeardOpening(start: 100, end: 190), near = HeardOpening(start: 104, end: 194), far = HeardOpening(start: 300, end: 390)
        func learned(_ heard: HeardOpening?, _ basis: OpeningMatcher.Basis?, _ marked: HeardOpening?, isSure: Bool) -> HeardEpisode {
            OpeningSound.learned(episode(1, opening: heard), by: basis, marked: marked, isSure: isSure)
        }
        XCTAssertEqual(learned(far, .known, marked, isSure: false).opening, far, "the song itself goes before another release's time")
        XCTAssertEqual(learned(near, .repeated, marked, isSure: false).opening, near)
        XCTAssertEqual(learned(far, .repeated, marked, isSure: false).opening, marked, "a scene played again")
        XCTAssertFalse(learned(far, .repeated, marked, isSure: false).hasSureOpening)
        XCTAssertFalse(learned(nil, nil, marked, isSure: false).hasSureOpening)
        XCTAssertEqual(learned(far, .known, marked, isSure: true).opening, marked)
        XCTAssertTrue(learned(nil, nil, marked, isSure: true).hasSureOpening)
        XCTAssertEqual(learned(far, .repeated, nil, isSure: false).opening, far)
    }

    /// An opening two episodes told is shown like any other, but stays open until something else says so too.
    func testWhatTwoEpisodesToldIsCertainOnceSomethingElseAgrees() {
        let marked = HeardOpening(start: 100, end: 190), near = HeardOpening(start: 104, end: 194), far = HeardOpening(start: 300, end: 390)
        func learned(_ heard: HeardOpening, _ basis: OpeningMatcher.Basis, _ marked: HeardOpening?, isSure: Bool = false) -> HeardEpisode {
            var one = episode(3, opening: heard)
            one.sameIn = [1, 2]
            return OpeningSound.learned(one, by: basis, marked: marked, isSure: isSure)
        }
        XCTAssertFalse(learned(near, .paired, nil).isCertain)
        XCTAssertTrue(learned(near, .paired, nil).hasSureOpening)
        XCTAssertTrue(learned(near, .paired, marked).isCertain)
        XCTAssertTrue(learned(near, .repeated, marked).isCertain)
        XCTAssertEqual(learned(far, .paired, marked).opening, far, "the song itself goes before another release's time")
        XCTAssertFalse(learned(far, .paired, marked).isCertain)
        XCTAssertEqual(learned(far, .paired, marked, isSure: true).opening, marked)
        XCTAssertTrue(learned(far, .paired, marked, isSure: true).isCertain)
    }

    func testAThirdEpisodeProvesAnOpeningWithoutDelayingTheButton() throws {
        var pair = episode(1, opening: .init(start: 100, end: 190))
        pair.sameIn = [1, 2]
        var matcher = OpeningMatcher(episodes: [pair])
        let found = findings(&matcher, to: 400, same: 198...289, shift: 100)
        XCTAssertEqual(found.map(\.finding.basis), [.paired, .known])
        XCTAssertEqual(found.map(\.finding.opening), Array(repeating: HeardOpening(start: 200, end: 290), count: 2))
        XCTAssertLessThanOrEqual(found[0].at, 204, "as soon as a certain one")
        XCTAssertLessThanOrEqual(found[1].at, 230)
        // Ten seconds of the same music prove nothing, and most of a short opening does.
        matcher = OpeningMatcher(episodes: [pair])
        XCTAssertEqual(findings(&matcher, to: 400, same: 240...250, shift: 100).map(\.finding.basis), [.paired])
        pair.opening = .init(start: 100, end: 130)
        matcher = OpeningMatcher(episodes: [pair])
        XCTAssertEqual(findings(&matcher, to: 400, same: 198...229, shift: 100).map(\.finding.basis), [.paired, .known])
    }

    /// Episode 2 repeated a scene of episode 1. Episode 3 hasn't got it, but finds the opening in episode 1.
    func testAThirdEpisodeCorrectsWhatTwoToldWrong() throws {
        let scene = HeardOpening(start: 400, end: 440)
        var first = episode(1), second = episode(2, opening: .init(start: 10, end: 50))
        second.sameIn = [1, 2]
        var season = OpeningSoundStore.merged([first], with: second, taught: [1: scene])
        first = try XCTUnwrap(season.first { $0.episode == 1 })
        XCTAssertEqual(first.opening, scene)
        XCTAssertEqual(first.sameIn, [1, 2])
        XCTAssertEqual(first.pieces, episode(1).pieces, "all of it is still needed")

        var matcher = OpeningMatcher(episodes: [first])
        let finding = try XCTUnwrap(findings(&matcher, to: 400, same: 198...289, shift: 100).first?.finding)
        XCTAssertEqual(finding.basis, .repeated)
        var third = episode(3, opening: finding.opening)
        third.sameIn = [1, 3]
        season = OpeningSoundStore.merged(season, with: third, taught: [1: try XCTUnwrap(finding.taught)])
        XCTAssertEqual(try XCTUnwrap(season.first { $0.episode == 1 }?.opening).start, 100, accuracy: 1)
        XCTAssertEqual(season.first { $0.episode == 1 }?.sameIn, [1, 3])

        // The fourth proves those two. What the second one told stays open.
        season = OpeningSoundStore.merged(season, with: episode(4, opening: .init(start: 60, end: 150)), taught: [:], proven: [1, 3, 4])
        XCTAssertEqual(season.filter(\.isCertain).map(\.episode).sorted(), [1, 3, 4])
        XCTAssertEqual(season.first { $0.episode == 2 }?.isCertain, false)
    }

    func testRefusingWhatTwoEpisodesToldForgetsBoth() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for number in 1...3 {
            var one = episode(number, opening: .init(start: 10, end: 100))
            one.sameIn = number < 3 ? [1, 2] : nil
            OpeningSoundStore.save(one, taught: [:], show: "tt1", season: 1, in: folder)
        }
        OpeningSoundStore.forget(episode: 2, andPairs: true, show: "tt1", season: 1, in: folder)
        XCTAssertEqual(OpeningSoundStore.load(show: "tt1", season: 1, in: folder).map(\.episode), [3])
    }

    /// The tables of anime are asked about a title a catalog in another language only calls animated.
    func testWhatMayBeAnimeIsLookedUp() {
        func may(_ genres: [String]?, id: String = "tt1") -> Bool {
            OpeningSound.mayBeAnime(NuvioMeta(id: id, name: "Show", type: "series", genres: genres))
        }
        for genre in ["Animation", "Animovaný", "Animace", "Animación", "Animazione", "Мультфильм", "アニメーション", "애니메이션"] {
            XCTAssertTrue(may(["Fantasy", genre]), genre)
        }
        XCTAssertTrue(may(nil))
        XCTAssertTrue(may([]))
        XCTAssertTrue(may(["Drama"], id: "kitsu:1"))
        XCTAssertFalse(may(["Drama", "Komedie"]))
    }

    /// IntroDB's and other viewers' times are checked a while longer, the file's own aren't.
    func testHowLongTheOpeningIsListenedFor() {
        XCTAssertTrue(OpeningSound.listensForOpening(at: 800, segments: []))
        for provider in ["introdb", OpeningSound.sharedProvider] {
            XCTAssertTrue(OpeningSound.listensForOpening(at: 250, segments: [intro(100, 190, provider)]))
            XCTAssertFalse(OpeningSound.listensForOpening(at: 320, segments: [intro(100, 190, provider)]))
        }
        for provider in ["chapters", OpeningSound.keptProvider] {
            XCTAssertTrue(OpeningSound.listensForOpening(at: 180, segments: [intro(100, 190, provider)]))
            XCTAssertFalse(OpeningSound.listensForOpening(at: 200, segments: [intro(100, 190, provider)]))
        }
    }

    // MARK: "Doesn't fit"

    func testTheNextSourceTakesThePlaceOfARefusedTime() {
        let introDB = intro(100, 190, "introdb"), shared = intro(130, 220, OpeningSound.sharedProvider)
        let outro = SkipInterval(startTime: 1300, endTime: 1390, type: "outro", provider: "introdb")
        func segments(without wrong: [SkipInterval], sound: [SkipInterval] = [shared]) -> [SkipInterval] {
            OpeningSound.segments(without: wrong) { isRefused in
                OpeningSound.merged(sound: sound.filter { !isRefused($0) }, others: [introDB, outro].filter { !isRefused($0) })
            }
        }
        XCTAssertEqual(segments(without: []), [shared, outro])
        XCTAssertEqual(segments(without: [shared]), [introDB, outro])
        XCTAssertEqual(segments(without: [shared, introDB]), [outro])
        // The same time is wrong whoever tells it, and another one by the same source is good.
        XCTAssertEqual(segments(without: [intro(101, 189, OpeningSound.keptProvider)], sound: []), [outro])
        let better = intro(400, 490, OpeningSound.provider)
        XCTAssertEqual(segments(without: [intro(100, 190, OpeningSound.provider)], sound: [better]), [better, outro])
        // A recap is refused as one, too.
        let recap = SkipInterval(startTime: 100, endTime: 190, type: "recap", provider: "introdb")
        XCTAssertEqual(segments(without: [recap]), [shared, outro])
        XCTAssertTrue(OpeningSound.isSameKind(recap, SkipInterval(startTime: 0, endTime: 30, type: "Recap", provider: "chapters")))
        // An opening's refusal says nothing about the ending.
        XCTAssertEqual(segments(without: [intro(1300, 1390, "introdb")]), [shared, outro])
    }

    func testABetterTimeStays() {
        let kept = intro(100, 190, OpeningSound.keptProvider), shared = intro(120, 210, OpeningSound.sharedProvider)
        XCTAssertEqual(OpeningSound.adding(shared, to: [kept]), [kept])
        XCTAssertEqual(OpeningSound.adding(kept, to: [shared]), [kept])
        let sound = intro(300, 390, OpeningSound.provider)
        XCTAssertEqual(OpeningSound.adding(sound, to: [kept]), [sound])
    }

    func testItIsOnUnlessTurnedOff() throws {
        let name = "OpeningSoundTests"
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        XCTAssertTrue(OpeningSound.isEnabled(in: settings))
        settings.set(false, forKey: SettingsKey.openingBySound)
        XCTAssertFalse(OpeningSound.isEnabled(in: settings))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.openingBySound))
    }

    // MARK: Keeping a season

    func testAnEpisodeLearnsItsOpeningFromTheNextOne() {
        let first = OpeningSoundStore.merged([], with: episode(1), taught: [:])
        XCTAssertNil(first.first?.opening)
        let opening = HeardOpening(start: 100, end: 190)
        let both = OpeningSoundStore.merged(first, with: episode(2, opening: .init(start: 200, end: 290)), taught: [1: opening])
        XCTAssertEqual(both.map(\.episode), [1, 2])
        XCTAssertEqual(both.first?.opening, opening)
    }

    /// IntroDB said 63 s, the music began at 60 s, where a piece of the sound ends as well. Without the
    /// one before it, nothing shows that the opening doesn't go on there.
    func testAnOpeningOnlyIntroDBToldKeepsWhatIsAroundIt() throws {
        var first = episode(2)
        first.pieces = stride(from: 0.0, to: 240, by: 60).map { .init(start: $0, duration: 60, signature: Data([1])) }
        (first.opening, first.isUnsure) = (HeardOpening(start: 63, end: 153), true)
        let kept = try XCTUnwrap(OpeningSoundStore.merged([], with: first, taught: [:]).first)
        XCTAssertEqual(kept, first)

        func told(by other: HeardEpisode) -> [OpeningMatcher.Finding] {
            var matcher = OpeningMatcher(episodes: [other])
            return findings(&matcher, to: 200, same: 51...145, shift: -7).map(\.finding)
        }
        XCTAssertEqual(told(by: first.trimmed).map(\.basis), [.unsure])
        XCTAssertEqual(told(by: kept).map(\.basis), [.unsure, .repeated])
        let taught = try XCTUnwrap(told(by: kept).last?.taught)
        XCTAssertEqual(taught.start, 60, accuracy: 1)
        XCTAssertEqual(taught.end, 153, accuracy: 1)

        // Once it is certain, only the opening is kept.
        var second = episode(3, opening: .init(start: 53, end: 146))
        second.pieces = first.pieces
        let season = OpeningSoundStore.merged([kept], with: second, taught: [2: taught])
        XCTAssertEqual(season.map(\.isCertain), [true, true])
        XCTAssertEqual(season.map { $0.pieces.map(\.start) }, [[60, 120], [0, 60, 120]])
    }

    func testASeasonKeepsFewEpisodesAndTheNewestOpening() {
        var season: [HeardEpisode] = []
        for number in 1...8 { season = OpeningSoundStore.merged(season, with: episode(number), taught: [:]) }
        XCTAssertEqual(season.map(\.episode), [7, 8])
        for number in 9...20 {
            // The new opening was skipped after ten seconds.
            let heard = number == 20 ? 95.0...110.0 : 95.0...200.0
            season = OpeningSoundStore.merged(season, with: episode(number, heard: heard, opening: .init(start: 100, end: 190)), taught: [:])
        }
        XCTAssertEqual(season.filter { $0.opening != nil }.count, OpeningSoundStore.maxKnown)
        XCTAssertTrue(season.contains { $0.episode == 20 })
        XCTAssertLessThanOrEqual(season.filter { $0.opening == nil }.count, OpeningSoundStore.maxUnknown)
    }

    func testARefusedEpisodeIsForgottenAndASureOpeningGoesFirst() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for number in 1...2 {
            OpeningSoundStore.save(episode(number, opening: .init(start: 10, end: 100)), taught: [:], show: "tt1", season: 1, in: folder)
        }
        OpeningSoundStore.forget(episode: 2, show: "tt1", season: 1, in: folder)
        XCTAssertEqual(OpeningSoundStore.load(show: "tt1", season: 1, in: folder).map(\.episode), [1])
        OpeningSoundStore.forget(episode: 1, show: "tt1", season: 1, in: folder)
        XCTAssertTrue(OpeningSoundStore.load(show: "tt1", season: 1, in: folder).isEmpty)

        var unsure = episode(1, opening: .init(start: 10, end: 100))
        unsure.isUnsure = true
        let taught = OpeningSoundStore.merged([unsure], with: episode(2), taught: [1: .init(start: 40, end: 130)])
        XCTAssertEqual(taught.first { $0.episode == 1 }?.opening?.start, 40)
        XCTAssertEqual(taught.first { $0.episode == 1 }?.hasSureOpening, true)
    }

    func testWatchingAgainFromTheMiddleForgetsNothing() {
        let known = episode(1, heard: 60...200, opening: .init(start: 100, end: 190))
        let season = OpeningSoundStore.merged([known], with: episode(1, heard: 400...600), taught: [:])
        XCTAssertEqual(season, [known])
    }

    func testConflictingFreshOpeningReplacesStaleEntry() {
        let stale = episode(1, heard: 320...400, opening: .init(start: 326, end: 386))
        XCTAssertTrue(stale.isCertain)

        var fresh = episode(1, heard: 266...326, opening: .init(start: 266, end: 325))
        fresh.isUnsure = true

        let replaced = OpeningSoundStore.merged([stale], with: fresh, taught: [:])
        XCTAssertEqual(replaced.first { $0.episode == 1 }?.opening, .init(start: 266, end: 325))
        XCTAssertEqual(replaced.first { $0.episode == 1 }?.isUnsure, true)

        var unheardFresh = episode(1, heard: 0...30, opening: .init(start: 266, end: 325))
        unheardFresh.isUnsure = true
        let preserved = OpeningSoundStore.merged([stale], with: unheardFresh, taught: [:])
        XCTAssertEqual(preserved.first { $0.episode == 1 }, stale)
    }

    func testUnknownEpisodeMergesNonOverlappingPiecesOnRewatch() {
        let first = episode(1, heard: 0...250)
        let rewatch = episode(1, heard: 260...320)
        let merged = OpeningSoundStore.merged([first], with: rewatch, taught: [:])
        let kept = merged.first { $0.episode == 1 }
        XCTAssertEqual(kept?.covers(0, 250), true)
        XCTAssertEqual(kept?.covers(260, 320), true)
    }

    func testASeasonIsWrittenAndReadBack() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let heard = episode(3, opening: .init(start: 10, end: 100))
        OpeningSoundStore.save(heard, taught: [:], show: "tt1", season: 2, in: folder)
        XCTAssertEqual(OpeningSoundStore.load(show: "tt1", season: 2, in: folder), [heard])
        XCTAssertTrue(OpeningSoundStore.load(show: "tt1", season: 1, in: folder).isEmpty)
        XCTAssertTrue(OpeningSoundStore.load(show: "tt2", season: 2, in: folder).isEmpty)
    }

    // MARK: With real sound

    /// Notes that never repeat, the same for the same seed: enough for ShazamKit to tell apart.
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

    private func play(_ samples: [Float], to listener: OpeningListener) async throws {
        try await play(samples, from: 0, to: Double(samples.count) / 48_000, in: listener)
    }

    private func play(_ samples: [Float], from: Double, to: Double, in listener: OpeningListener) async throws {
        let format = AetherEngine.audioTapFormat, end = min(samples.count, Int(to * 48_000))
        for start in stride(from: Int(from * 48_000), to: end, by: 4_800) {
            let part = samples[start..<min(start + 4_800, end)]
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(part.count)))
            buffer.frameLength = buffer.frameCapacity
            part.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: part.count) }
            await listener.hear(AudioTapBuffer(buffer: buffer, sourceTime: Double(start) / 48_000))
        }
    }

    /// A song can play in a scene as well, and its first seconds say little about how well it agrees.
    func testTheSameSongLaterDoesNotTakeItsPlace() async throws {
        let song = melody(seconds: 40, seed: 7), loud = melody(seconds: 10, seed: 11)
        let one = OpeningListener(episode: 1, others: []) { _, _ in }
        try await play(melody(seconds: 20, seed: 1) + song + melody(seconds: 20, seed: 2), to: one)
        var known = await one.heard
        known.opening = .init(start: 20, end: 60)

        let first = song.indices.map { song[$0] + ($0 < loud.count ? 4 * loud[$0] : 0) }
        let two = OpeningListener(episode: 2, others: [known]) { _, _ in }
        try await play(melody(seconds: 35, seed: 3) + first + melody(seconds: 30, seed: 4) + song + melody(seconds: 20, seed: 5), to: two)
        let heard = await two.heard, basis = await two.basis
        XCTAssertEqual(basis, .known)
        XCTAssertEqual(try XCTUnwrap(heard.opening).start, 35, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(heard.opening).end, 75, accuracy: 1.5)
    }

    /// What ShazamKit heard before, here or in another viewer's Nuvio, is good for Themeprint too. The other way round it isn't.
    func testWhatShazamKitHeardIsRecognizedByThemeprint() async throws {
        let opening = melody(seconds: 40, seed: 7), second = melody(seconds: 35, seed: 3) + opening + melody(seconds: 20, seed: 4)
        func heard(by program: SoundProgram) async throws -> HeardEpisode {
            let one = OpeningListener(episode: 1, others: [], program: program) { _, _ in }
            try await play(melody(seconds: 20, seed: 1) + opening + melody(seconds: 20, seed: 2), to: one)
            var heard = await one.heard
            heard.opening = .init(start: 20, end: 60)
            return heard
        }
        func recognized(_ known: HeardEpisode, by program: SoundProgram) async throws -> HeardOpening? {
            let two = OpeningListener(episode: 2, others: [known], program: program) { _, _ in }
            try await play(second, to: two)
            return await two.heard.opening
        }
        let shazam = try await heard(by: .shazam), own = try await heard(by: .themeprint)
        XCTAssertEqual(shazam.pieces.map { $0.duration.rounded() }, own.pieces.map { $0.duration.rounded() })
        for (known, program) in [(shazam, SoundProgram.shazam), (shazam, .themeprint), (own, .themeprint)] {
            let found = try await recognized(known, by: program)
            XCTAssertEqual(try XCTUnwrap(found).start, 35, accuracy: 0.5)
            XCTAssertEqual(try XCTUnwrap(found).end, 75, accuracy: 0.5)
        }
        let none = try await recognized(own, by: .shazam)
        XCTAssertNil(none)
    }

    /// Of a long episode with seeks in it, everything heard is kept.
    func testTheSoundBeforeManySeeksIsKept() async throws {
        let sound = melody(seconds: 200, seed: 7)
        let listener = OpeningListener(episode: 1, others: []) { _, _ in }
        for start in [0.0, 30, 60, 90, 120, 150] { try await play(sound, from: start, to: start + 20, in: listener) }
        let heard = await listener.heard
        XCTAssertEqual(heard.pieces.map(\.start), [0, 30, 60, 90, 120, 150])
        XCTAssertEqual(heard.pieces.map { $0.duration.rounded() }, Array(repeating: 20, count: 6))
    }

    /// Somebody looking for where a song begins jumps back again and again, and hears the same each time.
    func testWhatWasHeardAgainIsKeptOnce() async throws {
        let sound = melody(seconds: 240, seed: 7)
        let listener = OpeningListener(episode: 1, others: []) { _, _ in }
        for (start, end) in [(60.0, 240.0), (40, 200), (30, 190), (20, 190)] { try await play(sound, from: start, to: end, in: listener) }
        let heard = await listener.heard
        XCTAssertTrue(heard.covers(20, 239))
        XCTAssertEqual(heard.pieces.map(\.start), [20, 60, 120, 180])
    }

    /// Another release of the same episode begins with a logo, so everything in it comes later.
    func testARecapIsFoundInAnotherRelease() async throws {
        let recap = melody(seconds: 40, seed: 7), story = melody(seconds: 30, seed: 8)
        let one = OpeningListener(episode: 2, others: []) { _, _ in }
        try await play(recap + story, to: one)
        let heard = await one.heard
        let sound = try XCTUnwrap(heard.recap(at: .init(start: 0, end: 40)))
        XCTAssertNil(heard.recap(at: .init(start: 300, end: 340)), "never heard")

        let found = Recaps()
        let two = OpeningListener(episode: 2, others: []) { _, _ in }
        await two.listenForRecap([sound]) { found.add($0) }
        try await play(melody(seconds: 12, seed: 1) + Array(recap.prefix(10 * 48_000)), to: two)
        XCTAssertEqual(try XCTUnwrap(found.all.first).start, 12, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(found.all.first).end, 52, accuracy: 0.5)

        // The sound came from the database only after it was played, and once is enough.
        let late = Recaps()
        let three = OpeningListener(episode: 2, others: []) { _, _ in }
        try await play(melody(seconds: 12, seed: 1) + recap, to: three)
        await three.listenForRecap([sound]) { late.add($0) }
        try await play(story, to: three)
        XCTAssertEqual(late.all.map { $0.start.rounded() }, [12])

        // Another episode has another one.
        let other = Recaps()
        let four = OpeningListener(episode: 3, others: []) { _, _ in }
        await four.listenForRecap([sound]) { other.add($0) }
        try await play(melody(seconds: 40, seed: 11) + story, to: four)
        XCTAssertTrue(other.all.isEmpty)
    }

    func testARecapIsAShortPartOfTheFirstHalf() {
        XCTAssertEqual(OpeningSound.toldRecap(.init(start: 0, end: 58), duration: 2400, by: "shared")?.type, "recap")
        XCTAssertNil(OpeningSound.toldRecap(.init(start: 0, end: 400), duration: 2400, by: "shared"))
        XCTAssertNil(OpeningSound.toldRecap(.init(start: 1300, end: 1360), duration: 2400, by: "shared"))
        XCTAssertNil(OpeningSound.toldRecap(nil, duration: 2400, by: "shared"))
    }

    private final class Recaps: @unchecked Sendable {
        private let lock = NSLock()
        private var found: [HeardOpening] = []
        var all: [HeardOpening] { lock.withLock { found } }
        func add(_ one: HeardOpening) { lock.withLock { found.append(one) } }
    }

    /// The next episode has a middle that is 4 s longer, as real title sequences do.
    func testALongerMiddleIsHeardToTheEnd() async throws {
        let a = melody(seconds: 30, seed: 7), b = melody(seconds: 32, seed: 9)
        let one = OpeningListener(episode: 1, others: []) { _, _ in }
        try await play(melody(seconds: 20, seed: 1) + a + melody(seconds: 4, seed: 2) + b + melody(seconds: 10, seed: 3), to: one)
        var known = await one.heard
        known.opening = .init(start: 20, end: 86)

        let ends = Ends()
        let two = OpeningListener(episode: 2, others: [known]) { opening, _ in ends.add(opening.end) }
        try await play(melody(seconds: 35, seed: 4) + a + melody(seconds: 8, seed: 5) + b + melody(seconds: 10, seed: 6), to: two)
        let heard = await two.heard
        XCTAssertEqual(try XCTUnwrap(heard.opening).start, 35, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(heard.opening).end, 105, accuracy: 0.5)
        XCTAssertEqual(ends.all.count, 2)
        XCTAssertEqual(try XCTUnwrap(ends.all.first), 101, accuracy: 0.5, "the button doesn't wait for it")

        // The same when nobody knows it yet.
        known.opening = nil
        let three = OpeningListener(episode: 2, others: [known]) { _, _ in }
        try await play(melody(seconds: 35, seed: 4) + a + melody(seconds: 8, seed: 5) + b + melody(seconds: 20, seed: 6), to: three)
        let told = await three.heard
        XCTAssertEqual(try XCTUnwrap(told.opening).start, 35, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(told.opening).end, 105, accuracy: 1.5)
    }

    /// Of every three seconds the song is heard for little more than half of one, too little for a window.
    func testAnotherSeasonsOpeningIsKnownBetweenTheWords() async throws {
        let song = melody(seconds: 60, seed: 7), talk = melody(seconds: 60, seed: 12)
        let one = OpeningListener(episode: 1, others: []) { _, _ in }
        try await play(melody(seconds: 20, seed: 1) + song + melody(seconds: 10, seed: 3), to: one)
        var known = await one.heard
        known.opening = .init(start: 20, end: 80)
        known.isOfAnotherSeason = true

        let mixed = song.indices.map { $0 % 144_000 < 28_800 ? song[$0] : talk[$0] }
        let two = OpeningListener(episode: 2, others: [known]) { _, _ in }
        try await play(melody(seconds: 35, seed: 4) + mixed + melody(seconds: 20, seed: 6), to: two)
        let heard = await two.heard, basis = await two.basis
        XCTAssertEqual(basis, .inherited)
        XCTAssertEqual(try XCTUnwrap(heard.opening).start, 35, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(heard.opening).end, 95, accuracy: 0.5)
    }

    private final class Ends: @unchecked Sendable {
        private let lock = NSLock()
        private var ends: [Double] = []
        var all: [Double] { lock.withLock { ends } }
        func add(_ end: Double) { lock.withLock { ends.append(end) } }
    }

    func testThreeEpisodesOfRealSound() async throws {
        let opening = melody(seconds: 40, seed: 7)
        let first = melody(seconds: 20, seed: 1) + opening + melody(seconds: 20, seed: 2)
        let second = melody(seconds: 35, seed: 3) + opening.map { $0 * 0.6 } + melody(seconds: 20, seed: 4)
        let third = melody(seconds: 10, seed: 5) + opening + melody(seconds: 5, seed: 6)

        let one = OpeningListener(episode: 1, others: []) { _, _ in XCTFail("nothing to compare with") }
        try await play(first, to: one)
        var season = OpeningSoundStore.merged([], with: await one.heard, taught: await one.taught)

        let two = OpeningListener(episode: 2, others: season) { _, _ in }
        try await play(second, to: two)
        let heard = await two.heard
        XCTAssertEqual(try XCTUnwrap(heard.opening).start, 35, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(heard.opening).end, 75, accuracy: 1.5)
        season = OpeningSoundStore.merged(season, with: heard, taught: await two.taught)
        XCTAssertEqual(try XCTUnwrap(season.first?.opening).start, 20, accuracy: 1.5)
        XCTAssertEqual(season.map(\.sameIn), [[1, 2], [1, 2]], "only two so far")

        // One of them again is no third episode.
        let again = OpeningListener(episode: 2, others: season.filter { $0.episode == 1 }) { _, _ in }
        try await play(second, to: again)
        let twice = await again.basis
        XCTAssertEqual(twice, .paired)

        // The third plays all of it.
        let whole = OpeningListener(episode: 3, others: season) { _, _ in }
        try await play(third, to: whole)
        let proven = await whole.agreeing, certain = await whole.heard
        XCTAssertEqual(proven, [1, 2, 3])
        XCTAssertTrue(certain.isCertain)
        XCTAssertTrue(OpeningSoundStore.merged(season, with: certain, taught: [:], proven: proven).allSatisfy(\.isCertain))

        let three = OpeningListener(episode: 3, others: season) { _, _ in }
        // Ten seconds of the opening are enough.
        try await play(Array(third.prefix(20 * 48_000)), to: three)
        let known = await three.heard
        XCTAssertEqual(try XCTUnwrap(known.opening).start, 10, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(known.opening).end, 50, accuracy: 1.5)
        XCTAssertEqual(known.sameIn, [1, 2], "the button is there, but it proves nothing yet")
    }

    /// IntroDB had both episodes ten seconds off. Refused, they tell the right place together.
    func testRefusedTimesAreFoundAgainByBothEpisodes() async throws {
        let opening = melody(seconds: 40, seed: 7)
        let one = OpeningListener(episode: 1, others: []) { _, _ in }
        try await play(melody(seconds: 20, seed: 1) + opening + melody(seconds: 20, seed: 2), to: one)
        var first = await one.heard
        (first.opening, first.isUnsure) = (HeardOpening(start: 30, end: 70), true)

        let two = OpeningListener(episode: 2, others: [first]) { _, _ in }
        try await play(melody(seconds: 35, seed: 3) + opening + melody(seconds: 20, seed: 4), to: two)
        let together = await two.basis
        XCTAssertEqual(together, .repeated)
        let found = await two.heard.opening
        XCTAssertEqual(try XCTUnwrap(found).start, 35, accuracy: 1.5)
        let taught = await two.taught
        XCTAssertEqual(try XCTUnwrap(taught[1]).start, 20, accuracy: 1.5)

        // Going on after a pause it is found in what was heard before, but not where it was refused.
        await two.goOn(comparingWith: [first]) { _, _ in }
        await two.lookAgain(without: [try XCTUnwrap(found)])
        let next = AVAudioPCMBuffer(pcmFormat: AetherEngine.audioTapFormat, frameCapacity: 4_800)!
        next.frameLength = 4_800
        await two.hear(AudioTapBuffer(buffer: next, sourceTime: 95))
        let again = await two.basis
        XCTAssertNotEqual(again, .repeated)
        await two.lookAgain(without: [])
        await two.hear(AudioTapBuffer(buffer: next, sourceTime: 95.1))
        let back = await two.basis
        XCTAssertEqual(back, .repeated)
    }

    /// The sound is well ahead of the picture, so the whole opening may be over before its
    /// fingerprint is downloaded.
    func testAnOpeningIsRecognizedInWhatWasHeardBefore() async throws {
        let opening = melody(seconds: 40, seed: 7)
        let one = OpeningListener(episode: 1, others: []) { _, _ in }
        try await play(opening, to: one)
        var theme = await one.heard
        theme.opening = HeardOpening(start: 0, end: 40)

        let two = OpeningListener(episode: 2, others: []) { _, _ in }
        let episode = melody(seconds: 15, seed: 3) + opening + melody(seconds: 20, seed: 4)
        try await play(Array(episode.prefix(70 * 48_000)), to: two)
        await two.add([theme])
        let before = await two.heard.opening
        XCTAssertNil(before)
        let next = AVAudioPCMBuffer(pcmFormat: AetherEngine.audioTapFormat, frameCapacity: 4_800)!
        next.frameLength = 4_800
        await two.hear(AudioTapBuffer(buffer: next, sourceTime: 70))
        let found = await two.heard.opening
        XCTAssertEqual(try XCTUnwrap(found).start, 15, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(found).end, 55, accuracy: 1.5)
    }

    /// The first episode of a new season, with an episode of the same number in the one before.
    func testANewSeasonsFirstEpisodeKnowsTheOpeningOfTheLastOne() async throws {
        let opening = melody(seconds: 40, seed: 7), other = melody(seconds: 40, seed: 21)
        let last = OpeningListener(episode: 1, others: []) { _, _ in }
        try await play(melody(seconds: 20, seed: 1) + opening + melody(seconds: 10, seed: 2), to: last)
        var known = await last.heard
        known.opening = .init(start: 20, end: 60)
        let others = OpeningSoundStore.ofOtherSeasons([1]) { _ in [known] }
        XCTAssertEqual(others.count, 1)

        let times = Ends()
        let new = OpeningListener(episode: 1, others: []) { opening, _ in times.add(opening.end) }
        await new.add(others)
        let (isReady, knowsSeason) = (await new.hasReady, await new.knowsSeason)
        XCTAssertFalse(isReady)
        XCTAssertFalse(knowsSeason)
        try await play(melody(seconds: 33, seed: 4) + opening + melody(seconds: 20, seed: 5), to: new)
        let (heard, basis) = (await new.heard, await new.basis)
        XCTAssertEqual(basis, .inherited)
        XCTAssertEqual(try XCTUnwrap(heard.opening).start, 33, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(heard.opening).end, 73, accuracy: 0.5)
        XCTAssertTrue(heard.isCertain)
        XCTAssertTrue(heard.hasWholeOpening, "the season has its own from now on")
        XCTAssertEqual(heard.isInherited, true, "and its next episode tells whether it is all of it")
        XCTAssertNil(heard.isOfAnotherSeason)
        XCTAssertNil(heard.isNewSong)
        XCTAssertEqual(times.all.count, 2)

        // Only half of it is played: the button is put right, and the season doesn't take it for certain.
        let ends = Ends(), short = OpeningListener(episode: 1, others: others) { opening, _ in ends.add(opening.end) }
        try await play(melody(seconds: 33, seed: 4) + opening.prefix(20 * 48_000) + melody(seconds: 30, seed: 5), to: short)
        let half = await short.heard
        XCTAssertEqual(try XCTUnwrap(ends.all.first), 73, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(ends.all.last), 53, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(half.opening).end, 53, accuracy: 1.5)
        XCTAssertFalse(half.isCertain)

        // The same bars play in a scene first: the button is there for them, and then for the opening.
        let scene = OpeningListener(episode: 1, others: others) { _, _ in }
        try await play(melody(seconds: 20, seed: 4) + opening.prefix(12 * 48_000) + melody(seconds: 20, seed: 8) + opening + melody(seconds: 20, seed: 5), to: scene)
        let real = await scene.heard
        XCTAssertEqual(try XCTUnwrap(real.opening).start, 52, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(real.opening).end, 92, accuracy: 0.5)
        // Refused, it isn't offered again with another end.
        await short.lookAgain(without: [HeardOpening(start: 33, end: 53)])
        let more = AVAudioPCMBuffer(pcmFormat: AetherEngine.audioTapFormat, frameCapacity: 4_800)!
        more.frameLength = 4_800
        await short.hear(AudioTapBuffer(buffer: more, sourceTime: 83))
        let refused = await short.heard.opening
        XCTAssertNil(refused)

        // Another season with another song: nothing is marked.
        let changed = OpeningListener(episode: 1, others: others) { _, _ in XCTFail("not its opening") }
        try await play(melody(seconds: 33, seed: 4) + other + melody(seconds: 20, seed: 5), to: changed)
        let left = await changed.heard
        XCTAssertNil(left.opening)
    }

    /// The new season plays 15 s more of the opening than the one before.
    func testTheSecondEpisodeOfANewSeasonPutsTheEndRight() async throws {
        let opening = melody(seconds: 30, seed: 7), rest = melody(seconds: 15, seed: 21)
        var known = HeardEpisode(episode: 1)
        let last = OpeningListener(episode: 1, others: []) { _, _ in }
        try await play(melody(seconds: 20, seed: 1) + opening + melody(seconds: 10, seed: 2), to: last)
        known = await last.heard
        known.opening = .init(start: 20, end: 50)

        let one = OpeningListener(episode: 1, others: OpeningSoundStore.ofOtherSeasons([1]) { _ in [known] }) { _, _ in }
        try await play(melody(seconds: 12, seed: 3) + opening + rest + melody(seconds: 20, seed: 4), to: one)
        var season = OpeningSoundStore.merged([], with: await one.heard, taught: await one.taught)
        XCTAssertEqual(try XCTUnwrap(season.first?.opening).end, 42, accuracy: 0.5)
        XCTAssertEqual(season.first?.isInherited, true)
        XCTAssertGreaterThan(try XCTUnwrap(season.first).pieces.map(\.end).max() ?? 0, 70, "what is around it stays")

        // The same episode again tells nothing new.
        let again = OpeningListener(episode: 1, others: season) { _, _ in }
        try await play(melody(seconds: 12, seed: 3) + opening + rest + melody(seconds: 20, seed: 4), to: again)
        let twice = await again.heard
        XCTAssertEqual(twice.isInherited, true)
        XCTAssertEqual(try XCTUnwrap(twice.opening).end, 42, accuracy: 0.5)

        let ends = Ends(), two = OpeningListener(episode: 2, others: season) { opening, _ in ends.add(opening.end) }
        try await play(melody(seconds: 25, seed: 5) + opening + rest + melody(seconds: 20, seed: 6), to: two)
        let heard = await two.heard
        XCTAssertEqual(try XCTUnwrap(ends.all.first), 55, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(heard.opening).start, 25, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(heard.opening).end, 70, accuracy: 1.5)
        XCTAssertTrue(heard.isCertain)
        XCTAssertNil(heard.isInherited)
        season = OpeningSoundStore.merged(season, with: heard, taught: await two.taught)
        XCTAssertEqual(try XCTUnwrap(season.first { $0.episode == 1 }?.opening).end, 57, accuracy: 1.5)
        XCTAssertTrue(season.allSatisfy { $0.isInherited == nil })

        // The third one has it all at once.
        let third = Ends(), three = OpeningListener(episode: 3, others: season) { opening, _ in third.add(opening.end) }
        try await play(melody(seconds: 15, seed: 8) + opening + rest + melody(seconds: 10, seed: 9), to: three)
        XCTAssertEqual(try XCTUnwrap(third.all.first), 60, accuracy: 1.5)
        let basis = await three.basis
        XCTAssertEqual(basis, .known)
    }

    /// The sound is heard ahead of the picture, and a skip lands in what was heard.
    func testASkipIntoWhatWasHeardIsNoGap() async throws {
        let opening = melody(seconds: 40, seed: 7), last = OpeningListener(episode: 1, others: []) { _, _ in }
        try await play(melody(seconds: 20, seed: 1) + opening + melody(seconds: 10, seed: 2), to: last)
        var known = await last.heard
        known.opening = .init(start: 20, end: 60)
        let others = OpeningSoundStore.ofOtherSeasons([1]) { _ in [known] }

        // Only its first 25 seconds are played here.
        let sound = melody(seconds: 33, seed: 4) + opening.prefix(25 * 48_000) + melody(seconds: 30, seed: 5)
        let listener = OpeningListener(episode: 1, others: others) { _, _ in }
        try await play(sound, from: 0, to: 50, in: listener)
        let first = try XCTUnwrap(listener.heardEnd.withLock { $0 })
        XCTAssertEqual(first, 48, accuracy: 1.5)
        let expected = await listener.heard.opening
        XCTAssertEqual(try XCTUnwrap(expected).end, 73, accuracy: 0.5)
        try await play(sound, from: first, to: 88, in: listener)
        XCTAssertEqual(listener.heardEnd.withLock { $0 }, .infinity)
        let heard = await listener.heard
        XCTAssertEqual(try XCTUnwrap(heard.opening).start, 33, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(heard.opening).end, 58, accuracy: 1.5)
        XCTAssertTrue(heard.covers(1, 87), "nothing is missing in what is kept")

        // Further than it was heard, nobody knows where it ended.
        let gap = OpeningListener(episode: 1, others: others) { _, _ in }
        try await play(sound, from: 0, to: 45, in: gap)
        try await play(sound, from: 70, to: 88, in: gap)
        let left = await gap.heard.opening
        XCTAssertEqual(try XCTUnwrap(left).end, 73, accuracy: 0.5)
        XCTAssertLessThan(try XCTUnwrap(gap.heardEnd.withLock { $0 }), 46)
    }

    /// Two episodes can share a scene too, and an automatic skip would take it from the viewer.
    @MainActor
    func testAnOpeningOnlyTwoEpisodesToldIsNotSkippedByItself() {
        let viewModel = PlayerViewModel(), stored = ProfileSettings.current.object(forKey: SettingsKey.autoSkipIntro)
        defer { ProfileSettings.current.set(stored, forKey: SettingsKey.autoSkipIntro) }
        viewModel.autoSkipIntroEnabled = true
        let heard = SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: OpeningSound.provider)
        let marked = SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: "introdb")
        XCTAssertTrue(viewModel.shouldAutoSkip(interval: heard))
        let run = OpeningSoundRun(show: "tt1", season: 1, shift: 0, engine: .aether)
        run.isOpen = true
        viewModel.openingSoundRuns[.opening] = run
        XCTAssertFalse(viewModel.shouldAutoSkip(interval: heard))
        XCTAssertTrue(viewModel.shouldAutoSkip(interval: marked))
        // Nor is one that only another season told so far.
        let guessed = SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: OpeningSound.unsureProvider)
        XCTAssertFalse(viewModel.shouldAutoSkip(interval: guessed))
        run.isOpen = false
        XCTAssertTrue(viewModel.shouldAutoSkip(interval: heard))
    }

    /// A shorter cut of another season's opening: nobody may land in the story behind it.
    @MainActor
    func testAnOpeningFromAnotherSeasonIsSkippedAsFarAsItWasHeard() {
        let viewModel = PlayerViewModel(), run = OpeningSoundRun(show: "tt1", season: 2, shift: 1, engine: .aether)
        viewModel.openingSoundRuns[.opening] = run
        let guessed = SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: OpeningSound.unsureProvider)
        XCTAssertEqual(viewModel.skippableEnd(of: guessed), 150)
        run.heardEnd = 95
        XCTAssertEqual(viewModel.skippableEnd(of: guessed), 96)
        run.heardEnd = .infinity
        XCTAssertEqual(viewModel.skippableEnd(of: guessed), 150)
        run.heardEnd = 95
        for other in [
            SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: OpeningSound.provider),
            SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: "introdb"),
            SkipInterval(startTime: 60, endTime: 150, type: "outro", provider: OpeningSound.unsureProvider),
        ] { XCTAssertEqual(viewModel.skippableEnd(of: other), 150) }
    }

    /// One press is enough, though only a part of the opening was heard by then.
    @MainActor
    func testTheRestOfASkippedOpeningIsSkippedAsItIsHeard() async throws {
        let viewModel = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(aetherControllerFactory: { nil }))
        defer { viewModel.shutdown() }
        let run = OpeningSoundRun(show: "tt1", season: 2, shift: 0, engine: .aether)
        viewModel.openingSoundRuns[.opening] = run
        (viewModel.time, viewModel.status) = (PlayerTime(current: 62, duration: 1_400), .playing)
        let guessed = SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: OpeningSound.unsureProvider)
        run.heardEnd = 64
        viewModel.showFoundBySound(guessed)
        XCTAssertNil(viewModel.activeSkipInterval, "two seconds aren't worth a button")
        run.heardEnd = 95
        viewModel.showFoundBySound(guessed)
        XCTAssertEqual(viewModel.activeSkipInterval, guessed)

        viewModel.skipActiveInterval()
        XCTAssertEqual(viewModel.time.current, 95, accuracy: 0.5)
        XCTAssertNil(viewModel.activeSkipInterval)
        run.heardEnd = 120
        viewModel.showFoundBySound(guessed)
        XCTAssertEqual(viewModel.time.current, 95, accuracy: 0.5, "more is loaded first")
        try await Task.sleep(for: .seconds(OpeningSound.betweenSkips + 0.1))
        viewModel.showFoundBySound(guessed)
        XCTAssertEqual(viewModel.time.current, 120, accuracy: 0.5)

        // It ends sooner than in the other season, and the story goes on.
        try await Task.sleep(for: .seconds(OpeningSound.betweenSkips + 0.1))
        run.heardEnd = .infinity
        viewModel.showFoundBySound(SkipInterval(startTime: 60, endTime: 121, type: "intro", provider: OpeningSound.unsureProvider))
        XCTAssertEqual(viewModel.time.current, 120, accuracy: 0.5)
        XCTAssertNil(viewModel.activeSkipInterval)
    }

    /// The first episode had the end from another season; the second one tells that there is more.
    @MainActor
    func testAnEndPutRightAfterTheSkipOffersTheRest() {
        let viewModel = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(aetherControllerFactory: { nil }))
        defer { viewModel.shutdown() }
        (viewModel.time, viewModel.status) = (PlayerTime(current: 62, duration: 1_400), .playing)
        viewModel.showFoundBySound(SkipInterval(startTime: 60, endTime: 120, type: "intro", provider: OpeningSound.provider))
        viewModel.skipActiveInterval()
        XCTAssertEqual(viewModel.time.current, 120, accuracy: 0.5)
        let longer = SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: OpeningSound.provider)
        viewModel.showFoundBySound(longer)
        XCTAssertEqual(viewModel.activeSkipInterval, longer)
        // Not when it was left on purpose.
        viewModel.skipActiveInterval()
        viewModel.seek(to: 100)
        viewModel.showFoundBySound(longer)
        XCTAssertNil(viewModel.activeSkipInterval)
    }

    func testTheSizeOfAWholePackIsNotTheFiles() {
        XCTAssertNil(OpeningSound.fileSize(told: 91_109_908_552, duration: 1432))
        XCTAssertEqual(OpeningSound.fileSize(told: 25_760_000_000, duration: 2996), 25_760_000_000)
        XCTAssertNil(OpeningSound.fileSize(told: nil, duration: 1432))
    }

    func testSoundSegmentsSnapToMatchingUnnamedChaptersOnly() {
        let chapters = [
            PlaybackChapter(id: 0, name: "Chapter 01", startSeconds: 0, endSeconds: 53),
            PlaybackChapter(id: 1, name: "Chapter 02", startSeconds: 53, endSeconds: 143),
            PlaybackChapter(id: 2, name: "Chapter 03", startSeconds: 143, endSeconds: 1310),
            PlaybackChapter(id: 3, name: "Chapter 04", startSeconds: 1310, endSeconds: 1400),
            PlaybackChapter(id: 4, name: "Preview", startSeconds: 1400, endSeconds: 1430),
        ]
        // Jitter within 4 s on both edges snaps to exact chapter cuts.
        let heardOP = SkipInterval(startTime: 53.7, endTime: 142.3, type: "intro", provider: OpeningSound.provider)
        let heardED = SkipInterval(startTime: 1308.5, endTime: 1402.0, type: "outro", provider: OpeningSound.provider)
        let merged = OpeningSound.merged(sound: [heardOP, heardED], others: [], chapterList: chapters)
        XCTAssertEqual(merged, [
            SkipInterval(startTime: 53, endTime: 143, type: "intro", provider: OpeningSound.provider),
            SkipInterval(startTime: 1310, endTime: 1400, type: "outro", provider: OpeningSound.provider),
        ])

        // Unsure / inherited segments stay unsnapped until confirmed.
        let unsure = SkipInterval(startTime: 53.7, endTime: 142.3, type: "intro", provider: OpeningSound.unsureProvider)
        XCTAssertEqual(OpeningSound.aligned(unsure, to: chapters), unsure)

        // Chapters shifted more than 4 s on an edge (e.g. cold open + OP combined) never snap.
        let combined = [PlaybackChapter(id: 0, name: "Chapter 01", startSeconds: 45, endSeconds: 143)]
        XCTAssertEqual(OpeningSound.aligned(heardOP, to: combined), heardOP)

        // Short segments require >= 85% overlap so a 3 s shift on each side doesn't distort a 15 s opening.
        let shortOP = SkipInterval(startTime: 60, endTime: 75, type: "intro", provider: OpeningSound.provider)
        let looseShortChapter = [PlaybackChapter(id: 0, name: "Chapter 01", startSeconds: 57, endSeconds: 78)]
        XCTAssertEqual(OpeningSound.aligned(shortOP, to: looseShortChapter), shortOP)
        let tightShortChapter = [PlaybackChapter(id: 0, name: "Chapter 01", startSeconds: 59.5, endSeconds: 75.5)]
        XCTAssertEqual(OpeningSound.aligned(shortOP, to: tightShortChapter).startTime, 59.5)

        // Explicit Recap / Preview / opposite-song chapters never trap a sound match.
        let recapChapters = [PlaybackChapter(id: 0, name: "Recap", startSeconds: 53, endSeconds: 143)]
        XCTAssertEqual(OpeningSound.aligned(heardOP, to: recapChapters), heardOP)
        let previewED = SkipInterval(startTime: 1400.5, endTime: 1429.5, type: "outro", provider: OpeningSound.provider)
        XCTAssertEqual(OpeningSound.aligned(previewED, to: chapters), previewED)

        // Refusing the snapped time suppresses the sound segment via segments(without:).
        let refused = SkipInterval(startTime: 53, endTime: 143, type: "intro", provider: OpeningSound.provider)
        let afterRefuse = OpeningSound.segments(without: [refused]) { isRefused in
            OpeningSound.merged(sound: [heardOP].filter { !isRefused($0) }, others: [], chapterList: chapters)
        }
        XCTAssertTrue(afterRefuse.isEmpty)
    }

    func testFallbackThemeMatchesBelowExactThemeAndListenerTracksFlag() async throws {
        var fallback = episode(0, heard: 0...40, opening: .init(start: 0, end: 40))
        fallback.isOtherEpisodeTheme = true
        var matcher = OpeningMatcher(episodes: [fallback])
        let fallbackFinding = try XCTUnwrap(findings(&matcher, to: 100, same: 10...49, shift: 10).first?.finding)
        XCTAssertEqual(fallbackFinding.basis, .paired)
        XCTAssertTrue(fallbackFinding.isFallback)

        // Exact theme (.known) ranks strictly above a fallback theme (.paired).
        let exact = episode(0, heard: 0...40, opening: .init(start: 0, end: 40))
        var bothMatcher = OpeningMatcher(episodes: [fallback, exact])
        let exactFindings = stride(from: 0.0, to: 100, by: OpeningMatcher.hop).compactMap { time -> OpeningMatcher.Finding? in
            let hits = (10.0...49.0).contains(time)
                ? [Hit(episode: 0, time: time - 10), Hit(episode: 1, time: time - 10)]
                : []
            return bothMatcher.add(at: time, hits: hits)
        }
        XCTAssertTrue(exactFindings.contains { $0.basis == .known && !$0.isFallback })

        // OpeningListener tracks isFallbackTheme and clears it on forgetOpening().
        let themeA = melody(seconds: 30, seed: 31)
        let themeB = melody(seconds: 30, seed: 41)
        let refA = OpeningListener(episode: 0, others: []) { _, _ in }
        try await play(themeA, to: refA)
        var fallbackSong = await refA.heard
        fallbackSong.opening = .init(start: 0, end: 30)
        fallbackSong.isOtherEpisodeTheme = true

        let refB = OpeningListener(episode: 0, others: []) { _, _ in }
        try await play(themeB, to: refB)
        var exactSong = await refB.heard
        exactSong.opening = .init(start: 0, end: 30)

        let listener = OpeningListener(episode: 1, others: [fallbackSong, exactSong]) { _, _ in }
        try await play(melody(seconds: 5, seed: 1) + themeA + melody(seconds: 5, seed: 2), to: listener)
        let firstBasis = await listener.basis
        XCTAssertEqual(firstBasis, .paired)
        XCTAssertTrue(listener.isFallbackTheme.withLock { $0 })

        await listener.forgetOpening()
        XCTAssertFalse(listener.isFallbackTheme.withLock { $0 })

        let exactListener = OpeningListener(episode: 2, others: [fallbackSong, exactSong]) { _, _ in }
        try await play(melody(seconds: 5, seed: 3) + themeB + melody(seconds: 5, seed: 4), to: exactListener)
        let exactBasis = await exactListener.basis
        XCTAssertEqual(exactBasis, .known)
        XCTAssertFalse(exactListener.isFallbackTheme.withLock { $0 })
    }

    func testBriefChorusInColdOpenDoesNotClampToZero() throws {
        var matcher = OpeningMatcher(episodes: [episode(1, opening: .init(start: 0, end: 90))])
        // A ~6s chorus clip from offset 60s playing at t=15s gives shift=-45, projectedStart=-45 < -lateStart (-10).
        let chorus = findings(&matcher, to: 30, same: 15...21, shift: -45)
        XCTAssertTrue(chorus.isEmpty)

        // The real opening later at 53...143 still matches cleanly.
        let real = findings(&matcher, from: 30, to: 160, same: 53...143, shift: 53)
        let first = try XCTUnwrap(real.first?.finding)
        XCTAssertEqual(first.basis, .known)
        XCTAssertEqual(first.opening, HeardOpening(start: 53, end: 143))

        // A slightly trimmed opening at 0:00 (shift=-4, projectedStart=-4 >= -10) still matches and clamps to 0.
        var trimmed = OpeningMatcher(episodes: [episode(1, opening: .init(start: 0, end: 90))])
        let trimmedFound = findings(&trimmed, to: 40, same: 0...10, shift: -4)
        let clamped = try XCTUnwrap(trimmedFound.first?.finding)
        XCTAssertEqual(clamped.basis, .known)
        XCTAssertEqual(clamped.opening, HeardOpening(start: 0, end: 86))
    }

    func testShowSkipSourceDefaultsOffAndFormatsLabels() {
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.showSkipSource))
        let suiteName = "OpeningSoundTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        XCTAssertFalse(defaults.bool(forKey: SettingsKey.showSkipSource))

        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "intro", provider: OpeningSound.provider).sourceLabel, "Sound")
        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "intro", provider: OpeningSound.keptProvider).sourceLabel, "Sound")
        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "intro", provider: OpeningSound.unsureProvider).sourceLabel, "Sound")
        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "intro", provider: OpeningSound.sharedProvider).sourceLabel, "Shared")
        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "intro", provider: OpeningSound.anonymousProvider).sourceLabel, "Shared")
        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "outro", provider: FilmCredits.provider).sourceLabel, "Picture")
        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "intro", provider: "chapters").sourceLabel, "Chapters")
        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "intro", provider: PlexSkipMarkers.provider).sourceLabel, "Plex")
        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "intro", provider: "introdb").sourceLabel, "IntroDB")
        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "intro", provider: "introdb-season").sourceLabel, "IntroDB (Est.)")
        XCTAssertEqual(SkipInterval(startTime: 0, endTime: 90, type: "intro", provider: "animeskip").sourceLabel, "AnimeSkip")
        XCTAssertNil(SkipInterval(startTime: 0, endTime: 90, type: "post-credits", provider: "heuristic").sourceLabel)

        let introDB = SkipInterval(startTime: 53, endTime: 143, type: "intro", provider: "introdb")
        XCTAssertEqual(SkipSegmentOverlay.detailText(for: introDB, showSource: false), "Ends at 02:23")
        XCTAssertEqual(SkipSegmentOverlay.detailText(for: introDB, showSource: true), "Ends at 02:23 · IntroDB")

        let unsure = SkipInterval(startTime: 53, endTime: 143, type: "intro", provider: OpeningSound.unsureProvider)
        XCTAssertNil(SkipSegmentOverlay.detailText(for: unsure, showSource: false))
        XCTAssertEqual(SkipSegmentOverlay.detailText(for: unsure, showSource: true), "Sound")

        let sound = SkipInterval(startTime: 53, endTime: 143, type: "intro", provider: OpeningSound.provider)
        XCTAssertNil(SkipSegmentOverlay.optionSubtitle(for: sound, showSource: false))
        XCTAssertEqual(SkipSegmentOverlay.optionSubtitle(for: sound, showSource: true), "00:53–02:23 · Sound")
        XCTAssertNil(SkipSegmentOverlay.optionSubtitle(for: nil, showSource: true))
    }

    @MainActor
    func testSeasonGuessIntervalsAreNeverAutoSkipped() {
        let defaults = ProfileSettings.current
        let keys = [SettingsKey.autoSkipIntro, SettingsKey.autoSkipRecap, SettingsKey.autoSkipOutro]
        let previous = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for (key, value) in previous {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        for key in keys { defaults.set(true, forKey: key) }

        let viewModel = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(aetherControllerFactory: { nil }))
        defer { viewModel.shutdown() }

        for type in ["intro", "recap", "outro"] {
            let guess = SkipInterval(startTime: 10, endTime: 90, type: type, provider: "introdb-season")
            let exact = SkipInterval(startTime: 10, endTime: 90, type: type, provider: "introdb")
            XCTAssertFalse(viewModel.shouldAutoSkip(interval: guess), "season guess \(type) must not auto-skip")
            XCTAssertTrue(viewModel.shouldAutoSkip(interval: exact), "exact introdb \(type) should auto-skip")
        }
    }

    func testHitsBeforeOpeningStartCannotTriggerKnownFindingOnSingleBoundaryHit() throws {
        let ref = episode(4, heard: 480...600, opening: .init(start: 526.27, end: 586.77))

        // 45 hits before opening.start + 1 boundary hit at t=325 (there=525.29 > 526.27-1.0) must not trigger.
        var oneBoundary = OpeningMatcher(episodes: [ref])
        XCTAssertTrue(findings(&oneBoundary, from: 280, to: 326, same: 280...325, shift: -200.29).isEmpty)

        // Shifted reference with 45 hits before opening.start + 10 fadeout hits inside opening still must not trigger.
        var fadeoutOverlap = OpeningMatcher(episodes: [ref])
        XCTAssertTrue(findings(&fadeoutOverlap, from: 280, to: 335, same: 280...334, shift: -200.29).isEmpty)

        // Shared recap + full real opening (45 hits before + 50 hits inside >= 30) still matches.
        var recapAndOpening = OpeningMatcher(episodes: [ref])
        let recapFound = findings(&recapAndOpening, from: 280, to: 376, same: 280...375, shift: -200.29)
        let recapFirst = try XCTUnwrap(recapFound.first?.finding)
        XCTAssertEqual(recapFirst.basis, .known)
        XCTAssertEqual(recapFirst.opening.start, 325.98, accuracy: 0.1)
        XCTAssertEqual(recapFirst.opening.end, 386.48, accuracy: 0.1)

        // Normal opening without pre-opening match (hitsBeforeOpening == 0, hitsInOpening >= 3) triggers immediately.
        var normal = OpeningMatcher(episodes: [ref])
        let normalFound = findings(&normal, from: 320, to: 335, same: 325...330, shift: -200.29)
        let normalFirst = try XCTUnwrap(normalFound.first?.finding)
        XCTAssertEqual(normalFirst.basis, .known)
        XCTAssertEqual(normalFirst.opening.start, 325.98, accuracy: 0.1)
        XCTAssertEqual(normalFirst.opening.end, 386.48, accuracy: 0.1)
    }
}
