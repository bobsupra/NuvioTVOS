import Foundation
import AetherEngine
import FluidAudio
import UIKit

/// What hears speech that isn't English for Sync by Audio.
enum SpeechTimingModel: String, Equatable, Sendable {
    /// `AppleSpeechRecognizer`: first choice, where the Apple TV has it for the language.
    case apple = "Apple Speech"
    /// Cohere Transcribe 2.0 Nano: older Apple TVs, tvOS before 26, languages Apple lacks, and
    /// whenever Apple's recognizer fails.
    case cohere = "Cohere Nano"
}

/// What Sync by Audio is doing, for the AutoSubSync tab.
struct AudioSyncStatus: Equatable {
    enum Phase: Equatable {
        case reading
        case listening
        case following
        case stopped(String)
    }

    struct Change: Equatable {
        /// Where in the video (subtitle clock) the delay changed.
        var at: Double
        var shift: Double
    }

    var phase: Phase
    /// The add-on subtitle it runs for.
    var subtitleURL: String
    /// The external subtitle file that was selected when the run started.
    var loadedURL: String? = nil
    /// The absolute delay before audio sync changed it.
    var originalDelayMs: Int? = nil
    /// The latest absolute delay actually applied by audio sync.
    var syncedDelayMs: Int? = nil
    /// Whether the captured pre-sync delay is currently selected.
    var isOriginalTimingSelected = false
    var lines = 0
    /// Seconds of audio heard in the last window.
    var heard: Double = 0
    var last: AudioSyncEstimate?
    var estimates = 0
    var applied: Double?
    var isProvisional = false
    var scale: Double = 1.0
    var isAutoFallback = false
    var usesSileroVad = false
    var candidatesTried = 0
    var candidatesTotal = 0
    var asrActive = false
    var asrWordsHeard = 0
    var asrMatchedByWords = false
    var asrUsedBridge = false
    var asrUsesLiveGeneratedBridge = false
    var asrUltraTimingLanguage: String? = nil
    /// The model hearing speech that isn't English, and its language (nil: Parakeet or none).
    var asrSpeechModel: SpeechTimingModel?
    var asrSpeechLanguage: String?
    /// The speech model is downloading, so word timing waits.
    var asrModelNote: String?
    /// A change waiting for a moment without a line on screen.
    var pending: Double?
    var changes: [Change] = []
    var note: String?

    var isRunning: Bool {
        if case .stopped = phase { return false }
        return true
    }
}

/// The audio heard during one playback, as Silero VAD v5 speech probabilities (0…1) when bundled,
/// falling back to 300–3400 Hz speech-band energy (dB) otherwise.
actor AudioSyncListener {
    private var meter = SpeechLevelMeter()
    private var vadMeter: SileroVadMeter? = SileroVadWeights.bundled().map { SileroVadMeter(weights: $0) }
    private var timeline = SpeechLevelTimeline()
    private(set) var lastBufferUptime: TimeInterval = 0

    var isUsingSileroVad: Bool { vadMeter != nil }
    var heardFrameCount: Int { timeline.heardFrames }

    func take(_ tap: AudioTapBuffer) {
        lastBufferUptime = ProcessInfo.processInfo.systemUptime
        let pcm = tap.buffer
        guard let channel = pcm.floatChannelData?[0], pcm.frameLength > 0 else { return }
        let pointer = UnsafeBufferPointer(start: channel, count: Int(pcm.frameLength))
        if let vadMeter {
            if pcm.format.sampleRate > 0 {
                vadMeter.updateSampleRate(pcm.format.sampleRate)
            }
            let frames = vadMeter.add(pointer, at: tap.sourceTime, discontinuity: tap.discontinuity)
            for frame in frames { timeline.set(frame.probability, at: frame.frame) }
            return
        }
        if pcm.format.sampleRate > 0, meter.sampleRate != pcm.format.sampleRate {
            meter = SpeechLevelMeter(sampleRate: pcm.format.sampleRate)
        }
        let frames = meter.add(pointer, at: tap.sourceTime, discontinuity: tap.discontinuity)
        for frame in frames { timeline.set(frame.level, at: frame.frame) }
    }

    /// The audio around the playhead against the lines: seconds heard there, and the estimate
    /// once there is enough. `centerShift` keeps the ±60 s search locked when drift is large.
    func estimate(around playhead: Double, lines: [ClosedRange<Double>], centerShift: Double = 0) -> (heard: Double, estimate: AudioSyncEstimate?) {
        let fps = Double(AudioSubtitleSync.framesPerSecond)
        let first = max(0, Int(((playhead - AudioSubtitleSync.windowBefore) * fps).rounded(.down)))
        let last = max(first, Int(((playhead + AudioSubtitleSync.windowAfter) * fps).rounded(.up)))
        let levels = timeline.levels(from: first, count: last - first)
        let heard = Double(levels.filter { !$0.isNaN }.count) / fps
        guard heard >= AudioSubtitleSync.provisionalMinHeard else { return (heard, nil) }
        return (heard, AudioSubtitleSync.estimate(
            levels: levels,
            firstFrame: first,
            lines: lines,
            centerShift: centerShift,
            allowScaleSearch: heard >= AudioSubtitleSync.minHeard,
            isProbability: vadMeter != nil))
    }
}

/// One Sync by Audio run.
@MainActor
final class AudioSyncRun {
    struct PendingRetime {
        var mapping: SubtitleSyncMapping
        var estimate: AudioSyncEstimate
        var since: TimeInterval
    }

    let subtitleURL: String
    /// The file the engine shows (the add-on subtitle or its AutoSubSync/retimed copy).
    var loadedURL: String
    let language: String?
    let generation: UInt64
    let listener: AudioSyncListener
    var rawText: String?
    var format: SubtitleTextFormat?
    /// Un-retimed cues matching `rawText`, so refined retimes never double-scale.
    var originalCues: [SubtitleTimingCue]?
    /// Mapping already baked into `loadedURL` relative to `rawText`.
    var appliedMapping = SubtitleSyncMapping.identity
    var lines: [ClosedRange<Double>] = []
    var shown: [ClosedRange<Double>] = []
    var tracker = AudioShiftTracker()
    var driftTracker = AudioDriftTracker()
    var driftResidualExceeds = false
    var didAnnounceDrift = false
    var jumpGuard = AudioJumpGuard()
    /// The delay as Sync by Audio left it: anything else means it was changed by hand.
    var expectedDelayMs: Int
    var lastSavedDelayMs: Int
    var pending: Double?
    var pendingScale: Double = 1.0
    var pendingIsProvisional = false
    var pendingAnchorTime: Double?
    var pendingStandout: Double = 8.0
    var pendingFromASR = false
    var pendingSince: TimeInterval = 0
    var pendingRetime: PendingRetime?
    var subscription: UUID?
    var subscribedAt: TimeInterval = 0
    var startedAt: TimeInterval = 0
    var lockedAt: TimeInterval?
    var didReportUnmatched = false
    let isAutoFallback: Bool
    let allowCandidatePool: Bool
    var candidatePool: [NuvioSubtitle] = []
    var candidateIndex = 0
    var unsureEstimates = 0
    var isCheckingCandidates = false
    var asrControl: SpeechRecognitionControl?
    var asrTask: Task<Void, Never>?
    var asrSubscription: UUID?
    var asrWords = SpokenWordStore()
    var asrMatcher: WordAnchorMatcher?
    var asrEnglishRefCues: [SubtitleTimingCue]?
    var asrTargetCues: [SubtitleTimingCue]?
    var asrIsBridged = false
    var asrUsesLiveGeneratedBridge = false
    /// The speech isn't English and is lined up by its timing (`SpeechTimingModel`).
    var asrByTiming = false
    var asrTimingModel: SpeechTimingModel?
    /// The heard speech has set the shift, or won't: its model is let go for good.
    var asrDone = false
    /// Waits for tvOS' memory warning while speech that isn't English is heard.
    var asrMemoryWatch: Task<Void, Never>?
    /// All the audio heard when the speech model started, in seconds.
    var asrHeardFrom: Double?
    var consumer: Task<Void, Never>?
    var control: Task<Void, Never>?
    var nextEstimateAt: TimeInterval = 0
    var nextQuietCheckAt: TimeInterval = 0
    var lastEstimateHeardFrames = 0
    var lastEstimatePlayhead: Double = -.infinity

    init(
        subtitleURL: String,
        loadedURL: String,
        language: String? = nil,
        generation: UInt64,
        listener: AudioSyncListener,
        delayMs: Int,
        isAutoFallback: Bool = false,
        allowCandidatePool: Bool = false
    ) {
        self.subtitleURL = subtitleURL
        self.loadedURL = loadedURL
        self.language = language
        self.generation = generation
        self.listener = listener
        expectedDelayMs = delayMs
        lastSavedDelayMs = delayMs
        self.isAutoFallback = isAutoFallback
        self.allowCandidatePool = allowCandidatePool
        startedAt = ProcessInfo.processInfo.systemUptime
    }
}

/// Sync by Audio: lines the playing add-on subtitle up with the speech in the
/// soundtrack and keeps following it, through AetherEngine's audio tap.
extension PlayerViewModel {
    var isAudioSyncRunning: Bool { audioSyncRun != nil }

    var selectedAudioSyncExternalSubtitleURL: String? {
        aetherController?.subtitleTracks.first(where: {
            $0.selected && !$0.externalFilename.isEmpty
        })?.externalFilename
    }

    /// A completed audio sync can be restored only while its source and selected delay are
    /// still the ones it captured. This remains available after the listener stops.
    var audioSyncTimingStatusForCurrentSubtitle: AudioSyncStatus? {
        guard let audioSyncStatus,
              activeEngineKind == .aether,
              audioSyncStatus.subtitleURL == activeAddonSubtitle?.url,
              audioSyncStatus.applied != nil,
              let loadedURL = audioSyncStatus.loadedURL,
              let originalDelayMs = audioSyncStatus.originalDelayMs,
              let syncedDelayMs = audioSyncStatus.syncedDelayMs else {
            return nil
        }
        guard selectedAudioSyncExternalSubtitleURL == loadedURL
                || (selectedAudioSyncExternalSubtitleURL == nil && loadedURL == audioSyncStatus.subtitleURL),
              subtitleDelayMs == (audioSyncStatus.isOriginalTimingSelected ? originalDelayMs : syncedDelayMs) else {
            return nil
        }
        return audioSyncStatus
    }

    /// Switches between the captured original delay and the latest delay audio sync applied.
    func toggleAudioSyncTiming() {
        guard let status = audioSyncTimingStatusForCurrentSubtitle,
              let originalDelayMs = status.originalDelayMs,
              let syncedDelayMs = status.syncedDelayMs,
              originalDelayMs != syncedDelayMs else { return }

        let selectingOriginal = !status.isOriginalTimingSelected
        let targetDelayMs = selectingOriginal ? originalDelayMs : syncedDelayMs
        if let run = audioSyncRun {
            guard run.subtitleURL == status.subtitleURL, run.loadedURL == status.loadedURL else { return }
            // The next listener tick must treat this as an intentional timing selection.
            run.expectedDelayMs = targetDelayMs
        }

        audioSyncStatus?.isOriginalTimingSelected = selectingOriginal
        setSubtitleDelayMs(targetDelayMs, fromAudioSync: true)
        if selectingOriginal {
            clearSavedAudioSyncDelay(for: status.subtitleURL)
        } else {
            saveAudioSyncDelay(
                subtitleURL: status.subtitleURL,
                loadedURL: status.loadedURL,
                delayMs: targetDelayMs,
                originalDelayMs: originalDelayMs
            )
        }

        // Keep pending estimates while original timing is selected. When synced timing is
        // restored, let the normal quiet-gap check decide whether a pending follow can apply.
        if !selectingOriginal, let run = audioSyncRun {
            applyPendingAudioShift(run)
        }
    }

    func toggleAudioSync() {
        if audioSyncRun != nil {
            stopAudioSync(reason: "Stopped")
        } else {
            startAudioSync(autoFallback: false)
        }
    }

    func startAudioSync(autoFallback: Bool = false) {
        stopAudioSync(reason: nil)
        guard let subtitle = activeAddonSubtitle else { return }
        if !autoFallback {
            audioSyncPreferredEmbeddedURLs.remove(subtitle.url)
        }
        guard activeEngineKind == .aether, let aether = aetherController else {
            audioSyncStatus = AudioSyncStatus(phase: .stopped("Needs AetherEngine (playing on MPV)"), subtitleURL: subtitle.url)
            return
        }
        let loadedURL = aether.subtitleTracks.first(where: { $0.selected && !$0.externalFilename.isEmpty })?.externalFilename
            ?? subtitle.url
        let generation = sessionCoordinator.loadGeneration
        // The audio heard earlier in this playback still counts.
        let listener: AudioSyncListener
        if let heard = audioSyncHeard, heard.generation == generation {
            listener = heard.listener
        } else {
            listener = AudioSyncListener()
            audioSyncHeard = (generation, listener)
        }
        let sharedWords: SpokenWordStore
        if let cached = audioSyncHeardWords, cached.generation == generation {
            sharedWords = cached.words
        } else {
            sharedWords = SpokenWordStore()
            audioSyncHeardWords = (generation, sharedWords)
        }
        let alternatives = autoFallback ? Array(availableAlternativeSubtitles(for: subtitle).prefix(12)) : []
        let run = AudioSyncRun(
            subtitleURL: subtitle.url, loadedURL: loadedURL, language: subtitle.language,
            generation: generation, listener: listener, delayMs: subtitleDelayMs,
            isAutoFallback: autoFallback, allowCandidatePool: !alternatives.isEmpty)
        run.asrWords = sharedWords
        run.candidatePool = alternatives
        audioSyncRun = run
        audioSyncStatus = AudioSyncStatus(
            phase: .reading, subtitleURL: subtitle.url, loadedURL: loadedURL,
            originalDelayMs: subtitleDelayMs, isAutoFallback: autoFallback,
            candidatesTotal: alternatives.count)
        if autoFallback {
            showPlayerToast(L10n.string(
                "subtitle_audiosync_fallback_toast",
                fallback: "AutoSubSync couldn't match — listening to audio…"))
        }
        run.control = Task { @MainActor [weak self] in
            let loaded = await PlayerViewModel.audioSyncPayload(loadedURL, language: subtitle.language)
            guard !Task.isCancelled, let self, self.audioSyncRun === run else { return }
            run.rawText = loaded?.text
            run.format = loaded?.format
            run.originalCues = loaded?.cues
            self.beginListening(run, cues: loaded?.cues)
        }
    }

    func stopAudioSync(reason: String?) {
        guard let run = audioSyncRun else { return }
        audioSyncRun = nil
        run.control?.cancel()
        run.consumer?.cancel()
        stopAudioSyncASR(run)
        if let id = run.subscription { sceneAudioTapBroker.unsubscribe(id: id) }
        if let reason {
            audioSyncStatus?.phase = .stopped(reason)
            audioSyncStatus?.pending = nil
        }
    }

    /// A new file, or the player closing.
    func resetAudioSync() {
        stopAudioSync(reason: nil)
        audioSyncStatus = nil
        audioSyncHeard = nil
        audioSyncHeardWords = nil
        didRestoreAudioSyncDelay = false
    }

    private static func audioSyncPayload(
        _ url: String,
        language: String?
    ) async -> (text: String, format: SubtitleTextFormat, cues: [SubtitleTimingCue])? {
        guard let data = try? await SubtitleAutoSync.download(url),
              let text = SubtitleTiming.decodeText(data, language: language),
              let format = SubtitleTiming.format(of: text) else { return nil }
        return (text, format, SubtitleTiming.cues(in: text, format: format))
    }

    private func beginListening(_ run: AudioSyncRun, cues: [SubtitleTimingCue]?) {
        guard let cues else {
            stopAudioSync(reason: "Couldn't read the subtitle")
            return
        }
        run.lines = AudioSubtitleSync.intervals(of: cues)
        run.shown = AudioSubtitleSync.shown(cues)
        audioSyncStatus?.lines = run.lines.count
        guard run.lines.count >= 20 else {
            stopAudioSync(reason: "Only \(run.lines.count) dialogue lines")
            return
        }
        audioSyncStatus?.phase = .listening
        Task { @MainActor [weak self, weak run] in
            guard let self, let run else { return }
            let usingVad = await run.listener.isUsingSileroVad
            if self.audioSyncRun === run {
                self.audioSyncStatus?.usesSileroVad = usingVad
            }
        }
        subscribeAudioSync(run)
        startAudioSyncASRIfAvailable(run)
        run.control = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self, self.audioSyncRun === run else { return }
                await self.audioSyncTick(run)
            }
        }
    }

    private func subscribeAudioSync(_ run: AudioSyncRun) {
        if let id = run.subscription { sceneAudioTapBroker.unsubscribe(id: id) }
        run.consumer?.cancel()
        sceneAudioTapBroker.updateEngine(aetherController?.engine)
        let (id, stream) = sceneAudioTapBroker.subscribe()
        run.subscription = id
        run.subscribedAt = ProcessInfo.processInfo.systemUptime
        let listener = run.listener
        run.consumer = Task.detached(priority: .utility) {
            for await buffer in stream {
                if Task.isCancelled { break }
                await listener.take(buffer)
            }
        }
        if !sceneAudioTapBroker.hasDeliverySource {
            audioSyncStatus?.note = "No audio from the player yet"
        }
    }

    private var audioSyncClock: Double {
        aetherController?.sourceTimeSeconds ?? time.current
    }

    private func audioSyncTick(_ run: AudioSyncRun) async {
        if let reason = audioSyncStopReason(run) {
            stopAudioSync(reason: reason)
            return
        }
        if run.asrByTiming, run.asrSubscription != nil,
           !CohereMemoryGuard.canGoOn(freeMB: CohereMemoryGuard.freeMB) {
            stopSpeechTimingForMemory(run)
        }
        applyPendingRetime(run)
        applyPendingAudioShift(run)
        applyDriftPrediction(run)
        let now = ProcessInfo.processInfo.systemUptime

        // The tap ends with an audio-track switch or a reload: listen again.
        if now >= run.nextQuietCheckAt {
            run.nextQuietCheckAt = now + 2
            let last = await run.listener.lastBufferUptime
            guard audioSyncRun === run else { return }
            if status == .playing, now - max(last, run.subscribedAt) > 6 {
                subscribeAudioSync(run)
                audioSyncStatus?.note = "Audio stopped coming, listening again"
            }
        }

        guard now >= run.nextEstimateAt else { return }
        let elapsedSinceStart = now - run.startedAt
        let isUnlocked = run.tracker.applied == nil
        // After 5 min without a confident lock, slow down silently and note it once.
        if isUnlocked, elapsedSinceStart >= AudioSubtitleSync.unmatchedTimeout {
            if !run.didReportUnmatched {
                run.didReportUnmatched = true
                audioSyncStatus?.note = "No confident match after 5 min; still listening quietly"
            }
            run.nextEstimateAt = now + AudioSubtitleSync.unmatchedSearchEvery
        } else {
            run.nextEstimateAt = now + (isUnlocked ? AudioSubtitleSync.searchEvery : AudioSubtitleSync.followEvery)
        }
        // Duty cycle 1 min in 3 once locked for >10 min (and steady) to save CPU/heat on Apple TV.
        // Smooth drift prediction above still glides on every tick during the quiet windows.
        if let lockedAt = run.lockedAt,
           !run.tracker.appliedIsProvisional,
           !run.driftResidualExceeds,
           (now - lockedAt) >= AudioSubtitleSync.dutyCycleAfter {
            let cyclePos = (now - lockedAt - AudioSubtitleSync.dutyCycleAfter)
                .truncatingRemainder(dividingBy: AudioSubtitleSync.dutyWindow * Double(AudioSubtitleSync.dutyCycle))
            if cyclePos >= AudioSubtitleSync.dutyWindow {
                return
            }
        }
        let clock = audioSyncClock
        let totalHeardFrames = await run.listener.heardFrameCount
        guard audioSyncRun === run else { return }
        // Skip redundant full correlation searches when paused or almost no new audio arrived.
        let heardDeltaSeconds = Double(totalHeardFrames - run.lastEstimateHeardFrames) / Double(AudioSubtitleSync.framesPerSecond)
        let playheadMoved = abs(clock - run.lastEstimatePlayhead) >= 2.0
        if run.lastEstimateHeardFrames > 0, heardDeltaSeconds < 1.5, !playheadMoved {
            return
        }
        run.lastEstimateHeardFrames = totalHeardFrames
        run.lastEstimatePlayhead = clock
        // A subtitle the speech model can't match won't match later either: don't keep it loaded.
        if run.asrSubscription != nil {
            let heard = Double(totalHeardFrames) / Double(AudioSubtitleSync.framesPerSecond)
            let from = run.asrHeardFrom ?? heard
            run.asrHeardFrom = from
            if heard - from >= AudioSubtitleSync.speechGiveUpAfter {
                run.asrDone = true
                stopAudioSyncASR(run)
            }
        }
        let predictedShift = run.driftTracker.model?.delay(atMediaTime: clock)
            ?? run.tracker.applied
            ?? (Double(run.expectedDelayMs) / 1000.0)
        let searchCenter = abs(predictedShift) > 15.0 ? predictedShift : 0
        let reading = await run.listener.estimate(around: clock, lines: run.lines, centerShift: searchCenter)
        guard audioSyncRun === run else { return }
        audioSyncStatus?.heard = reading.heard
        // If ASR word-anchor or live generated-cue bridge can lock from already-heard words, check now.
        // (Speech that isn't English is checked as it comes.)
        if run.tracker.applied == nil, !run.asrByTiming,
           (run.asrMatcher != nil || run.asrUsesLiveGeneratedBridge) {
            let bestWords = (generatedSubtitleRun?.heardWords.words.count ?? 0) >= run.asrWords.words.count
                ? (generatedSubtitleRun?.heardWords.words ?? run.asrWords.words)
                : run.asrWords.words
            if bestWords.count >= 8 {
                evaluateASRWordAnchors(words: bestWords, run: run)
                if audioSyncRun !== run || run.tracker.applied != nil { return }
            }
        }
        guard let estimate = reading.estimate else {
            if run.tracker.applied == nil {
                audioSyncStatus?.note = String(format: "Listening: %.0f of %.0f s needed", reading.heard, AudioSubtitleSync.provisionalMinHeard)
            }
            return
        }
        takeAudioEstimate(
            estimate,
            run: run,
            heard: Double(totalHeardFrames) / Double(AudioSubtitleSync.framesPerSecond))
    }

    private func audioSyncStopReason(_ run: AudioSyncRun) -> String? {
        if sessionCoordinator.loadGeneration != run.generation { return "New video" }
        if activeEngineKind != .aether { return "Engine switched to MPV" }
        if activeAddonSubtitle?.url != run.subtitleURL { return "Subtitle changed" }
        if let loadedURL = selectedAudioSyncExternalSubtitleURL, loadedURL != run.loadedURL {
            return "Subtitle timing switched"
        }
        if subtitleDelayMs != run.expectedDelayMs { return "Delay changed by hand" }
        return nil
    }

    private func takeAudioEstimate(_ estimate: AudioSyncEstimate, run: AudioSyncRun, heard: Double) {
        audioSyncStatus?.last = estimate
        audioSyncStatus?.estimates += 1
        let priorModel = run.driftTracker.model
        let expectedAtAnchor = priorModel?.delay(atMediaTime: estimate.anchorTime)
            ?? run.tracker.applied
            ?? (Double(run.expectedDelayMs) / 1000.0)
        if estimate.isSure,
           !run.jumpGuard.allows(estimate, from: expectedAtAnchor, heard: heard) {
            audioSyncStatus?.note = String(
                format: "Fits at %+.1f s (×%.3f); checking that it holds (%.0f of %.0f s)",
                estimate.shift, estimate.scale, run.jumpGuard.held(at: heard), AudioJumpGuard.holdFor)
            return
        }
        let needsRetimeCopy = abs(estimate.shift) > AudioSubtitleSync.maxDelay || abs(estimate.scale - 1.0) > 0.0005
        if estimate.isSure, needsRetimeCopy {
            // Apply shifts beyond ±30 s or FPS rate changes via a retimed copy (preserving ASS/VTT styling)
            // while keeping Audio Sync alive to follow residual drift or later cuts.
            guard !estimate.isProvisional else {
                audioSyncStatus?.note = String(format: "Fits at %+.1f s (×%.3f); gathering more audio", estimate.shift, estimate.scale)
                return
            }
            let full = Self.composedMapping(
                for: SubtitleSyncMapping(scale: estimate.scale, offset: estimate.shift),
                run: run)
            if queueAudioSyncRetime(mapping: full, estimate: estimate, run: run) {
                return
            }
            audioSyncStatus?.note = String(format: "Fits at %+.1f s (×%.3f); gathering more audio", estimate.shift, estimate.scale)
            return
        }
        // Track continuous linear drift across confirmed unit-scale checkpoints. Large jumps
        // wait for AudioShiftTracker to confirm twice before resetting the drift segment.
        let residualFromExpected = abs(estimate.shift - expectedAtAnchor)
        let isPotentialCut = run.tracker.applied != nil && residualFromExpected > AudioDriftTracker.resetJumpThreshold
        if estimate.isSure, !estimate.isProvisional, abs(estimate.scale - 1.0) <= 0.0005 {
            run.driftResidualExceeds = residualFromExpected > 0.25
            if !isPotentialCut {
                let anchorSubtitleTime = estimate.anchorTime - estimate.shift
                let updated = run.driftTracker.record(
                    subtitleTime: anchorSubtitleTime,
                    shift: estimate.shift,
                    standout: estimate.standout)
                if let updated {
                    let totalScale = run.appliedMapping.scale * updated.scale
                    audioSyncStatus?.scale = totalScale
                    if !run.didAnnounceDrift {
                        run.didAnnounceDrift = true
                        audioSyncStatus?.note = String(format: "Tracking drift (×%.4f)", totalScale)
                    }
                    if run.tracker.applied != nil,
                       abs(estimate.shift - updated.delay(atMediaTime: estimate.anchorTime)) <= AudioShiftTracker.changeAbove {
                        run.unsureEstimates = 0
                        run.driftResidualExceeds = false
                        audioSyncStatus?.isProvisional = false
                        if run.lockedAt == nil {
                            run.lockedAt = ProcessInfo.processInfo.systemUptime
                        }
                        applyDriftPrediction(run)
                        return
                    }
                } else if priorModel != nil {
                    run.didAnnounceDrift = false
                    audioSyncStatus?.scale = run.appliedMapping.scale
                }
            }
        }
        switch run.tracker.take(estimate) {
        case .apply(let shift):
            if run.tracker.applied != nil,
               abs(shift - expectedAtAnchor) > AudioDriftTracker.resetJumpThreshold {
                run.driftTracker.reset()
                run.didAnnounceDrift = false
                run.driftResidualExceeds = false
                audioSyncStatus?.scale = run.appliedMapping.scale
            }
            run.pending = shift
            run.pendingScale = estimate.scale
            run.pendingIsProvisional = estimate.isProvisional
            run.pendingAnchorTime = estimate.anchorTime
            run.pendingStandout = estimate.standout
            run.pendingFromASR = false
            run.pendingSince = ProcessInfo.processInfo.systemUptime
            audioSyncStatus?.pending = shift
            audioSyncStatus?.note = nil
            applyPendingAudioShift(run)
        case .hold:
            if let doubt = estimate.doubt {
                audioSyncStatus?.note = "Not sure yet: " + doubt
                if run.allowCandidatePool,
                   run.tracker.applied == nil,
                   !estimate.isProvisional,
                   estimate.heard >= AudioSubtitleSync.minHeard,
                   !run.isCheckingCandidates,
                   run.candidateIndex < run.candidatePool.count {
                    run.unsureEstimates += 1
                    if run.unsureEstimates >= 2 {
                        run.unsureEstimates = 0
                        probeAudioSyncCandidatePool(run)
                    }
                }
            } else if estimate.isProvisional {
                audioSyncStatus?.note = String(format: "Early match %+.2f s, confirming…", estimate.shift)
            } else {
                audioSyncStatus?.note = String(format: "Seen %+.2f s once, checking again", estimate.shift)
            }
        case .keep:
            run.unsureEstimates = 0
            audioSyncStatus?.isProvisional = run.tracker.appliedIsProvisional
            if !run.tracker.appliedIsProvisional, run.lockedAt == nil {
                run.lockedAt = ProcessInfo.processInfo.systemUptime
            }
            audioSyncStatus?.note = nil
        }
    }

    /// Evaluates the next batch of up to 4 same-language external subtitle alternatives against the
    /// speech timeline already heard (no extra audio decode). Switches automatically when a strong
    /// candidate matches cleanly.
    private func probeAudioSyncCandidatePool(_ run: AudioSyncRun) {
        let batchEnd = min(run.candidateIndex + 4, run.candidatePool.count)
        guard batchEnd > run.candidateIndex else { return }
        let batch = Array(run.candidatePool[run.candidateIndex..<batchEnd])
        run.candidateIndex = batchEnd
        run.isCheckingCandidates = true
        audioSyncStatus?.candidatesTried = batchEnd
        audioSyncStatus?.note = "Checking \(batch.count) alternative subtitle\(batch.count == 1 ? "" : "s") against audio…"
        let clock = audioSyncClock
        let listener = run.listener

        Task { @MainActor [weak self, weak run] in
            defer {
                if let self, let run, self.audioSyncRun === run {
                    run.isCheckingCandidates = false
                }
            }
            // Download and parse the batch in parallel before scoring against the heard timeline.
            struct DownloadedCandidate: Sendable {
                let index: Int
                let subtitle: NuvioSubtitle
                let text: String
                let format: SubtitleTextFormat
                let cues: [SubtitleTimingCue]
                let lines: [ClosedRange<Double>]
            }
            var downloaded: [DownloadedCandidate] = []
            await withTaskGroup(of: DownloadedCandidate?.self) { group in
                for (index, candidate) in batch.enumerated() {
                    group.addTask {
                        guard let loaded = await PlayerViewModel.audioSyncPayload(candidate.url, language: candidate.language) else {
                            return nil
                        }
                        let lines = AudioSubtitleSync.intervals(of: loaded.cues)
                        guard lines.count >= 20 else { return nil }
                        return DownloadedCandidate(
                            index: index,
                            subtitle: candidate,
                            text: loaded.text,
                            format: loaded.format,
                            cues: loaded.cues,
                            lines: lines)
                    }
                }
                for await item in group {
                    if let item { downloaded.append(item) }
                }
            }
            downloaded.sort { $0.index < $1.index }

            var bestMatch: (subtitle: NuvioSubtitle, text: String, format: SubtitleTextFormat, cues: [SubtitleTimingCue], estimate: AudioSyncEstimate)?
            for item in downloaded {
                if Task.isCancelled { return }
                guard let self, self.audioSyncRun === run else { return }
                let reading = await listener.estimate(around: clock, lines: item.lines)
                guard let est = reading.estimate,
                      est.isSure,
                      !est.isProvisional,
                      est.standout >= 5.0,
                      est.rival <= 0.80,
                      est.halvesApart <= AudioSyncEstimate.maxHalvesApart else {
                    continue
                }
                if let current = bestMatch {
                    if est.peakScore > current.estimate.peakScore {
                        bestMatch = (item.subtitle, item.text, item.format, item.cues, est)
                    }
                } else {
                    bestMatch = (item.subtitle, item.text, item.format, item.cues, est)
                }
            }
            guard !Task.isCancelled, let self, let run, self.audioSyncRun === run, let winner = bestMatch else { return }
            self.applyAudioSyncCandidateSwitch(winner.subtitle, text: winner.text, format: winner.format, cues: winner.cues, estimate: winner.estimate, run: run)
        }
    }

    private func applyAudioSyncCandidateSwitch(
        _ candidate: NuvioSubtitle,
        text: String,
        format: SubtitleTextFormat,
        cues: [SubtitleTimingCue],
        estimate: AudioSyncEstimate,
        run: AudioSyncRun
    ) {
        let name = candidate.label ?? candidate.source ?? candidate.language
        stopAudioSync(reason: "Switched to \(name)")
        let needsRetimeCopy = abs(estimate.shift) > AudioSubtitleSync.maxDelay || abs(estimate.scale - 1.0) > 0.0005
        if needsRetimeCopy,
           let source = subtitleAutoSyncPlayback,
           let retimed = SubtitleRetimer.retime(
               text, format: format,
               plan: .single(SubtitleSyncMapping(scale: estimate.scale, offset: estimate.shift), lines: cues.count)),
           let fileURL = SubtitleAutoSync.writeCopy(
               retimed,
               key: SubtitleAutoSync.cacheKey(fileKey: source.fileKey, subtitleURL: candidate.url),
               plan: .single(SubtitleSyncMapping(scale: estimate.scale, offset: estimate.shift), lines: cues.count),
               format: format) {
            let mapping = SubtitleSyncMapping(scale: estimate.scale, offset: estimate.shift)
            let result = SubtitleAutoSyncResult(mapping: mapping, coverage: 1.0, reference: "Audio sync", elapsedMs: 0)
            let report = SubtitleAutoSyncReport(source: "Audio sync", result: result.shortLabel)
            setSubtitleDelayMs(0, fromAudioSync: true)
            selectExternalSubtitle(candidate)
            finishSubtitleAutoSync(candidate, run: SubtitleAutoSyncRun(outcome: .synced(fileURL: fileURL, result: result), report: report), announce: false)
            showPlayerToast(String(format: "Audio sync: Switched to %@ (%@)", name, result.shortLabel))
            return
        }
        let ms = min(max(Int((estimate.shift * 1000).rounded()), -30_000), 30_000)
        selectExternalSubtitle(candidate)
        setSubtitleDelayMs(ms, fromAudioSync: true)
        saveAudioSyncDelay(subtitleURL: candidate.url, loadedURL: candidate.url, delayMs: ms, originalDelayMs: 0)
        audioSyncStatus = AudioSyncStatus(
            phase: .stopped("Switched by audio"),
            subtitleURL: candidate.url,
            loadedURL: candidate.url,
            originalDelayMs: 0,
            syncedDelayMs: ms,
            lines: AudioSubtitleSync.intervals(of: cues).count,
            heard: estimate.heard,
            last: estimate,
            estimates: 1,
            applied: estimate.shift,
            scale: estimate.scale,
            isAutoFallback: run.isAutoFallback,
            candidatesTried: run.candidateIndex,
            candidatesTotal: run.candidatePool.count
        )
        showPlayerToast(String(format: "Audio sync: Switched to %@ (%+.2f s)", name, estimate.shift))
    }

    private static func composedMapping(for delta: SubtitleSyncMapping, run: AudioSyncRun) -> SubtitleSyncMapping {
        SubtitleSyncMapping(
            scale: delta.scale * run.appliedMapping.scale,
            offset: delta.scale * run.appliedMapping.offset + delta.offset)
    }

    /// Glides `subtitleDelayMs` smoothly along the fitted linear drift line on quiet gaps so
    /// small FPS/clock mismatches never visibly slip or wait for a coarse 0.3 s jump.
    private func applyDriftPrediction(_ run: AudioSyncRun) {
        guard let model = run.driftTracker.model,
              run.pending == nil,
              run.pendingRetime == nil,
              audioSyncStatus?.isOriginalTimingSelected != true else { return }
        let at = audioSyncClock
        guard at.isFinite, at >= 0 else { return }
        let predicted = model.delay(atMediaTime: at)
        if abs(predicted) > AudioSubtitleSync.maxDelay - 2.0 {
            let full = Self.composedMapping(for: model.mapping, run: run)
            let est = AudioSyncEstimate(
                shift: predicted, standout: 10, rival: 0.3, halvesApart: 0,
                lines: run.lines.count, heard: AudioSubtitleSync.minHeard, speech: 1,
                scale: full.scale, peakScore: 1, isProvisional: false, anchorTime: at)
            _ = queueAudioSyncRetime(mapping: full, estimate: est, run: run)
            return
        }
        let current = Double(subtitleDelayMs) / 1000.0
        let delta = abs(predicted - current)
        guard delta >= SubtitleAutoSyncSettings.minimumCorrection else { return }
        guard delta >= 0.25
                || AudioSyncGap.isClear(at: at, shown: run.shown, from: current, to: predicted) else {
            return
        }
        let ms = min(max(Int((predicted * 1000).rounded()), -30_000), 30_000)
        guard ms != subtitleDelayMs else { return }
        run.expectedDelayMs = ms
        run.tracker.didApply(predicted)
        setSubtitleDelayMs(ms, fromAudioSync: true)
        if abs(ms - run.lastSavedDelayMs) >= 250 {
            run.lastSavedDelayMs = ms
            saveAudioSyncDelay(
                subtitleURL: run.subtitleURL,
                loadedURL: run.loadedURL,
                delayMs: ms,
                originalDelayMs: audioSyncStatus?.originalDelayMs ?? 0)
        }
        audioSyncStatus?.applied = predicted
        audioSyncStatus?.syncedDelayMs = ms
        audioSyncStatus?.scale = run.appliedMapping.scale * model.scale
    }

    private func queueAudioSyncRetime(
        mapping: SubtitleSyncMapping,
        estimate: AudioSyncEstimate,
        run: AudioSyncRun
    ) -> Bool {
        guard run.rawText != nil,
              run.format != nil,
              subtitleAutoSyncPlayback != nil,
              let subtitle = activeAddonSubtitle,
              subtitle.url == run.subtitleURL else { return false }
        if let existing = run.pendingRetime,
           abs(existing.mapping.scale - mapping.scale) <= 0.0001,
           abs(existing.mapping.offset - mapping.offset) <= 0.1 {
            return true
        }
        run.pendingRetime = AudioSyncRun.PendingRetime(
            mapping: mapping,
            estimate: estimate,
            since: ProcessInfo.processInfo.systemUptime)
        audioSyncStatus?.note = String(format: "Applying retimed copy (×%.4f)…", mapping.scale)
        applyPendingRetime(run)
        return true
    }

    private func applyPendingRetime(_ run: AudioSyncRun) {
        guard let pending = run.pendingRetime,
              audioSyncStatus?.isOriginalTimingSelected != true else { return }
        let at = audioSyncClock
        let first = run.tracker.applied == nil
        let waited = ProcessInfo.processInfo.systemUptime - pending.since
        guard first || status != .playing || waited >= AudioSubtitleSync.maxGapWait
                || AudioSyncGap.isClear(at: at, shown: run.shown, from: Double(subtitleDelayMs) / 1000.0, to: 0) else {
            return
        }
        guard applyAudioSyncRetimedCopy(mapping: pending.mapping, estimate: pending.estimate, run: run) else {
            run.pendingRetime = nil
            return
        }
    }

    /// Writes and swaps a retimed copy built from the un-retimed `run.rawText`, then keeps Audio
    /// Sync active against the retimed cues so residual drift or later scene cuts are still caught.
    private func applyAudioSyncRetimedCopy(
        mapping: SubtitleSyncMapping,
        estimate: AudioSyncEstimate,
        run: AudioSyncRun
    ) -> Bool {
        guard let text = run.rawText,
              let format = run.format,
              let source = subtitleAutoSyncPlayback,
              let subtitle = activeAddonSubtitle,
              subtitle.url == run.subtitleURL else { return false }
        let cueCount = run.originalCues?.count ?? run.lines.count
        let plan = SubtitleSyncPlan.single(mapping, lines: cueCount)
        guard let retimed = SubtitleRetimer.retime(text, format: format, plan: plan) else { return false }
        let key = SubtitleAutoSync.cacheKey(fileKey: source.fileKey, subtitleURL: subtitle.url)
        guard let fileURL = SubtitleAutoSync.writeCopy(retimed, key: key, plan: plan, format: format) else { return false }
        var result = SubtitleAutoSyncResult(
            mapping: mapping, coverage: 1.0, reference: "Audio sync", elapsedMs: 0)
        result.notes = [String(format: "Audio sync retimed copy (%+.2f s ×%.4f)", mapping.offset, mapping.scale)]
        let runReport = SubtitleAutoSyncRun(
            outcome: .synced(fileURL: fileURL, result: result),
            report: SubtitleAutoSyncReport(source: "Audio sync", result: result.shortLabel, notes: result.notes ?? []))
        finishSubtitleAutoSync(subtitle, run: runReport, announce: true, deferUntilGap: false)
        guard selectedAudioSyncExternalSubtitleURL == fileURL.absoluteString
                || selectedAudioSyncExternalSubtitleURL == nil else {
            return false
        }
        let mappedCues: [SubtitleTimingCue] = (run.originalCues ?? []).map { cue in
            let (start, end) = SubtitleRetimer.mapped(start: cue.start, end: cue.end, mapping: mapping)
            return SubtitleTimingCue(
                start: start, end: end,
                isDialogue: cue.isDialogue, isSongLike: cue.isSongLike, isSDH: cue.isSDH)
        }
        run.loadedURL = fileURL.absoluteString
        run.appliedMapping = mapping
        if !mappedCues.isEmpty {
            run.lines = AudioSubtitleSync.intervals(of: mappedCues)
            run.shown = AudioSubtitleSync.shown(mappedCues)
        }
        run.expectedDelayMs = 0
        run.lastSavedDelayMs = 0
        run.pending = nil
        run.pendingRetime = nil
        run.driftTracker.reset()
        run.driftResidualExceeds = false
        run.didAnnounceDrift = false
        run.tracker = AudioShiftTracker()
        run.tracker.didApply(0)
        run.jumpGuard = AudioJumpGuard()
        run.lockedAt = ProcessInfo.processInfo.systemUptime
        setSubtitleDelayMs(0, fromAudioSync: true)
        clearSavedAudioSyncDelay(for: subtitle.url)
        audioSyncStatus?.phase = .following
        audioSyncStatus?.loadedURL = fileURL.absoluteString
        audioSyncStatus?.originalDelayMs = 0
        audioSyncStatus?.syncedDelayMs = 0
        audioSyncStatus?.isOriginalTimingSelected = false
        audioSyncStatus?.applied = 0
        audioSyncStatus?.isProvisional = false
        audioSyncStatus?.scale = mapping.scale
        audioSyncStatus?.pending = nil
        audioSyncStatus?.note = String(format: "Retimed copy active (×%.4f); monitoring", mapping.scale)
        return true
    }

    // MARK: ASR Word-Anchor Sync (reuses FluidAudio Parakeet when already downloaded)

    private func stopAudioSyncASR(_ run: AudioSyncRun) {
        run.asrControl?.invalidate()
        run.asrTask?.cancel()
        run.asrTask = nil
        run.asrMemoryWatch?.cancel()
        run.asrMemoryWatch = nil
        if let id = run.asrSubscription {
            sceneAudioTapBroker.unsubscribe(id: id)
            run.asrSubscription = nil
        }
        if audioSyncRun === run {
            audioSyncStatus?.asrActive = false
        }
    }

    /// Lets the model hearing speech that isn't English go, or doesn't load it, because the app is
    /// short of memory. The voice estimate goes on; the speech is heard again the next time Sync by
    /// Audio starts.
    private func stopSpeechTimingForMemory(_ run: AudioSyncRun) {
        guard run.asrByTiming, !run.asrDone else { return }
        print("[AudioSync] Speech model let go: \(CohereMemoryGuard.freeMB.map { "\($0) MB" } ?? "unknown") free")
        run.asrDone = true
        stopAudioSyncASR(run)
        guard audioSyncRun === run else { return }
        audioSyncStatus?.asrSpeechModel = nil
        audioSyncStatus?.asrSpeechLanguage = nil
        audioSyncStatus?.asrModelNote = "Low memory, voice only"
    }

    /// The language of the selected audio (its label or name, or the title's language when neither
    /// names one) when its speech can be heard for timing; nil for English and other languages.
    /// With the setting on, it is asked before `AudioSyncLanguageRouter`, which decides about the
    /// rest.
    var selectedAudioCohereLanguage: CohereAsrConfig.Language? {
        let audio = audioTracks.first(where: { $0.isSelected }) ?? audioTracks.first
        return CohereSpeechLanguage.inAudio(
            language: audio?.language ?? "",
            languageName: audio?.languageName ?? "",
            trackName: audio?.name ?? "",
            titleLanguage: activeMeta?.language)
    }

    private func startAudioSyncASRIfAvailable(_ run: AudioSyncRun) {
        guard let text = run.rawText,
              let format = run.format,
              activeEngineKind == .aether,
              let subtitle = activeAddonSubtitle,
              subtitle.url == run.subtitleURL else { return }
        if CohereSpeechModelStore.isWanted, let language = selectedAudioCohereLanguage {
            startSpeechTiming(run, language: language, text: text, format: format)
            return
        }

        let selectedAudio = audioTracks.first(where: { $0.isSelected }) ?? audioTracks.first
        let route = AudioSyncLanguageRouter.route(
            language: selectedAudio?.language ?? "",
            languageName: selectedAudio?.languageName ?? "",
            name: selectedAudio?.name ?? "",
            selectedQuality: SpeechModelStore.shared.quality,
            hasStandard: SpeechModelStore.isDownloaded(quality: .standard),
            hasUltra: SpeechModelStore.isDownloaded(quality: .highAccuracy)
        )

        let targetQuality: SpeechModelQuality
        let useUltraTimingOnly: Bool
        let ultraLanguage: String?
        switch route {
        case .parakeetEnglishWords(let quality):
            targetQuality = quality
            useUltraTimingOnly = false
            ultraLanguage = nil
        case .parakeetUltraTiming(let code):
            targetQuality = .highAccuracy
            useUltraTimingOnly = true
            ultraLanguage = code
        case .vadOnly:
            return
        }

        let targetIsEnglish = !useUltraTimingOnly && Self.isSameSubtitleLanguage(subtitle.language, "en")
        let englishBridge = (useUltraTimingOnly || targetIsEnglish)
            ? nil
            : availableExternalSubtitles.first {
                $0.url != subtitle.url && !$0.url.hasPrefix("file:") && Self.isSameSubtitleLanguage($0.language, "en")
            }
        let useLiveGeneratedBridge = useUltraTimingOnly || (!targetIsEnglish && englishBridge == nil)

        let windowConfig = preferredGeneratedSubtitleWindowConfig
        let reuseGeneratedWords = !useUltraTimingOnly && generatedSubtitleRun?.task != nil

        run.asrTargetCues = SubtitleTiming.cues(in: text, format: format)
        run.asrIsBridged = !targetIsEnglish
        run.asrUsesLiveGeneratedBridge = useLiveGeneratedBridge
        audioSyncStatus?.asrUsedBridge = run.asrIsBridged
        audioSyncStatus?.asrUsesLiveGeneratedBridge = useLiveGeneratedBridge
        audioSyncStatus?.asrUltraTimingLanguage = ultraLanguage
        audioSyncStatus?.asrActive = true

        Task { @MainActor [weak self, weak run] in
            guard let self, let run, self.audioSyncRun === run else { return }
            if useLiveGeneratedBridge {
                // Align directly against speech-timed cues (live EN cues or Ultra timing on EU audio).
                let existingWords: [SpokenWord]
                if useUltraTimingOnly {
                    existingWords = run.asrWords.words
                } else {
                    existingWords = (self.generatedSubtitleRun?.heardWords.words.count ?? 0) >= run.asrWords.words.count
                        ? (self.generatedSubtitleRun?.heardWords.words ?? run.asrWords.words)
                        : run.asrWords.words
                }
                if existingWords.count >= 8 {
                    self.evaluateASRWordAnchors(words: existingWords, run: run)
                    if self.audioSyncRun !== run || run.tracker.applied != nil { return }
                }
            } else {
                let matcher: WordAnchorMatcher
                if targetIsEnglish {
                    let textCues = SubtitleTiming.textCues(in: text, format: format)
                    matcher = WordAnchorMatcher(cues: textCues)
                } else if let bridge = englishBridge,
                          let loaded = await PlayerViewModel.audioSyncPayload(bridge.url, language: bridge.language) {
                    let textCues = SubtitleTiming.textCues(in: loaded.text, format: loaded.format)
                    matcher = WordAnchorMatcher(cues: textCues)
                    run.asrEnglishRefCues = loaded.cues
                } else {
                    self.stopAudioSyncASR(run)
                    return
                }
                guard !Task.isCancelled, self.audioSyncRun === run, !matcher.isEmpty else {
                    self.stopAudioSyncASR(run)
                    return
                }
                run.asrMatcher = matcher
                // Instant lock attempt against words already heard earlier in this playback.
                let existingWords = (self.generatedSubtitleRun?.heardWords.words.count ?? 0) >= run.asrWords.words.count
                    ? (self.generatedSubtitleRun?.heardWords.words ?? run.asrWords.words)
                    : run.asrWords.words
                if existingWords.count >= 8 {
                    self.evaluateASRWordAnchors(words: existingWords, run: run)
                    if self.audioSyncRun !== run || run.tracker.applied != nil { return }
                }
            }
            if reuseGeneratedWords {
                return
            }
            // The voice may have set the shift while the English subtitle was being read.
            guard run.tracker.applied == nil else {
                self.stopAudioSyncASR(run)
                return
            }
            let control = SpeechRecognitionControl()
            run.asrControl = control
            self.sceneAudioTapBroker.updateEngine(self.aetherController?.engine)
            let (subID, tapStream) = self.sceneAudioTapBroker.subscribe(
                preferredChannels: .dialogue,
                bufferingCapacity: 256
            )
            run.asrSubscription = subID
            let handleWords: @Sendable ([SpokenWord], ClosedRange<Double>, [SpokenWord]?, UInt64) async -> Void = { [weak self, weak run] words, range, leftContext, invalidationEpoch in
                guard invalidationEpoch == control.invalidationEpoch,
                      let owner = self,
                      let activeRun = run else { return }
                await MainActor.run {
                    guard owner.audioSyncRun === activeRun,
                          activeRun.tracker.applied == nil else { return }
                    activeRun.asrWords.add(words, covering: range, leftContext: leftContext)
                    owner.evaluateASRWordAnchors(words: activeRun.asrWords.words, run: activeRun)
                }
            }
            run.asrTask = Task.detached(priority: .utility) { [weak self, weak run] in
                guard let models = await SpeechModelStore.load(quality: targetQuality) else {
                    await MainActor.run { [weak self, weak run] in
                        if let self, let run { self.stopAudioSyncASR(run) }
                    }
                    return
                }
                await SpeechWordRecognizer.run(
                    models: models,
                    audio: tapStream,
                    windowConfig: windowConfig,
                    control: control,
                    onWords: handleWords
                )
            }
        }
    }

    /// Audio that isn't English: a speech model hears when lines are spoken, and the subtitle is
    /// lined up with those heard lines by timing alone (as with live Generated English), whatever
    /// the subtitle's language. Words can't be compared across languages. Apple's recognizer does
    /// the hearing where this Apple TV has it for the language, Cohere everywhere else.
    private func startSpeechTiming(
        _ run: AudioSyncRun,
        language: CohereAsrConfig.Language,
        text: String,
        format: SubtitleTextFormat
    ) {
        run.asrTargetCues = SubtitleTiming.cues(in: text, format: format)
        run.asrIsBridged = true
        run.asrUsesLiveGeneratedBridge = true
        run.asrByTiming = true
        audioSyncStatus?.asrUsedBridge = true
        audioSyncStatus?.asrUsesLiveGeneratedBridge = true
        audioSyncStatus?.asrUltraTimingLanguage = nil

        // Speech heard earlier in this playback may do, without loading a model again.
        if !run.asrWords.words.isEmpty {
            evaluateASRWordAnchors(words: run.asrWords.words, run: run)
            guard audioSyncRun === run, !run.asrDone else { return }
        }
        guard #available(tvOS 26.0, *) else {
            startCohereSpeechTiming(run, language: language)
            return
        }
        let audio = audioTracks.first(where: { $0.isSelected }) ?? audioTracks.first
        let identifier = CohereSpeechLanguage.appleLocale(for: language, trackLanguage: audio?.language ?? "")
        run.asrTask = Task { @MainActor [weak self, weak run] in
            var recognizer: AppleSpeechRecognizer?
            if let locale = await AppleSpeechRecognizer.locale(for: identifier) {
                do {
                    recognizer = try await AppleSpeechRecognizer.prepare(locale) { [weak self, weak run] fraction in
                        await self?.showSpeechModelDownload(run, language: language, fraction: fraction)
                    }
                } catch {
                    print("[AudioSync] Apple's speech model isn't ready: \(error.localizedDescription)")
                }
            }
            guard let self, let run, !Task.isCancelled, self.audioSyncRun === run, !run.asrDone else { return }
            run.asrTask = nil
            self.audioSyncStatus?.asrModelNote = nil
            if let recognizer {
                self.startAppleSpeechTiming(run, language: language, recognizer: recognizer)
            } else {
                self.startCohereSpeechTiming(run, language: language)
            }
        }
    }

    private func showSpeechModelDownload(_ run: AudioSyncRun?, language: CohereAsrConfig.Language, fraction: Double) {
        guard let run, audioSyncRun === run, !run.asrDone else { return }
        let status = L10n.format("player_generated_subs_downloading", fallback: "Downloading %d%%", Int((fraction * 100).rounded()))
        audioSyncStatus?.asrModelNote = "\(language.englishName) · \(status)"
    }

    @available(tvOS 26.0, *)
    private func startAppleSpeechTiming(
        _ run: AudioSyncRun,
        language: CohereAsrConfig.Language,
        recognizer: AppleSpeechRecognizer
    ) {
        hearSpeechForTiming(run, model: .apple, language: language) { audio, control, onWords in
            let isDone = await SpeechWordRecognizer.runApple(
                audio: audio,
                control: control,
                transcribe: { try await recognizer.words(in: $0, sampleRate: $1) },
                onWords: onWords)
            await AppleSpeechRecognizer.letGo()
            return isDone
        } onFailure: { [weak self, weak run] in
            guard let self, let run, self.audioSyncRun === run, !run.asrDone else { return }
            self.startCohereSpeechTiming(run, language: language)
        }
    }

    private func startCohereSpeechTiming(_ run: AudioSyncRun, language: CohereAsrConfig.Language) {
        guard CohereSpeechModelStore.shared.state == .ready else {
            waitForCohereModel(run, language: language)
            return
        }
        guard CohereMemoryGuard.canLoad(freeMB: CohereMemoryGuard.freeMB) else {
            stopSpeechTimingForMemory(run)
            return
        }
        hearSpeechForTiming(run, model: .cohere, language: language) { audio, control, onWords in
            guard let models = await CohereSpeechModelStore.load() else { return false }
            await SpeechWordRecognizer.runCohere(
                models: models,
                language: language,
                audio: audio,
                control: control,
                onWords: onWords)
            return true
        } onFailure: {}
    }

    private typealias SpeechWordHandler = @Sendable ([SpokenWord], ClosedRange<Double>, [SpokenWord]?, UInt64) async -> Void

    /// Hands the playing audio to `hear` and lines the subtitle up with the words it brings. When
    /// `hear` returns false, the model couldn't do it: it is stopped and `onFailure` may start
    /// another.
    private func hearSpeechForTiming(
        _ run: AudioSyncRun,
        model: SpeechTimingModel,
        language: CohereAsrConfig.Language,
        hear: @escaping @Sendable (AsyncStream<AudioTapBuffer>, SpeechRecognitionControl, @escaping SpeechWordHandler) async -> Bool,
        onFailure: @escaping @MainActor () -> Void
    ) {
        run.asrTimingModel = model
        audioSyncStatus?.asrSpeechModel = model
        audioSyncStatus?.asrSpeechLanguage = language.englishName
        audioSyncStatus?.asrModelNote = nil
        audioSyncStatus?.asrActive = true
        run.asrMemoryWatch = Task { @MainActor [weak self, weak run] in
            let warnings = NotificationCenter.default
                .notifications(named: UIApplication.didReceiveMemoryWarningNotification)
                .map { _ in () }
            for await _ in warnings {
                guard !Task.isCancelled, let self, let run, self.audioSyncRun === run else { return }
                self.stopSpeechTimingForMemory(run)
                return
            }
        }

        let control = SpeechRecognitionControl()
        run.asrControl = control
        sceneAudioTapBroker.updateEngine(aetherController?.engine)
        let (subID, tapStream) = sceneAudioTapBroker.subscribe(
            preferredChannels: .dialogue,
            bufferingCapacity: 256
        )
        run.asrSubscription = subID
        let handleWords: SpeechWordHandler = { [weak self, weak run] words, range, leftContext, invalidationEpoch in
            guard invalidationEpoch == control.invalidationEpoch,
                  let owner = self,
                  let activeRun = run else { return }
            await MainActor.run {
                guard owner.audioSyncRun === activeRun, !activeRun.asrDone else { return }
                activeRun.asrWords.add(words, covering: range, leftContext: leftContext)
                owner.evaluateASRWordAnchors(words: activeRun.asrWords.words, run: activeRun)
            }
        }
        run.asrTask = Task.detached(priority: .utility) { [weak self, weak run] in
            guard await !hear(tapStream, control, handleWords) else { return }
            await MainActor.run { [weak self, weak run] in
                // Stopped, or listening anew, in the meantime.
                guard let self, let run, run.asrControl === control, run.asrSubscription == subID else { return }
                self.stopAudioSyncASR(run)
                onFailure()
            }
        }
    }

    /// The model isn't on the Apple TV yet: it downloads now, the first time audio only Cohere
    /// hears is synced, the panel shows how far it got, and listening starts once it's there. The
    /// voice estimate keeps working meanwhile; stopping Sync by Audio ends the wait.
    private func waitForCohereModel(_ run: AudioSyncRun, language: CohereAsrConfig.Language) {
        let store = CohereSpeechModelStore.shared
        store.prepare()
        run.asrTask?.cancel()
        run.asrTask = Task { @MainActor [weak self, weak run] in
            for await state in store.$state.values {
                guard let self, let run, self.audioSyncRun === run, !Task.isCancelled else { return }
                switch state {
                case .ready:
                    run.asrTask = nil
                    self.audioSyncStatus?.asrModelNote = nil
                    self.startCohereSpeechTiming(run, language: language)
                    return
                case .absent:
                    // The download was stopped (the setting was turned off).
                    run.asrTask = nil
                    run.asrDone = true
                    self.audioSyncStatus?.asrModelNote = nil
                    return
                case .downloading, .failed:
                    self.audioSyncStatus?.asrModelNote = "\(language.englishName) · \(store.statusText)"
                }
            }
        }
    }

    private func evaluateASRWordAnchors(words: [SpokenWord], run: AudioSyncRun) {
        // Speech that isn't English still lines up a subtitle the voice already moved: it is the
        // closer of the two (about 0.1 s against 0.3 s). Otherwise the first shift ends the speech
        // check.
        guard run.tracker.applied == nil || (run.asrByTiming && !run.asrDone) else { return }
        audioSyncStatus?.asrWordsHeard = words.count

        let finalMapping: SubtitleSyncMapping
        let synthetic: AudioSyncEstimate
        let toastTag: String
        let anchorMediaTime: Double

        if run.asrUsesLiveGeneratedBridge {
            guard let targetCues = run.asrTargetCues else { return }
            let generatedCues = run.asrByTiming
                ? SpeechUtterances.cues(from: words)
                : SpeechCaptions.lines(from: words).map { SubtitleTimingCue(start: $0.start, end: $0.end) }
            guard let bridged = SubtitleASRBridge.alignAgainstLiveReference(
                targetCues: targetCues,
                generatedCues: generatedCues) else {
                return
            }
            if run.asrByTiming, run.asrTimingModel != .cohere,
               !SubtitleASRBridge.heardSpeechHolds(
                   bridged.mapping, words: words, targetCues: targetCues,
                   from: run.tracker.applied ?? Double(run.expectedDelayMs) / 1000) {
                return
            }
            finalMapping = bridged.mapping
            anchorMediaTime = ((generatedCues.first?.start ?? 0) + (generatedCues.last?.end ?? 0)) * 0.5
            synthetic = AudioSyncEstimate(
                shift: finalMapping.offset,
                standout: max(7.0, bridged.fit.coverage * 10.0),
                rival: 0.4,
                halvesApart: 0.0,
                lines: bridged.fit.checkable,
                heard: max(AudioSubtitleSync.minHeard, (generatedCues.last?.end ?? 0) - (generatedCues.first?.start ?? 0)),
                speech: 1.0,
                scale: finalMapping.scale,
                peakScore: bridged.fit.coverage,
                isProvisional: false,
                anchorTime: anchorMediaTime)
            if run.asrByTiming {
                toastTag = "Synced by heard speech"
            } else {
                toastTag = audioSyncStatus?.asrUltraTimingLanguage != nil
                    ? "Synced by Ultra speech timing"
                    : "Synced by live English bridge"
            }
        } else {
            guard let matcher = run.asrMatcher else { return }
            let anchors = HeardWordAnchor.from(spokenWords: words)
            guard anchors.count >= 6,
                  let fit = matcher.fit(heard: anchors),
                  fit.isConfident else { return }
            if run.asrIsBridged {
                guard let targetCues = run.asrTargetCues,
                      let englishRef = run.asrEnglishRefCues,
                      let combined = SubtitleASRBridge.combine(
                          targetCues: targetCues,
                          englishReferenceCues: englishRef,
                          englishFit: fit) else {
                    audioSyncStatus?.note = "English speech matched, bridge alignment unsure"
                    return
                }
                finalMapping = combined
                toastTag = "Synced by speech bridge"
            } else {
                finalMapping = SubtitleSyncMapping(scale: fit.scale, offset: fit.shift)
                toastTag = "Synced by speech words"
            }
            anchorMediaTime = fit.anchorTime * fit.scale + fit.shift
            synthetic = AudioSyncEstimate(
                shift: finalMapping.offset,
                standout: max(8.0, fit.score * 2.0),
                rival: min(0.5, fit.runnerUp / max(fit.score, 1.0)),
                halvesApart: 0.0,
                lines: max(AudioSyncEstimate.minLines, fit.segments * 3),
                heard: max(AudioSubtitleSync.minHeard, fit.span),
                speech: 1.0,
                scale: finalMapping.scale,
                peakScore: fit.score,
                isProvisional: false,
                anchorTime: anchorMediaTime)
        }

        // Stop ASR immediately once locked to free memory and CPU/ANE; VAD keeps following drift.
        run.asrDone = true
        stopAudioSyncASR(run)
        audioSyncStatus?.asrMatchedByWords = true
        audioSyncStatus?.last = synthetic
        audioSyncStatus?.estimates += 1

        if abs(finalMapping.offset) > AudioSubtitleSync.maxDelay || abs(finalMapping.scale - 1.0) > 0.0005 {
            let full = Self.composedMapping(for: finalMapping, run: run)
            _ = queueAudioSyncRetime(mapping: full, estimate: synthetic, run: run)
            return
        }
        run.pending = finalMapping.offset
        run.pendingScale = finalMapping.scale
        run.pendingIsProvisional = false
        run.pendingAnchorTime = anchorMediaTime
        run.pendingStandout = 10.0
        run.pendingFromASR = true
        run.pendingSince = ProcessInfo.processInfo.systemUptime
        applyPendingAudioShift(run, toastOverride: String(format: "%@ (%+.2f s)", toastTag, finalMapping.offset))
    }

    /// Changes the delay, the first time at once, after that when no line is on screen.
    private func applyPendingAudioShift(_ run: AudioSyncRun, toastOverride: String? = nil) {
        guard let shift = run.pending else { return }
        guard audioSyncStatus?.isOriginalTimingSelected != true else { return }
        let first = run.tracker.applied == nil
        let isProvisional = run.pendingIsProvisional
        let waited = ProcessInfo.processInfo.systemUptime - run.pendingSince
        let at = audioSyncClock
        guard first || waited >= AudioSubtitleSync.maxGapWait
                || AudioSyncGap.isClear(at: at, shown: run.shown, from: Double(subtitleDelayMs) / 1000, to: shift) else { return }
        let ms = min(max(Int((shift * 1000).rounded()), -30_000), 30_000)
        run.expectedDelayMs = ms
        run.pending = nil
        let anchorTime = run.pendingAnchorTime
        let standout = run.pendingStandout
        let fromASR = run.pendingFromASR
        run.pendingAnchorTime = nil
        run.pendingFromASR = false
        if !isProvisional, let anchorTime, abs(run.pendingScale - 1.0) <= 0.0005,
           fromASR || run.driftTracker.points.isEmpty {
            if fromASR, let prior = run.driftTracker.model?.delay(atMediaTime: anchorTime) ?? run.tracker.applied,
               abs(shift - prior) > AudioDriftTracker.resetJumpThreshold {
                run.driftTracker.reset()
                run.didAnnounceDrift = false
            }
            _ = run.driftTracker.record(
                subtitleTime: anchorTime - shift,
                shift: shift,
                standout: standout)
        }
        run.tracker.didApply(shift, provisional: isProvisional)
        // Heard words only count until a shift is applied: let the speech model go, whichever of
        // the two found it, instead of transcribing the rest of the video for nothing. Speech that
        // isn't English is heard until its own words have lined the subtitle up (see
        // `evaluateASRWordAnchors`).
        if !run.asrByTiming { stopAudioSyncASR(run) }
        if !isProvisional, run.lockedAt == nil {
            run.lockedAt = ProcessInfo.processInfo.systemUptime
        }
        setSubtitleDelayMs(ms, fromAudioSync: true)
        if !isProvisional {
            run.lastSavedDelayMs = ms
            saveAudioSyncDelay(
                subtitleURL: run.subtitleURL,
                loadedURL: run.loadedURL,
                delayMs: ms,
                originalDelayMs: audioSyncStatus?.originalDelayMs ?? 0
            )
        }
        audioSyncStatus?.phase = .following
        audioSyncStatus?.applied = shift
        let activeScale = run.driftTracker.model?.scale ?? 1.0
        audioSyncStatus?.scale = run.appliedMapping.scale * (abs(run.pendingScale - 1.0) > 0.0005 ? run.pendingScale : activeScale)
        audioSyncStatus?.isProvisional = isProvisional
        audioSyncStatus?.syncedDelayMs = ms
        audioSyncStatus?.isOriginalTimingSelected = false
        audioSyncStatus?.pending = nil
        audioSyncStatus?.changes.append(AudioSyncStatus.Change(at: at, shift: shift))
        if (audioSyncStatus?.changes.count ?? 0) > 8 { audioSyncStatus?.changes.removeFirst() }
        let label = toastOverride ?? (isProvisional
            ? String(format: "Audio sync (provisional): %+.2f s", shift)
            : String(format: first ? "Synced by audio (%+.2f s)" : "Audio sync: %+.2f s", shift))
        showPlayerToast(label)
    }
}
