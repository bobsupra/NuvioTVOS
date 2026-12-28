import AetherEngine
import AVFAudio
import Combine
import XCTest
@testable import NuvioTV

final class SpeechCaptionsAndDualSubtitlesTests: XCTestCase {

    /// Words spoken back to back from `start`, 0.3 s each.
    private func words(_ text: String, from start: Double) -> [SpokenWord] {
        text.split(separator: " ").enumerated().map { index, word in
            let at = start + Double(index) * 0.3
            return SpokenWord(text: String(word), start: at, end: at + 0.25, confidence: 1)
        }
    }

    // MARK: - SpeechCaptions (ported from Rivulet)

    func testAPauseStartsANewLine() {
        let lines = SpeechCaptions.lines(from: words("Come here.", from: 10) + words("No.", from: 12))
        XCTAssertEqual(lines.map(\.text), ["Come here.", "No."])
        XCTAssertEqual(lines[0].start, 10)
        // Held past the last word, but off before the next line.
        XCTAssertEqual(lines[0].end, 10.3 + 0.25 + SpeechCaptions.hold, accuracy: 0.001)
    }

    func testAShortPauseMidSentenceKeepsTheLine() {
        let lines = SpeechCaptions.lines(from: words("Whoa, this", from: 0) + words("is a rejection letter.", from: 1.4))
        XCTAssertEqual(lines.map(\.text), ["Whoa, this is a rejection letter."])
    }

    func testTitlesDoNotEndASentence() {
        let lines = SpeechCaptions.lines(from: words("I'm gonna be a serious writer, Mr. Blackley.", from: 0))
        XCTAssertEqual(lines.count, 1)
    }

    func testShortSentencesShareALine() {
        let lines = SpeechCaptions.lines(from: words("Yeah. No worries, man.", from: 0))
        XCTAssertEqual(lines.map(\.text), ["Yeah. No worries, man."])

        let beforeSuffix = words("Yeah. No", from: 0)
        let afterSuffix = beforeSuffix + words("worries, man.", from: 0.6)
        XCTAssertEqual(SpeechCaptions.lines(from: beforeSuffix).first?.text, "Yeah. No")
        XCTAssertEqual(SpeechCaptions.lines(from: afterSuffix).first?.text, "Yeah. No worries, man.")
    }

    func testOneWordQuestionStartsAReplyLine() {
        let question = [SpokenWord(text: "Ready?", start: 0, end: 0.25, confidence: 1)]
        let reply = [SpokenWord(text: "Yes.", start: 0.30, end: 0.55, confidence: 1)]
        let lines = SpeechCaptions.lines(from: question + reply)
        guard lines.count == 2 else { return XCTFail("Expected question and reply on separate lines") }
        XCTAssertEqual(lines.map(\.text), ["Ready?", "Yes."])
        XCTAssertLessThan(lines[0].end, lines[1].start)
        XCTAssertGreaterThanOrEqual(lines[0].end - lines[0].start, 0.6)
        XCTAssertGreaterThan(lines[1].start, reply[0].start)
        XCTAssertLessThanOrEqual(lines[1].start, reply[0].start + 0.62)

        let what = [SpokenWord(text: "What?", start: 1.0, end: 1.25, confidence: 1)]
        let that = [SpokenWord(text: "That.", start: 1.30, end: 1.55, confidence: 1)]
        XCTAssertEqual(SpeechCaptions.lines(from: what + that).map(\.text), ["What?", "That."])
        XCTAssertEqual(SpokenWordAlignment.droppingSeamRepeat(that, after: what).map(\.text), ["That."])
    }

    func testAFinishedSentenceEndsALongLine() {
        let lines = SpeechCaptions.lines(from: words("I read her articles all the time. Articles, Miss Phelan?", from: 0))
        XCTAssertEqual(lines.map(\.text), ["I read her articles all the time.", "Articles, Miss Phelan?"])
    }

    func testAFullLineCarriesItsUnfinishedClause() {
        let text = "Then read these letters and answer them just like she would, nobody is going to know the difference"
        let lines = SpeechCaptions.lines(from: words(text, from: 0))
        XCTAssertGreaterThan(lines.count, 1)
        XCTAssertTrue(lines[0].text.hasSuffix("would,"), lines[0].text)
        XCTAssertTrue(lines[1].text.hasPrefix("nobody"), lines[1].text)
        XCTAssertTrue(lines.allSatisfy { $0.text.count <= SpeechCaptions.maxChars + 1 })
    }

    func testWrapKeepsTheVisiblePrefixStableAsWordsArrive() {
        let initial = "We need to get everyone out of the building"
        let growing = initial + " before the storm reaches us"
        let initialLines = SpeechCaptions.wrapped(initial).components(separatedBy: "\n")
        let growingLines = SpeechCaptions.wrapped(growing).components(separatedBy: "\n")

        XCTAssertEqual(initialLines.first, growingLines.first)
        let exactWidth = String(repeating: "a", count: SpeechCaptions.lineChars)
        XCTAssertEqual(SpeechCaptions.wrapped(exactWidth + " next"), exactWidth + "\nnext")
        XCTAssertEqual(SpeechCaptions.wrapped("Shut the door."), "Shut the door.")
    }

    func testUnpunctuatedShortAnswerStartsAReplyLine() {
        for text in ["Ready Yes.", "Ready! Yes."] {
            let lines = SpeechCaptions.lines(from: words(text, from: 0))
            guard lines.count == 2 else {
                XCTFail("Expected a separate reply line for \(text)")
                continue
            }
            let firstLine = text.hasPrefix("Ready!") ? "Ready!" : "Ready"
            XCTAssertEqual(lines.map(\.text), [firstLine, "Yes."], text)
            XCTAssertLessThan(lines[0].end, lines[1].start, text)
            XCTAssertGreaterThanOrEqual(lines[0].end - lines[0].start, 0.6, text)
        }
    }

    func testIdenticalTurnStartsRemainPositiveAndNonoverlapping() {
        let question = [SpokenWord(text: "Ready?", start: 1.0, end: 1.25, confidence: 1)]
        let reply = [SpokenWord(text: "Yes.", start: 1.0, end: 1.25, confidence: 1)]
        let lines = SpeechCaptions.lines(from: question + reply)

        guard lines.count == 2 else { return XCTFail("Expected two lines for identical turn starts") }
        XCTAssertEqual(lines.map(\.text), ["Ready?", "Yes."])
        XCTAssertGreaterThan(lines[0].end, lines[0].start)
        XCTAssertLessThan(lines[0].end, lines[1].start)
        XCTAssertLessThanOrEqual(lines[1].start, reply[0].start + 0.62)
    }

    func testRapidTurnStartDelaysStayBounded() {
        let turns = ["What?", "Who?", "Where?", "When?"].map {
            SpokenWord(text: $0, start: 2.0, end: 2.1, confidence: 1)
        }
        let lines = SpeechCaptions.lines(from: turns)

        guard lines.count == turns.count else { return XCTFail("Expected each rapid turn on its own line") }
        XCTAssertEqual(lines.count, turns.count)
        for index in lines.indices {
            XCTAssertGreaterThan(lines[index].end, lines[index].start)
            XCTAssertLessThanOrEqual(lines[index].start, turns[index].start + 0.62)
            if index + 1 < lines.count {
                XCTAssertLessThan(lines[index].end, lines[index + 1].start)
            }
        }
    }

    func testASeamRepeatIsDropped() {
        let previous = words("answer them just like she would.", from: 0)
        let next = words("like she would. Nobody", from: 1.6)
        XCTAssertEqual(SpokenWordAlignment.droppingSeamRepeat(next, after: previous).map(\.text), ["Nobody"])
        // The same words said again later are speech, not a seam.
        let later = words("like she would.", from: 4)
        XCTAssertEqual(SpokenWordAlignment.droppingSeamRepeat(later, after: previous).count, 3)
    }

    func testLongSentenceStreamsMonotonicallyWithoutResettingToFirstHalf() {
        let firstWindow = words(
            "If we don't hurry up and leave right now, we're never going to make it back",
            from: 0
        )
        let secondWindow = firstWindow + words(
            "before the storm hits the island and cuts off every bridge out of here.",
            from: 4.8
        )

        let earlyLines = SpeechCaptions.lines(from: firstWindow)
        let fullLines = SpeechCaptions.lines(from: secondWindow)

        // First line must already be finalized at the clause break and never shrink when later words arrive.
        XCTAssertEqual(earlyLines.first?.text, fullLines.first?.text)
        XCTAssertTrue(fullLines.first?.text.hasSuffix("now,") == true)
        XCTAssertGreaterThanOrEqual(fullLines.count, 2)
    }

    func testBackToBackSpeakersSplitCleanlyWithoutOverlappingOrMixing() {
        // Person A says a short sentence (< 21 chars), Person B replies 0.25s later.
        let personA = words("Are you serious?", from: 10.0) // 10.0..10.85
        let personB = words("Yes, I told you earlier!", from: 11.10) // gap = 0.25s
        let lines = SpeechCaptions.lines(from: personA + personB)

        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].text, "Are you serious?")
        XCTAssertEqual(lines[1].text, "Yes, I told you earlier!")
        XCTAssertLessThan(lines[0].end, lines[1].start)
    }

    func testConsecutiveLinesNeverOverlapEvenWhenWordEndExceedsNextStart() {
        let overlapping = [
            SpokenWord(text: "First", start: 1.0, end: 1.4, confidence: 1),
            SpokenWord(text: "line.", start: 1.4, end: 2.2, confidence: 1),
            SpokenWord(text: "Second", start: 2.0, end: 2.3, confidence: 1),
            SpokenWord(text: "line.", start: 2.3, end: 2.6, confidence: 1),
        ]
        let lines = SpeechCaptions.lines(from: overlapping)
        XCTAssertEqual(lines.count, 2)
        XCTAssertLessThan(lines[0].end, lines[1].start)
    }

    func testSeamRepeatDropsFuzzySpellingAndPrefixOverlapButKeepsNextDistinctWord() {
        let prev = [
            SpokenWord(text: "what", start: 2.80, end: 3.00, confidence: 1),
            SpokenWord(text: "you're", start: 3.05, end: 3.26, confidence: 1),
        ]
        let next = [
            SpokenWord(text: "your", start: 3.12, end: 3.32, confidence: 1),
            SpokenWord(text: "doing", start: 3.35, end: 3.60, confidence: 1),
        ]
        XCTAssertEqual(SpokenWordAlignment.droppingSeamRepeat(next, after: prev).map(\.text), ["doing"])

        // Fast speech distinct word ("know") starting slightly before previous end must NOT be dropped.
        let fastPrev = [SpokenWord(text: "you", start: 3.00, end: 3.25, confidence: 1)]
        let fastNext = [SpokenWord(text: "know", start: 3.18, end: 3.40, confidence: 1)]
        XCTAssertEqual(SpokenWordAlignment.droppingSeamRepeat(fastNext, after: fastPrev).map(\.text), ["know"])

        let distinct = [SpokenWord(text: "right", start: 4.0, end: 4.2, confidence: 1)]
        let jittered = [SpokenWord(text: "light", start: 4.3, end: 4.5, confidence: 1)]
        XCTAssertEqual(SpokenWordAlignment.droppingSeamRepeat(jittered, after: distinct).map(\.text), ["light"])
        let slightOverlap = [SpokenWord(text: "light", start: 4.15, end: 4.35, confidence: 1)]
        XCTAssertEqual(SpokenWordAlignment.droppingSeamRepeat(slightOverlap, after: distinct).map(\.text), ["light"])

        let prefixPrevious = [SpokenWord(text: "some", start: 5.0, end: 5.3, confidence: 1)]
        let prefixNext = [
            SpokenWord(text: "something", start: 5.1, end: 5.4, confidence: 1),
            SpokenWord(text: "distinct", start: 5.45, end: 5.7, confidence: 1),
        ]
        XCTAssertEqual(SpokenWordAlignment.droppingSeamRepeat(prefixNext, after: prefixPrevious).map(\.text), ["distinct"])
    }

    // MARK: - WindowBuffer & SpokenWordStore

    func testWindowBufferCutsOverlappingWindowsWithMonotonicKeepRanges() {
        var buffer = WindowBuffer(sampleRate: 100)
        let chunk = [Float](repeating: 0.25, count: 700) // 7.0 s
        chunk.withUnsafeBufferPointer { ptr in
            buffer.append(ptr, at: 10.0, restart: false)
        }

        let first = buffer.nextWindow(length: 4.0, context: 0.75)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.start ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(first?.keeps.lowerBound ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(first?.keeps.upperBound ?? -1, 13.25, accuracy: 0.001)

        let second = buffer.nextWindow(length: 4.0, context: 0.75)
        XCTAssertNotNil(second)
        XCTAssertEqual(second?.start ?? -1, 12.5, accuracy: 0.001)
        XCTAssertEqual(second?.keeps.lowerBound ?? -1, 13.25, accuracy: 0.001)
        XCTAssertEqual(second?.keeps.upperBound ?? -1, 15.75, accuracy: 0.001)

        XCTAssertNil(buffer.nextWindow(length: 4.0, context: 0.75))

        // Discontinuity resets the buffer timeline.
        let jump = [Float](repeating: 0.5, count: 200)
        jump.withUnsafeBufferPointer { ptr in
            buffer.append(ptr, at: 50.0, restart: true)
        }
        let flushed = buffer.flush()
        XCTAssertNotNil(flushed)
        XCTAssertEqual(flushed?.start ?? -1, 50.0, accuracy: 0.001)
        XCTAssertEqual(flushed?.keeps.upperBound ?? -1, 52.0, accuracy: 0.001)
    }

    func testWindowBoundaryMidpointBelongsOnlyToFirstCut() {
        XCTAssertTrue(SpokenWordAlignment.owns(midpoint: 3.25, in: 0.0...3.25))
        XCTAssertFalse(SpokenWordAlignment.owns(midpoint: 3.25, in: 3.25...4.0))

        var store = SpokenWordStore()
        let boundaryWord = [SpokenWord(text: "boundary", start: 3.15, end: 3.35, confidence: 1)]
        store.add(boundaryWord, covering: 0.0...3.25)
        store.add([], covering: 3.25...4.0)
        XCTAssertEqual(store.words.map(\.text), ["boundary"])
    }

    func testSpokenWordStoreKeepsRapidExactRepeatButDropsOverlappingDuplicate() {
        var store = SpokenWordStore()
        store.add(
            [SpokenWord(text: "No!", start: 3.0, end: 3.25, confidence: 1)],
            covering: 0.0...3.25
        )
        store.add(
            [SpokenWord(text: "No!", start: 3.35, end: 3.60, confidence: 1)],
            covering: 3.25...4.0
        )
        XCTAssertEqual(store.words.map(\.text), ["No!", "No!"])

        store.reset()
        store.add(
            [SpokenWord(text: "No!", start: 3.0, end: 3.30, confidence: 1)],
            covering: 0.0...3.25
        )
        store.add(
            [SpokenWord(text: "No!", start: 3.10, end: 3.50, confidence: 1)],
            covering: 3.25...4.0
        )
        XCTAssertEqual(store.words.map(\.text), ["No!"])
    }

    func testSpokenWordStoreKeepsRepeatedPhraseWithoutTimelineOverlap() {
        var store = SpokenWordStore()
        store.add(words("like she would.", from: 0.0), covering: 0.0...2.5)
        store.add(words("like she would.", from: 4.0), covering: 2.5...6.0)

        XCTAssertEqual(store.words.map(\.text), ["like", "she", "would.", "like", "she", "would."])
    }

    func testBackwardReplacementDeduplicatesOnlyAfterRemovingReplacedWords() {
        var store = SpokenWordStore()
        store.add(
            [SpokenWord(text: "No!", start: 9.5, end: 9.8, confidence: 0.2)],
            covering: 9.0...10.0
        )
        store.add(
            [SpokenWord(text: "No!", start: 9.5, end: 9.8, confidence: 0.9)],
            covering: 9.5...10.5
        )

        XCTAssertEqual(store.words.count, 1)
        XCTAssertEqual(store.words.first?.confidence, 0.9)
    }

    func testSpokenWordStoreMergesHeardSpansAndReplacesOverlaps() {
        var store = SpokenWordStore()
        store.add(words("hello world", from: 1.0), covering: 0.0...3.0)
        store.add(words("there", from: 3.1), covering: 3.0...6.0)

        XCTAssertTrue(store.covers(0.5...5.5))
        XCTAssertEqual(store.heard.count, 1)
        XCTAssertEqual(store.words.map(\.text), ["hello", "world", "there"])

        // Re-transcribing 0...3 replaces the earlier words in that span.
        store.add(words("hi again", from: 1.0), covering: 0.0...3.0)
        XCTAssertEqual(store.words.map(\.text), ["hi", "again", "there"])

        store.reset()
        XCTAssertTrue(store.words.isEmpty)
        XCTAssertTrue(store.heard.isEmpty)
    }

    // MARK: - DualSubtitlePosition & Overlay State

    func testDualSubtitlePositionResolution() {
        // Anime Signs & Songs (ASS primary, no plain bottom text) -> Secondary renders at bottom.
        XCTAssertEqual(
            DualSubtitlePosition.auto.resolvedPlacement(primaryHasPlainBottomText: false, primaryIsTopAligned: false),
            .bottom
        )
        // Primary plain dialogue at bottom -> Auto moves secondary to top.
        XCTAssertEqual(
            DualSubtitlePosition.auto.resolvedPlacement(primaryHasPlainBottomText: true, primaryIsTopAligned: false),
            .top
        )
        // Above Primary stacks directly above plain bottom dialogue.
        XCTAssertEqual(
            DualSubtitlePosition.abovePrimary.resolvedPlacement(primaryHasPlainBottomText: true, primaryIsTopAligned: false),
            .stackedAbovePrimary
        )
        // Top setting avoids primary when primary itself is top-aligned.
        XCTAssertEqual(
            DualSubtitlePosition.top.resolvedPlacement(primaryHasPlainBottomText: true, primaryIsTopAligned: true),
            .bottom
        )
    }

    @MainActor
    func testAetherSubtitleOverlayStateEmitsChangesForSecondaryAndRespectsDelayFlags() {
        let state = AetherSubtitleOverlayState()
        var changeCount = 0
        let cancellable = state.objectWillChange.sink { _ in
            changeCount += 1
        }
        defer { cancellable.cancel() }

        let primaryCue = SubtitleCue(id: 1, startTime: 5.0, endTime: 7.0, body: .text("Sign"))
        let secondaryCue = SubtitleCue(id: 2, startTime: 10.0, endTime: 12.0, body: .text("Dub dialogue"))

        state.updateSubtitleDelay(2.0)
        state.updateCues([primaryCue], appliesDelay: true)
        state.updateSecondaryCues([secondaryCue], appliesDelay: false)
        changeCount = 0

        // Primary applies 2.0s delay (visible at sourceTime 7.0..9.0).
        state.updateSourceTime(5.5)
        XCTAssertEqual(changeCount, 0)
        state.updateSourceTime(7.5)
        XCTAssertEqual(changeCount, 1)

        // Secondary ignores delay (`appliesDelay: false`), so it activates at sourceTime 10.0.
        state.updateSourceTime(10.5)
        XCTAssertEqual(changeCount, 2)

        // Exiting secondary triggers another change.
        state.updateSourceTime(12.5)
        XCTAssertEqual(changeCount, 3)
    }

    // MARK: - Seek Cancellation & Pipeline Hardening

    private func tapBuffer(
        at sourceTime: Double,
        duration: Double,
        sampleRate: Double = 100,
        discontinuity: Bool = false
    ) -> AudioTapBuffer {
        let frames = AVAudioFrameCount((duration * sampleRate).rounded())
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        pcm.frameLength = frames
        return AudioTapBuffer(buffer: pcm, sourceTime: sourceTime, discontinuity: discontinuity)
    }

    private actor BlockingCutGate {
        private var waiters: [CheckedContinuation<Bool, Never>] = []

        func waitForCancel() async -> Bool {
            await withTaskCancellationHandler {
                await withCheckedContinuation { cont in
                    if Task.isCancelled {
                        cont.resume(returning: false)
                    } else {
                        waiters.append(cont)
                    }
                }
            } onCancel: {
                Task { await self.cancelAll() }
            }
        }

        private func cancelAll() {
            let current = waiters
            waiters.removeAll()
            for waiter in current {
                waiter.resume(returning: false)
            }
        }
    }

    private actor PipelineRecorder {
        var started: [ClosedRange<Double>] = []
        var cancelled: [ClosedRange<Double>] = []
        var completed: [ClosedRange<Double>] = []
        var delivered: [([SpokenWord], ClosedRange<Double>, UInt64)] = []
        private var startWaiters: [CheckedContinuation<Void, Never>] = []

        func recordStarted(_ range: ClosedRange<Double>) {
            started.append(range)
            let waiters = startWaiters
            startWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }

        func recordCancelled(_ range: ClosedRange<Double>) {
            cancelled.append(range)
        }

        func recordCompleted(_ range: ClosedRange<Double>) {
            completed.append(range)
        }

        func recordDelivered(_ words: [SpokenWord], range: ClosedRange<Double>, epoch: UInt64) {
            delivered.append((words, range, epoch))
        }

        func waitForStart(count: Int = 1) async {
            while started.count < count {
                await withCheckedContinuation { cont in
                    startWaiters.append(cont)
                }
            }
        }
    }

    func testSpeechSeekFilterDropsStaleChunksAcrossForwardBackwardAndShortSeeks() {
        let issuedAt = 1000.0

        // Large forward seek: 100 -> 300
        let forward = SpeechSeekFilter(targetSourceTime: 300, previousSourceTime: 100, issuedAt: issuedAt)
        XCTAssertFalse(forward.isBackwardSeek)
        XCTAssertFalse(forward.shouldAccept(chunkStart: 104, chunkEnd: 105, discontinuity: false, now: issuedAt + 0.05))
        XCTAssertTrue(forward.shouldAccept(chunkStart: 299, chunkEnd: 300, discontinuity: true, now: issuedAt + 0.1))
        // Long-GOP keyframe snap backward from target still passes with discontinuity.
        XCTAssertTrue(forward.shouldAccept(chunkStart: 290, chunkEnd: 291, discontinuity: true, now: issuedAt + 0.1))

        // Large backward seek: 100 -> 20
        let backward = SpeechSeekFilter(targetSourceTime: 20, previousSourceTime: 100, issuedAt: issuedAt)
        XCTAssertTrue(backward.isBackwardSeek)
        XCTAssertFalse(backward.shouldAccept(chunkStart: 104, chunkEnd: 105, discontinuity: false, now: issuedAt + 0.05))
        XCTAssertTrue(backward.shouldAccept(chunkStart: 19.5, chunkEnd: 20.5, discontinuity: true, now: issuedAt + 0.1))

        // Short backward seek: 100 -> 90
        let shortBackward = SpeechSeekFilter(targetSourceTime: 90, previousSourceTime: 100, issuedAt: issuedAt)
        XCTAssertTrue(shortBackward.isBackwardSeek)
        XCTAssertFalse(shortBackward.shouldAccept(chunkStart: 101, chunkEnd: 102, discontinuity: false, now: issuedAt + 0.05))
        XCTAssertFalse(shortBackward.shouldAccept(chunkStart: 98.5, chunkEnd: 99.5, discontinuity: false, now: issuedAt + 0.05))
        XCTAssertTrue(shortBackward.shouldAccept(chunkStart: 89.5, chunkEnd: 90.5, discontinuity: true, now: issuedAt + 0.1))

        // Short forward seek inside lookahead: 100 -> 105 (no discontinuity required)
        let shortForward = SpeechSeekFilter(targetSourceTime: 105, previousSourceTime: 100, issuedAt: issuedAt)
        XCTAssertFalse(shortForward.isBackwardSeek)
        XCTAssertFalse(shortForward.shouldAccept(chunkStart: 100, chunkEnd: 101, discontinuity: false, now: issuedAt + 0.05))
        XCTAssertTrue(shortForward.shouldAccept(chunkStart: 103.5, chunkEnd: 104.5, discontinuity: false, now: issuedAt + 0.05))

        // Expiry fallback prevents wedging on unusual PTS streams.
        XCTAssertTrue(forward.shouldAccept(chunkStart: 104, chunkEnd: 105, discontinuity: false, now: issuedAt + SpeechSeekFilter.expiryAge))
    }

    func testSpeechWordRecognizerCancelsInFlightCutAndDiscardsPreSeekAudioOnSeek() async {
        let control = SpeechRecognitionControl()
        let recorder = PipelineRecorder()
        let gate = BlockingCutGate()
        let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)

        let pipelineTask = Task {
            await SpeechWordRecognizer.runPipeline(
                audio: stream,
                control: control,
                now: { 1000.0 },
                transcribeCut: { cut, _ in
                    await recorder.recordStarted(cut.keeps)
                    if cut.start < 150 {
                        _ = await gate.waitForCancel()
                        if Task.isCancelled {
                            await recorder.recordCancelled(cut.keeps)
                            return nil
                        }
                    }
                    await recorder.recordCompleted(cut.keeps)
                    return RecognizedSpeechWindow(
                        words: [SpokenWord(text: "post", start: cut.start, end: cut.start + 0.3, confidence: 1)],
                        leftContext: nil
                    )
                },
                onWords: { words, range, _, epoch in
                    await recorder.recordDelivered(words, range: range, epoch: epoch)
                }
            )
        }

        // Feed 100...108s (yields cut 1: 100...103.25 and cut 2: 102.5...105.75).
        continuation.yield(tapBuffer(at: 100, duration: 8.0, discontinuity: true))
        await recorder.waitForStart(count: 1)

        // Seek forward to 300s while cut 1 is active and cut 2 is queued.
        control.notifySeek(targetSourceTime: 300, previousSourceTime: 100, now: 1000.0)
        // Stale pre-seek chunk arrives after seek notification and must be dropped.
        continuation.yield(tapBuffer(at: 108, duration: 2.0, discontinuity: false))
        // Post-seek audio arrives.
        continuation.yield(tapBuffer(at: 300, duration: 4.5, discontinuity: true))
        continuation.finish()

        await pipelineTask.value

        let started = await recorder.started
        let cancelled = await recorder.cancelled
        let completed = await recorder.completed
        let delivered = await recorder.delivered

        XCTAssertEqual(started.count, 3) // cut 1 (cancelled), post-seek window, post-seek tail flush
        XCTAssertEqual(cancelled, [100.0...103.25])
        XCTAssertFalse(started.contains(where: { $0.lowerBound >= 102 && $0.lowerBound < 200 }))
        XCTAssertTrue(completed.allSatisfy { $0.lowerBound >= 300 })
        XCTAssertFalse(delivered.isEmpty)
        XCTAssertTrue(delivered.allSatisfy { $0.1.lowerBound >= 300 && $0.2 == control.invalidationEpoch })
    }

    func testSpeechWordRecognizerHandlesBackwardSeekAndShortForwardSeek() async {
        // 1. Backward seek: 100 -> 20
        do {
            let control = SpeechRecognitionControl()
            let recorder = PipelineRecorder()
            let gate = BlockingCutGate()
            let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)

            let task = Task {
                await SpeechWordRecognizer.runPipeline(
                    audio: stream,
                    control: control,
                    now: { 2000.0 },
                    transcribeCut: { cut, _ in
                        await recorder.recordStarted(cut.keeps)
                        if cut.start >= 90 {
                            _ = await gate.waitForCancel()
                            if Task.isCancelled {
                                await recorder.recordCancelled(cut.keeps)
                                return nil
                            }
                        }
                        await recorder.recordCompleted(cut.keeps)
                        return RecognizedSpeechWindow(
                            words: [SpokenWord(text: "back", start: cut.start, end: cut.start + 0.25, confidence: 1)],
                            leftContext: nil
                        )
                    },
                    onWords: { words, range, _, epoch in
                        await recorder.recordDelivered(words, range: range, epoch: epoch)
                    }
                )
            }

            continuation.yield(tapBuffer(at: 100, duration: 8.0, discontinuity: true))
            await recorder.waitForStart(count: 1)

            control.notifySeek(targetSourceTime: 20, previousSourceTime: 100, now: 2000.0)
            continuation.yield(tapBuffer(at: 108, duration: 2.0, discontinuity: false))
            continuation.yield(tapBuffer(at: 20, duration: 4.5, discontinuity: true))
            continuation.finish()
            await task.value

            let cancelled = await recorder.cancelled
            let delivered = await recorder.delivered
            XCTAssertEqual(cancelled, [100.0...103.25])
            XCTAssertFalse(delivered.isEmpty)
            XCTAssertTrue(delivered.allSatisfy { $0.1.lowerBound >= 20 && $0.1.upperBound <= 24.5 })
        }

        // 2. Short forward seek inside lookahead without discontinuity: 100 -> 105
        do {
            let control = SpeechRecognitionControl()
            let recorder = PipelineRecorder()
            let gate = BlockingCutGate()
            let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)

            let task = Task {
                await SpeechWordRecognizer.runPipeline(
                    audio: stream,
                    control: control,
                    now: { 3000.0 },
                    transcribeCut: { cut, _ in
                        await recorder.recordStarted(cut.keeps)
                        if cut.start < 103 {
                            _ = await gate.waitForCancel()
                            if Task.isCancelled {
                                await recorder.recordCancelled(cut.keeps)
                                return nil
                            }
                        }
                        await recorder.recordCompleted(cut.keeps)
                        return RecognizedSpeechWindow(
                            words: [SpokenWord(text: "short", start: cut.start, end: cut.start + 0.25, confidence: 1)],
                            leftContext: nil
                        )
                    },
                    onWords: { words, range, _, epoch in
                        await recorder.recordDelivered(words, range: range, epoch: epoch)
                    }
                )
            }

            continuation.yield(tapBuffer(at: 100, duration: 4.5, discontinuity: true))
            await recorder.waitForStart(count: 1)

            control.notifySeek(targetSourceTime: 105, previousSourceTime: 100, now: 3000.0)
            continuation.yield(tapBuffer(at: 101, duration: 1.0, discontinuity: false))
            continuation.yield(tapBuffer(at: 103.5, duration: 4.0, discontinuity: false))
            continuation.finish()
            await task.value

            let cancelled = await recorder.cancelled
            let delivered = await recorder.delivered
            XCTAssertEqual(cancelled, [100.0...103.25])
            XCTAssertFalse(delivered.isEmpty)
            XCTAssertTrue(delivered.allSatisfy { $0.1.lowerBound >= 103.5 })
        }
    }

    func testSpeechWordRecognizerUnnotifiedDiscontinuityCancelsInFlightAndSkipsStaleFlush() async {
        let recorder = PipelineRecorder()
        let gate = BlockingCutGate()
        let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)

        let task = Task {
            await SpeechWordRecognizer.runPipeline(
                audio: stream,
                transcribeCut: { cut, _ in
                    await recorder.recordStarted(cut.keeps)
                    if cut.start < 100 {
                        _ = await gate.waitForCancel()
                        if Task.isCancelled {
                            await recorder.recordCancelled(cut.keeps)
                            return nil
                        }
                    }
                    await recorder.recordCompleted(cut.keeps)
                    return RecognizedSpeechWindow(
                        words: [SpokenWord(text: "jump", start: cut.start, end: cut.start + 0.25, confidence: 1)],
                        leftContext: nil
                    )
                },
                onWords: { words, range, _, epoch in
                    await recorder.recordDelivered(words, range: range, epoch: epoch)
                }
            )
        }

        // 10...16s emits cut 10...13.25 and leaves a 2.75s pre-jump tail in WindowBuffer.
        continuation.yield(tapBuffer(at: 10, duration: 6.0, discontinuity: true))
        await recorder.waitForStart(count: 1)

        // Unnotified discontinuity jump to 200s must cancel cut 1 and drop the 12.5...16s tail.
        continuation.yield(tapBuffer(at: 200, duration: 4.5, discontinuity: true))
        continuation.finish()
        await task.value

        let started = await recorder.started
        let cancelled = await recorder.cancelled
        let delivered = await recorder.delivered

        XCTAssertEqual(cancelled, [10.0...13.25])
        XCTAssertFalse(started.contains(where: { $0.lowerBound > 10 && $0.lowerBound < 200 }))
        XCTAssertFalse(delivered.isEmpty)
        XCTAssertTrue(delivered.allSatisfy { $0.1.lowerBound >= 200 })
    }

    /// Parakeet hears English only: "English (Generated)" isn't offered on audio labelled otherwise.
    func testGeneratedEnglishNeedsAudioThatCanBeEnglish() {
        func track(_ language: String, _ name: String = "") -> AudioTrack {
            AudioTrack(id: "1", name: "Audio", language: language, isSelected: true, languageName: name)
        }
        XCTAssertTrue(PlayerViewModel.canBeEnglish(track("eng")))
        XCTAssertTrue(PlayerViewModel.canBeEnglish(track("en-US")))
        XCTAssertTrue(PlayerViewModel.canBeEnglish(track("", "English")))
        XCTAssertTrue(PlayerViewModel.canBeEnglish(track("")), "no label: it may be English")
        XCTAssertTrue(PlayerViewModel.canBeEnglish(track("und")))
        XCTAssertTrue(PlayerViewModel.canBeEnglish(nil))
        XCTAssertFalse(PlayerViewModel.canBeEnglish(track("ger")))
        XCTAssertFalse(PlayerViewModel.canBeEnglish(track("jpn", "Japanese")))
        XCTAssertFalse(PlayerViewModel.canBeEnglish(track("und", "German")))
    }

    /// A FLAC track through the software decoder skips 0.256 s every 20.7 s. That gap is filled
    /// with silence, so a 30 s window still fills and its words keep their place.
    func testSpeechWordRecognizerBridgesAShortTimelineSkip() async {
        let recorder = PipelineRecorder()
        let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)

        let task = Task {
            await SpeechWordRecognizer.runPipeline(
                audio: stream,
                windowConfig: SpeechWordRecognizer.cohereWindow,
                transcribeCut: { cut, sampleRate in
                    await recorder.recordCompleted(cut.keeps)
                    // The 30 s window holds the skipped 0.256 s as silence.
                    let gapStart = Int((20.0 * sampleRate).rounded())
                    let gapEnd = Int((20.256 * sampleRate).rounded())
                    let silent = cut.start == 0
                        && cut.samples[gapStart..<gapEnd].allSatisfy { $0 == 0 }
                        && cut.samples[gapEnd] == 0.5 && cut.samples[gapStart - 1] == 0.5
                    return RecognizedSpeechWindow(
                        words: [SpokenWord(text: silent ? "bridged" : "shifted", start: cut.start + 25, end: cut.start + 25.5, confidence: 1)],
                        leftContext: nil
                    )
                },
                onWords: { words, range, _, epoch in
                    await recorder.recordDelivered(words, range: range, epoch: epoch)
                }
            )
        }

        func audible(_ buffer: AudioTapBuffer) -> AudioTapBuffer {
            let channel = buffer.buffer.floatChannelData![0]
            for i in 0..<Int(buffer.buffer.frameLength) { channel[i] = 0.5 }
            return buffer
        }
        continuation.yield(audible(tapBuffer(at: 0, duration: 20, discontinuity: true)))
        continuation.yield(audible(tapBuffer(at: 20.256, duration: 15, discontinuity: false)))
        continuation.finish()
        await task.value

        let completed = await recorder.completed
        let delivered = await recorder.delivered
        XCTAssertEqual(completed.first?.lowerBound, 0, "the skip didn't start the window over")
        XCTAssertEqual(delivered.first?.0.first?.text, "bridged")
        XCTAssertEqual(delivered.first?.0.first?.start ?? 0, 25, accuracy: 0.001)
    }

    func testSpeechWordRecognizerFlushesFinalPartialWindowOnNormalEndOfStream() async {
        let recorder = PipelineRecorder()
        let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)

        let task = Task {
            await SpeechWordRecognizer.runPipeline(
                audio: stream,
                transcribeCut: { cut, _ in
                    await recorder.recordCompleted(cut.keeps)
                    return RecognizedSpeechWindow(
                        words: [SpokenWord(text: "tail", start: cut.start, end: cut.start + 0.3, confidence: 1)],
                        leftContext: nil
                    )
                },
                onWords: { words, range, _, epoch in
                    await recorder.recordDelivered(words, range: range, epoch: epoch)
                }
            )
        }

        continuation.yield(tapBuffer(at: 0, duration: 2.5, discontinuity: true))
        continuation.finish()
        await task.value

        let completed = await recorder.completed
        let delivered = await recorder.delivered
        XCTAssertEqual(completed, [0.0...2.5])
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.0.map(\.text), ["tail"])
    }

    func testSpeechWordRecognizerInvalidateForAudioTrackChangeCancelsAndBumpsEpoch() async {
        let control = SpeechRecognitionControl()
        let recorder = PipelineRecorder()
        let gate = BlockingCutGate()
        let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)

        let task = Task {
            await SpeechWordRecognizer.runPipeline(
                audio: stream,
                control: control,
                transcribeCut: { cut, _ in
                    await recorder.recordStarted(cut.keeps)
                    if cut.start < 5 {
                        _ = await gate.waitForCancel()
                        if Task.isCancelled {
                            await recorder.recordCancelled(cut.keeps)
                            return nil
                        }
                    }
                    await recorder.recordCompleted(cut.keeps)
                    return RecognizedSpeechWindow(
                        words: [SpokenWord(text: "track2", start: cut.start, end: cut.start + 0.3, confidence: 1)],
                        leftContext: nil
                    )
                },
                onWords: { words, range, _, epoch in
                    await recorder.recordDelivered(words, range: range, epoch: epoch)
                }
            )
        }

        continuation.yield(tapBuffer(at: 0, duration: 4.5, discontinuity: true))
        await recorder.waitForStart(count: 1)

        control.invalidate()
        XCTAssertEqual(control.invalidationEpoch, 1)

        continuation.yield(tapBuffer(at: 5, duration: 4.5, discontinuity: true))
        continuation.finish()
        await task.value

        let cancelled = await recorder.cancelled
        let delivered = await recorder.delivered
        XCTAssertEqual(cancelled, [0.0...3.25])
        XCTAssertFalse(delivered.isEmpty)
        XCTAssertTrue(delivered.allSatisfy { $0.2 == 1 && $0.1.lowerBound >= 5 })
    }

    func testSeamRepeatDropsTDTFrameQuantizedSingleWordJitter() {
        // 1. Small positive gap (0.02s) across seam 3.25 from 80ms frame quantization.
        let prev1 = [SpokenWord(text: "you", start: 3.20, end: 3.28, confidence: 1)]
        let next1 = [
            SpokenWord(text: "you", start: 3.30, end: 3.38, confidence: 1),
            SpokenWord(text: "are", start: 3.42, end: 3.58, confidence: 1),
            SpokenWord(text: "great", start: 3.62, end: 3.90, confidence: 1),
        ]
        XCTAssertEqual(
            SpokenWordAlignment.droppingSeamRepeat(next1, after: prev1).map(\.text),
            ["are", "great"]
        )

        // 2. Zero-gap abutment (160ms word shifted by one 160ms span).
        let prev2 = [SpokenWord(text: "you", start: 3.04, end: 3.20, confidence: 1)]
        let next2 = [
            SpokenWord(text: "you", start: 3.20, end: 3.36, confidence: 1),
            SpokenWord(text: "are", start: 3.40, end: 3.56, confidence: 1),
            SpokenWord(text: "great", start: 3.60, end: 3.88, confidence: 1),
        ]
        XCTAssertEqual(
            SpokenWordAlignment.droppingSeamRepeat(next2, after: prev2).map(\.text),
            ["are", "great"]
        )

        // 3. Slight overlap (< half of shorterDuration) on a longer exact word.
        let prev3 = [SpokenWord(text: "great", start: 2.96, end: 3.20, confidence: 1)]
        let next3 = [SpokenWord(text: "great", start: 3.12, end: 3.36, confidence: 1)]
        XCTAssertEqual(
            SpokenWordAlignment.droppingSeamRepeat(next3, after: prev3).map(\.text),
            []
        )
    }

    func testSeamRepeatUsesLeftContextToDropLargerDriftWhileKeepingGenuineRepeat() {
        // 1. Left context empty -> Window 2 did NOT hear a second "you" before the seam: drop drifted duplicate.
        let prev = [SpokenWord(text: "You", start: 3.12, end: 3.24, confidence: 1)]
        let next = [
            SpokenWord(text: "you", start: 3.40, end: 3.52, confidence: 1),
            SpokenWord(text: "are", start: 3.56, end: 3.72, confidence: 1),
            SpokenWord(text: "great", start: 3.76, end: 4.02, confidence: 1),
        ]
        XCTAssertEqual(
            SpokenWordAlignment.droppingSeamRepeat(next, after: prev, leftContext: []).map(\.text),
            ["are", "great"]
        )

        // 2. Left context's trailing word matches the seam word -> genuine second occurrence stays.
        let no1 = [SpokenWord(text: "No!", start: 3.0, end: 3.25, confidence: 1)]
        let no2 = [SpokenWord(text: "No!", start: 3.35, end: 3.60, confidence: 1)]
        XCTAssertEqual(
            SpokenWordAlignment.droppingSeamRepeat(no2, after: no1, leftContext: no1).map(\.text),
            ["No!"]
        )

        // 3. Earlier identical word separated by another word in leftContext does NOT block dropping drifted seam duplicate.
        let earlierContext = [
            SpokenWord(text: "you", start: 2.60, end: 2.75, confidence: 1),
            SpokenWord(text: "know", start: 2.78, end: 2.98, confidence: 1),
        ]
        let seamWord = [SpokenWord(text: "you", start: 3.12, end: 3.24, confidence: 1)]
        let drifted = [
            SpokenWord(text: "you", start: 3.36, end: 3.48, confidence: 1),
            SpokenWord(text: "are", start: 3.52, end: 3.68, confidence: 1),
            SpokenWord(text: "great", start: 3.72, end: 3.98, confidence: 1),
        ]
        XCTAssertEqual(
            SpokenWordAlignment.droppingSeamRepeat(drifted, after: seamWord, leftContext: earlierContext).map(\.text),
            ["are", "great"]
        )
    }

    func testSeamRepeatDropsTwoWordFrameShiftedPhrase() {
        let prev = [
            SpokenWord(text: "you", start: 3.00, end: 3.08, confidence: 1),
            SpokenWord(text: "are", start: 3.08, end: 3.16, confidence: 1),
        ]
        let next = [
            SpokenWord(text: "you", start: 3.18, end: 3.26, confidence: 1),
            SpokenWord(text: "are", start: 3.26, end: 3.34, confidence: 1),
            SpokenWord(text: "great", start: 3.38, end: 3.65, confidence: 1),
        ]
        XCTAssertEqual(
            SpokenWordAlignment.droppingSeamRepeat(next, after: prev, leftContext: []).map(\.text),
            ["great"]
        )
    }

    func testSpokenWordStoreDeduplicatesRightEdgeSeamWhenInsertingEarlierWindow() {
        var store = SpokenWordStore()
        store.add(
            [
                SpokenWord(text: "you", start: 53.28, end: 53.36, confidence: 1),
                SpokenWord(text: "are", start: 53.40, end: 53.52, confidence: 1),
                SpokenWord(text: "great", start: 53.56, end: 53.80, confidence: 1),
            ],
            covering: 53.25...56.0
        )
        store.add(
            [
                SpokenWord(text: "you", start: 53.16, end: 53.24, confidence: 1),
            ],
            covering: 50.0...53.25
        )

        XCTAssertEqual(store.words.map(\.text), ["you", "are", "great"])
    }

    func testSpeechWindowConfigSelectsLookaheadForNativeVODAndRealtimeOtherwise() {
        XCTAssertEqual(
            SpeechWindowConfig.preferred(isNativeBackend: true, isLiveStream: false),
            .lookahead
        )
        XCTAssertEqual(SpeechWindowConfig.lookahead.window, 6.0)
        XCTAssertEqual(SpeechWindowConfig.lookahead.context, 1.0)
        XCTAssertEqual(SpeechWindowConfig.lookahead.step, 4.0)

        XCTAssertEqual(
            SpeechWindowConfig.preferred(isNativeBackend: true, isLiveStream: true),
            .realtime
        )
        XCTAssertEqual(
            SpeechWindowConfig.preferred(isNativeBackend: false, isLiveStream: false),
            .realtime
        )
        XCTAssertEqual(SpeechWindowConfig.realtime.window, 4.0)
        XCTAssertEqual(SpeechWindowConfig.realtime.context, 0.75)
        XCTAssertEqual(SpeechWindowConfig.realtime.step, 1.5)
    }

    func testWindowBufferSupportsShorterRealtimeStepForEarlierSeamCommits() {
        var buffer = WindowBuffer(sampleRate: 100)
        let initial = [Float](repeating: 0.25, count: 550) // 5.5 s
        initial.withUnsafeBufferPointer { ptr in
            buffer.append(ptr, at: 10.0, restart: false)
        }

        let first = buffer.nextWindow(length: 4.0, context: 0.75, step: 1.5)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.start ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(first?.keeps.lowerBound ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(first?.keeps.upperBound ?? -1, 13.25, accuracy: 0.001)

        // With 1.5 s step, Cut 2 (11.5...15.5) commits 13.25...14.75 once 5.5 s is buffered.
        let second = buffer.nextWindow(length: 4.0, context: 0.75, step: 1.5)
        XCTAssertNotNil(second)
        XCTAssertEqual(second?.start ?? -1, 11.5, accuracy: 0.001)
        XCTAssertEqual(second?.keeps.lowerBound ?? -1, 13.25, accuracy: 0.001)
        XCTAssertEqual(second?.keeps.upperBound ?? -1, 14.75, accuracy: 0.001)

        XCTAssertNil(buffer.nextWindow(length: 4.0, context: 0.75, step: 1.5))

        let more = [Float](repeating: 0.25, count: 150) // reaches 17.0
        more.withUnsafeBufferPointer { ptr in
            buffer.append(ptr, at: 15.5, restart: false)
        }
        let third = buffer.nextWindow(length: 4.0, context: 0.75, step: 1.5)
        XCTAssertNotNil(third)
        XCTAssertEqual(third?.start ?? -1, 13.0, accuracy: 0.001)
        XCTAssertEqual(third?.keeps.lowerBound ?? -1, 14.75, accuracy: 0.001)
        XCTAssertEqual(third?.keeps.upperBound ?? -1, 16.25, accuracy: 0.001)
    }

    func testSpeechWordRecognizerUsesRealtimeShortStepCuts() async {
        let recorder = PipelineRecorder()
        let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)

        let task = Task {
            await SpeechWordRecognizer.runPipeline(
                audio: stream,
                windowConfig: .realtime,
                transcribeCut: { cut, _ in
                    await recorder.recordCompleted(cut.keeps)
                    return RecognizedSpeechWindow(
                        words: [SpokenWord(text: "word", start: cut.keeps.lowerBound + 0.1, end: cut.keeps.lowerBound + 0.3, confidence: 1)],
                        leftContext: nil
                    )
                },
                onWords: { words, range, _, epoch in
                    await recorder.recordDelivered(words, range: range, epoch: epoch)
                }
            )
        }

        continuation.yield(tapBuffer(at: 0, duration: 7.0, discontinuity: true))
        continuation.finish()
        await task.value

        let completed = await recorder.completed
        XCTAssertEqual(completed, [0.0...3.25, 3.25...4.75, 4.75...6.25, 6.25...7.0])
    }

    func testSpeechWordRecognizerUsesLookaheadWindowConfigCuts() async {
        let recorder = PipelineRecorder()
        let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)

        let task = Task {
            await SpeechWordRecognizer.runPipeline(
                audio: stream,
                windowConfig: .lookahead,
                transcribeCut: { cut, _ in
                    await recorder.recordCompleted(cut.keeps)
                    return RecognizedSpeechWindow(
                        words: [SpokenWord(text: "word", start: cut.keeps.lowerBound + 0.1, end: cut.keeps.lowerBound + 0.3, confidence: 1)],
                        leftContext: nil
                    )
                },
                onWords: { words, range, _, epoch in
                    await recorder.recordDelivered(words, range: range, epoch: epoch)
                }
            )
        }

        continuation.yield(tapBuffer(at: 0, duration: 10.5, discontinuity: true))
        continuation.finish()
        await task.value

        let completed = await recorder.completed
        XCTAssertEqual(completed, [0.0...5.0, 5.0...9.0, 9.0...10.5])
    }

    func testSpeechModelQualityMapsVersionsDecoderLayersAndSeparateCacheDirectories() {
        XCTAssertEqual(SpeechModelQuality.standard.asrVersion, .tdtCtc110m)
        XCTAssertEqual(SpeechModelQuality.standard.asrVersion.decoderLayers, 1)
        XCTAssertEqual(SpeechModelQuality.standard.approxDownloadSizeLabel, "~230 MB")

        XCTAssertEqual(SpeechModelQuality.highAccuracy.asrVersion, .ultra)
        XCTAssertEqual(SpeechModelQuality.highAccuracy.asrVersion.decoderLayers, 2)
        XCTAssertEqual(SpeechModelQuality.highAccuracy.approxDownloadSizeLabel, "~630 MB")

        XCTAssertNotEqual(
            SpeechModelStore.cacheDirectory(for: .standard),
            SpeechModelStore.cacheDirectory(for: .highAccuracy)
        )
        XCTAssertTrue(SettingsKey.deviceLocal.contains(SettingsKey.generatedSubtitlesModelQuality))
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.generatedSubtitlesModelQuality))
    }

    @MainActor
    func testSpeechModelStoreRetriesAFailedDownloadAtOnceAndKeepsOneInProgress() async throws {
        // prepare() looks in the real Caches folder first: with the model there, nothing is fetched.
        try XCTSkipIf(SpeechModelStore.isDownloaded(quality: SpeechModelQuality.current))
        var attempts = 0
        var finishRetry: CheckedContinuation<Void, Never>?
        let store = SpeechModelStore { _, _, _ in
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
            await withCheckedContinuation { finishRetry = $0 }
        }

        store.prepare()
        await waitUntil { store.state == .failed }
        XCTAssertEqual(store.state, .failed)

        // What selecting "Download failed — select to retry" does.
        store.prepare()
        XCTAssertEqual(store.state, .downloading(0))
        await waitUntil { finishRetry != nil }
        XCTAssertEqual(attempts, 2)

        // A download in progress is left alone.
        store.prepare()
        finishRetry?.resume()
        await waitUntil { store.state == .ready }
        XCTAssertEqual(store.state, .ready)
        XCTAssertEqual(attempts, 2)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - InSight Cast Name Correction

    @MainActor
    private final class MockEnglishWordChecker: SpeechEnglishWordChecking {
        let known: Set<String>
        init(_ known: Set<String> = []) {
            self.known = known
        }
        func isKnownEnglishWord(_ lowercasedWord: String) -> Bool {
            SystemEnglishWordChecker.protectedCommonWords.contains(lowercasedWord)
                || known.contains(lowercasedWord)
        }
    }

    private func castCandidate(_ id: String, character: String, order: Int) -> SceneCastCandidate {
        SceneCastCandidate(id: id, name: "Actor \(id)", character: character, order: order)
    }

    @MainActor
    func testCastNameCorrectorFixesAnimeNameMisrecognitionsAndPreservesPunctuation() {
        let checker = MockEnglishWordChecker(["light", "white", "walter", "guard", "narrator", "noel"])
        let candidates = [
            castCandidate("1", character: "Asta (voice)", order: 0),
            castCandidate("2", character: "Yuno Grinberryall (voice)", order: 1),
            castCandidate("3", character: "Noelle Silva (voice)", order: 2),
            castCandidate("4", character: "Yami Sukehiro (voice)", order: 3),
            castCandidate("5", character: "Narrator (voice)", order: 4),
            castCandidate("6", character: "Guard #1", order: 5),
        ]

        let vocab = SpeechCastVocabulary.extract(from: candidates, checker: checker)
        let singleKeys = Set(vocab.singleWords.map(\.key))
        XCTAssertTrue(singleKeys.contains("asta"))
        XCTAssertTrue(singleKeys.contains("yuno"))
        XCTAssertTrue(singleKeys.contains("noelle"))
        XCTAssertTrue(singleKeys.contains("yami"))
        XCTAssertTrue(singleKeys.contains("sukehiro"))
        XCTAssertFalse(singleKeys.contains("narrator"))
        XCTAssertFalse(singleKeys.contains("guard"))

        let corrector = SpeechCastNameCorrector(vocabulary: vocab, checker: checker)
        XCTAssertEqual(corrector.correct(words("yast", from: 0)).map(\.text), ["Asta"])
        XCTAssertEqual(corrector.correct(words("austa", from: 0)).map(\.text), ["Asta"])
        XCTAssertEqual(corrector.correct(words("Yasta!", from: 0)).map(\.text), ["Asta!"])
        XCTAssertEqual(corrector.correct(words("Austa's", from: 0)).map(\.text), ["Asta's"])
        XCTAssertEqual(corrector.correct(words("Hey, Astor!", from: 0)).map(\.text), ["Hey,", "Asta!"])
        XCTAssertEqual(corrector.correct(words("Come on, Noel!", from: 0)).map(\.text), ["Come", "on,", "Noelle!"])
        XCTAssertEqual(corrector.correct(words("Watch out, Juno!", from: 0)).map(\.text), ["Watch", "out,", "Yuno!"])
    }

    @MainActor
    func testCastNameCorrectorNeverCorruptsCommonEnglishWords() {
        let checker = MockEnglishWordChecker(["pasta", "master", "astor"])
        let candidates = [
            castCandidate("1", character: "Asta (voice)", order: 0),
            castCandidate("2", character: "Light Yagami (voice)", order: 1),
            castCandidate("3", character: "Walter White", order: 2),
            castCandidate("4", character: "Yami Sukehiro (voice)", order: 3),
        ]
        let corrector = SpeechCastNameCorrector(candidates: candidates, checker: checker)

        let sentences = [
            "In the past I was last and fast",
            "Ask after the cast went east",
            "That pasta master is the best",
            "Turn off the light in black and white",
            "That was yummy"
        ]
        for sentence in sentences {
            let input = words(sentence, from: 0)
            XCTAssertEqual(corrector.correct(input).map(\.text), input.map(\.text), sentence)
        }
    }

    @MainActor
    func testCastNameCorrectorFixesMultiWordCharacterNamesAndOtherAnimeNames() {
        let checker = MockEnglishWordChecker(["light"])
        let candidates = [
            castCandidate("1", character: "Yami Sukehiro (voice)", order: 0),
            castCandidate("2", character: "Sasuke Uchiha (voice)", order: 1),
            castCandidate("3", character: "Naruto Uzumaki (voice)", order: 2),
            castCandidate("4", character: "Monkey D. Luffy (voice)", order: 3),
            castCandidate("5", character: "Izuku Midoriya (voice)", order: 4),
        ]
        let corrector = SpeechCastNameCorrector(candidates: candidates, checker: checker)

        XCTAssertEqual(corrector.correct(words("Yami Sukihero", from: 0)).map(\.text), ["Yami", "Sukehiro"])
        XCTAssertEqual(corrector.correct(words("saske", from: 0)).map(\.text), ["Sasuke"])
        XCTAssertEqual(corrector.correct(words("saskay", from: 0)).map(\.text), ["Sasuke"])
        XCTAssertEqual(corrector.correct(words("sasuki", from: 0)).map(\.text), ["Sasuke"])
        XCTAssertEqual(corrector.correct(words("narudo", from: 0)).map(\.text), ["Naruto"])
        XCTAssertEqual(corrector.correct(words("loofy", from: 0)).map(\.text), ["Luffy"])
        XCTAssertEqual(corrector.correct(words("midoriyah", from: 0)).map(\.text), ["Midoriya"])
    }

    @MainActor
    func testSpokenWordStoreAppliesRetroactiveCastNameCorrectionAndDeduplicatesCorrectedSeams() {
        let checker = MockEnglishWordChecker()
        let candidates = [castCandidate("1", character: "Asta (voice)", order: 0)]
        let corrector = SpeechCastNameCorrector(candidates: candidates, checker: checker)

        // Two seam words misheard differently ("yast" and "austa") unify to "Asta" and deduplicate.
        var store = SpokenWordStore()
        let cut1 = corrector.correct([SpokenWord(text: "yast", start: 3.16, end: 3.24, confidence: 1)])
        let cut2 = corrector.correct([
            SpokenWord(text: "austa", start: 3.26, end: 3.34, confidence: 1),
            SpokenWord(text: "is", start: 3.40, end: 3.55, confidence: 1),
            SpokenWord(text: "here", start: 3.60, end: 3.85, confidence: 1),
        ])
        store.add(cut1, covering: 0.0...3.25)
        store.add(cut2, covering: 3.25...6.0)
        XCTAssertEqual(store.words.map(\.text), ["Asta", "is", "here"])

        // Raw words added before cast loaded are retroactively corrected once cast arrives.
        var retroactiveStore = SpokenWordStore()
        retroactiveStore.add([SpokenWord(text: "yast", start: 1.0, end: 1.25, confidence: 1)], covering: 0.0...3.0)
        XCTAssertTrue(retroactiveStore.applyNameCorrection(using: corrector))
        XCTAssertEqual(retroactiveStore.words.map(\.text), ["Asta"])
        XCTAssertFalse(retroactiveStore.applyNameCorrection(using: corrector))
    }
}
