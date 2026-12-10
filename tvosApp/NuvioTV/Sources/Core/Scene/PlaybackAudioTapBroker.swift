import Foundation
import AVFAudio
import AetherEngine

/// Shared, reference-counted broker for AetherEngine's decoded PCM audio tap.
///
/// Ensures multiple host features (Scene music recognition, speech transcription, audio probes)
/// can consume decoded playback audio concurrently without interfering with each other's lifecycle.
@MainActor
final class PlaybackAudioTapBroker {
    private struct Subscriber {
        let continuation: AsyncStream<AudioTapBuffer>.Continuation
        let preferredChannels: AudioTapChannels
    }

    private weak var engine: AetherEngine?
    private var subscribers: [UUID: Subscriber] = [:]
    private var consumerTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var activeTapChannels: AudioTapChannels?
    /// Identifies the current consumer task. `installAudioTap()` finishes the previous tap's
    /// stream, so a replaced consumer still reaches its end handler; it must not tear down
    /// or reinstall the tap that replaced it. Nor may its buffers reach subscribers: one can
    /// already be on its way to the main actor when the tap is replaced (see `broadcast`).
    private(set) var consumerGeneration: UInt64 = 0
    
    init(engine: AetherEngine?) {
        self.engine = engine
    }
    
    func updateEngine(_ engine: AetherEngine?) {
        guard self.engine !== engine else { return }
        print("[AudioTapBroker] updateEngine: \(engine != nil ? "present" : "nil") (subscribers: \(subscribers.count))")
        teardownEngineTap()
        self.engine = engine
        if !subscribers.isEmpty {
            ensureEngineTapActive()
        }
    }
    
    var hasActiveSubscribers: Bool {
        !subscribers.isEmpty
    }
    
    var hasDeliverySource: Bool {
        engine?.audioTapHasDeliverySource ?? false
    }

    private var resolvedChannels: AudioTapChannels {
        subscribers.values.contains(where: { $0.preferredChannels == .downmix }) ? .downmix : .dialogue
    }
    
    /// Adds a subscriber and returns an AsyncStream of AudioTapBuffers with source PTS timestamps.
    func subscribe(
        preferredChannels: AudioTapChannels = .downmix,
        bufferingCapacity: Int = 50
    ) -> (id: UUID, stream: AsyncStream<AudioTapBuffer>) {
        let id = UUID()
        print("[AudioTapBroker] New subscriber \(id) added (total: \(subscribers.count + 1))")
        let (stream, continuation) = AsyncStream.makeStream(
            of: AudioTapBuffer.self,
            bufferingPolicy: .bufferingNewest(max(1, bufferingCapacity))
        )
        subscribers[id] = Subscriber(continuation: continuation, preferredChannels: preferredChannels)
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.unsubscribe(id: id)
            }
        }
        let targetChannels = resolvedChannels
        if consumerTask != nil, activeTapChannels != targetChannels {
            teardownEngineTap()
        }
        ensureEngineTapActive()
        return (id, stream)
    }
    
    /// Unsubscribes a subscriber. If no subscribers remain, tears down the engine tap.
    func unsubscribe(id: UUID) {
        guard let subscriber = subscribers.removeValue(forKey: id) else { return }
        print("[AudioTapBroker] Unsubscribed \(id) (remaining: \(subscribers.count))")
        subscriber.continuation.finish()
        if subscribers.isEmpty {
            teardownEngineTap()
        } else if consumerTask != nil, activeTapChannels != resolvedChannels {
            teardownEngineTap()
            ensureEngineTapActive()
        }
    }
    
    /// Teardown all subscribers and release the engine tap.
    func teardown() {
        print("[AudioTapBroker] Teardown all subscribers")
        for (_, subscriber) in subscribers {
            subscriber.continuation.finish()
        }
        subscribers.removeAll()
        teardownEngineTap()
    }
    
    private func ensureEngineTapActive() {
        guard let engine, consumerTask == nil else {
            if engine == nil {
                print("[AudioTapBroker] ensureEngineTapActive: engine is nil")
            }
            return
        }
        retryTask?.cancel()
        retryTask = nil

        let channels = resolvedChannels
        let engineStream = engine.installAudioTap(channels: channels)
        guard engine.audioTapHasDeliverySource else {
            print("[AudioTapBroker] ⚠️ engine.installAudioTap: audioTapHasDeliverySource is false (no active audio pipeline)")
            scheduleRetryIfNeeded()
            return
        }
        activeTapChannels = channels
        print("[AudioTapBroker] ✅ Installed audio tap on AetherEngine (channels: \(channels), live delivery source: true)")
        
        consumerGeneration &+= 1
        let generation = consumerGeneration
        consumerTask = Task.detached(priority: .userInitiated) { [weak self, engineStream] in
            var bufferCount = 0
            var isFirstBuffer = true
            for await buffer in engineStream {
                guard !Task.isCancelled else { break }
                bufferCount += 1
                let stamped = AudioTapBuffer(
                    buffer: buffer.buffer,
                    sourceTime: buffer.sourceTime,
                    discontinuity: buffer.discontinuity || isFirstBuffer,
                    channels: buffer.channels
                )
                isFirstBuffer = false
                #if DEBUG
                if bufferCount == 1 || bufferCount % 30 == 0 {
                    print("[AudioTapBroker] Yielded buffer #\(bufferCount): pts=\(String(format: "%.2f", stamped.sourceTime))s, frames=\(stamped.buffer.frameLength), discontinuity=\(stamped.discontinuity)")
                }
                #endif
                await self?.broadcast(buffer: stamped, generation: generation)
            }
            print("[AudioTapBroker] Engine tap stream ended after \(bufferCount) buffer(s)")
            await self?.handleEngineStreamEnded(generation: generation)
        }
    }

    private func scheduleRetryIfNeeded() {
        guard retryTask == nil, !subscribers.isEmpty, consumerTask == nil else { return }
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            guard !self.subscribers.isEmpty, self.consumerTask == nil else { return }
            self.ensureEngineTapActive()
        }
    }
    
    private func teardownEngineTap() {
        print("[AudioTapBroker] Teardown engine tap")
        consumerGeneration &+= 1
        retryTask?.cancel()
        retryTask = nil
        consumerTask?.cancel()
        consumerTask = nil
        activeTapChannels = nil
        engine?.removeAudioTap()
    }
    
    /// The consumer hops to the main actor for each buffer. If `updateEngine` (or a teardown)
    /// replaces the tap while a buffer is waiting to hop, cancelling the consumer doesn't stop
    /// that call, so without this check the previous session's audio, with its source time,
    /// would reach the current subscribers.
    func broadcast(buffer: AudioTapBuffer, generation: UInt64) {
        guard generation == consumerGeneration else { return }
        for subscriber in subscribers.values {
            subscriber.continuation.yield(buffer)
        }
    }
    
    private func handleEngineStreamEnded(generation: UInt64) {
        // A torn-down or replaced consumer: the current tap, if any, is not this one's.
        guard generation == consumerGeneration else { return }
        consumerTask = nil
        activeTapChannels = nil
        guard !subscribers.isEmpty else { return }
        print("[AudioTapBroker] Stream ended, re-ensuring active tap for remaining subscribers...")
        ensureEngineTapActive()
    }
}
