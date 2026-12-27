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
        /// Listens along to whatever the others need.
        let yieldsToOthers: Bool
        let leadSeconds: Double?
    }

    private final class BroadcastState: @unchecked Sendable {
        private let lock = NSLock()
        private var generation: UInt64 = 0
        private var continuations: [UUID: AsyncStream<AudioTapBuffer>.Continuation] = [:]

        func setGeneration(_ generation: UInt64) {
            lock.lock()
            self.generation = generation
            lock.unlock()
        }

        func addSubscriber(id: UUID, continuation: AsyncStream<AudioTapBuffer>.Continuation) {
            lock.lock()
            continuations[id] = continuation
            lock.unlock()
        }

        func removeSubscriber(id: UUID) {
            lock.lock()
            continuations.removeValue(forKey: id)
            lock.unlock()
        }

        func removeAllSubscribers() {
            lock.lock()
            continuations.removeAll()
            lock.unlock()
        }

        func broadcast(_ buffer: AudioTapBuffer, generation: UInt64) {
            lock.lock()
            guard self.generation == generation else {
                lock.unlock()
                return
            }
            let targets = Array(continuations.values)
            lock.unlock()

            // Every subscriber reads the same buffer, on its own thread. AVAudioPCMBuffer fills its
            // channel pointers on the first read, and a second reader at that moment gets an empty
            // one and crashes copying from it. Filled here, they are only read from then on.
            _ = buffer.buffer.floatChannelData

            for continuation in targets {
                continuation.yield(buffer)
            }
        }
    }

    private weak var engine: AetherEngine?
    private var subscribers: [UUID: Subscriber] = [:]
    private let broadcastState = BroadcastState()
    private var consumerTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var activeTapChannels: AudioTapChannels?
    private var activeLeadSeconds: Double?
    /// Identifies the current consumer task. `installAudioTap()` finishes the previous tap's
    /// stream, so a replaced consumer still reaches its end handler; it must not tear down
    /// or reinstall the tap that replaced it. Nor may its buffers reach subscribers: one can
    /// already be in flight when the tap is replaced (see `broadcast`).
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

    var resolvedChannels: AudioTapChannels {
        let deciding = subscribers.values.filter { !$0.yieldsToOthers }
        return (deciding.isEmpty ? Array(subscribers.values) : deciding)
            .contains(where: { $0.preferredChannels == .downmix }) ? .downmix : .dialogue
    }
    
    /// Nobody needs the sound at the playhead.
    var isOnlyListenedAlong: Bool { !subscribers.isEmpty && subscribers.values.allSatisfy(\.yieldsToOthers) }

    /// How far ahead of the picture the sound is wanted. Speech and music are followed at the
    /// playhead, so nobody else's wish counts while they are.
    var resolvedLeadSeconds: Double? {
        guard subscribers.values.allSatisfy(\.yieldsToOthers) else { return nil }
        return subscribers.values.compactMap(\.leadSeconds).max()
    }

    /// Adds a subscriber and returns an AsyncStream of AudioTapBuffers with source PTS timestamps.
    /// One that `yieldsToOthers` has no say in the channels, and doesn't cost the others anything:
    /// the first of them still hears the sound from the playhead on, not from where the tap got to.
    /// Alone, it may have the sound `leadSeconds` ahead, as far as the video is loaded.
    func subscribe(
        preferredChannels: AudioTapChannels = .downmix,
        bufferingCapacity: Int = 50,
        yieldsToOthers: Bool = false,
        leadSeconds: Double? = nil
    ) -> (id: UUID, stream: AsyncStream<AudioTapBuffer>) {
        let id = UUID()
        print("[AudioTapBroker] New subscriber \(id) added (total: \(subscribers.count + 1))")
        let (stream, continuation) = AsyncStream.makeStream(
            of: AudioTapBuffer.self,
            bufferingPolicy: .bufferingNewest(max(1, bufferingCapacity))
        )
        let startsOver = !yieldsToOthers && isOnlyListenedAlong
        subscribers[id] = Subscriber(
            continuation: continuation,
            preferredChannels: preferredChannels,
            yieldsToOthers: yieldsToOthers,
            leadSeconds: leadSeconds
        )
        broadcastState.addSubscriber(id: id, continuation: continuation)
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.unsubscribe(id: id)
            }
        }
        let targetChannels = resolvedChannels
        if consumerTask != nil, startsOver || activeTapChannels != targetChannels {
            teardownEngineTap()
        }
        ensureEngineTapActive()
        return (id, stream)
    }
    
    /// Unsubscribes a subscriber. If no subscribers remain, tears down the engine tap.
    func unsubscribe(id: UUID) {
        guard let subscriber = subscribers.removeValue(forKey: id) else { return }
        broadcastState.removeSubscriber(id: id)
        print("[AudioTapBroker] Unsubscribed \(id) (remaining: \(subscribers.count))")
        subscriber.continuation.finish()
        if subscribers.isEmpty {
            teardownEngineTap()
        } else if consumerTask != nil, activeTapChannels != resolvedChannels || activeLeadSeconds != resolvedLeadSeconds {
            teardownEngineTap()
            ensureEngineTapActive()
        }
    }
    
    /// Teardown all subscribers and release the engine tap.
    func teardown() {
        print("[AudioTapBroker] Teardown all subscribers")
        broadcastState.removeAllSubscribers()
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
        let leadSeconds = resolvedLeadSeconds
        let engineStream = engine.installAudioTap(channels: channels, leadSeconds: leadSeconds)
        guard engine.audioTapHasDeliverySource else {
            print("[AudioTapBroker] ⚠️ engine.installAudioTap: audioTapHasDeliverySource is false (no active audio pipeline)")
            scheduleRetryIfNeeded()
            return
        }
        activeTapChannels = channels
        activeLeadSeconds = leadSeconds
        print("[AudioTapBroker] ✅ Installed audio tap on AetherEngine (channels: \(channels), live delivery source: true)")
        
        consumerGeneration &+= 1
        let generation = consumerGeneration
        broadcastState.setGeneration(generation)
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
                self?.broadcast(buffer: stamped, generation: generation)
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
        broadcastState.setGeneration(consumerGeneration)
        retryTask?.cancel()
        retryTask = nil
        consumerTask?.cancel()
        consumerTask = nil
        activeTapChannels = nil
        activeLeadSeconds = nil
        engine?.removeAudioTap()
    }
    
    /// Broadcasts directly off the consumer's utility task without hopping to `@MainActor`.
    /// The lock-protected generation guard ensures a replaced consumer's in-flight buffer
    /// cannot reach current subscribers after `updateEngine` or `teardownEngineTap`.
    nonisolated func broadcast(buffer: AudioTapBuffer, generation: UInt64) {
        broadcastState.broadcast(buffer, generation: generation)
    }
    
    private func handleEngineStreamEnded(generation: UInt64) {
        // A torn-down or replaced consumer: the current tap, if any, is not this one's.
        guard generation == consumerGeneration else { return }
        consumerTask = nil
        activeTapChannels = nil
        activeLeadSeconds = nil
        guard !subscribers.isEmpty else { return }
        print("[AudioTapBroker] Stream ended, re-ensuring active tap for remaining subscribers...")
        ensureEngineTapActive()
    }
}
