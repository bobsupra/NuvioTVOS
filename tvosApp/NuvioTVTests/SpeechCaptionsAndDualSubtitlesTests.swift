import AetherEngine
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

    func testLongLinesWrapInTheMiddle() {
        let text = SpeechCaptions.wrapped("I guarantee you one day they're going to figure out cigarettes")
        XCTAssertEqual(text, "I guarantee you one day they're\ngoing to figure out cigarettes")
        XCTAssertEqual(SpeechCaptions.wrapped("Shut the door."), "Shut the door.")
    }

    func testASeamRepeatIsDropped() {
        let previous = words("answer them just like she would.", from: 0)
        let next = words("like she would. Nobody", from: 1.6)
        XCTAssertEqual(SpokenWordAlignment.droppingSeamRepeat(next, after: previous).map(\.text), ["Nobody"])
        // The same words said again later are speech, not a seam.
        let later = words("like she would.", from: 4)
        XCTAssertEqual(SpokenWordAlignment.droppingSeamRepeat(later, after: previous).count, 3)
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
}
