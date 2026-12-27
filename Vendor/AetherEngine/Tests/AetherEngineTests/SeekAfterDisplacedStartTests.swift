import Foundation
import Testing
@testable import AetherEngine

/// Where a jump lands after a start that opened its first segment below its boundary (AE#418). AVPlayer shows
/// such a run late, and what of that it takes along on a jump decides where the picture ends up.
@Suite("A jump after a start below its boundary", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct SeekAfterDisplacedStartTests {

    @Test("it lands where it was asked to", arguments: [[10.0], [5.0], [35.0, 5.0], [10.0, 50.0], [10.0, 24.0]])
    func landsWhereAsked(targets: [Double]) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("levels-\(UUID().uuidString).mkv")
        try SoundLevelClockFixture.data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let engine = try AetherEngine()
        defer { engine.stop() }
        engine.volume = 0
        _ = try await engine.load(url: file, startPosition: 42)
        #expect(engine.playbackBackend == .native)
        engine.play()
        try await waitFor { engine.playlistShiftSeconds < -15 && engine.sourceTime > 0 && engine.sourceTime < 30 }

        for target in targets {
            await engine.seek(to: target)
            let asked = ContinuousClock.now
            func landed() -> Bool {
                let since = (ContinuousClock.now - asked) / .seconds(1)
                return engine.sourceTime > target - 1.5 && engine.sourceTime < target + since + 2.5
            }
            // The engine reads where AVPlayer put the run and corrects it, later while all tests run at once.
            try await Task.sleep(for: .seconds(3))
            let isThere = try await waitFor(upTo: .seconds(20)) { landed() }
            #expect(isThere, "asked for \(target), \(ContinuousClock.now - asked) later the picture is at \(engine.sourceTime)")
        }
    }
}

@Suite("Where a jump out of a displaced run is aimed")
struct DisplacedRunJumpTests {
    @Test("what AVPlayer leaves behind is taken off, unless that shows the old run")
    func aim() {
        #expect(AetherEngine.itemTarget(140, leavingBehind: -20, loaded: [(40, 64)]) == 120)
        #expect(AetherEngine.itemTarget(140, leavingBehind: 0, loaded: [(40, 64)]) == 140)
        #expect(AetherEngine.itemTarget(70, leavingBehind: -20, loaded: [(40, 64)]) == 70)
        #expect(AetherEngine.itemTarget(10, leavingBehind: -20, loaded: []) == 0)
    }

    @Test("the base is read off where the opening segment sits")
    func base() {
        let opening = (start: 324.0, end: 328.0)
        func read(_ landing: Double, _ run: (Double, Double), _ bases: [Double]) -> Double? {
            HLSVideoEngine.landingBase(landing: landing, ranges: [run], opening: opening, bases: bases)
        }
        #expect(read(325.3, (324, 340), [-20, 0]) == 0)
        #expect(read(345.3, (344.2, 360), [-20, 0]) == -20)
        #expect(read(325.3, (300, 340), [-20, 0]) == nil)
        #expect(read(500, (324, 340), [-20, 0]) == nil)
    }

    @Test("a run that opens at the landing is told by which base puts the segment there")
    func runOpeningAtTheLanding() {
        let opening = (start: 340.0, end: 344.0)
        #expect(HLSVideoEngine.baseHoldingLanding(340.3, opening: opening, bases: [-20, 0]) == 0)
        #expect(HLSVideoEngine.baseHoldingLanding(360.3, opening: opening, bases: [-20, 0]) == -20)
        // Both do, neither does, or there is nothing to choose from.
        #expect(HLSVideoEngine.baseHoldingLanding(343, opening: opening, bases: [-2, 0]) == nil)
        #expect(HLSVideoEngine.baseHoldingLanding(350, opening: opening, bases: [-20, 0]) == nil)
        #expect(HLSVideoEngine.baseHoldingLanding(340.3, opening: opening, bases: [-0.4, 0]) == nil)
    }
}
