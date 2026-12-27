import AVFAudio
import AetherEngine
import XCTest
@testable import NuvioTV

final class MPVSoundTests: XCTestCase {
    /// `loadedAt` tells how far mpv has loaded after so many checks; the recording goes as far, `late` seconds behind.
    private func start(of clock: inout MPVSoundClock, from begin: Double, checks: Range<Int>, late: Double = 0.2, loadedAt: (Double) -> Double) -> Bool {
        checks.allSatisfy {
            let now = Double($0) / 4, loaded = loadedAt(now)
            return clock.check(heard: loaded - begin - late, loaded: loaded, at: now)
        }
    }

    func testTheStartIsKnownOnceMPVLoadsAsFastAsItPlays() throws {
        var clock = MPVSoundClock(start: nil)
        XCTAssertTrue(start(of: &clock, from: 600, checks: 0..<12) { 601 + $0 * 40 })
        XCTAssertNil(clock.start)
        XCTAssertTrue(start(of: &clock, from: 600, checks: 12..<24) { 721 + ($0 - 3) })
        XCTAssertEqual(try XCTUnwrap(clock.start), 600.2, accuracy: 0.01)
    }

    func testARecordingThatGoesOnElsewhereIsNoticed() {
        var clock = MPVSoundClock(start: 0)
        XCTAssertTrue(start(of: &clock, from: 0, checks: 0..<20) { 5 + $0 })
        // mpv has jumped to 900 s and the recording went on without a gap.
        XCTAssertFalse(start(of: &clock, from: 890, checks: 20..<30) { 900 + $0 })
    }

    func testAMomentBehindIsNoJump() {
        var clock = MPVSoundClock(start: 0)
        XCTAssertTrue(start(of: &clock, from: 0, checks: 0..<20, late: 4) { 5 + $0 })
        XCTAssertTrue(clock.check(heard: 1, loaded: 20, at: 6))
        XCTAssertTrue(clock.check(heard: 19, loaded: 20, at: 6.25))
        XCTAssertTrue(clock.check(heard: 1, loaded: 20, at: 6.5))
    }

    private func sound(at time: Double, seconds: Double = 1) throws -> AudioTapBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 48_000)))
        buffer.frameLength = buffer.frameCapacity
        return AudioTapBuffer(buffer: buffer, sourceTime: time, discontinuity: false, channels: .downmix)
    }

    func testWhatWasHeardBeforeAnybodyListensWaitsAndGetsTheTimeInTheVideo() async throws {
        let recorded = MPVRecordedSound(start: nil)
        for second in 0..<3 { XCTAssertTrue(recorded.hear(try sound(at: Double(second)))) }
        let (stream, continuation) = AsyncStream.makeStream(of: AudioTapBuffer.self)
        recorded.set(listeners: [(continuation, 604)])
        for check in 0..<8 { XCTAssertTrue(recorded.check(loaded: 603, heard: 3, at: Double(check) / 4)) }
        for second in 3..<6 { XCTAssertTrue(recorded.hear(try sound(at: Double(second)))) }
        continuation.finish()
        var times: [Double] = []
        for await one in stream { times.append(one.sourceTime) }
        XCTAssertEqual(times, [600, 601, 602, 603])
        recorded.stop()
        XCTAssertFalse(recorded.hear(try sound(at: 6)))
    }

    /// mpv opens the pipe for writing, or finds nothing there: it must never wait.
    func testThePipeIsGoneAsSoonAsItIsClosedAndIsReadToItsEnd() async throws {
        let pipe = try MPVSoundPipe()
        XCTAssertTrue(FileManager.default.fileExists(atPath: pipe.path))
        let ended = expectation(description: "read to the end")
        let writer = open(pipe.path, O_WRONLY)
        XCTAssertGreaterThanOrEqual(writer, 0)
        pipe.read(into: MPVRecordedSound(start: 0)) { _ in ended.fulfill() }
        pipe.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: (pipe.path as NSString).deletingLastPathComponent))
        // More than a pipe holds, and nothing anybody can play.
        let bytes = [UInt8](repeating: 7, count: 1 << 20)
        await Task.detached {
            var written = 0
            while written < bytes.count {
                let count = bytes[written...].withUnsafeBytes { write(writer, $0.baseAddress, $0.count) }
                guard count > 0 else { break }
                written += count
            }
            XCTAssertEqual(written, bytes.count)
            close(writer)
        }.value
        await fulfillment(of: [ended], timeout: 10)
    }

    func testAPipeNobodyWritesToEndsWhenItIsClosed() async throws {
        let pipe = try MPVSoundPipe()
        let ended = expectation(description: "ended")
        pipe.read(into: MPVRecordedSound(start: 0)) { _ in ended.fulfill() }
        pipe.close()
        await fulfillment(of: [ended], timeout: 10)
    }
}
