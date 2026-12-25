import AetherEngine
import AVFoundation
import FluidAudio
import os
import XCTest
@testable import NuvioTV

/// Sync by Audio on audio that isn't English (Japanese here, Korean or Chinese alike), heard by
/// Apple's recognizer or Cohere: the heard words become spoken stretches, and a subtitle in
/// another language is lined up with them by timing.
final class NonEnglishSpeechSyncTests: XCTestCase {
    private struct Numbers {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((state >> 33) & 0x7FFF_FFFF) / Double(0x8000_0000)
        }
    }

    private static let kana = ["こ", "ん", "に", "ちは", "わた", "し", "の", "です", "か", "ね", "よ", "だ", "本当", "行", "く"]

    func testUtterancesSplitHeardWordsAtPauses() {
        func word(_ text: String, _ start: Double, _ end: Double) -> SpokenWord {
            SpokenWord(text: text, start: start, end: end, confidence: 1)
        }
        let words = [
            word("本当", 10.00, 10.30), word("に", 10.32, 10.40), word("行", 10.45, 10.60), word("く", 10.62, 10.70),
            // 0.5 s of silence: a new stretch.
            word("うん", 11.20, 11.50),
            // A word alone and too short to time by.
            word("あ", 14.00, 14.10),
        ] + (0..<60).map { word("の", 20.0 + 0.2 * Double($0), 20.15 + 0.2 * Double($0)) }
        let cues = SpeechUtterances.cues(from: words)
        let lead = SpeechUtterances.leadIn
        XCTAssertEqual(cues.count, 4)
        XCTAssertEqual(cues[0].start, 10.00 - lead, accuracy: 0.001)
        XCTAssertEqual(cues[0].end, 10.70 - lead, accuracy: 0.001)
        XCTAssertEqual(cues[1].start, 11.20 - lead, accuracy: 0.001)
        // 12 s of unbroken speech is cut at 8 s.
        XCTAssertEqual(cues[2].start, 20.00 - lead, accuracy: 0.001)
        XCTAssertLessThanOrEqual(cues[2].end - cues[2].start, SpeechUtterances.maxDuration)
        XCTAssertEqual(cues[3].end, 31.95 - lead, accuracy: 0.001)
    }

    func testPlaybackAudioIsResampledTo16kHz() throws {
        let rate = 48_000.0
        let tone = (0..<Int(rate)).map { Float(sin(2 * Double.pi * 440 * Double($0) / rate)) * 0.5 }
        let samples = try XCTUnwrap(SpeechWordRecognizer.resampledTo16k(tone, sampleRate: rate))
        XCTAssertEqual(Double(samples.count), 16_000, accuracy: 160)
        XCTAssertEqual(SpeechWordRecognizer.resampledTo16k([0.1, 0.2], sampleRate: 16_000), [0.1, 0.2])
    }

    func testAudioTrackGivesTheLanguageCohereHears() {
        func heard(_ language: String, _ languageName: String = "", track: String = "", title: String? = nil) -> CohereAsrConfig.Language? {
            CohereSpeechLanguage.inAudio(
                language: language, languageName: languageName, trackName: track, titleLanguage: title)
        }
        XCTAssertEqual(heard("jpn", "Japanese", track: "Stereo", title: "en"), .japanese)
        XCTAssertEqual(heard("fr", "French"), .french)
        XCTAssertEqual(heard("pt-BR"), .portuguese)
        // Without a label, the track's name decides, then the title's own language.
        XCTAssertEqual(heard("und", "", track: "Korean 5.1", title: "en"), .korean)
        XCTAssertEqual(heard("und", "Unknown", title: "ja"), .japanese)
        XCTAssertNil(heard("und", "", track: "English 5.1", title: "ja"), "an English dub of a Japanese title")
        XCTAssertNil(heard("", "", title: nil))
        // Left to Parakeet or the voice.
        XCTAssertNil(heard("eng", "English", title: "ja"))
        XCTAssertNil(heard("cze", "Czech", title: "ja"))
        XCTAssertNil(heard("rus", "Russian"))
    }

    func testAudioLabelsPickTheLanguageCohereHears() {
        let cases: [([String], CohereAsrConfig.Language)] = [
            (["jpn"], .japanese), (["ja"], .japanese), (["Japanese"], .japanese), (["ja-JP"], .japanese),
            (["kor"], .korean), (["ko"], .korean), (["Korean"], .korean),
            (["chi"], .chinese), (["zho"], .chinese), (["Mandarin"], .chinese),
            (["spa"], .spanish), (["fre"], .french), (["ger"], .german), (["por"], .portuguese),
            // The track's code decides before its name; an empty code leaves it to the name.
            (["kor", "Japanese"], .korean), (["", "Korean"], .korean),
        ]
        for (labels, language) in cases {
            XCTAssertEqual(CohereSpeechLanguage.language(of: labels), language, labels.joined(separator: " / "))
        }
        // English stays with Parakeet, and Cohere doesn't hear Czech or Hindi.
        for label in ["eng", "en", "English", "cze", "Czech", "hin", "und", ""] {
            XCTAssertNil(CohereSpeechLanguage.language(of: [label]), label)
        }
        XCTAssertFalse(CohereSpeechLanguage.heard.contains(.english))
    }

    func testAppleIsAskedForTheTracksOwnRegion() {
        func locale(_ language: CohereAsrConfig.Language, _ track: String) -> String {
            CohereSpeechLanguage.appleLocale(for: language, trackLanguage: track)
        }
        XCTAssertEqual(locale(.japanese, "jpn"), "ja-JP")
        XCTAssertEqual(locale(.portuguese, "por"), "pt-BR")
        XCTAssertEqual(locale(.portuguese, "pt-PT"), "pt-PT")
        XCTAssertEqual(locale(.spanish, "es_419"), "es-419")
        XCTAssertEqual(locale(.chinese, "zh-TW"), "zh-TW")
        // The title's language decided, not the track's code.
        XCTAssertEqual(locale(.korean, "und"), "ko-KR")
        // Apple doesn't know these (yet): it is asked, and Cohere hears them.
        XCTAssertEqual(locale(.dutch, "dut"), "nl")
    }

    func testAppleWordsStartWhenTheyAreSaid() throws {
        // Apple gives a word the pause before it: 2 s of silence, then two signs.
        let word = try XCTUnwrap(AppleSpeechWords.word(" 本当", start: 3.0, end: 5.4))
        XCTAssertEqual(word.text, "本当")
        XCTAssertEqual(word.end, 5.4, accuracy: 0.001)
        XCTAssertEqual(word.start, 5.4 - 0.36, accuracy: 0.001)
        // A Latin letter is quicker to say than a sign that is a whole syllable.
        let latin = try XCTUnwrap(AppleSpeechWords.word("déjà", start: 3.0, end: 5.4))
        XCTAssertEqual(latin.start, 5.4 - 0.28, accuracy: 0.001)
        let short = try XCTUnwrap(AppleSpeechWords.word("oui", start: 3.0, end: 3.2))
        XCTAssertEqual(short.start, 3.0, accuracy: 0.001)
        XCTAssertEqual(short.end, 3.2, accuracy: 0.001)
        XCTAssertNil(AppleSpeechWords.word("。", start: 3.0, end: 3.1))
        XCTAssertNil(AppleSpeechWords.word(" ", start: 3.0, end: 3.1))
        XCTAssertNil(AppleSpeechWords.word("あ", start: .nan, end: 3.1))
    }

    private struct RecognizerDown: Error {}

    /// `seconds` of audio from 100 s on, heard by `transcribe` as Apple's recognizer.
    private func hear(
        seconds: Int,
        endsAudio: Bool = true,
        transcribe: @escaping @Sendable ([Float], Double) async throws -> [SpokenWord]
    ) async throws -> (isDone: Bool, words: [SpokenWord]) {
        let rate = 16_000.0
        let (stream, feed) = AsyncStream.makeStream(of: AudioTapBuffer.self)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        for second in 0..<seconds {
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate)))
            pcm.frameLength = pcm.frameCapacity
            // Every sample is the video's own time, so that a window can tell where it is.
            for index in 0..<Int(rate) {
                pcm.floatChannelData?[0][index] = Float(100 + second) + Float(index) / Float(rate)
            }
            feed.yield(AudioTapBuffer(buffer: pcm, sourceTime: Double(100 + second)))
        }
        if endsAudio { feed.finish() }
        let heard = OSAllocatedUnfairLock(initialState: [SpokenWord]())
        let isDone = await SpeechWordRecognizer.runApple(audio: stream, transcribe: transcribe) { words, _, _, _ in
            heard.withLock { $0 += words }
        }
        return (isDone, heard.withLock { $0 })
    }

    func testAppleWindowsReportEveryWordOnceInItsPlace() async throws {
        // A word every half second of the video, timed from the window's start as Apple does.
        let result = try await hear(seconds: 60) { samples, rate in
            let start = Double(samples[0])
            let end = start + Double(samples.count) / rate
            return stride(from: (start * 2).rounded(.up) / 2, to: end - 0.2, by: 0.5).map {
                SpokenWord(text: String($0), start: $0 - start, end: $0 - start + 0.2, confidence: 1)
            }
        }
        XCTAssertTrue(result.isDone)
        XCTAssertEqual(result.words.count, 120)
        XCTAssertEqual(Set(result.words.map(\.text)).count, 120, "no word twice where windows meet")
        for word in result.words {
            XCTAssertEqual(word.start, try XCTUnwrap(Double(word.text)), accuracy: 0.01)
        }
    }

    func testCohereTakesOverOnlyWhenAppleKeepsFailing() async throws {
        // The audio goes on, as in a playing video: only giving up ends the listening.
        let down = try await hear(seconds: 60, endsAudio: false) { _, _ in throw RecognizerDown() }
        XCTAssertFalse(down.isDone)
        XCTAssertTrue(down.words.isEmpty)

        // One bad window among good ones is no reason to stop.
        let windows = OSAllocatedUnfairLock(initialState: 0)
        let shaky = try await hear(seconds: 60) { _, _ in
            guard windows.withLock({ $0 += 1; return $0 % 2 == 0 }) else { throw RecognizerDown() }
            return [SpokenWord(text: "あ", start: 5, end: 5.2, confidence: 1)]
        }
        XCTAssertTrue(shaky.isDone)
        XCTAssertGreaterThanOrEqual(shaky.words.count, 2)
    }

    func testCzechSubtitleLinesUpWithHeardJapaneseLines() throws {
        // Dialogue of an episode on the subtitle's clock.
        var numbers = Numbers(state: 2024)
        var t = 95.0
        var subtitle: [SubtitleTimingCue] = []
        for i in 0..<300 {
            t += i % 9 == 8 ? 6.0 : 0.5 + 3.0 * numbers.next()
            let length = 1.2 + 2.6 * numbers.next()
            subtitle.append(SubtitleTimingCue(start: t, end: t + length))
            t += length
        }

        // The video plays the same speech 4.6 s later. Each line's voice starts 0.15 s after the
        // line, as subtitles are timed. The model hears it as kana and kanji pieces every ~0.2 s,
        // misses a few lines, and also hears shouts that have no subtitle.
        let shift = 4.6
        var words: [SpokenWord] = []
        for (index, cue) in subtitle.enumerated() where (40..<95).contains(index) {
            if index % 11 == 3 { continue }
            var time = cue.start + shift + 0.15
            while time < cue.end + shift - 0.35 {
                let piece = Self.kana[Int(numbers.next() * Double(Self.kana.count)) % Self.kana.count]
                words.append(SpokenWord(text: piece, start: time, end: time + 0.16, confidence: 0.8))
                time += 0.17 + 0.08 * numbers.next()
            }
            if index % 13 == 5 {
                let shout = cue.end + shift + 1.6
                words.append(SpokenWord(text: "あ", start: shout, end: shout + 0.3, confidence: 0.6))
            }
        }
        let heard = SpeechUtterances.cues(from: words)
        XCTAssertGreaterThanOrEqual(heard.count, SubtitleASRBridge.liveMinCues)

        let result = try XCTUnwrap(SubtitleASRBridge.alignAgainstLiveReference(
            targetCues: subtitle,
            generatedCues: heard))
        XCTAssertEqual(result.mapping.scale, 1.0, accuracy: 0.002)
        XCTAssertEqual(result.mapping.offset, shift, accuracy: 0.1)
    }

    /// Speech over a song can fit other lines for a while: a big move has to have been there before
    /// the newest speech, a small one is taken at once.
    func testBigMoveFromHeardSpeechHasToHold() {
        var numbers = Numbers(state: 77)
        var t = 20.0
        var subtitle: [SubtitleTimingCue] = []
        for _ in 0..<200 {
            t += 0.6 + 3.5 * numbers.next()
            let length = 1.0 + 2.5 * numbers.next()
            subtitle.append(SubtitleTimingCue(start: t, end: t + length))
            t += length
        }
        func words(moved shift: Double, until end: Double) -> [SpokenWord] {
            subtitle.filter { $0.end < end }.flatMap { cue in
                stride(from: cue.start + shift + 0.15, to: cue.end + shift - 0.1, by: 0.2).map {
                    SpokenWord(text: "の", start: $0, end: $0 + 0.18, confidence: 1)
                }
            }
        }
        func holds(_ shift: Double, words: [SpokenWord], from current: Double = 0) -> Bool {
            SubtitleASRBridge.heardSpeechHolds(
                SubtitleSyncMapping(scale: 1, offset: shift), words: words, targetCues: subtitle, from: current)
        }
        let long = words(moved: 12, until: 260)
        XCTAssertTrue(holds(12, words: long), "the speech said so all along")
        XCTAssertFalse(holds(-20, words: long), "the earlier speech says something else")
        XCTAssertFalse(holds(12, words: words(moved: 12, until: 90)), "too little speech to have said it before")
        XCTAssertTrue(holds(1.5, words: words(moved: 1.5, until: 90)), "a small move doesn't wait")
        XCTAssertTrue(holds(12, words: words(moved: 12, until: 90), from: 11), "small from where the subtitle is")
        XCTAssertFalse(holds(12, words: []))
    }

    /// Cohere needs room to load and is let go before the app's memory runs out; no limit known
    /// (the simulator) means it may listen.
    func testCohereLeavesTheAppRoom() {
        XCTAssertTrue(CohereMemoryGuard.canLoad(freeMB: 974))
        XCTAssertTrue(CohereMemoryGuard.canLoad(freeMB: CohereMemoryGuard.neededToLoadMB))
        XCTAssertFalse(CohereMemoryGuard.canLoad(freeMB: CohereMemoryGuard.neededToLoadMB - 1))
        XCTAssertTrue(CohereMemoryGuard.canLoad(freeMB: nil))

        // The least left while it listened on an Apple TV 4K (3rd generation) is still fine.
        XCTAssertTrue(CohereMemoryGuard.canGoOn(freeMB: 467))
        XCTAssertFalse(CohereMemoryGuard.canGoOn(freeMB: CohereMemoryGuard.neededToGoOnMB - 1))
        XCTAssertFalse(CohereMemoryGuard.canGoOn(freeMB: 0))
        XCTAssertTrue(CohereMemoryGuard.canGoOn(freeMB: nil))
        XCTAssertGreaterThan(CohereMemoryGuard.neededToLoadMB, CohereMemoryGuard.neededToGoOnMB)
    }
}
