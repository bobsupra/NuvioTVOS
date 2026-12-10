import AVFoundation
import Combine
import FluidAudio
import Foundation

/// Decoded playback audio: mono PCM, stamped on the source axis.
nonisolated struct PlaybackAudioChunk: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let sourceTime: Double
    /// True when this chunk does not follow the previous one (start, seek, gap).
    let discontinuity: Bool
}

// MARK: - Model

/// On-device Parakeet TDT-CTC 110M speech model store.
/// Downloaded into Caches/SpeechModels when generated subtitles are enabled or picked.
@MainActor
final class SpeechModelStore: ObservableObject {
    static let shared = SpeechModelStore()

    enum State: Equatable {
        case absent
        case downloading(Double)
        case ready
        case failed
    }

    @Published private(set) var state: State

    nonisolated static let version: AsrModelVersion = .tdtCtc110m

    nonisolated private static var folderName: String {
        AsrModels.defaultCacheDirectory(for: version).lastPathComponent
    }

    nonisolated static var cacheDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("SpeechModels", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    private var download: Task<Void, Never>?

    private init() {
        state = AsrModels.modelsExist(at: Self.cacheDirectory, version: Self.version) ? .ready : .absent
    }

    var statusText: String {
        switch state {
        case .absent:
            return L10n.string("action_off", fallback: "Off")
        case .downloading(let fraction):
            return "\(Int((fraction * 100).rounded()))%"
        case .ready:
            return L10n.string("tvos_settings_speech_model_ready", fallback: "Ready")
        case .failed:
            return L10n.string("tvos_settings_speech_model_failed", fallback: "Failed")
        }
    }

    var menuStatusText: String {
        switch state {
        case .ready:
            return L10n.string("player_generated_subs_ready", fallback: "On-Device")
        case .absent:
            return L10n.string("player_generated_subs_download", fallback: "Downloads ~230 MB")
        case .downloading(let fraction):
            return L10n.format("player_generated_subs_downloading", fallback: "Downloading %d%%", Int((fraction * 100).rounded()))
        case .failed:
            return L10n.string("player_generated_subs_failed", fallback: "Download failed — select to retry")
        }
    }

    /// Ensure the model is downloaded to disk. Safe to call repeatedly.
    func prepare() {
        if AsrModels.modelsExist(at: Self.cacheDirectory, version: Self.version) {
            state = .ready
            return
        }
        guard download == nil else { return }
        state = .downloading(0)
        download = Task {
            let report: @Sendable (Double) -> Void = { fraction in
                Task { @MainActor in
                    if case .downloading = SpeechModelStore.shared.state {
                        SpeechModelStore.shared.state = .downloading(fraction)
                    }
                }
            }
            do {
                try await AsrModels.download(to: Self.cacheDirectory, version: Self.version) { progress in
                    report(progress.fractionCompleted)
                }
                state = .ready
            } catch {
                print("[SpeechModelStore] Speech model download failed: \(error.localizedDescription)")
                state = .failed
                try? await Task.sleep(for: .seconds(30))
                download = nil
                if Self.isWanted {
                    prepare()
                }
                return
            }
            download = nil
        }
    }

    private static var isWanted: Bool {
        ProfileSettings.current.bool(forKey: SettingsKey.generatedSubtitlesFallback)
    }

    /// Load the model from disk; nil when absent or unloadable.
    /// Uses `loadLocal` rather than `load` so FluidAudio does not fetch an extra 115 MB CTC model.
    nonisolated static func load() async -> AsrModels? {
        try? AsrModels.loadLocal(from: cacheDirectory, version: version)
    }
}

// MARK: - Recognizer

/// Cuts playback audio into short overlapping windows and transcribes each.
nonisolated enum SpeechWordRecognizer {
    static let window = 4.0
    /// Audio on each side of a window that is decoded for context only; its
    /// words come from the neighbouring window.
    static let context = 0.75

    /// Transcribe `audio` until it ends or the task is cancelled, handing each
    /// window's words and the stretch they cover to `onWords`.
    static func run(
        models: AsrModels,
        audio: AsyncStream<PlaybackAudioChunk>,
        onWords: @escaping @Sendable ([SpokenWord], ClosedRange<Double>) async -> Void
    ) async {
        let asr = AsrManager()
        do {
            try await asr.loadModels(models)
        } catch {
            print("[SpeechWordRecognizer] Speech model failed to load: \(error.localizedDescription)")
            return
        }
        var currentSampleRate = 48_000.0
        var format = AVAudioFormat(standardFormatWithSampleRate: currentSampleRate, channels: 1)!
        var buffer = WindowBuffer(sampleRate: currentSampleRate)
        /// The last words reported, so words at a window seam aren't reported twice.
        var recent: [SpokenWord] = []

        func transcribe(_ cut: WindowBuffer.Cut) async {
            guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(cut.samples.count)),
                  let channel = pcm.floatChannelData?[0] else { return }
            pcm.frameLength = pcm.frameCapacity
            cut.samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
            var state = TdtDecoderState.make(decoderLayers: SpeechModelStore.version.decoderLayers)
            guard let result = try? await asr.transcribe(pcm, decoderState: &state),
                  let timings = result.tokenTimings else { return }
            let words = buildWordTimings(from: timings).compactMap { word -> SpokenWord? in
                let start = cut.start + word.startTime
                // A word before a pause carries the pause in its last token's duration:
                // end it on its letters, capped.
                let letters = timings.filter {
                    $0.startTime >= word.startTime && $0.endTime <= word.endTime && $0.token.contains(where: \.isLetter)
                }
                let spoken = letters.map(\.endTime).max() ?? word.endTime
                let end = cut.start + min(spoken, word.startTime + 0.2 + 0.09 * Double(word.word.filter(\.isLetter).count))
                guard cut.keeps.contains((start + end) / 2) else { return nil }
                let confidence = timings
                    .filter { $0.startTime >= word.startTime && $0.endTime <= word.endTime }
                    .map(\.confidence).min() ?? 0
                return SpokenWord(text: word.word, start: start, end: end, confidence: confidence)
            }
            let fresh = SpokenWordAlignment.droppingSeamRepeat(words, after: recent)
            recent = Array((recent + fresh).suffix(4))
            await onWords(fresh, cut.keeps)
        }

        for await chunk in audio {
            guard !Task.isCancelled else { break }
            let chunkRate = chunk.buffer.format.sampleRate
            if chunkRate > 0, chunkRate != currentSampleRate {
                if let rest = buffer.flush() { await transcribe(rest) }
                currentSampleRate = chunkRate
                format = AVAudioFormat(standardFormatWithSampleRate: currentSampleRate, channels: 1)!
                buffer = WindowBuffer(sampleRate: currentSampleRate)
                recent = []
            } else if chunk.discontinuity {
                if let rest = buffer.flush() { await transcribe(rest) }
                recent = []
            }
            guard let data = chunk.buffer.floatChannelData?[0], chunk.buffer.frameLength > 0 else { continue }
            buffer.append(
                UnsafeBufferPointer(start: data, count: Int(chunk.buffer.frameLength)),
                at: chunk.sourceTime,
                restart: chunk.discontinuity
            )
            while let cut = buffer.nextWindow(length: window, context: context) {
                await transcribe(cut)
            }
        }
        if !Task.isCancelled, let rest = buffer.flush() { await transcribe(rest) }
        await asr.cleanup()
    }
}

/// Mono samples waiting to be transcribed, and the window cutting. Pure.
nonisolated struct WindowBuffer {
    struct Cut {
        let samples: [Float]
        /// Source time of the first sample.
        let start: Double
        /// The stretch whose words this cut reports.
        let keeps: ClosedRange<Double>
    }

    let sampleRate: Double
    private(set) var samples: [Float] = []
    private(set) var start: Double = 0
    /// Words before this were reported by an earlier cut.
    private var reportedUntil: Double?

    init(sampleRate: Double) { self.sampleRate = sampleRate }

    mutating func append(_ new: UnsafeBufferPointer<Float>, at time: Double, restart: Bool) {
        if restart || samples.isEmpty {
            samples = []
            start = time
            reportedUntil = nil
        }
        samples.append(contentsOf: new)
    }

    /// The next full window, keeping `context` behind it for the one after.
    mutating func nextWindow(length: Double, context: Double) -> Cut? {
        let count = Int(length * sampleRate)
        guard samples.count >= count else { return nil }
        let end = start + length
        let keepFrom = reportedUntil ?? start
        let keepTo = end - context
        let cut = Cut(samples: Array(samples.prefix(count)), start: start, keeps: keepFrom...keepTo)
        reportedUntil = keepTo
        let drop = Int((keepTo - context - start) * sampleRate)
        samples.removeFirst(max(0, min(drop, samples.count)))
        start += Double(max(0, drop)) / sampleRate
        return cut
    }

    /// Whatever is left, reported to its end (before a jump to new audio).
    mutating func flush() -> Cut? {
        defer { samples = []; reportedUntil = nil }
        guard samples.count >= Int(sampleRate) else { return nil }
        let end = start + Double(samples.count) / sampleRate
        let keepFrom = reportedUntil ?? start
        guard end > keepFrom else { return nil }
        return Cut(samples: samples, start: start, keeps: keepFrom...end)
    }
}
