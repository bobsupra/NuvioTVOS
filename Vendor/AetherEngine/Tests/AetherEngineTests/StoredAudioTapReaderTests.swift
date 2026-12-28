import AVFAudio
import Foundation
import Testing
@testable import AetherEngine

/// The software path's tap past the player's own lead: it reads the audio the packet read-ahead has
/// stored for playback already (Nuvio host patch).
@Suite("Stored audio tap reader")
struct StoredAudioTapReaderTests {
    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }

    /// 25 fps video and 1200 Hz audio frames whose millisecond timestamps repeat, like TrueHD in Matroska.
    private func readAhead(seconds: Int, forward: Double = 100) throws -> SoftwarePacketReadAhead {
        var packets: [SoftwareStoredPacket] = []
        var frame = 0
        func packet(_ pts: Int64, _ stream: Int32) -> SoftwareStoredPacket {
            SoftwareStoredPacket(
                pts: pts, dts: pts, duration: stream == 0 ? 40 : 0, position: Int64(frame), streamIndex: stream, flags: 1,
                timeBaseNumerator: 1, timeBaseDenominator: 1000, bytes: Data(repeating: 7, count: 64), sideData: [])
        }
        for picture in 0..<seconds * 25 {
            packets.append(packet(Int64(picture * 40), 0))
            for _ in 0..<48 {
                packets.append(packet(Int64((Double(frame) / 1.2).rounded(.down)), 1))
                frame += 1
            }
        }
        let next = Box(0), all = packets
        let source = SoftwarePacketReadAhead(
            video: .init(index: 0, numerator: 1, denominator: 1000), audio: .init(index: 1, numerator: 1, denominator: 1000),
            byteBudget: 64 << 20, forwardSeconds: forward, initialSourceClock: 0, fifo: SoftwarePacketMemoryFIFO(historyCapBytes: 64 << 20)
        ) { _ in
            defer { next.value += 1 }
            return next.value < all.count ? all[next.value] : nil
        }
        source.start()
        return source
    }

    @Test("runs one after another hold every packet once, also where timestamps repeat")
    func runsPartitionTheSound() async throws {
        let source = try readAhead(seconds: 12)
        defer { source.close() }
        try await waitFor { source.snapshot.sourceEnded }
        var positions: [Int64] = []
        for step in 0..<6 {
            positions += try #require(source.audioRun(from: Double(step * 2), span: 2, warmsUp: false)).map(\.position)
        }
        #expect(positions == Array(0..<Int64(12 * 1200)))
        // A decoder that starts in the middle gets what it needs before it.
        let first = try #require(source.audioRun(from: 6, span: 2, warmsUp: true)?.first)
        #expect(first.pts < 6000 && first.pts >= 5000)
        #expect(source.audioRun(from: 40, span: 2, warmsUp: true) == nil)
    }

    @Test("nothing is handed out while the stretch isn't loaded whole")
    func waitsForTheRest() async throws {
        let source = try readAhead(seconds: 40, forward: 10)
        defer { source.close() }
        // Parked at its forward limit, with the source far from its end.
        try await waitFor { source.producerParkedForTesting }
        #expect(source.audioRun(from: 6, span: 2, warmsUp: false) != nil)
        #expect(source.audioRun(from: 9, span: 4, warmsUp: false) == nil)
    }

    private func reader(playhead: Box<Double>, loaded: Box<Double>, heard: Box<[AudioTapBuffer]>, flushes: Box<Int>) -> StoredAudioTapReader {
        StoredAudioTapReader(deps: .init(
            playhead: { playhead.value },
            packets: { from, span, _ in
                guard from + span <= loaded.value else { return nil }
                return stride(from: from, to: from + span, by: 0.5).map {
                    SoftwareStoredPacket(pts: Int64($0 * 1000), dts: 0, duration: 500, position: 0, streamIndex: 1, flags: 1,
                                         timeBaseNumerator: 1, timeBaseDenominator: 1000, bytes: Data(), sideData: [])
                }
            },
            decode: { packet in
                let sound = AVAudioPCMBuffer(pcmFormat: AetherEngine.audioTapFormat, frameCapacity: 24_000)!
                sound.frameLength = 24_000
                return [AudioTapChunk(buffer: sound, ptsSeconds: Double(packet.pts) / 1000, channels: .downmix)]
            },
            flush: { flushes.value += 1 },
            emit: { heard.value.append($0) }
        ), leadSeconds: 60)
    }

    @Test("it hands over what is loaded, up to its lead, without a gap")
    func followsWhatIsLoaded() {
        let playhead = Box(10.0), loaded = Box(30.0), heard = Box<[AudioTapBuffer]>([]), flushes = Box(0)
        let reader = reader(playhead: playhead, loaded: loaded, heard: heard, flushes: flushes)
        for _ in 0..<40 { _ = reader.runOnce() }
        #expect(heard.value.first?.sourceTime == 10)
        #expect(heard.value.last?.sourceTime == 29.5)
        loaded.value = 200
        for _ in 0..<80 { _ = reader.runOnce() }
        // The lead, not all that is loaded.
        #expect(heard.value.last?.sourceTime == 69.5)
        #expect(heard.value.map(\.sourceTime) == stride(from: 10, to: 70, by: 0.5).map { $0 })
        #expect(flushes.value == 1)
        // Past the first ten seconds it takes its time.
        playhead.value = 12
        #expect(reader.runOnce() == StoredAudioTapReader.step / LoopbackAudioReader.catchUpRate)
    }

    @Test("a seek starts it again at the picture")
    func followsASeek() {
        let playhead = Box(10.0), loaded = Box(1000.0), heard = Box<[AudioTapBuffer]>([]), flushes = Box(0)
        let reader = reader(playhead: playhead, loaded: loaded, heard: heard, flushes: flushes)
        for _ in 0..<5 { _ = reader.runOnce() }
        playhead.value = 500
        _ = reader.runOnce()
        #expect(heard.value.last?.sourceTime == 501.5)
        playhead.value = 100
        _ = reader.runOnce()
        #expect(heard.value.last?.sourceTime == 101.5)
        #expect(flushes.value == 3)
    }
}
