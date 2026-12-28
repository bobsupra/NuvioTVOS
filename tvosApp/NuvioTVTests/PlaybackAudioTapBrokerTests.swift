import AVFAudio
import XCTest
import AetherEngine
@testable import NuvioTV

final class PlaybackAudioTapBrokerTests: XCTestCase {
    private func buffer(at sourceTime: Double) -> AudioTapBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
        pcm.frameLength = 480
        return AudioTapBuffer(buffer: pcm, sourceTime: sourceTime)
    }

    /// Collects what a subscriber received, ending its stream first.
    @MainActor
    private func received(_ broker: PlaybackAudioTapBroker, id: UUID, stream: AsyncStream<AudioTapBuffer>) async -> [Double] {
        broker.unsubscribe(id: id)
        var times: [Double] = []
        for await buffer in stream { times.append(buffer.sourceTime) }
        return times
    }

    @MainActor
    func testABufferFromAReplacedConsumerDoesNotReachCurrentSubscribers() async {
        let broker = PlaybackAudioTapBroker(engine: nil)
        let oldGeneration = broker.consumerGeneration

        // The tap is replaced (as updateEngine does): the previous consumer's generation is stale.
        broker.teardown()
        let (id, stream) = broker.subscribe()
        XCTAssertNotEqual(broker.consumerGeneration, oldGeneration)

        // A buffer the old consumer had in flight arrives now, then one from the current consumer.
        broker.broadcast(buffer: buffer(at: 120), generation: oldGeneration)
        broker.broadcast(buffer: buffer(at: 5), generation: broker.consumerGeneration)

        let times = await received(broker, id: id, stream: stream)
        XCTAssertEqual(times, [5])
    }

    @MainActor
    func testBuffersFromTheCurrentConsumerReachEverySubscriber() async {
        let broker = PlaybackAudioTapBroker(engine: nil)
        let first = broker.subscribe()
        let second = broker.subscribe()
        let generation = broker.consumerGeneration
        broker.broadcast(buffer: buffer(at: 1), generation: generation)
        broker.broadcast(buffer: buffer(at: 2), generation: generation)

        let firstTimes = await received(broker, id: first.id, stream: first.stream)
        let secondTimes = await received(broker, id: second.id, stream: second.stream)
        XCTAssertEqual(firstTimes, [1, 2])
        XCTAssertEqual(secondTimes, [1, 2])
    }

    @MainActor
    func testBroadcastDeliversOffMainActorWithoutDroppingCurrentGeneration() async {
        let broker = PlaybackAudioTapBroker(engine: nil)
        let sub = broker.subscribe()
        let currentGeneration = broker.consumerGeneration
        let staleGeneration = currentGeneration &+ 99
        let staleBuffer = buffer(at: 42)
        let freshBuffer = buffer(at: 12)

        await Task.detached(priority: .utility) {
            XCTAssertFalse(Thread.isMainThread)
            broker.broadcast(buffer: staleBuffer, generation: staleGeneration)
            broker.broadcast(buffer: freshBuffer, generation: currentGeneration)
        }.value

        let times = await received(broker, id: sub.id, stream: sub.stream)
        XCTAssertEqual(times, [12])
    }

    /// Two features read the same buffer at the same moment (the voice meter and the speech model of
    /// Sync by Audio). `AVAudioPCMBuffer` fills `floatChannelData` on its first read, so one of them
    /// could see an empty channel and crash copying it.
    @MainActor
    func testBuffersCanBeReadByTwoSubscribersAtOnce() async {
        final class Reader: @unchecked Sendable {
            let buffers: [AVAudioPCMBuffer]
            var empty = [0, 0]
            init(buffers: [AVAudioPCMBuffer]) { self.buffers = buffers }
        }
        let format = AetherEngine.audioTapFormat
        var empty = 0
        for _ in 0..<8 {
            let broker = PlaybackAudioTapBroker(engine: nil)
            let count = 20_000
            let (id, stream) = broker.subscribe(bufferingCapacity: count)
            for index in 0..<count {
                let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16)!
                pcm.frameLength = 16
                broker.broadcast(
                    buffer: AudioTapBuffer(buffer: pcm, sourceTime: Double(index)),
                    generation: broker.consumerGeneration)
            }
            broker.unsubscribe(id: id)
            var buffers: [AVAudioPCMBuffer] = []
            for await buffer in stream { buffers.append(buffer.buffer) }
            XCTAssertEqual(buffers.count, count)

            let reader = Reader(buffers: buffers)
            DispatchQueue.concurrentPerform(iterations: 2) { side in
                for buffer in reader.buffers {
                    guard let channels = buffer.floatChannelData else { continue }
                    // The first entry as it is in memory: Swift takes it for never empty.
                    if UnsafeRawPointer(channels).load(as: UInt.self) == 0 { reader.empty[side] += 1 }
                }
            }
            empty += reader.empty[0] + reader.empty[1]
        }
        XCTAssertEqual(empty, 0)
    }

    @MainActor
    func testAYieldingSubscriberLeavesTheChannelsToTheOthers() {
        let broker = PlaybackAudioTapBroker(engine: nil)
        let listening = broker.subscribe(yieldsToOthers: true)
        XCTAssertEqual(broker.resolvedChannels, .downmix)
        let speech = broker.subscribe(preferredChannels: .dialogue)
        XCTAssertEqual(broker.resolvedChannels, .dialogue)
        let music = broker.subscribe()
        XCTAssertEqual(broker.resolvedChannels, .downmix)
        broker.unsubscribe(id: music.id)
        broker.unsubscribe(id: speech.id)
        XCTAssertEqual(broker.resolvedChannels, .downmix)
        broker.unsubscribe(id: listening.id)
    }

    @MainActor
    func testTheSoundRunsFarAheadOnlyWhileNobodyElseListens() {
        let broker = PlaybackAudioTapBroker(engine: nil)
        XCTAssertNil(broker.resolvedLeadSeconds)
        let listening = broker.subscribe(yieldsToOthers: true, leadSeconds: 120)
        XCTAssertEqual(broker.resolvedLeadSeconds, 120)
        XCTAssertTrue(broker.isOnlyListenedAlong)
        let speech = broker.subscribe(preferredChannels: .dialogue)
        XCTAssertNil(broker.resolvedLeadSeconds)
        XCTAssertFalse(broker.isOnlyListenedAlong)
        broker.unsubscribe(id: speech.id)
        XCTAssertEqual(broker.resolvedLeadSeconds, 120)
        broker.unsubscribe(id: listening.id)
    }
}
