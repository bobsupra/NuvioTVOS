import AetherEngine
import AVFoundation
import Combine
import CoreML
import FluidAudio
import Foundation
import os

// MARK: - Model

/// On-device speech recognition model tier.
nonisolated enum SpeechModelQuality: String, CaseIterable, Sendable, Equatable {
    case standard = "standard"
    case highAccuracy = "highAccuracy"

    var asrVersion: AsrModelVersion {
        switch self {
        case .standard: return .tdtCtc110m
        case .highAccuracy: return .ultra
        }
    }

    var displayTitle: String {
        switch self {
        case .standard:
            return L10n.string("tvos_settings_speech_model_standard", fallback: "Standard (110M)")
        case .highAccuracy:
            return L10n.string("tvos_settings_speech_model_high_accuracy", fallback: "High Accuracy (Ultra)")
        }
    }

    var approxDownloadSizeLabel: String {
        switch self {
        case .standard: return "~230 MB"
        case .highAccuracy: return "~630 MB"
        }
    }

    @MainActor
    static var current: SpeechModelQuality {
        guard let raw = ProfileSettings.current.string(forKey: SettingsKey.generatedSubtitlesModelQuality),
              let quality = SpeechModelQuality(rawValue: raw) else {
            return .standard
        }
        return quality
    }
}

/// Sliding recognition window geometry: wider when native VOD lookahead provides 10 s lead.
nonisolated struct SpeechWindowConfig: Equatable, Sendable {
    let window: Double
    let context: Double
    let step: Double

    init(window: Double, context: Double, step: Double? = nil) {
        self.window = window
        self.context = context
        self.step = step ?? max(0.25, window - 2 * context)
    }

    static let realtime = SpeechWindowConfig(window: 4.0, context: 0.75, step: 1.5)
    static let lookahead = SpeechWindowConfig(window: 6.0, context: 1.0, step: 4.0)

    static func preferred(isNativeBackend: Bool, isLiveStream: Bool) -> SpeechWindowConfig {
        (isNativeBackend && !isLiveStream) ? .lookahead : .realtime
    }
}

/// On-device Parakeet speech model store (Standard 110M default, High Accuracy Ultra optional).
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

    @Published private(set) var quality: SpeechModelQuality
    @Published private(set) var state: State

    nonisolated static func cacheDirectory(for quality: SpeechModelQuality) -> URL {
        let folderName = AsrModels.defaultCacheDirectory(for: quality.asrVersion).lastPathComponent
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("SpeechModels", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    nonisolated static func isDownloaded(quality: SpeechModelQuality) -> Bool {
        AsrModels.modelsExist(
            at: cacheDirectory(for: quality),
            version: quality.asrVersion
        )
    }

    private var download: Task<Void, Never>?
    private let fetch: (URL, AsrModelVersion, @escaping ProgressHandler) async throws -> Void

    init(
        fetch: @escaping (URL, AsrModelVersion, @escaping ProgressHandler) async throws -> Void = { directory, version, progress in
            _ = try await AsrModels.download(to: directory, version: version, progressHandler: progress)
        }
    ) {
        self.fetch = fetch
        let initialQuality = SpeechModelQuality.current
        quality = initialQuality
        state = AsrModels.modelsExist(
            at: Self.cacheDirectory(for: initialQuality),
            version: initialQuality.asrVersion
        ) ? .ready : .absent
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
            return L10n.format("player_generated_subs_download_sized", fallback: "Downloads %@", quality.approxDownloadSizeLabel)
        case .downloading(let fraction):
            return L10n.format("player_generated_subs_downloading", fallback: "Downloading %d%%", Int((fraction * 100).rounded()))
        case .failed:
            return L10n.string("player_generated_subs_failed", fallback: "Download failed — select to retry")
        }
    }

    func setQuality(_ newQuality: SpeechModelQuality, prepareIfNeeded: Bool = false) {
        if quality != newQuality {
            download?.cancel()
            download = nil
            quality = newQuality
            state = AsrModels.modelsExist(
                at: Self.cacheDirectory(for: newQuality),
                version: newQuality.asrVersion
            ) ? .ready : .absent
        }
        if prepareIfNeeded {
            prepare()
        }
    }

    /// Ensure the active model is downloaded to disk. Safe to call repeatedly.
    func prepare() {
        let targetQuality = quality
        let targetDir = Self.cacheDirectory(for: targetQuality)
        let version = targetQuality.asrVersion
        if AsrModels.modelsExist(at: targetDir, version: version) {
            state = .ready
            return
        }
        // A failed download waits before retrying on its own; a new request retries now.
        if state == .failed {
            download?.cancel()
            download = nil
        }
        guard download == nil else { return }
        state = .downloading(0)
        download = Task {
            let report: @Sendable (Double) -> Void = { fraction in
                Task { @MainActor in
                    let store = SpeechModelStore.shared
                    guard store.quality == targetQuality else { return }
                    if case .downloading = store.state {
                        store.state = .downloading(fraction)
                    }
                }
            }
            do {
                try await fetch(targetDir, version) { progress in
                    report(progress.fractionCompleted)
                }
                guard !Task.isCancelled, self.quality == targetQuality else { return }
                state = .ready
            } catch {
                guard !Task.isCancelled, self.quality == targetQuality else { return }
                print("[SpeechModelStore] Speech model download failed: \(error.localizedDescription)")
                state = .failed
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, self.quality == targetQuality else { return }
                download = nil
                if Self.isWanted {
                    prepare()
                }
                return
            }
            if self.quality == targetQuality {
                download = nil
            }
        }
    }

    private static var isWanted: Bool {
        ProfileSettings.current.bool(forKey: SettingsKey.generatedSubtitlesFallback)
    }

    /// Load the model from disk; nil when absent or unloadable.
    /// Uses `loadLocal` rather than `load` so FluidAudio does not fetch an extra 115 MB CTC model.
    nonisolated static func load(quality: SpeechModelQuality) async -> AsrModels? {
        try? AsrModels.loadLocal(from: cacheDirectory(for: quality), version: quality.asrVersion)
    }
}

// MARK: - Cohere Speech Model (Sync by Non-English Audio)

/// Cohere Transcribe 2.0 Nano (Cohere Labs, Apache-2.0; Core ML INT8 conversion by
/// FluidInference), for Sync by Audio on audio in the languages it hears other than English
/// (`CohereSpeechLanguage`), where Apple's recognizer can't do it. It is downloaded into
/// Caches/SpeechModels only when Settings › Playback › AutoSubSync › Sync by Non-English Audio is
/// on, apart from the English model of Generated Subtitles.
@MainActor
final class CohereSpeechModelStore: ObservableObject {
    static let shared = CohereSpeechModelStore()
    nonisolated static let repo: Repo = .cohereTranscribe2NanoCoreml
    static let approxDownloadSizeLabel = "~510 MB"

    @Published private(set) var state: SpeechModelStore.State
    private var download: Task<Void, Never>?

    nonisolated static var cacheRoot: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("SpeechModels", isDirectory: true)
    }

    /// Where `ModelHub` puts the model: `cacheRoot/<repo folder>`.
    nonisolated static var modelDirectory: URL {
        cacheRoot.appendingPathComponent(repo.folderName, isDirectory: true)
    }

    nonisolated static var modelsExist: Bool {
        ModelNames.CohereTranscribe.requiredModelsNanoWithWordTimestamps.allSatisfy {
            FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent($0).path)
        }
    }

    private init() {
        state = Self.modelsExist ? .ready : .absent
    }

    static var isWanted: Bool {
        ProfileSettings.current.bool(forKey: SettingsKey.subtitleAutoSyncCohereSpeech)
    }

    var statusText: String {
        switch state {
        case .absent:
            return L10n.format("player_generated_subs_download_sized", fallback: "Downloads %@", Self.approxDownloadSizeLabel)
        case .downloading(let fraction):
            return L10n.format("player_generated_subs_downloading", fallback: "Downloading %d%%", Int((fraction * 100).rounded()))
        case .ready:
            return L10n.string("tvos_settings_speech_model_ready", fallback: "Ready")
        case .failed:
            return L10n.string("tvos_settings_speech_model_failed", fallback: "Failed")
        }
    }

    /// Ensure the model is on disk. Safe to call repeatedly.
    func prepare() {
        if Self.modelsExist {
            state = .ready
            return
        }
        guard download == nil else { return }
        state = .downloading(0)
        download = Task {
            let report: @Sendable (Double) -> Void = { fraction in
                Task { @MainActor in
                    let store = CohereSpeechModelStore.shared
                    if case .downloading = store.state {
                        store.state = .downloading(fraction)
                    }
                }
            }
            do {
                try await ModelHub.download(Self.repo, to: Self.cacheRoot) { progress in
                    report(progress.fractionCompleted)
                }
                guard !Task.isCancelled else { return }
                state = Self.modelsExist ? .ready : .failed
            } catch {
                guard !Task.isCancelled else { return }
                print("[CohereSpeechModelStore] Download failed: \(error.localizedDescription)")
                state = .failed
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                download = nil
                if Self.isWanted {
                    prepare()
                }
                return
            }
            download = nil
        }
    }

    /// Stops a download in progress; a model already on disk stays.
    func cancelDownload() {
        download?.cancel()
        download = nil
        if case .downloading = state {
            state = .absent
        }
    }

    /// Stops a download and deletes the model, giving its space back (the setting turned off).
    func removeModel() {
        cancelDownload()
        try? FileManager.default.removeItem(at: Self.modelDirectory)
        state = .absent
    }

    nonisolated static func load() async -> CoherePipeline.LoadedModels? {
        let directory = modelDirectory
        do {
            return try await CoherePipeline.loadModels(
                encoderDir: directory,
                decoderDir: directory,
                vocabDir: directory,
                model: .transcribe2Nano,
                // All on the CPU. On an Apple TV 4K (A15) the Neural Engine hears half a minute in
                // 0.7 s against 1.2 s, but holds about 550 MB more and takes a minute to get
                // ready the first time against 6 s. Subtitles line up the same.
                encoderComputeUnits: .cpuOnly,
                decoderComputeUnits: .cpuOnly,
                wordTimestamps: true,
                // FluidAudio puts the word timestamp heads on the GPU by default, and Core ML's
                // GPU compile of them aborts the app on tvOS 27.3 (MPSGraphPackage assertion).
                alignmentComputeUnits: .cpuOnly
            )
        } catch {
            print("[CohereSpeechModelStore] Load failed: \(error.localizedDescription)")
            return nil
        }
    }
}

/// Which audio Sync by Audio hears the speech of when it isn't English: the languages Cohere
/// Transcribe 2.0 Nano knows, most of which Apple's recognizer (`AppleSpeechRecognizer`) knows
/// too. English is left to Parakeet (word anchors and the English bridge).
enum CohereSpeechLanguage {
    static let heard: [CohereAsrConfig.Language] = CohereAsrConfig.Language.allCases.filter { $0 != .english }

    /// The language the first label that names one of `heard` names (a code such as `kor` or
    /// `zh`, or a name such as "Korean"); nil when none does.
    static func language(of labels: [String]) -> CohereAsrConfig.Language? {
        for label in labels {
            let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let match = heard.first(where: { SubtitleLanguagePreferences.matches(text, target: $0.englishName) }) {
                return match
            }
        }
        return nil
    }

    /// The locale to ask Apple's recognizer for (`AppleSpeechRecognizer.locale(for:)`): the
    /// track's own code when it names a region (`pt-PT`, `zh-TW`), otherwise the usual one.
    static func appleLocale(for language: CohereAsrConfig.Language, trackLanguage: String) -> String {
        let parts = trackLanguage.replacingOccurrences(of: "_", with: "-").split(separator: "-")
        if parts.count > 1, parts[0].lowercased() == language.rawValue {
            return parts.joined(separator: "-")
        }
        switch language {
        case .french: return "fr-FR"
        case .german: return "de-DE"
        case .spanish: return "es-ES"
        case .italian: return "it-IT"
        case .portuguese: return "pt-BR"
        case .japanese: return "ja-JP"
        case .chinese: return "zh-CN"
        case .korean: return "ko-KR"
        default: return language.rawValue
        }
    }

    /// The language Cohere hears in an audio track: the one its label or name gives, or the
    /// title's own language when neither gives one. nil for English and languages not in `heard`.
    static func inAudio(
        language: String,
        languageName: String,
        trackName: String,
        titleLanguage: String?
    ) -> CohereAsrConfig.Language? {
        switch AudioSyncLanguageRouter.classify(language: language, languageName: languageName, name: trackName) {
        case .english:
            return nil
        case .ultraEuropean(let code), .otherNonEnglish(let code):
            return self.language(of: [language, code])
        case .unknown:
            return self.language(of: [titleLanguage ?? ""])
        }
    }
}

/// Keeps Cohere from taking the app's last memory: tvOS closes an app that runs out of it, and
/// older Apple TVs have less. Without Cohere, Sync by Audio goes on by voice alone.
nonisolated enum CohereMemoryGuard {
    /// Free memory asked for before the model is loaded. During playback on an Apple TV 4K (3rd
    /// generation) the app's free memory fell by up to 500 MB while Cohere listened, the video's
    /// own ups and downs included; the rest is `neededToGoOnMB`.
    static let neededToLoadMB = 750
    /// With less than this left, the model is let go while it listens.
    static let neededToGoOnMB = 250

    /// How much more tvOS lets the app use, 0 once it is over its limit; nil in the simulator,
    /// which sets none.
    static var freeMB: Int? {
        #if targetEnvironment(simulator)
        return nil
        #else
        return Int(os_proc_available_memory() / 1_048_576)
        #endif
    }

    static func canLoad(freeMB: Int?) -> Bool {
        freeMB.map { $0 >= neededToLoadMB } ?? true
    }

    static func canGoOn(freeMB: Int?) -> Bool {
        freeMB.map { $0 >= neededToGoOnMB } ?? true
    }
}

// MARK: - Seek Filter & Control

/// Filters out queued pre-seek audio buffers after a user seek until post-seek audio arrives.
nonisolated struct SpeechSeekFilter: Equatable, Sendable {
    let targetSourceTime: Double
    let previousSourceTime: Double?
    let issuedAt: TimeInterval

    static let forwardLowerTolerance: Double = 2.0
    static let discontinuityLowerTolerance: Double = 12.0
    static let upperTolerance: Double = 15.0
    static let discontinuityFallbackAge: TimeInterval = 0.5
    static let expiryAge: TimeInterval = 1.5

    var isBackwardSeek: Bool {
        guard let previousSourceTime else { return false }
        return targetSourceTime < previousSourceTime - Self.forwardLowerTolerance
    }

    func shouldAccept(
        chunkStart: Double,
        chunkEnd: Double,
        discontinuity: Bool,
        now: TimeInterval
    ) -> Bool {
        guard chunkStart.isFinite, chunkEnd.isFinite else { return false }
        let age = now - issuedAt
        if age >= Self.expiryAge {
            return true
        }
        if discontinuity {
            if age >= Self.discontinuityFallbackAge {
                return true
            }
            return chunkEnd >= targetSourceTime - Self.discontinuityLowerTolerance
                && chunkStart <= targetSourceTime + Self.upperTolerance
        }
        if isBackwardSeek, let previousSourceTime,
           chunkStart >= previousSourceTime - Self.forwardLowerTolerance {
            return false
        }
        return chunkEnd >= targetSourceTime - Self.forwardLowerTolerance
            && chunkStart <= targetSourceTime + Self.upperTolerance
    }
}

/// Thread-safe handle for cancelling outdated recognition work on seeks or audio-track switches.
nonisolated final class SpeechRecognitionControl: @unchecked Sendable {
    private let lock = NSLock()
    private var _invalidationEpoch: UInt64 = 0
    private var onInvalidate: (@Sendable (SpeechSeekFilter?, UInt64) -> Void)?
    private var pendingFilter: SpeechSeekFilter?
    private var hasPendingInvalidation = false

    var invalidationEpoch: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _invalidationEpoch
    }

    func notifySeek(
        targetSourceTime: Double,
        previousSourceTime: Double? = nil,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let filter = SpeechSeekFilter(
            targetSourceTime: targetSourceTime,
            previousSourceTime: previousSourceTime,
            issuedAt: now
        )
        invalidate(filter: filter)
    }

    func invalidate(filter: SpeechSeekFilter? = nil) {
        lock.lock()
        _invalidationEpoch &+= 1
        let epoch = _invalidationEpoch
        let handler = onInvalidate
        if handler == nil {
            pendingFilter = filter
            hasPendingInvalidation = true
        }
        lock.unlock()
        handler?(filter, epoch)
    }

    func attach(
        _ handler: @escaping @Sendable (SpeechSeekFilter?, UInt64) -> Void
    ) -> (filter: SpeechSeekFilter?, epoch: UInt64) {
        lock.lock()
        onInvalidate = handler
        let initialFilter = hasPendingInvalidation ? pendingFilter : nil
        let epoch = _invalidationEpoch
        pendingFilter = nil
        hasPendingInvalidation = false
        lock.unlock()
        return (initialFilter, epoch)
    }

    func detach() {
        lock.lock()
        onInvalidate = nil
        lock.unlock()
    }
}

// MARK: - Recognizer

nonisolated struct RecognizedSpeechWindow: Sendable {
    let words: [SpokenWord]
    let leftContext: [SpokenWord]?
}

/// Cuts playback audio into short overlapping windows and transcribes each.
nonisolated enum SpeechWordRecognizer {
    static let window = SpeechWindowConfig.realtime.window
    /// Audio on each side of a window that is decoded for context only; its
    /// words come from the neighbouring window.
    static let context = SpeechWindowConfig.realtime.context

    /// Transcribe `audio` until it ends or the task is cancelled, handing each
    /// window's kept words, the stretch they cover, any decoded left-context words,
    /// and the active control epoch to `onWords`.
    static func run(
        models: AsrModels,
        audio: AsyncStream<AudioTapBuffer>,
        windowConfig: SpeechWindowConfig = .realtime,
        control: SpeechRecognitionControl? = nil,
        onWords: @escaping @Sendable ([SpokenWord], ClosedRange<Double>, [SpokenWord]?, UInt64) async -> Void
    ) async {
        let asr = AsrManager()
        do {
            try await asr.loadModels(models)
        } catch {
            print("[SpeechWordRecognizer] Speech model failed to load: \(error.localizedDescription)")
            return
        }
        let decoderLayers = models.version.decoderLayers
        let vadGate = SileroVadSpeechGate.bundled()
        await runPipeline(
            audio: audio,
            windowConfig: windowConfig,
            control: control,
            transcribeCut: { cut, sampleRate in
                guard !Task.isCancelled else { return nil }
                // Skip Parakeet on non-speech windows (silence, music, SFX) using Silero VAD v5.
                if let vadGate, !vadGate.containsSpeech(samples: cut.samples, sampleRate: sampleRate) {
                    return RecognizedSpeechWindow(words: [], leftContext: nil)
                }
                guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
                      let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(cut.samples.count)),
                      let channel = pcm.floatChannelData?[0] else { return nil }
                pcm.frameLength = pcm.frameCapacity
                cut.samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
                var state = TdtDecoderState.make(decoderLayers: decoderLayers)
                guard !Task.isCancelled else { return nil }
                guard let result = try? await asr.transcribe(pcm, decoderState: &state),
                      !Task.isCancelled,
                      let timings = result.tokenTimings else { return nil }
                var words = buildWordTimings(from: timings).map { word -> SpokenWord in
                    let start = cut.start + word.startTime
                    // A word before a pause carries the pause in its last token's duration:
                    // end it on its letters/digits, capped.
                    let letters = timings.filter {
                        $0.startTime >= word.startTime && $0.endTime <= word.endTime
                            && $0.token.contains(where: { $0.isLetter || $0.isNumber })
                    }
                    let spoken = letters.map(\.endTime).max() ?? word.endTime
                    let charCount = word.word.filter { $0.isLetter || $0.isNumber }.count
                    let end = cut.start + min(spoken, word.startTime + 0.2 + 0.09 * Double(charCount))
                    let confidence = timings
                        .filter { $0.startTime >= word.startTime && $0.endTime <= word.endTime }
                        .map(\.confidence).min() ?? 0
                    return SpokenWord(text: word.word, start: start, end: max(start, end), confidence: confidence)
                }
                for index in 0..<max(0, words.count - 1) {
                    let nextStart = words[index + 1].start
                    if words[index].end > nextStart, nextStart > words[index].start {
                        words[index] = SpokenWord(
                            text: words[index].text,
                            start: words[index].start,
                            end: max(words[index].start, nextStart - 0.005),
                            confidence: words[index].confidence
                        )
                    }
                }
                let hasLeftContext = cut.keeps.lowerBound > cut.start + 0.05
                let leftContext: [SpokenWord]? = hasLeftContext
                    ? words.filter { ($0.start + $0.end) / 2 <= cut.keeps.lowerBound }
                    : nil
                let kept = words.filter {
                    SpokenWordAlignment.owns(midpoint: ($0.start + $0.end) / 2, in: cut.keeps)
                }
                return RecognizedSpeechWindow(words: kept, leftContext: leftContext)
            },
            onWords: onWords
        )
        await asr.cleanup()
    }

    /// Audio cut for Cohere Transcribe 2.0 Nano: half-minute windows hear whole sentences,
    /// which its word timing needs; 2.5 s each side is context only.
    static let cohereWindow = SpeechWindowConfig(window: 30.0, context: 2.5, step: 25.0)

    /// Transcribe `audio` spoken in `language` with Cohere Transcribe 2.0 Nano, handing each
    /// window's kept words to `onWords` as `run` does.
    static func runCohere(
        models: CoherePipeline.LoadedModels,
        language: CohereAsrConfig.Language,
        audio: AsyncStream<AudioTapBuffer>,
        control: SpeechRecognitionControl? = nil,
        onWords: @escaping @Sendable ([SpokenWord], ClosedRange<Double>, [SpokenWord]?, UInt64) async -> Void
    ) async {
        let pipeline = CoherePipeline()
        await runPipeline(
            audio: audio,
            windowConfig: cohereWindow,
            control: control,
            transcribeCut: { cut, sampleRate in
                guard !Task.isCancelled,
                      let samples = resampledTo16k(cut.samples, sampleRate: sampleRate),
                      !Task.isCancelled else { return nil }
                guard let result = try? await pipeline.transcribeLong(
                    audio: samples,
                    models: models,
                    language: language,
                    skipSilentWindows: true
                ), !Task.isCancelled else { return nil }
                let words: [SpokenWord] = (result.wordTimings ?? []).compactMap { timing in
                    guard timing.word.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
                    return SpokenWord(
                        text: timing.word,
                        start: timing.startTime,
                        end: max(timing.startTime, timing.endTime),
                        confidence: 1
                    )
                }
                return recognizedWindow(words, in: cut)
            },
            onWords: onWords
        )
    }

    /// Audio cut for Apple's recognizer: 15 s windows time subtitles as well as 30 s ones and bring
    /// the words sooner.
    static let appleWindow = SpeechWindowConfig(window: 15.0, context: 2.0, step: 11.0)

    /// Windows in a row that may fail before `runApple` gives up.
    static let appleFailuresAllowed = 2

    /// Hears `audio` with Apple's recognizer (`transcribe`, `AppleSpeechRecognizer.words`), handing
    /// each window's kept words to `onWords` as `run` does. Returns false when it keeps failing, so
    /// that another model can take over; true when the audio ended or the task was cancelled.
    static func runApple(
        audio: AsyncStream<AudioTapBuffer>,
        control: SpeechRecognitionControl? = nil,
        transcribe: @escaping @Sendable ([Float], Double) async throws -> [SpokenWord],
        onWords: @escaping @Sendable ([SpokenWord], ClosedRange<Double>, [SpokenWord]?, UInt64) async -> Void
    ) async -> Bool {
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let (gaveUp, giveUp) = AsyncStream.makeStream(of: Void.self)
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await runPipeline(
                    audio: audio,
                    windowConfig: appleWindow,
                    control: control,
                    transcribeCut: { cut, sampleRate in
                        let heard: [SpokenWord]
                        do {
                            heard = try await transcribe(cut.samples, sampleRate)
                        } catch {
                            // A seek cancels the window being heard: that is no failure.
                            guard !Task.isCancelled else { return nil }
                            print("[SpeechWordRecognizer] Apple's recognizer failed: \(error.localizedDescription)")
                            let inARow = failures.withLock { $0 += 1; return $0 }
                            if inARow >= appleFailuresAllowed { giveUp.yield() }
                            return nil
                        }
                        guard !Task.isCancelled else { return nil }
                        failures.withLock { $0 = 0 }
                        return recognizedWindow(heard, in: cut)
                    },
                    onWords: onWords
                )
                return true
            }
            group.addTask {
                for await _ in gaveUp { return false }
                return true
            }
            let finished = await group.next() ?? true
            group.cancelAll()
            return finished
        }
    }

    /// Words timed from the start of `cut`, placed in the video: the ones this window reports and
    /// the ones heard in its left context.
    private static func recognizedWindow(_ words: [SpokenWord], in cut: WindowBuffer.Cut) -> RecognizedSpeechWindow {
        let placed = words.map {
            SpokenWord(text: $0.text, start: cut.start + $0.start, end: cut.start + $0.end, confidence: $0.confidence)
        }
        let hasLeftContext = cut.keeps.lowerBound > cut.start + 0.05
        return RecognizedSpeechWindow(
            words: placed.filter { SpokenWordAlignment.owns(midpoint: ($0.start + $0.end) / 2, in: cut.keeps) },
            leftContext: hasLeftContext
                ? placed.filter { ($0.start + $0.end) / 2 <= cut.keeps.lowerBound }
                : nil)
    }

    /// Mono samples at `sampleRate` as the 16 kHz mono Cohere expects.
    static func resampledTo16k(_ samples: [Float], sampleRate: Double) -> [Float]? {
        if sampleRate == 16_000 { return samples }
        guard !samples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = pcm.floatChannelData?[0] else { return nil }
        pcm.frameLength = pcm.frameCapacity
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        return try? AudioConverter().resampleBuffer(pcm)
    }

    static func runPipeline(
        audio: AsyncStream<AudioTapBuffer>,
        windowConfig: SpeechWindowConfig = .realtime,
        control: SpeechRecognitionControl? = nil,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        transcribeCut: @escaping @Sendable (WindowBuffer.Cut, Double) async -> RecognizedSpeechWindow?,
        onWords: @escaping @Sendable ([SpokenWord], ClosedRange<Double>, [SpokenWord]?, UInt64) async -> Void
    ) async {
        let coordinator = PipelineCoordinator(windowConfig: windowConfig)
        if let control {
            let initial = control.attach { filter, epoch in
                coordinator.invalidate(filter: filter, controlEpoch: epoch)
            }
            coordinator.applyInitial(filter: initial.filter, controlEpoch: initial.epoch)
        }
        defer {
            control?.detach()
            coordinator.stop()
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask(priority: .utility) {
                for await chunk in audio {
                    guard !Task.isCancelled else { break }
                    coordinator.ingest(chunk, now: now())
                }
                if Task.isCancelled {
                    coordinator.stop()
                } else {
                    coordinator.finishInput()
                }
            }
            group.addTask(priority: .utility) {
                while !Task.isCancelled, let item = await coordinator.nextWorkItem() {
                    let cutTask = Task(priority: .utility) {
                        guard !Task.isCancelled else { return }
                        guard let recognized = await transcribeCut(item.cut, item.sampleRate) else { return }
                        guard !Task.isCancelled, coordinator.isCurrent(epoch: item.epoch) else { return }
                        await onWords(recognized.words, item.cut.keeps, recognized.leftContext, item.controlEpoch)
                    }
                    coordinator.registerActiveTask(cutTask, forEpoch: item.epoch)
                    await cutTask.value
                    coordinator.clearActiveTask(cutTask)
                }
            }
        }
    }
}

private final class PipelineCoordinator: @unchecked Sendable {
    struct WorkItem {
        let epoch: UInt64
        let controlEpoch: UInt64
        let cut: WindowBuffer.Cut
        let sampleRate: Double
    }

    static let maxPendingCuts = 8
    /// The longest forward jump in the tap's timeline that is filled with silence instead of
    /// starting the window over (see `WindowBuffer.bridgeGap`).
    static let maxBridgedGap = 1.0

    private let lock = NSLock()
    private let windowConfig: SpeechWindowConfig
    private var epoch: UInt64 = 0
    private var controlEpoch: UInt64 = 0
    private var currentSampleRate: Double = 48_000.0
    private var buffer = WindowBuffer(sampleRate: 48_000.0)
    private var seekFilter: SpeechSeekFilter?
    private var hasAudioInCurrentEpoch = false
    private var pending: [WorkItem] = []
    private var activeTask: Task<Void, Never>?
    private var isInputFinished = false
    private var isStopped = false
    private var waiter: CheckedContinuation<WorkItem?, Never>?

    init(windowConfig: SpeechWindowConfig = .realtime) {
        self.windowConfig = windowConfig
    }

    func applyInitial(filter: SpeechSeekFilter?, controlEpoch: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard controlEpoch > self.controlEpoch else { return }
        self.controlEpoch = controlEpoch
        self.seekFilter = filter
    }

    func invalidate(filter: SpeechSeekFilter?, controlEpoch: UInt64) {
        lock.lock()
        epoch &+= 1
        self.controlEpoch = controlEpoch
        seekFilter = filter
        buffer = WindowBuffer(sampleRate: currentSampleRate)
        hasAudioInCurrentEpoch = false
        pending.removeAll(keepingCapacity: true)
        let taskToCancel = activeTask
        activeTask = nil
        lock.unlock()

        taskToCancel?.cancel()
    }

    func ingest(_ chunk: AudioTapBuffer, now: TimeInterval) {
        guard let data = chunk.buffer.floatChannelData?[0], chunk.buffer.frameLength > 0 else { return }
        let chunkRate = chunk.buffer.format.sampleRate > 0 ? chunk.buffer.format.sampleRate : 0

        lock.lock()
        if isStopped {
            lock.unlock()
            return
        }
        let effectiveRate = chunkRate > 0 ? chunkRate : currentSampleRate
        let chunkEnd = chunk.sourceTime + Double(chunk.buffer.frameLength) / effectiveRate
        var seekJustSatisfied = false
        if let filter = seekFilter {
            guard filter.shouldAccept(
                chunkStart: chunk.sourceTime,
                chunkEnd: chunkEnd,
                discontinuity: chunk.discontinuity,
                now: now
            ) else {
                lock.unlock()
                return
            }
            seekFilter = nil
            seekJustSatisfied = true
        }

        let rateChanged = chunkRate > 0 && chunkRate != currentSampleRate
        var timelineGap = buffer.hasTimelineGap(at: chunk.sourceTime)
        if timelineGap, !chunk.discontinuity, !rateChanged,
           buffer.bridgeGap(to: chunk.sourceTime, upTo: Self.maxBridgedGap) {
            timelineGap = false
        }
        let isDiscontinuity = chunk.discontinuity || timelineGap

        var taskToCancel: Task<Void, Never>?
        if isDiscontinuity && hasAudioInCurrentEpoch {
            // Unnotified seek/discontinuity: drop stale pre-jump work instead of flushing it.
            epoch &+= 1
            pending.removeAll(keepingCapacity: true)
            taskToCancel = activeTask
            activeTask = nil
            if rateChanged {
                currentSampleRate = chunkRate
            }
            buffer = WindowBuffer(sampleRate: currentSampleRate)
        } else if rateChanged {
            if let rest = buffer.flush() {
                enqueueWorkItemLocked(rest, sampleRate: currentSampleRate)
            }
            currentSampleRate = chunkRate
            buffer = WindowBuffer(sampleRate: currentSampleRate)
        }

        let restart = isDiscontinuity || seekJustSatisfied || !hasAudioInCurrentEpoch
        buffer.append(
            UnsafeBufferPointer(start: data, count: Int(chunk.buffer.frameLength)),
            at: chunk.sourceTime,
            restart: restart
        )
        hasAudioInCurrentEpoch = true

        while let cut = buffer.nextWindow(
            length: windowConfig.window,
            context: windowConfig.context,
            step: windowConfig.step
        ) {
            enqueueWorkItemLocked(cut, sampleRate: currentSampleRate)
        }

        let cont = !pending.isEmpty ? waiter : nil
        var resumeItem: WorkItem?
        if cont != nil {
            waiter = nil
            resumeItem = pending.removeFirst()
        }
        lock.unlock()

        taskToCancel?.cancel()
        cont?.resume(returning: resumeItem)
    }

    private func enqueueWorkItemLocked(_ cut: WindowBuffer.Cut, sampleRate: Double) {
        pending.append(WorkItem(epoch: epoch, controlEpoch: controlEpoch, cut: cut, sampleRate: sampleRate))
        if pending.count > Self.maxPendingCuts {
            pending.removeFirst(pending.count - Self.maxPendingCuts)
        }
    }

    func finishInput() {
        lock.lock()
        if !isStopped && seekFilter == nil {
            if let rest = buffer.flush() {
                enqueueWorkItemLocked(rest, sampleRate: currentSampleRate)
            }
        }
        isInputFinished = true
        let cont = waiter
        var resumeItem: WorkItem?
        if cont != nil {
            waiter = nil
            resumeItem = (!isStopped && !pending.isEmpty) ? pending.removeFirst() : nil
        }
        lock.unlock()

        cont?.resume(returning: resumeItem)
    }

    func stop() {
        lock.lock()
        isStopped = true
        epoch &+= 1
        pending.removeAll()
        let taskToCancel = activeTask
        activeTask = nil
        let cont = waiter
        waiter = nil
        lock.unlock()

        taskToCancel?.cancel()
        cont?.resume(returning: nil)
    }

    func nextWorkItem() async -> WorkItem? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<WorkItem?, Never>) in
                var immediate: (Bool, WorkItem?)?
                lock.lock()
                if !pending.isEmpty {
                    immediate = (true, pending.removeFirst())
                } else if isStopped || isInputFinished {
                    immediate = (true, nil)
                } else {
                    waiter = cont
                }
                lock.unlock()
                if let (_, item) = immediate {
                    cont.resume(returning: item)
                }
            }
        } onCancel: {
            self.stop()
        }
    }

    func registerActiveTask(_ task: Task<Void, Never>, forEpoch itemEpoch: UInt64) {
        lock.lock()
        let stale = isStopped || itemEpoch != epoch
        if !stale {
            activeTask = task
        }
        lock.unlock()

        if stale {
            task.cancel()
        }
    }

    func clearActiveTask(_ task: Task<Void, Never>) {
        lock.lock()
        if activeTask == task {
            activeTask = nil
        }
        lock.unlock()
    }

    func isCurrent(epoch itemEpoch: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !isStopped && itemEpoch == epoch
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

    var expectedNextTime: Double? {
        guard !samples.isEmpty else { return nil }
        return start + Double(samples.count) / sampleRate
    }

    func hasTimelineGap(at time: Double, tolerance: Double = 0.25) -> Bool {
        guard let expected = expectedNextTime, time.isFinite else { return false }
        return abs(time - expected) > tolerance
    }

    /// Fills a short forward jump in the timeline with silence so the audio after it keeps its
    /// place. Some sources skip a little now and then (a FLAC track through the software decoder
    /// jumps 0.256 s every 20.7 s); starting over there never left a 30 s window whole.
    mutating func bridgeGap(to time: Double, upTo maximum: Double) -> Bool {
        guard let expected = expectedNextTime, time.isFinite else { return false }
        let gap = time - expected
        guard gap > 0, gap <= maximum else { return false }
        samples.append(contentsOf: repeatElement(Float(0), count: Int((gap * sampleRate).rounded())))
        return true
    }

    mutating func append(_ new: UnsafeBufferPointer<Float>, at time: Double, restart: Bool) {
        if restart || samples.isEmpty {
            samples = []
            start = time
            reportedUntil = nil
        }
        samples.append(contentsOf: new)
    }

    /// The next full window, keeping `context` behind it for the one after.
    mutating func nextWindow(length: Double, context: Double, step: Double? = nil) -> Cut? {
        let count = Int(length * sampleRate)
        guard samples.count >= count else { return nil }
        let end = start + length
        let keepFrom = reportedUntil ?? start
        let keepTo = end - context
        let cut = Cut(samples: Array(samples.prefix(count)), start: start, keeps: keepFrom...keepTo)
        reportedUntil = keepTo
        let maxStep = max(0.25, length - 2 * context)
        let effectiveStep = min(max(step ?? maxStep, 0.25), maxStep)
        let drop = max(1, min(Int((effectiveStep * sampleRate).rounded()), samples.count))
        samples.removeFirst(drop)
        start += Double(drop) / sampleRate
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
