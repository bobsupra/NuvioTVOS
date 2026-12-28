import Foundation
import AVFAudio

/// The software path's tap when it is asked to run further ahead than the player decodes (Nuvio host
/// patch). It decodes the audio packets the packet read-ahead has stored for playback already, so
/// nothing is downloaded for it; a local file has no read-ahead and is read a second time instead. Runs
/// on its own thread at utility QoS and never moves playback's cursor.
final class StoredAudioTapReader: @unchecked Sendable {
    struct Dependencies: @unchecked Sendable {
        let playhead: @Sendable () -> Double
        /// Packets from a time on (`SoftwarePacketReadAhead.audioRun`, `AudioSampler.packets`).
        let packets: @Sendable (_ from: Double, _ span: Double, _ warmsUp: Bool) -> [SoftwareStoredPacket]?
        let decode: @Sendable (SoftwareStoredPacket) -> [AudioTapChunk]
        /// The next packet doesn't follow the last one.
        let flush: @Sendable () -> Void
        let emit: @Sendable (AudioTapBuffer) -> Void
    }

    /// Seconds of sound read and decoded at once.
    static let step: Double = 2
    static let idlePause: TimeInterval = 0.25

    private let deps: Dependencies
    private let leadSeconds: Double
    private let condition = NSCondition()
    private var stopped = false

    // Worker thread only.
    private var next: Double?
    private var isFresh = true
    private var previousPlayhead: Double?

    init(deps: Dependencies, leadSeconds: Double) {
        self.deps = deps
        self.leadSeconds = leadSeconds
    }

    func start() {
        let thread = Thread { [weak self] in
            while let self, !self.isStopped {
                let pause = self.runOnce()
                guard pause > 0 else { continue }
                self.condition.lock()
                if !self.stopped { self.condition.wait(until: Date().addingTimeInterval(pause)) }
                self.condition.unlock()
            }
        }
        thread.name = "com.aetherengine.audiotap.stored"
        thread.qualityOfService = .utility
        thread.start()
    }

    func stop() {
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }

    private var isStopped: Bool {
        condition.lock()
        defer { condition.unlock() }
        return stopped
    }

    /// One step; returns how long to rest before the next one.
    func runOnce() -> TimeInterval {
        let playhead = deps.playhead()
        let decision = AudioTapPacing.decide(
            lastDecodedEndPTS: next, playhead: playhead, previousPlayhead: previousPlayhead,
            leadSeconds: leadSeconds, toleranceSeconds: AudioTapDefaults.toleranceSeconds)
        previousPlayhead = playhead
        if decision == .sleep { return Self.idlePause }
        if decision == .reanchor || next == nil {
            next = playhead
            isFresh = true
            deps.flush()
        }
        guard let from = next, let packets = deps.packets(from, Self.step, isFresh) else { return Self.idlePause }
        isFresh = false
        for packet in packets {
            for chunk in deps.decode(packet) {
                let end = chunk.ptsSeconds + Double(chunk.buffer.frameLength) / AudioTapDefaults.sampleRate
                guard end > playhead - AudioTapDefaults.toleranceSeconds else { continue }
                deps.emit(AudioTapBuffer(buffer: chunk.buffer, sourceTime: chunk.ptsSeconds, channels: chunk.channels))
            }
        }
        next = from + Self.step
        // Like the loopback reader: past the default lead it grows at a set rate, not in one burst.
        return from - playhead > AudioTapDefaults.leadSeconds ? Self.step / LoopbackAudioReader.catchUpRate : 0
    }
}
