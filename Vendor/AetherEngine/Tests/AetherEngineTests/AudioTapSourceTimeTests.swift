import AVFAudio
import Foundation
import Testing
@testable import AetherEngine

/// The tap's `sourceTime` against the sound itself, through a real session and AVPlayer: the fixture's
/// level says which source second a buffer is from.
///
/// A session that starts where the source has no keyframe opens its first segment below the boundary,
/// and AVPlayer then shows the run that much late. The clock and the picture account for it
/// (`playlistShiftSeconds`); the segments' own timestamps never moved. The tap added the clock's shift
/// to them, so all of its sound was stamped 20 s early here, and it read 20 s ahead of the picture.
@Suite("Audio tap source time", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct AudioTapSourceTimeTests {

    private struct Heard {
        let start: Double
        let end: Double
        let second: Double
        /// How far ahead of the picture it was handed over.
        let ahead: Double
        /// How far the stamp is from the source second the sound states.
        var error: Double { (start + end) / 2 - 0.5 - second }
    }

    private static func heard(_ tap: AudioTapBuffer, at picture: Double) -> Heard? {
        let frames = Int(tap.buffer.frameLength)
        guard frames > 0, let samples = tap.buffer.floatChannelData?[0] else { return nil }
        let level = (0..<frames).reduce(0.0) { $0 + Double(samples[$1]) } / Double(frames)
        return Heard(start: tap.sourceTime,
                     end: tap.sourceTime + Double(frames) / tap.buffer.format.sampleRate,
                     second: SoundLevelClockFixture.second(ofLevel: level),
                     ahead: tap.sourceTime - picture)
    }

    @MainActor private final class Log { var heard: [Heard] = [] }

    @Test("a start below its boundary keeps the sound on the source's own time, from the picture on")
    func startBelowTheBoundary() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("levels-\(UUID().uuidString).mkv")
        try SoundLevelClockFixture.data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let engine = try AetherEngine()
        defer { engine.stop() }
        engine.volume = 0
        _ = try await engine.load(url: file, startPosition: 42)
        #expect(engine.playbackBackend == .native)

        let log = Log()
        let stream = engine.installAudioTap()
        let collecting = Task { @MainActor in
            for await tap in stream { if let heard = Self.heard(tap, at: engine.sourceTime) { log.heard.append(heard) } }
        }
        defer { collecting.cancel() }
        engine.play()

        // AVPlayer has put the first segment in its place, and the picture shows source time 20-odd.
        try await waitFor { engine.playlistShiftSeconds < -15 && engine.sourceTime > 0 && engine.sourceTime < 30 }
        let shown = engine.sourceTime
        let before = log.heard.count
        try await waitFor { log.heard.dropFirst(before).contains { $0.end > shown + 6 } }

        let wrong = log.heard.filter { abs($0.error) > 1.1 }
        #expect(wrong.isEmpty, "\(wrong.count) of \(log.heard.count) buffers, the first \(String(describing: wrong.first))")
        // From the picture on, by the tap's lead of 10 s, and not only what comes 20 s later.
        let first = try #require(log.heard.first { $0.end > shown })
        #expect(first.ahead < 15, "\(first)")

        // A jump back opens another run, again below its boundary, with segments of both producers around.
        log.heard.removeAll()
        await engine.seek(to: 5)
        let landed = engine.sourceTime
        try await waitFor { log.heard.contains { $0.end > max(landed, engine.sourceTime) + 6 } }
        let wrongAfterJump = log.heard.filter { abs($0.error) > 1.1 }
        #expect(wrongAfterJump.isEmpty,
                "\(wrongAfterJump.count) of \(log.heard.count) buffers, the first \(String(describing: wrongAfterJump.first))")
    }

    @Test("a segment comes with the shift it was written with, except where the clock has one of its own",
          arguments: [(live: false, sequential: false, shift: 600.0), (false, true, 0), (true, false, 0)])
    func shiftOfAStoredSegment(kind: (live: Bool, sequential: Bool, shift: Double)) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tap-axis-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let cache = SegmentCache(retentionBudgetBytes: 1 << 30, baseDirectory: base)
        defer { cache.close() }
        let staging = base.appendingPathComponent("staging")
        try Data([1, 2, 3]).write(to: staging)
        #expect(cache.adopt(index: 4, stagingPath: staging, byteCount: 3, lineage: SegmentLineage(
            axis: .init(videoShiftPts: 600_000, audioShiftPts: 600_000, audioDelaySeconds: 0), opensEpoch: true)))

        // Nothing published yet, so `playlistShiftSeconds` is 0. A sequential origin's clock is the item's (#368).
        let session = HLSVideoEngine(url: URL(fileURLWithPath: "/unused/tap-axis.mkv"), dvModeAvailable: false,
                                     isLiveSession: kind.live, sequentialOrigin: kind.sequential)
        let segment = try #require(session.audioTapSegment(at: 4, in: cache))
        #expect(segment.data == Data([1, 2, 3]))
        #expect(segment.shiftSeconds == kind.shift)
        #expect(session.audioTapSegment(at: 5, in: cache) == nil)
    }
}
