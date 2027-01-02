import AVFAudio
import AetherEngine
import XCTest
@testable import NuvioTV

/// Openings and endings looked for in short samples of the whole episode, before they play.
final class OpeningSamplesTests: XCTestCase {
    // MARK: Where to listen

    /// A sample that begins up to a keyframe's distance earlier still has to fall into the song.
    private func assertNoSongFits(between places: [Double], in stretch: ClosedRange<Double>, songSeconds: Double) {
        for start in stride(from: stretch.lowerBound, through: stretch.upperBound - songSeconds, by: 1) {
            let song = start...(start + songSeconds)
            XCTAssertTrue(places.contains { place in
                song.contains(place - OpeningSamples.keyframeDistance) && song.contains(place + OpeningSamples.seconds)
            }, "a song at \(start) is missed")
        }
    }

    func testNoSongFitsBetweenTwoPlaces() {
        for songSeconds in [45.0, 90, 120] {
            let opening = OpeningSamples.places(in: 0...900, songSeconds: songSeconds)
            assertNoSongFits(between: opening, in: 0...900, songSeconds: songSeconds)
            XCTAssertEqual(opening, opening.sorted())
            let ending = OpeningSamples.places(in: 940...1420, songSeconds: songSeconds, fromTheEnd: true)
            assertNoSongFits(between: ending, in: 940...1420, songSeconds: songSeconds)
            XCTAssertEqual(ending, ending.sorted(by: >))
        }
        XCTAssertLessThanOrEqual(OpeningSamples.places(in: 0...900, songSeconds: 90).count, 13)
        XCTAssertLessThanOrEqual(OpeningSamples.places(in: 940...1420, songSeconds: 90, fromTheEnd: true).count, 7)
    }

    func testTheLikelyPlacesComeFirst() {
        let places = OpeningSamples.places(in: 0...900, songSeconds: 90, likely: [140, 143, 2_000, 60])
        XCTAssertEqual(places.prefix(2), [140, 60], "near ones once, and none outside")
        XCTAssertEqual(Array(places.dropFirst(2)), OpeningSamples.places(in: 0...900, songSeconds: 90))
        // Next to nothing left.
        XCTAssertEqual(OpeningSamples.places(in: 895...900, songSeconds: 90), [897.5])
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

    private static func buffers(_ samples: [Float], from start: Double, seconds: Double) -> [AudioTapBuffer] {
        let first = max(0, Int(start * 48_000)), last = min(samples.count, first + Int(seconds * 48_000))
        return stride(from: first, to: last, by: 4_800).map { index in
            let part = samples[index..<min(index + 4_800, last)]
            let buffer = AVAudioPCMBuffer(pcmFormat: AetherEngine.audioTapFormat, frameCapacity: AVAudioFrameCount(part.count))!
            buffer.frameLength = buffer.frameCapacity
            part.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: part.count) }
            return AudioTapBuffer(buffer: buffer, sourceTime: Double(index) / 48_000, discontinuity: index == first)
        }
    }

    private func song(_ samples: [Float], episode: Int = 0) async -> HeardEpisode {
        let listener = OpeningListener(episode: episode, others: []) { _, _ in }
        for buffer in Self.buffers(samples, from: 0, seconds: 1000) { await listener.hear(buffer) }
        var song = await listener.heard
        song.opening = HeardOpening(start: 0, end: Double(samples.count) / 48_000)
        return song
    }

    private actor Asked {
        private(set) var places: [Double] = []
        func add(_ place: Double) -> Int { places.append(place); return places.count }
    }

    func testASongIsFoundFarAheadFromAFewSamples() async throws {
        let theme = melody(seconds: 60, seed: 7)
        // At 3:05 of six minutes.
        let episode = melody(seconds: 185, seed: 1) + theme + melody(seconds: 115, seed: 2)
        let asked = Asked()
        let songs = [await song(melody(seconds: 60, seed: 9)), await song(theme)]
        let sought = OpeningSamples.places(in: 0...360, songSeconds: 60)
        let found = await OpeningSamples.find(
            songs, in: 3, at: sought,
            sample: { place in
                // Playback needs the connection for itself at first.
                if await asked.add(place) <= sought.count { return .yielded }
                // A keyframe is where it is.
                return .sound(Self.buffers(episode, from: (place / 7).rounded(.down) * 7, seconds: OpeningSamples.seconds))
            }
        )
        let opening = try XCTUnwrap(found?.heard.opening)
        XCTAssertEqual(opening.start, 185, accuracy: 0.5)
        XCTAssertEqual(opening.end, 245, accuracy: 0.5)
        XCTAssertEqual(found?.basis, .known)
        let places = await asked.places
        XCTAssertEqual(Array(places.prefix(sought.count)), sought)
        XCTAssertEqual(places[sought.count], sought[0], "they are asked for again")
        XCTAssertLessThan(places.count, 2 * sought.count, "it stops once it is found")
    }

    func testWhatIsLoadedIsHeardWithoutWaitingForTheRest() async throws {
        let theme = melody(seconds: 60, seed: 7)
        let episode = melody(seconds: 185, seed: 1) + theme + melody(seconds: 115, seed: 2)
        let songs = [await song(theme)]
        let found = await OpeningSamples.find(songs, in: 3, at: [340, 60, 200, 215], sample: { place in
            guard OpeningSamples.isLoaded(place, playing: 10, until: 270) else { return .yielded }
            return .sound(Self.buffers(episode, from: place, seconds: OpeningSamples.seconds))
        })
        XCTAssertEqual(try XCTUnwrap(found?.heard.opening).start, 185, accuracy: 0.5)
    }

    func testTheLikelierPlaceIsHeardAsSoonAsItIsLoaded() async {
        let asked = Asked(), songs = [await song(melody(seconds: 40, seed: 7))], sound = melody(seconds: 60, seed: 1)
        // Something more is loaded with every sample.
        _ = await OpeningSamples.find(songs, in: 1, at: [40, 30, 20, 10], sample: { place in
            guard await place <= 20 + 10 * Double(asked.places.count) else { return .yielded }
            _ = await asked.add(place)
            return .sound(Self.buffers(sound, from: place, seconds: 2))
        })
        let places = await asked.places
        XCTAssertEqual(places, [20, 30, 40, 10])
    }

    func testTheEndOfWhatIsLoadedIsntReliedOn() {
        XCTAssertTrue(OpeningSamples.isLoaded(180, playing: 100, until: 200))
        XCTAssertFalse(OpeningSamples.isLoaded(185, playing: 100, until: 200))
        XCTAssertFalse(OpeningSamples.isLoaded(20, playing: 20, until: 0), "nothing is known yet")
    }

    func testTheDiskCacheHasToHoldTheWholeSample() {
        // The start, what was played, and the file's index at its end.
        let ranges: [Range<Int64>] = [0..<2_000, 100_000..<300_000, 990_000..<1_000_000]
        func isCached(_ place: Double) -> Bool {
            OpeningSamples.isCached(place, in: ranges, of: 1_000_000, bytesPerSecond: 1_000)
        }
        XCTAssertEqual([0, 100, 130, 270, 280, 400, 985].map(isCached), [false, false, true, true, false, false, false])
        XCTAssertTrue(OpeningSamples.isCached(985, in: [900_000..<1_000_000], of: 1_000_000, bytesPerSecond: 1_000))
    }

    func testOnlyTheRightPlaceCounts() async throws {
        let theme = melody(seconds: 40, seed: 7)
        // Played in the story at 0:20, and as the ending at 3:00.
        let episode = melody(seconds: 20, seed: 1) + theme + melody(seconds: 120, seed: 2) + theme + melody(seconds: 10, seed: 3)
        let songs = [await song(theme)]
        let sample: OpeningSamples.Sample = { .sound(Self.buffers(episode, from: $0, seconds: OpeningSamples.seconds)) }
        let ending = await OpeningSamples.find(songs, in: 1, at: [30, 190], sample: sample, isRight: { $0.start > 115 })
        XCTAssertEqual(try XCTUnwrap(ending?.heard.opening).start, 180, accuracy: 0.5)
        let other = await OpeningSamples.find(
            songs, in: 1, at: [30, 190], refused: [HeardOpening(start: 20, end: 60)], sample: sample
        )
        XCTAssertEqual(try XCTUnwrap(other?.heard.opening).start, 180, accuracy: 0.5, "the viewer refused the first one")
        let past = await OpeningSamples.find(songs, in: 1, at: [30, 190], wants: { $0 > 100 }, sample: sample)
        XCTAssertEqual(try XCTUnwrap(past?.heard.opening).start, 180, accuracy: 0.5, "behind the picture it isn't looked for")
    }

    func testItGivesUpWhereTheFileCantBeReadAgain() async {
        let asked = Asked(), songs = [await song(melody(seconds: 40, seed: 7))]
        let found = await OpeningSamples.find(songs, in: 1, at: [10, 20, 30, 40], sample: { place in
            _ = await asked.add(place)
            return .unavailable
        })
        XCTAssertNil(found)
        let places = await asked.places
        XCTAssertEqual(places, [10, 20])
    }

    // MARK: When

    func testReadingDuringPlaybackIsOffUnlessTurnedOn() {
        let name = "OpeningSamplesTests", settings = UserDefaults(suiteName: name)!
        defer { settings.removePersistentDomain(forName: name) }
        XCTAssertFalse(OpeningSound.readsAhead(in: settings))
        settings.set(true, forKey: SettingsKey.openingAhead)
        XCTAssertTrue(OpeningSound.readsAhead(in: settings))
        settings.set(false, forKey: SettingsKey.openingBySound)
        XCTAssertFalse(OpeningSound.readsAhead(in: settings))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.openingAhead))
    }

    func testOnlyDoubtfulTimesAreLookedFor() {
        func intro(_ provider: String) -> SkipInterval { SkipInterval(startTime: 10, endTime: 100, type: "intro", provider: provider) }
        XCTAssertTrue(["introdb", "introdb-season", "sound-unsure"].allSatisfy { OpeningSound.isDoubtful(intro($0)) })
        XCTAssertFalse(["chapters", "plex", "sound", "kept", "shared"].contains { OpeningSound.isDoubtful(intro($0)) })
    }

    func testUnnamedChaptersGiveLookAheadHintsClosestToSongLengthFirst() {
        let chapters = [
            PlaybackChapter(id: 0, name: "Recap", startSeconds: 0, endSeconds: 90),
            PlaybackChapter(id: 1, name: "Chapter 02", startSeconds: 90, endSeconds: 140),
            PlaybackChapter(id: 2, name: "Chapter 03", startSeconds: 140, endSeconds: 230),
            PlaybackChapter(id: 3, name: "Chapter 04", startSeconds: 230, endSeconds: 1310),
            PlaybackChapter(id: 4, name: "Chapter 05", startSeconds: 1310, endSeconds: 1400),
            PlaybackChapter(id: 5, name: "Preview", startSeconds: 1400, endSeconds: 1430),
        ]
        // Opening: Recap is skipped, Part A (1080 s) is skipped, 90 s Chapter 03 comes before 50 s Chapter 02.
        let openingHints = OpeningSamples.chapterHints(
            in: chapters, stretch: 0...900, songSeconds: 90, isOpening: true, duration: 1430
        )
        XCTAssertEqual(openingHints, [185, 115])

        // Ending: Preview is skipped, 90 s Chapter 05 is found in the ending stretch.
        let endingHints = OpeningSamples.chapterHints(
            in: chapters, stretch: 950...1430, songSeconds: 90, isOpening: false, duration: 1430
        )
        XCTAssertEqual(endingHints, [1355])

        // Explicit opposite-song chapters are never hinted for the other part.
        let opposite = [
            PlaybackChapter(id: 0, name: "Ending", startSeconds: 60, endSeconds: 150),
            PlaybackChapter(id: 1, name: "Opening", startSeconds: 1300, endSeconds: 1390),
        ]
        XCTAssertEqual(OpeningSamples.chapterHints(in: opposite, stretch: 0...900, songSeconds: 90, isOpening: true, duration: 1430), [])
        XCTAssertEqual(OpeningSamples.chapterHints(in: opposite, stretch: 950...1430, songSeconds: 90, isOpening: false, duration: 1430), [])
    }

    @MainActor
    func testAudioTrackChangeRestartsLookAheadAndUnconfirmedRunsOnly() {
        let viewModel = PlayerViewModel(sessionCoordinator: PlaybackSessionCoordinator(aetherControllerFactory: { nil }))
        defer { viewModel.shutdown() }
        let sampleTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        viewModel.openingSampleTask = sampleTask

        let openingRun = OpeningSoundRun(show: "tt1", season: 1, shift: 0, engine: .aether)
        let endingRun = OpeningSoundRun(show: "tt1", season: 1, shift: 0, engine: .aether)
        viewModel.openingSoundRuns = [.opening: openingRun, .ending: endingRun]
        viewModel.openingSoundListeners = [
            .opening: OpeningListener(episode: 1, others: []) { _, _ in },
            .ending: OpeningListener(episode: 1, others: []) { _, _ in },
        ]
        // Opening is already confirmed by sound; ending is still unconfirmed.
        viewModel.showFoundBySound(SkipInterval(startTime: 60, endTime: 150, type: "intro", provider: OpeningSound.provider))

        viewModel.restartOpeningSoundForAudioTrackChange()

        XCTAssertTrue(sampleTask.isCancelled)
        XCTAssertNil(viewModel.openingSampleTask)
        XCTAssertTrue(viewModel.openingSoundRuns[.opening] === openingRun, "confirmed opening run stays")
        XCTAssertNotNil(viewModel.openingSoundListeners[.opening])
        XCTAssertNil(viewModel.openingSoundRuns[.ending], "unconfirmed ending run is cleared for the new track")
        XCTAssertNil(viewModel.openingSoundListeners[.ending])
        XCTAssertTrue(endingRun.isFinished)
    }

    func testFindInheritedConfirmsFullOpeningAndRejectsShortenedOrBriefCues() async throws {
        let theme = melody(seconds: 60, seed: 17)
        var inheritedSong = await song(theme)
        inheritedSong.isOfAnotherSeason = true

        // Full 60 s opening from another season matches and confirms both edges.
        let fullEpisode = melody(seconds: 40, seed: 1) + theme + melody(seconds: 40, seed: 2)
        let fullFound = await OpeningSamples.findInherited(
            [inheritedSong], in: 2, at: [65],
            sample: { .sound(Self.buffers(fullEpisode, from: $0, seconds: OpeningSamples.seconds)) }
        )
        XCTAssertEqual(fullFound?.basis, .inherited)
        XCTAssertEqual(fullFound?.heard.isInherited, true)
        XCTAssertEqual(fullFound?.isFallback, false)
        XCTAssertEqual(try XCTUnwrap(fullFound?.heard.opening).start, 40, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(fullFound?.heard.opening).end, 100, accuracy: 0.5)

        // Shortened cut (only first 25 s of a 60 s opening) is rejected by the end-edge check.
        let shortEpisode = melody(seconds: 40, seed: 3) + Array(theme.prefix(25 * 48_000)) + melody(seconds: 60, seed: 4)
        let shortFound = await OpeningSamples.findInherited(
            [inheritedSong], in: 2, at: [45, 70],
            sample: { .sound(Self.buffers(shortEpisode, from: $0, seconds: OpeningSamples.seconds)) }
        )
        XCTAssertNil(shortFound)

        // Brief cue in a recap (15 s) is rejected and the real 60 s opening later is still found.
        let cueAndFull = melody(seconds: 10, seed: 5)
            + Array(theme.prefix(15 * 48_000))
            + melody(seconds: 50, seed: 6)
            + theme
            + melody(seconds: 30, seed: 7)
        let cueFound = await OpeningSamples.findInherited(
            [inheritedSong], in: 2, at: [12, 100],
            sample: { .sound(Self.buffers(cueAndFull, from: $0, seconds: OpeningSamples.seconds)) }
        )
        XCTAssertEqual(cueFound?.basis, .inherited)
        XCTAssertEqual(cueFound?.heard.isInherited, true)
        XCTAssertEqual(try XCTUnwrap(cueFound?.heard.opening).start, 75, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(cueFound?.heard.opening).end, 135, accuracy: 0.5)
    }

    func testFindUnsureConfirmsSameSeasonIntroDBOpeningAndRejectsShortOrWrongMarks() async throws {
        let theme = melody(seconds: 60, seed: 23)
        var unsureSong = await song(theme, episode: 1)
        unsureSong.isUnsure = true

        // 1. Full 60 s opening taught by Ep 1 matches in Ep 2 and confirms both edges.
        let fullEpisode = melody(seconds: 40, seed: 1) + theme + melody(seconds: 40, seed: 2)
        let fullFound = await OpeningSamples.findUnsure(
            [unsureSong], in: 2, at: [65],
            sample: { .sound(Self.buffers(fullEpisode, from: $0, seconds: OpeningSamples.seconds)) }
        )
        XCTAssertEqual(fullFound?.basis, .repeated)
        XCTAssertNil(fullFound?.heard.isUnsure)
        XCTAssertNil(fullFound?.heard.isInherited)
        XCTAssertEqual(fullFound?.heard.sameIn, [1, 2])
        XCTAssertEqual(fullFound?.isFallback, false)
        XCTAssertEqual(try XCTUnwrap(fullFound?.heard.opening).start, 40, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(fullFound?.heard.opening).end, 100, accuracy: 0.5)

        // 2. Short 18 s opening taught by Ep 1 sampled near its end still verifies both edges.
        let shortTheme = melody(seconds: 18, seed: 29)
        var shortUnsure = await song(shortTheme, episode: 1)
        shortUnsure.isUnsure = true
        let shortIntroEpisode = melody(seconds: 30, seed: 3) + shortTheme + melody(seconds: 40, seed: 4)
        let shortIntroFound = await OpeningSamples.findUnsure(
            [shortUnsure], in: 2, at: [38],
            sample: { .sound(Self.buffers(shortIntroEpisode, from: $0, seconds: OpeningSamples.seconds)) }
        )
        XCTAssertEqual(shortIntroFound?.basis, .repeated)
        XCTAssertEqual(shortIntroFound?.heard.sameIn, [1, 2])
        XCTAssertEqual(try XCTUnwrap(shortIntroFound?.heard.opening).start, 30, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(shortIntroFound?.heard.opening).end, 48, accuracy: 0.5)

        // 3. Partial/wrong IntroDB mark (Ep 2 only plays 25 s of Ep 1's 60 s opening) is rejected.
        let partialEpisode = melody(seconds: 40, seed: 5) + Array(theme.prefix(25 * 48_000)) + melody(seconds: 60, seed: 6)
        let partialFound = await OpeningSamples.findUnsure(
            [unsureSong], in: 2, at: [45, 70],
            sample: { .sound(Self.buffers(partialEpisode, from: $0, seconds: OpeningSamples.seconds)) }
        )
        XCTAssertNil(partialFound)

        // 4. Brief 15 s cue in cold open is rejected and the real 60 s opening later is still found.
        let cueAndFull = melody(seconds: 10, seed: 7)
            + Array(theme.prefix(15 * 48_000))
            + melody(seconds: 50, seed: 8)
            + theme
            + melody(seconds: 30, seed: 9)
        let cueFound = await OpeningSamples.findUnsure(
            [unsureSong], in: 2, at: [12, 100],
            sample: { .sound(Self.buffers(cueAndFull, from: $0, seconds: OpeningSamples.seconds)) }
        )
        XCTAssertEqual(cueFound?.basis, .repeated)
        XCTAssertEqual(cueFound?.heard.sameIn, [1, 2])
        XCTAssertEqual(try XCTUnwrap(cueFound?.heard.opening).start, 75, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(cueFound?.heard.opening).end, 135, accuracy: 0.5)
    }

    func testFindFallsBackToUnsureOnSameSampleWhenKnownSongIsShifted() async throws {
        let theme = melody(seconds: 60, seed: 31)
        var shiftedKnown = await song(theme, episode: 2)
        shiftedKnown.opening = HeardOpening(start: 60, end: 120)

        var unsureSong = await song(theme, episode: 1)
        unsureSong.isUnsure = true

        let fullEpisode = melody(seconds: 40, seed: 10) + theme + melody(seconds: 40, seed: 11)
        var sampleCount = 0
        let found = await OpeningSamples.find(
            [shiftedKnown], unsure: [unsureSong], in: 2, at: [65],
            sample: { place in
                sampleCount += 1
                return .sound(Self.buffers(fullEpisode, from: place, seconds: OpeningSamples.seconds))
            }
        )
        XCTAssertEqual(found?.basis, .repeated)
        XCTAssertEqual(found?.heard.sameIn, [1, 2])
        XCTAssertEqual(found?.isFallback, false)
        XCTAssertEqual(try XCTUnwrap(found?.heard.opening).start, 40, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(found?.heard.opening).end, 100, accuracy: 0.5)
        XCTAssertLessThanOrEqual(sampleCount, 3)
    }
}
