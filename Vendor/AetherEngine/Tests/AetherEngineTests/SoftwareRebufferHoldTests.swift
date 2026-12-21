import Testing
import Foundation
@testable import AetherEngine

/// The software host's rebuffer hold after a seek on a slow source.
///
/// Two parties can stop the clock for a rebuffer: the combined demux loop (audio lead exhausted) and
/// the host's time tick (decoded media stalled). The time tick's hold lives in the shared
/// `SWPlaybackDiagState`, and both resume it only while they can see it there. The loop used to write
/// its local copy of the flag there after every turn, so a hold the time tick took while the loop sat
/// in a blocked read was cleared again. The clock then stayed stopped under a playing transport with
/// audio 4 s ahead, until play() restarted it.
@Suite("Software rebuffer hold")
struct SoftwareRebufferHoldTests {

    @Test("The loop's per-turn write keeps a hold the time tick took")
    func loopWriteKeepsTheHold() {
        let diag = SWPlaybackDiagState()
        diag.audioFlushed(generation: 3)
        // The time tick: decoded media stalled after the seek.
        #expect(diag.setRebuffering(true, generation: 3))
        // The loop comes out of the read that blocked through it.
        diag.update(lastAudioPts: 885.38, parked: 80, generation: 3)
        let s = diag.snapshot
        #expect(s.rebuffering)
        #expect(s.lastAudioPts == 885.38)
        #expect(s.parked == 80)
    }

    @Test("A hold that is kept is released once audio is back")
    func keptHoldResumes() {
        let diag = SWPlaybackDiagState()
        diag.audioFlushed(generation: 3)
        #expect(diag.setRebuffering(true, generation: 3))
        diag.update(lastAudioPts: 885.38, parked: 80, generation: 3)
        #expect(Self.action(diag.snapshot, audioLead: 4.02) == .resume)
    }

    @Test("Without the flag the same moment resumes nothing, which is why losing it froze the picture")
    func lostHoldNeverResumes() {
        let diag = SWPlaybackDiagState()
        diag.audioFlushed(generation: 3)
        #expect(Self.action(diag.snapshot, audioLead: 4.02) == .none)
    }

    @Test("A seek's flush still ends the hold")
    func seekFlushEndsTheHold() {
        let diag = SWPlaybackDiagState()
        diag.audioFlushed(generation: 3)
        #expect(diag.setRebuffering(true, generation: 3))
        diag.audioFlushed(generation: 4)
        #expect(!diag.snapshot.rebuffering)
    }

    private static func action(
        _ s: (lastAudioPts: Double, parked: Int, rebuffering: Bool,
              lastMediaProgressAt: Double, videoFrameGeneration: UInt64,
              rebufferVideoFrameGeneration: UInt64, sourceExhausted: Bool),
        audioLead: Double
    ) -> AudioLookaheadPolicy.ClockAction {
        SWSoftwareClockStarvationPolicy.action(
            clockArmed: true,
            isPlaying: true,
            seekInFlight: false,
            sourceExhausted: s.sourceExhausted,
            hasAudio: true,
            rebuffering: s.rebuffering,
            now: s.lastMediaProgressAt,
            lastMediaProgressAt: s.lastMediaProgressAt,
            videoFrameGeneration: s.videoFrameGeneration,
            rebufferVideoFrameGeneration: s.rebufferVideoFrameGeneration,
            audioLead: audioLead
        )
    }
}
