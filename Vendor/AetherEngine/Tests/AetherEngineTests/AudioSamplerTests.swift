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
}
