import AetherLibavcodec
import os
import XCTest
@testable import AetherEngine

/// `AudioSampler`: short pieces of a source's sound from anywhere in it (Nuvio host patch).
final class AudioSamplerTests: XCTestCase {
    /// 6 s of Matroska with a keyframe every second and two audio tracks.
    private func sampler(track: Int32 = 1, yieldWhile: @escaping @Sendable () -> Bool = { false }) -> AudioSampler {
        AudioSampler(streamIndex: track, yieldWhile: yieldWhile) {
            try $0.open(reader: DataIOReader(data: TwoAudioTrackFixture.data), profile: .stillExtraction)
        }
    }

    func testASampleBeginsAtTheKeyframeBeforeItsPlaceAndIsOnePiece() async throws {
        let sampler = sampler()
        for place in [3.5, 0.2, 4.4] {
            guard case .sound(let buffers) = await sampler.sample(at: place, length: 1) else { return XCTFail("no sound at \(place)") }
            let first = try XCTUnwrap(buffers.first)
            XCTAssertLessThanOrEqual(first.sourceTime, place + 0.15)
            XCTAssertGreaterThan(first.sourceTime, place - 1.2)
            XCTAssertEqual(buffers.map(\.discontinuity), [true] + Array(repeating: false, count: buffers.count - 1))
            var expected = first.sourceTime
            for buffer in buffers {
                XCTAssertEqual(buffer.sourceTime, expected, accuracy: 0.05)
                expected = buffer.sourceTime + Double(buffer.buffer.frameLength) / 48_000
            }
            XCTAssertGreaterThanOrEqual(expected - first.sourceTime, 1)
            XCTAssertLessThan(expected - first.sourceTime, 1.5)
        }
        sampler.close()
    }

    func testEachTrackIsReadByItsIndex() async throws {
        // 440 Hz and 660 Hz: the second crosses zero half as often again.
        var crossings: [Int32: Double] = [:]
        for track in [Int32(1), 2] {
            let sampler = sampler(track: track)
            guard case .sound(let buffers) = await sampler.sample(at: 2, length: 1) else { return XCTFail("no sound") }
            var count = 0, frames = 0
            for buffer in buffers {
                let samples = UnsafeBufferPointer(start: buffer.buffer.floatChannelData![0], count: Int(buffer.buffer.frameLength))
                for (a, b) in zip(samples, samples.dropFirst()) where (a < 0) != (b < 0) { count += 1 }
                frames += samples.count
            }
            crossings[track] = Double(count) / 2 / (Double(frames) / 48_000)
            sampler.close()
        }
        XCTAssertEqual(crossings[1] ?? 0, 440, accuracy: 20)
        XCTAssertEqual(crossings[2] ?? 0, 660, accuracy: 25)
    }

    func testItStandsBackForPlaybackAndEndsWhenClosed() async {
        let busy = sampler(yieldWhile: { true })
        guard case .yielded = await busy.sample(at: 1, length: 1) else { return XCTFail("it read while playback needed the link") }
        let sampler = sampler()
        sampler.close()
        guard case .unavailable = await sampler.sample(at: 1, length: 1) else { return XCTFail("it read after it was closed") }
    }

    func testNoSoundPastTheEndOrOnAPictureTrack() async {
        let sampler = sampler(track: 0)
        guard case .unavailable = await sampler.sample(at: 1, length: 1) else { return XCTFail("a picture track has no sound") }
        sampler.close()
    }

    /// A tap that reads a local file ahead of the player takes its sound in steps.
    func testPacketsGoOnFromCallToCall() throws {
        let sampler = sampler()
        defer { sampler.close() }
        let whole = try XCTUnwrap(sampler.packets(from: 0, span: 100, startsThere: true)).map(\.pts)
        XCTAssertEqual(whole, whole.sorted())
        XCTAssertGreaterThan(whole.count, 40)
        XCTAssertNil(sampler.packets(from: 100, span: 1, startsThere: false), "it is over")
        XCTAssertNil(sampler.packets(from: 100, span: 1, startsThere: true))

        var steps: [Int64] = [], from = 0.0
        while let run = sampler.packets(from: from, span: 1.5, startsThere: from == 0) {
            steps += run.map(\.pts)
            from += 1.5
        }
        XCTAssertEqual(steps, whole)

        // From the middle it begins up to a second earlier, for the decoder.
        let run = try XCTUnwrap(sampler.packets(from: 3.5, span: 1, startsThere: true))
        let times = run.map { Double($0.pts) / 1000 }
        XCTAssertLessThanOrEqual(times[0], 3.5)
        XCTAssertGreaterThanOrEqual(times[0], 2.5)
        XCTAssertEqual(try XCTUnwrap(times.last), 4.5, accuracy: 0.15)
    }

    func testATapHearsALocalFileFarAheadOfThePicture() throws {
        let source = sampler(), demuxer = Demuxer(), decoder = AudioTapDecoder()
        defer { source.close(); demuxer.close() }
        try demuxer.open(reader: DataIOReader(data: TwoAudioTrackFixture.data), profile: .stillExtraction)
        try decoder.open(stream: XCTUnwrap(demuxer.stream(at: 1)))
        let playhead = AtomicDouble(0), heard = OSAllocatedUnfairLock<[(start: Double, end: Double)]>(uncheckedState: [])
        let reader = StoredAudioTapReader(deps: .init(
            playhead: { playhead.get() },
            packets: { source.packets(from: $0, span: $1, startsThere: $2) },
            decode: { stored in
                guard let packet = try? stored.makeAVPacket() else { return [] }
                var held: UnsafeMutablePointer<AVPacket>? = packet
                defer { av_packet_free(&held) }
                return decoder.decode(packet: packet)
            },
            flush: { decoder.flush() },
            emit: { sound in
                let end = sound.sourceTime + Double(sound.buffer.frameLength) / 48_000
                heard.withLockUnchecked { $0.append((sound.sourceTime, end)) }
            }
        ), leadSeconds: 60)
        for _ in 0..<6 { _ = reader.runOnce() }
        let sound = heard.withLockUnchecked { $0 }
        XCTAssertLessThan(try XCTUnwrap(sound.first).start, 0.1)
        XCTAssertGreaterThan(try XCTUnwrap(sound.last).end, 5.8)
        for (one, next) in zip(sound, sound.dropFirst()) { XCTAssertEqual(next.start, one.end, accuracy: 0.01) }

        // After a seek back it starts there again.
        playhead.set(5)
        _ = reader.runOnce()
        playhead.set(1.5)
        heard.withLockUnchecked { $0 = [] }
        _ = reader.runOnce()
        XCTAssertLessThan(try XCTUnwrap(heard.withLockUnchecked { $0.first }).start, 1.6)
    }
}
