import XCTest
@testable import NuvioTV

final class AudioSubtitleSyncTests: XCTestCase {
    /// A repeatable stream of numbers in 0..<1.
    private struct Numbers {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((state >> 33) & 0x7FFF_FFFF) / Double(0x8000_0000)
        }
    }

    /// 70 lines from 5 s on, with short gaps and now and then a longer one.
    private func lines(seed: UInt64) -> [ClosedRange<Double>] {
        var numbers = Numbers(state: seed)
        var time = 5.0
        var out: [ClosedRange<Double>] = []
        for i in 0..<70 {
            let gap = i % 9 == 8 ? 6.0 : 0.6 + 2.4 * numbers.next()
            let length = 1.2 + 2.8 * numbers.next()
            time += gap
            out.append(time...(time + length))
            time += length
        }
        return out
    }

    /// Speech levels (dB per 20 ms frame) of a soundtrack where the lines are spoken `shift`
    /// seconds after their subtitle times: a quiet bed, speech from just after each line starts
    /// to half a second before it ends, with syllable dips.
    private func soundtrack(_ lines: [ClosedRange<Double>], shift: Double, seconds: Double = 260) -> [Float] {
        var numbers = Numbers(state: 7)
        let count = Int(seconds * 50)
        var levels = (0..<count).map { _ in Float(-45 + 6 * (numbers.next() - 0.5)) }
        for line in lines {
            let start = Int(((line.lowerBound + shift + 0.1) * 50).rounded())
            let end = Int(((line.upperBound + shift - 0.5) * 50).rounded())
            guard max(start, 0) < min(end, count) else { continue }
            for frame in max(start, 0)..<min(end, count) {
                levels[frame] = Float(-24 - ((frame / 10) % 3 == 2 ? 10 : 0) + 4 * (numbers.next() - 0.5))
            }
        }
        return levels
    }

    private func window(_ levels: [Float]) -> (levels: [Float], first: Int) {
        (Array(levels[3250..<10750]), 3250)
    }

    // MARK: Estimate

    func testTheLinesAreFoundWhereTheyAreSpoken() throws {
        let subtitle = lines(seed: 42)
        let (levels, first) = window(soundtrack(subtitle, shift: 2.4))
        let estimate = try XCTUnwrap(AudioSubtitleSync.estimate(levels: levels, firstFrame: first, lines: subtitle))
        // Speech sets in 0.1 s after each line does.
        XCTAssertEqual(estimate.shift, 2.5, accuracy: 0.15)
        XCTAssertTrue(estimate.isSure, estimate.doubt ?? "")
        XCTAssertGreaterThan(estimate.lines, 20)
    }

    func testASubtitleShownTooLateIsPulledEarlier() throws {
        let subtitle = lines(seed: 42)
        let (levels, first) = window(soundtrack(subtitle, shift: -7.3))
        let estimate = try XCTUnwrap(AudioSubtitleSync.estimate(levels: levels, firstFrame: first, lines: subtitle))
        XCTAssertEqual(estimate.shift, -7.2, accuracy: 0.15)
        XCTAssertTrue(estimate.isSure, estimate.doubt ?? "")
    }

    func testTheWrongSubtitleIsNotSure() throws {
        let (levels, first) = window(soundtrack(lines(seed: 42), shift: 2.4))
        let estimate = try XCTUnwrap(AudioSubtitleSync.estimate(levels: levels, firstFrame: first, lines: lines(seed: 1234)))
        XCTAssertFalse(estimate.isSure)
        XCTAssertNotNil(estimate.doubt)
    }

    func testNothingHeardGivesNoEstimate() {
        let levels = [Float](repeating: .nan, count: 7500)
        XCTAssertNil(AudioSubtitleSync.estimate(levels: levels, firstFrame: 3250, lines: lines(seed: 42)))
    }

    func testOverlappingLinesAreMerged() {
        let cues = [
            SubtitleTimingCue(start: 1, end: 3),
            SubtitleTimingCue(start: 2, end: 4),
            SubtitleTimingCue(start: 6, end: 7),
        ]
        XCTAssertEqual(AudioSubtitleSync.intervals(of: cues), [1...4, 6...7])
    }

    // MARK: Meter

    private func tone(_ frequency: Double, seconds: Double, amplitude: Float = 0.5) -> [Float] {
        (0..<Int(seconds * 48_000)).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / 48_000)) }
    }

    func testTheMeterHearsTheSpeechBand() {
        var meter = SpeechLevelMeter()
        let voice = tone(1000, seconds: 0.2)
        let frames = voice.withUnsafeBufferPointer { meter.add($0, at: 10, discontinuity: true) }
        XCTAssertEqual(frames.map { $0.frame }, Array(500..<510))
        // A sine of 0.5 is 0.125 in mean square: −9 dB.
        XCTAssertEqual(frames[5].level, -9.0, accuracy: 1.0)

        var low = SpeechLevelMeter()
        let hum = tone(100, seconds: 0.2)
        let humFrames = hum.withUnsafeBufferPointer { low.add($0, at: 10, discontinuity: true) }
        XCTAssertLessThan(humFrames[5].level, frames[5].level - 12)
    }

    func testAFrameSpanningTwoBuffersIsOneFrame() {
        var meter = SpeechLevelMeter()
        let half = tone(1000, seconds: 0.01)
        let first = half.withUnsafeBufferPointer { meter.add($0, at: 1.0, discontinuity: true) }
        XCTAssertTrue(first.isEmpty)
        let second = half.withUnsafeBufferPointer { meter.add($0, at: 1.01, discontinuity: false) }
        XCTAssertEqual(second.map { $0.frame }, [50])
    }

    func testTheTimelineKeepsWhatWasHeard() {
        var timeline = SpeechLevelTimeline()
        timeline.set(-20, at: 0)
        timeline.set(-21, at: 1)
        timeline.set(-22, at: 1)
        timeline.set(-23, at: 600)
        XCTAssertEqual(timeline.heardFrames, 3)
        let start = timeline.levels(from: -1, count: 3)
        XCTAssertTrue(start[0].isNaN)
        XCTAssertEqual(Array(start[1...]), [-20, -22])
        let later = timeline.levels(from: 599, count: 2)
        XCTAssertTrue(later[0].isNaN)
        XCTAssertEqual(later[1], -23)
    }

    // MARK: Following

    private func estimate(_ shift: Double, sure: Bool = true) -> AudioSyncEstimate {
        AudioSyncEstimate(shift: shift, standout: sure ? 8 : 2, rival: 0.5, halvesApart: 0.05,
                          lines: 30, heard: 120, speech: 0.4)
    }

    func testTheShiftFollowsAChangeSeenTwice() {
        var tracker = AudioShiftTracker()
        XCTAssertEqual(tracker.take(estimate(2.0, sure: false)), .hold)
        XCTAssertEqual(tracker.take(estimate(2.0)), .apply(2.0))
        tracker.didApply(2.0)
        XCTAssertEqual(tracker.take(estimate(2.25)), .keep)
        XCTAssertEqual(tracker.take(estimate(3.0)), .hold)
        XCTAssertEqual(tracker.take(estimate(3.125)), .apply(3.0625))
        tracker.didApply(3.0625)
        XCTAssertEqual(tracker.take(estimate(1.0)), .hold)
        XCTAssertEqual(tracker.take(estimate(5.0)), .hold)
        XCTAssertEqual(tracker.take(estimate(5.125)), .apply(5.0625))
    }

    /// On one episode's opening the voice estimate was sure of +46.5 s ×0.959, all wrong: a move
    /// that big has to hold for a minute of heard audio, a small one doesn't.
    func testABigMoveHasToHoldForAMinute() {
        func voice(_ shift: Double, scale: Double = 1, provisional: Bool = false) -> AudioSyncEstimate {
            AudioSyncEstimate(shift: shift, standout: 18.7, rival: 0.66, halvesApart: 0.16,
                              lines: 13, heard: 60, speech: 0.19, scale: scale, isProvisional: provisional)
        }
        // Small corrections pass at once, measured from where the subtitle is now.
        var quick = AudioJumpGuard()
        XCTAssertTrue(quick.allows(voice(0.31), from: 0, heard: 40))
        XCTAssertTrue(quick.allows(voice(-2.5, provisional: true), from: 0, heard: 25))
        XCTAssertTrue(quick.allows(voice(6.2), from: 4, heard: 50))
        XCTAssertNil(quick.waiting)

        // The opening's fit is gone before the minute is over.
        var opening = AudioJumpGuard()
        XCTAssertFalse(opening.allows(voice(46.52, scale: 0.959), from: 0, heard: 60))
        XCTAssertFalse(opening.allows(voice(46.50, scale: 0.959), from: 0, heard: 90))
        XCTAssertEqual(opening.held(at: 90), 30)
        XCTAssertTrue(opening.allows(voice(0.29), from: 0, heard: 110))
        XCTAssertFalse(opening.allows(voice(46.52, scale: 0.959), from: 0, heard: 125), "it starts over")

        // A right one stays and is taken; another shift or rate starts the minute again.
        var moved = AudioJumpGuard()
        XCTAssertFalse(moved.allows(voice(20, provisional: true), from: 0, heard: 30))
        XCTAssertFalse(moved.allows(voice(20), from: 0, heard: 41))
        XCTAssertFalse(moved.allows(voice(20.4), from: 0, heard: 100))
        XCTAssertTrue(moved.allows(voice(20.1), from: 0, heard: 101))
        XCTAssertFalse(moved.allows(voice(21), from: 0, heard: 104))
        XCTAssertFalse(moved.allows(voice(0.2, scale: 25 / 23.976), from: 0, heard: 170))
        XCTAssertTrue(moved.allows(voice(0.2, scale: 25 / 23.976), from: 0, heard: 230))
    }

    func testTheDelayChangesWithoutALineOnScreen() {
        let shown: [ClosedRange<Double>] = [10...12, 14...15]
        XCTAssertTrue(AudioSyncGap.isClear(at: 13, shown: shown, from: 0, to: 0))
        XCTAssertFalse(AudioSyncGap.isClear(at: 11, shown: shown, from: 0, to: 0))
        XCTAssertFalse(AudioSyncGap.isClear(at: 13.7, shown: shown, from: 0, to: 0))
        XCTAssertFalse(AudioSyncGap.isClear(at: 13, shown: shown, from: 0, to: 1.5))
        XCTAssertTrue(AudioSyncGap.isClear(at: 16, shown: shown, from: 0, to: 0.5))
    }

    func testProvisionalEarlyEstimateAppliesAfterTwoAgreeingHitsAndConfirms() {
        var tracker = AudioShiftTracker()
        let prov1 = AudioSyncEstimate(
            shift: 1.8, standout: 6.0, rival: 0.5, halvesApart: 0.2,
            lines: 6, heard: 25, speech: 0.4, isProvisional: true)
        let prov2 = AudioSyncEstimate(
            shift: 2.0, standout: 6.5, rival: 0.45, halvesApart: 0.2,
            lines: 6, heard: 28, speech: 0.4, isProvisional: true)
        XCTAssertEqual(tracker.take(prov1), .hold)
        XCTAssertEqual(tracker.take(prov2), .apply(2.0))
        tracker.didApply(2.0, provisional: true)
        XCTAssertTrue(tracker.appliedIsProvisional)

        // Confirmed estimate agreeing within 0.3 s clears provisional flag without jumping.
        let confirm = AudioSyncEstimate(
            shift: 2.1, standout: 8.0, rival: 0.4, halvesApart: 0.05,
            lines: 20, heard: 45, speech: 0.4, isProvisional: false)
        XCTAssertEqual(tracker.take(confirm), .keep)
        XCTAssertFalse(tracker.appliedIsProvisional)
    }

    func testWideFiftyFiveSecondShiftIsFound() throws {
        let subtitle = lines(seed: 42)
        let (levels, first) = window(soundtrack(subtitle, shift: 55.0))
        let estimate = try XCTUnwrap(AudioSubtitleSync.estimate(levels: levels, firstFrame: first, lines: subtitle))
        XCTAssertEqual(estimate.shift, 55.1, accuracy: 0.2)
        XCTAssertTrue(estimate.isSure, estimate.doubt ?? "")
    }

    func testFPSScaleSearchDetectsPALSpeedup() throws {
        // Generate 90 dialogue lines around 1000 s so a 25/23.976 scale change shifts significantly
        // across the 150 s window (~6.4 s drift, breaking unit-scale match).
        var numbers = Numbers(state: 99)
        var t = 900.0
        var target: [ClosedRange<Double>] = []
        for i in 0..<70 {
            let gap = i % 9 == 8 ? 5.0 : 0.6 + 2.2 * numbers.next()
            let len = 1.2 + 2.4 * numbers.next()
            t += gap
            target.append(t...(t + len))
            t += len
        }
        let scale = 25.0 / 23.976
        let scaledLines = target.map { ($0.lowerBound * scale)...($0.upperBound * scale) }
        let full = soundtrack(scaledLines, shift: 0.0, seconds: 1400)
        let startSec = 1000.0
        let first = Int(startSec * 50)
        let slice = Array(full[first..<(first + 7500)])
        let estimate = try XCTUnwrap(AudioSubtitleSync.estimate(
            levels: slice, firstFrame: first, lines: target, allowScaleSearch: true))
        XCTAssertEqual(estimate.scale, scale, accuracy: 0.001)
        XCTAssertTrue(estimate.isSure, estimate.doubt ?? "")
    }

    // MARK: ASR Word-Anchor Sync

    func testTextCuesParseSRTAndASSAndSkipPureSDH() {
        let srt = """
        1
        00:00:01,000 --> 00:00:03,000
        [door slams]

        2
        00:00:05,000 --> 00:00:07,500
        <i>Commander, prepare the shuttle.</i>
        """
        let srtCues = SubtitleTiming.textCues(in: srt, format: .srt)
        XCTAssertEqual(srtCues.count, 1)
        XCTAssertEqual(srtCues[0].start, 5.0, accuracy: 0.001)
        XCTAssertEqual(srtCues[0].text, "<i>Commander, prepare the shuttle.</i>")

        let ass = """
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:10.00,0:00:12.00,Default,,0,0,0,,{\\an8}Launching in three seconds.
        Dialogue: 0,0:00:14.00,0:00:15.00,Signs,,0,0,0,,CAUTION
        """
        let assCues = SubtitleTiming.textCues(in: ass, format: .ass)
        XCTAssertEqual(assCues.count, 1)
        XCTAssertEqual(assCues[0].text, "Launching in three seconds.")
    }

    func testWordAnchorMatcherFindsConfidentOffsetAndRejectsWrongTranscript() throws {
        let cues: [(start: Double, end: Double, text: String)] = [
            (10.0, 13.0, "Commander prepare the hyperdrive engines now"),
            (20.0, 23.0, "Atmospheric pressure dropping across sector seven"),
            (32.0, 35.0, "Evacuate all personnel before detonation occurs"),
            (45.0, 48.0, "Navigation telemetry confirms orbital insertion"),
        ]
        let matcher = WordAnchorMatcher(cues: cues)
        let shift = 4.25
        let heard: [HeardWordAnchor] = [
            HeardWordAnchor(time: 10.0 + shift, text: "Commander", segment: 0),
            HeardWordAnchor(time: 10.5 + shift, text: "prepare", segment: 0),
            HeardWordAnchor(time: 11.5 + shift, text: "hyperdrive", segment: 0),
            HeardWordAnchor(time: 20.0 + shift, text: "Atmospheric", segment: 1),
            HeardWordAnchor(time: 20.6 + shift, text: "pressure", segment: 1),
            HeardWordAnchor(time: 32.0 + shift, text: "Evacuate", segment: 2),
            HeardWordAnchor(time: 32.7 + shift, text: "personnel", segment: 2),
            HeardWordAnchor(time: 45.0 + shift, text: "Navigation", segment: 3),
            HeardWordAnchor(time: 45.6 + shift, text: "telemetry", segment: 3),
        ]
        let fit = try XCTUnwrap(matcher.fit(heard: heard))
        XCTAssertTrue(fit.isConfident)
        XCTAssertEqual(fit.scale, 1.0, accuracy: 0.0001)
        XCTAssertEqual(fit.shift, shift, accuracy: 0.25)

        let unrelated: [HeardWordAnchor] = [
            HeardWordAnchor(time: 10, text: "breakfast", segment: 0),
            HeardWordAnchor(time: 20, text: "pancakes", segment: 1),
            HeardWordAnchor(time: 30, text: "blueberry", segment: 2),
        ]
        XCTAssertNil(matcher.fit(heard: unrelated))
    }

    func testWordAnchorMatcherDetectsPALSpeedupAcrossLongSpan() throws {
        let cues: [(start: Double, end: Double, text: String)] = [
            (100.0, 102.0, "Alpha bravo charlie"),
            (220.0, 222.0, "Delta echo foxtrot"),
            (360.0, 362.0, "Golf hotel india"),
            (500.0, 502.0, "Juliett kilo lima"),
            (640.0, 642.0, "Mike november oscar"),
            (780.0, 782.0, "Papa quebec romeo"),
        ]
        let matcher = WordAnchorMatcher(cues: cues)
        let scale = 25.0 / 23.976
        var heard: [HeardWordAnchor] = []
        for (seg, cue) in cues.enumerated() {
            let words = cue.text.split(separator: " ").map(String.init)
            let dur = cue.end - cue.start
            for (k, w) in words.enumerated() {
                let subTime = cue.start + dur * Double(k) / Double(words.count)
                heard.append(HeardWordAnchor(time: subTime * scale + 2.0, text: w, segment: seg))
            }
        }
        let fit = try XCTUnwrap(matcher.fit(heard: heard))
        XCTAssertTrue(fit.isConfident)
        XCTAssertEqual(fit.scale, scale, accuracy: 0.001)
        XCTAssertEqual(fit.shift, 2.0, accuracy: 0.3)
    }

    func testHeardWordAnchorSegmentsBySilenceGap() {
        let spoken: [SpokenWord] = [
            SpokenWord(text: "Hello", start: 1.0, end: 1.4, confidence: 1.0),
            SpokenWord(text: "world", start: 1.5, end: 1.9, confidence: 1.0),
            SpokenWord(text: "again", start: 3.5, end: 4.0, confidence: 1.0),
        ]
        let anchors = HeardWordAnchor.from(spokenWords: spoken)
        XCTAssertEqual(anchors.map(\.segment), [0, 0, 1])
    }

    func testSubtitleASRBridgeCombinesTargetAndEnglishFit() throws {
        let englishRef = lines(seed: 42).map { SubtitleTimingCue(start: $0.lowerBound, end: $0.upperBound) }
        // Foreign target is shifted +3.0 s relative to English reference.
        let foreignTarget = englishRef.map { SubtitleTimingCue(start: $0.start + 3.0, end: $0.end + 3.0) }
        // English reference is shifted +2.0 s relative to audio.
        let englishFit = WordAnchorFit(
            scale: 1.0, shift: 2.0, score: 8.0, segments: 5, runnerUp: 0.5, span: 120.0, anchorTime: 60.0)
        let combined = try XCTUnwrap(SubtitleASRBridge.combine(
            targetCues: foreignTarget,
            englishReferenceCues: englishRef,
            englishFit: englishFit))
        // Target -> English is -3.0, English -> Audio is +2.0 => Target -> Audio is -1.0.
        XCTAssertEqual(combined.scale, 1.0, accuracy: 0.001)
        XCTAssertEqual(combined.offset, -1.0, accuracy: 0.2)
    }

    func testAlignAgainstLiveReferenceMatchesPartialTranscriptAndRejectsShortSpan() throws {
        // Realistic irregular dialogue cues across a full film/episode.
        var numbers = Numbers(state: 314)
        var t = 10.0
        var full: [SubtitleTimingCue] = []
        for i in 0..<250 {
            let gap = i % 7 == 6 ? 5.5 : 0.4 + 3.2 * numbers.next()
            let len = 1.1 + 2.8 * numbers.next()
            t += gap
            full.append(SubtitleTimingCue(start: t, end: t + len))
            t += len
        }
        // Live Generated English cues heard over ~140 s (30 lines) on the audio clock (+3.2 s later).
        let generatedSlice = full[20..<50].map {
            SubtitleTimingCue(start: $0.start + 3.2, end: $0.end + 3.2)
        }
        let result = try XCTUnwrap(SubtitleASRBridge.alignAgainstLiveReference(
            targetCues: full,
            generatedCues: generatedSlice))
        XCTAssertEqual(result.mapping.offset, 3.2, accuracy: 0.2)
        XCTAssertGreaterThanOrEqual(result.fit.coverage, 0.80)

        // Too-short span (< 60 s) should not align yet.
        let tooShort = (0..<22).map { i in
            SubtitleTimingCue(start: 10.0 + Double(i) * 2.0, end: 11.5 + Double(i) * 2.0)
        }
        XCTAssertNil(SubtitleASRBridge.alignAgainstLiveReference(targetCues: full, generatedCues: tooShort))
    }

    /// Minutes of heard speech can't tell ×0.999 from the subtitle's own rate: the subtitle keeps
    /// its rate and sits where it was heard. A real rate change (×0.959) is still found.
    func testHeardSpeechKeepsTheSubtitleRateUnlessItIsClearlyAnother() throws {
        var numbers = Numbers(state: 77)
        var t = 1500.0
        var full: [SubtitleTimingCue] = []
        for i in 0..<250 {
            t += i % 9 == 8 ? 6.0 : 0.5 + 3.0 * numbers.next()
            let length = 1.2 + 2.6 * numbers.next()
            full.append(SubtitleTimingCue(start: t, end: t + length))
            t += length
        }
        func heard(at rate: Double) -> [SubtitleTimingCue] {
            full[60..<110].map { SubtitleTimingCue(start: $0.start * rate + 2, end: $0.end * rate + 2) }
        }
        let near = heard(at: 0.999)
        let kept = try XCTUnwrap(SubtitleASRBridge.alignAgainstLiveReference(targetCues: full, generatedCues: near))
        XCTAssertEqual(kept.mapping.scale, 1)
        let middle = (near[0].start + near[49].end) / 2
        XCTAssertEqual(kept.mapping.offset, middle - (middle - 2) / 0.999, accuracy: 0.2)

        let pal = try XCTUnwrap(SubtitleASRBridge.alignAgainstLiveReference(targetCues: full, generatedCues: heard(at: 0.959)))
        XCTAssertEqual(pal.mapping.scale, 0.959, accuracy: 0.002)
    }

    // MARK: Silero VAD v5

    func testSileroVadLoadsBundledWeightsAndProducesValidProbabilities() throws {
        let weights = try XCTUnwrap(SileroVadWeights.bundled(), "silero_vad_v5_16k.bin should be bundled")
        let vad = SileroVad(weights: weights)
        let silence = [Float](repeating: 0, count: SileroVad.chunkSamples)
        let silenceProb = silence.withUnsafeBufferPointer { vad.process($0) }
        XCTAssertGreaterThanOrEqual(silenceProb, 0)
        XCTAssertLessThanOrEqual(silenceProb, 1)
        XCTAssertLessThan(silenceProb, 0.5, "silence should have low speech probability")

        // Repeated calls should remain finite and bounded.
        let loudTone = (0..<SileroVad.chunkSamples).map { Float(0.3 * sin(2 * .pi * 440 * Double($0) / 16_000)) }
        let toneProb = loudTone.withUnsafeBufferPointer { vad.process($0) }
        XCTAssertTrue(toneProb.isFinite)
        XCTAssertGreaterThanOrEqual(toneProb, 0)
        XCTAssertLessThanOrEqual(toneProb, 1)
    }

    func testSileroVadMeterDownsamples48kHzAndMapsTo50HzGrid() throws {
        let weights = try XCTUnwrap(SileroVadWeights.bundled())
        let meter = SileroVadMeter(weights: weights, sampleRate: 48_000)
        let samples = [Float](repeating: 0, count: 48_000) // 1 s at 48 kHz
        let frames = samples.withUnsafeBufferPointer { meter.add($0, at: 10.0, discontinuity: true) }
        XCTAssertFalse(frames.isEmpty, "1 s of audio should emit VAD frames after warmup")
        XCTAssertTrue(frames.allSatisfy { $0.frame >= 500 && $0.probability >= 0 && $0.probability <= 1 })
    }

    func testEstimateWorksDirectlyOnVadProbabilities() throws {
        let subtitle = lines(seed: 42)
        let count = 7500
        let first = 3250
        let shift = 3.4
        var probs = [Float](repeating: 0.05, count: count)
        for line in subtitle {
            let s = Int(((line.lowerBound + shift) * 50).rounded()) - first
            let e = Int(((line.upperBound + shift) * 50).rounded()) - first
            guard max(s, 0) < min(e, count) else { continue }
            for i in max(s, 0)..<min(e, count) { probs[i] = 0.92 }
        }
        let estimate = try XCTUnwrap(AudioSubtitleSync.estimate(
            levels: probs, firstFrame: first, lines: subtitle, isProbability: true))
        XCTAssertEqual(estimate.shift, shift, accuracy: 0.15)
        XCTAssertTrue(estimate.isSure, estimate.doubt ?? "")
    }

    func testSileroVadSpeechGateSkipsSilenceAndKeepsShortEdges() throws {
        let gate = try XCTUnwrap(SileroVadSpeechGate.bundled())
        let silence48k = [Float](repeating: 0, count: 48_000 * 2) // 2 s silence at 48 kHz
        XCTAssertFalse(gate.containsSpeech(samples: silence48k, sampleRate: 48_000))

        let shortEdge = [Float](repeating: 0, count: 200)
        XCTAssertTrue(gate.containsSpeech(samples: shortEdge, sampleRate: 16_000), "short edges never dropped")
    }

    func testFFTCorrelationMatchesDirectConvolution() {
        var numbers = Numbers(state: 2026)
        let lo = 100
        let hi = 900
        let shifts = 600
        let lines = (0..<(hi + shifts + 50)).map { _ in Float(numbers.next() - 0.5) }
        let audio = (0..<hi).map { _ in Float(numbers.next() - 0.5) }

        let fft = AudioSubtitleSync.correlate(lines, audio, from: lo, to: hi, shifts: shifts)
        let direct = AudioSubtitleSync.correlateDirect(lines, audio, from: lo, to: hi, shifts: shifts)
        XCTAssertEqual(fft.count, direct.count)
        let maxDiff = zip(fft, direct).map { abs($0 - $1) }.max() ?? .infinity
        XCTAssertLessThan(maxDiff, 0.01, "FFT cross-correlation should match direct vDSP_conv (maxDiff=\(maxDiff))")
    }

    // MARK: Smart Audio-Language Router

    func testAudioSyncLanguageRouterClassifiesAndRoutesCleanly() {
        XCTAssertEqual(AudioSyncLanguageRouter.classify(language: "eng"), .english)
        XCTAssertEqual(AudioSyncLanguageRouter.classify(language: "fre"), .ultraEuropean("fr"))
        XCTAssertEqual(AudioSyncLanguageRouter.classify(language: "", name: "Czech 5.1"), .ultraEuropean("cs"))
        XCTAssertEqual(AudioSyncLanguageRouter.classify(language: "jpn"), .otherNonEnglish("ja"))
        XCTAssertEqual(AudioSyncLanguageRouter.classify(language: "und"), .unknown)

        // English prefers selected model, falls back to whichever is downloaded.
        XCTAssertEqual(
            AudioSyncLanguageRouter.route(
                language: "en", selectedQuality: .standard, hasStandard: true, hasUltra: true),
            .parakeetEnglishWords(.standard))
        XCTAssertEqual(
            AudioSyncLanguageRouter.route(
                language: "en", selectedQuality: .standard, hasStandard: false, hasUltra: true),
            .parakeetEnglishWords(.highAccuracy))

        // European non-English reuses Ultra in timing-only mode even when Standard is selected.
        XCTAssertEqual(
            AudioSyncLanguageRouter.route(
                language: "fr", selectedQuality: .standard, hasStandard: true, hasUltra: true),
            .parakeetUltraTiming(language: "fr"))
        // Without Ultra, European non-English skips English 110M and stays on Silero VAD.
        XCTAssertEqual(
            AudioSyncLanguageRouter.route(
                language: "fr", selectedQuality: .standard, hasStandard: true, hasUltra: false),
            .vadOnly(reason: "non-English audio (fr); Parakeet Ultra not downloaded"))

        // Non-Ultra languages (e.g. Japanese) skip Parakeet even when Ultra is downloaded.
        XCTAssertEqual(
            AudioSyncLanguageRouter.route(
                language: "ja", selectedQuality: .highAccuracy, hasStandard: false, hasUltra: true),
            .vadOnly(reason: "non-English audio (ja); using Silero VAD"))
    }

    func testHIDIVESubtitleStyleIsTreatedAsDialogue() {
        XCTAssertTrue(SubtitleTiming.isDialogue(style: "Subtitle", text: "Hello there."))
        XCTAssertTrue(SubtitleTiming.isDialogue(style: "Subtitles", text: "Hello there."))
        XCTAssertFalse(SubtitleTiming.isSongLike(style: "Subtitle", text: "Hello there."))
        XCTAssertFalse(SubtitleTiming.isDialogue(style: "Title", text: "Episode 1"))
        XCTAssertFalse(SubtitleTiming.isDialogue(style: "TitleCard", text: "Chapter 2"))
    }

    // MARK: Linear Drift Tracking & Search Centering

    func testEstimateCentersSearchWindowAroundLargeShift() throws {
        let subtitle = lines(seed: 42)
        let (levels, first) = window(soundtrack(subtitle, shift: 82.4))
        // Without centering, ±60 s cannot see an +82.4 s offset.
        let uncentered = AudioSubtitleSync.estimate(levels: levels, firstFrame: first, lines: subtitle)
        XCTAssertFalse(uncentered?.isSure ?? false)

        let centered = try XCTUnwrap(AudioSubtitleSync.estimate(
            levels: levels, firstFrame: first, lines: subtitle, centerShift: 80.0))
        XCTAssertEqual(centered.shift, 82.5, accuracy: 0.2)
        XCTAssertTrue(centered.isSure, centered.doubt ?? "")
        XCTAssertGreaterThan(centered.anchorTime, Double(first) / Double(AudioSubtitleSync.framesPerSecond))
    }

    func testDriftTrackerDetects24vs23976MismatchAndPredictsAcrossMovie() throws {
        var tracker = AudioDriftTracker()
        let trueScale = 24.0 / 23.976
        let trueOffset = 2.0
        let jitter: [Double] = [0.03, -0.02, 0.04, -0.03, 0.01, -0.04, 0.02, -0.01]

        // Too short a span shouldn't lock yet.
        for i in 0..<5 {
            let u = 600.0 + Double(i) * 60.0
            let s = (trueScale - 1.0) * u + trueOffset + jitter[i]
            XCTAssertNil(tracker.record(subtitleTime: u, shift: s, standout: 10.0))
        }

        // Once span >= 300 s and total drift >= 0.35 s, the linear drift model locks.
        for i in 5..<8 {
            let u = 600.0 + Double(i) * 60.0
            let s = (trueScale - 1.0) * u + trueOffset + jitter[i]
            _ = tracker.record(subtitleTime: u, shift: s, standout: 10.0)
        }
        let model = try XCTUnwrap(tracker.model)
        XCTAssertEqual(model.scale, trueScale, accuracy: 0.00025)
        // Predicted delay at 90 minutes should stay accurate within ~0.3 s (instead of drifting > 5 s).
        let mediaAt90Min = 5400.0 * trueScale + trueOffset
        let expectedDelay = mediaAt90Min - 5400.0
        XCTAssertEqual(model.delay(atMediaTime: mediaAt90Min), expectedDelay, accuracy: 0.4)
    }

    func testDriftTrackerIgnoresFlatJitterAndOutliers() throws {
        // Pure flat jitter around +1.5 s must not invent a slope.
        var flat = AudioDriftTracker()
        let noise: [Double] = [0.04, -0.05, 0.06, -0.03, 0.02, -0.06, 0.05, -0.04, 0.03, -0.02]
        for (i, n) in noise.enumerated() {
            XCTAssertNil(flat.record(subtitleTime: 300.0 + Double(i) * 60.0, shift: 1.5 + n, standout: 9.0))
        }

        // A single large outlier in the middle of a real drift ramp shouldn't break the fit.
        var robust = AudioDriftTracker()
        let trueScale = 23.976 / 24.0
        let trueOffset = 4.0
        for i in 0..<8 {
            let u = 500.0 + Double(i) * 90.0
            let s = (trueScale - 1.0) * u + trueOffset + (i == 3 ? 2.5 : 0.0)
            _ = robust.record(subtitleTime: u, shift: s, standout: 9.0)
        }
        let model = try XCTUnwrap(robust.model)
        XCTAssertEqual(model.scale, trueScale, accuracy: 0.0001)
        XCTAssertEqual(model.offset, trueOffset, accuracy: 0.1)
    }

    func testDriftTrackerRejectsSceneCutStepFunction() {
        var tracker = AudioDriftTracker()
        // Step jump of +0.8 s halfway through must be rejected as a cut, not fit as drift.
        for i in 0..<10 {
            let u = 300.0 + Double(i) * 60.0
            let s = i < 5 ? 1.0 : 1.8
            _ = tracker.record(subtitleTime: u, shift: s, standout: 9.0)
        }
        XCTAssertNil(tracker.model)

        // Resetting at a cut allows a new segment to track cleanly afterwards.
        tracker.reset()
        let slope = 0.001
        for i in 0..<8 {
            let u = 1200.0 + Double(i) * 60.0
            _ = tracker.record(subtitleTime: u, shift: 1.8 + slope * (u - 1200.0), standout: 9.0)
        }
        XCTAssertNotNil(tracker.model)
        XCTAssertEqual(tracker.model?.scale ?? 1.0, 1.0 + slope, accuracy: 0.0001)
    }

    func testDriftTrackerBucketsOverlappingWindows() {
        var tracker = AudioDriftTracker()
        // 12 readings all within 90 s (3 buckets) shouldn't meet minPoints = 5.
        for i in 0..<12 {
            let u = 500.0 + Double(i) * 7.0
            XCTAssertNil(tracker.record(subtitleTime: u, shift: 1.0 + 0.002 * u, standout: 8.0))
        }
        XCTAssertLessThanOrEqual(tracker.points.count, 4)
    }
}
