import Foundation
import UIKit
import AVFoundation
import AVKit
import MediaPlayer
import Combine
import ImageIO
import CryptoKit
import Darwin
import AetherEngine
import AetherEngineSMB

@MainActor
private final class SceneFrameAnalysisResultBox {
    var capture: AetherEngine.VideoFrameAnalysisCapture?
}

private final class SceneAnalysisYieldLatch: @unchecked Sendable {
    private let signal: @Sendable () -> Bool
    private let lock = NSLock()
    private var observedYield = false

    init(signal: @escaping @Sendable () -> Bool) {
        self.signal = signal
    }

    func check() -> Bool {
        let value = signal()
        if value {
            lock.lock()
            observedYield = true
            lock.unlock()
        }
        return value
    }

    var didYield: Bool {
        lock.lock()
        defer { lock.unlock() }
        return observedYield
    }
}

struct AetherSceneFrameAnalysisIdentity: Equatable, @unchecked Sendable {
    let hostGeneration: UInt64
    let engineStartupGeneration: UInt64?
    let nativePlayer: AnyObject?
    let nativeItem: AnyObject?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hostGeneration == rhs.hostGeneration
            && lhs.engineStartupGeneration == rhs.engineStartupGeneration
            && lhs.nativePlayer === rhs.nativePlayer
            && lhs.nativeItem === rhs.nativeItem
    }
}

/// High-frequency state observed only by the subtitle overlay. Keeping it
/// separate prevents Aether's 10 Hz presentation clock from rebuilding the
/// whole player screen while still making cue changes immediately visible.
@MainActor
final class AetherSubtitleOverlayState: ObservableObject {
    /// Announced by `updateCues` itself: not while libass draws the channel (`drawsPrimaryCues`).
    private(set) var cues: [SubtitleCue] = []
    private(set) var secondaryCues: [SubtitleCue] = []
    /// The newest presentation time. Deliberately not `@Published`: the clock ticks ten times
    /// a second, and publishing each tick rebuilt the full-screen overlay (and re-laid-out the
    /// outlined cue text) ten times a second for a picture that changes once every few seconds.
    /// `updateSourceTime` announces a change itself, and only when the cues on screen change.
    private(set) var sourceTime: Double = 0
    @Published private(set) var nativeVideoRect: CGRect?
    @Published private(set) var fillPictureArea: CGRect?
    @Published private(set) var assRenderer: LibassSubtitleRenderer?
    @Published private(set) var isASSActive = false
    @Published private(set) var secondaryASSRenderer: LibassSubtitleRenderer?
    @Published private(set) var isSecondaryASSActive = false
    let assReloadSignal = PassthroughSubject<ASSRenderCoordinator.ReloadEvent, Never>()
    let secondaryASSReloadSignal = PassthroughSubject<ASSRenderCoordinator.ReloadEvent, Never>()
    var onASSCanvasSizeChanged: ((LibassSubtitleRenderer, CGSize, CGFloat) -> Void)?
    var onSecondaryASSCanvasSizeChanged: ((LibassSubtitleRenderer, CGSize, CGFloat) -> Void)?
    /// Each channel's coordinator's, for the presentation thread (`ASSPresentationDrive`).
    var assPresentationDrive: ASSPresentationDrive?
    var secondaryASSPresentationDrive: ASSPresentationDrive?
    /// The points the ASS renderers lift their bottom lines by, over the player controls.
    var onASSBottomLiftChanged: ((CGFloat) -> Void)?
    var onSecondaryASSBottomLiftChanged: ((CGFloat) -> Void)?

    /// Whether each channel's cues shift by `subtitleDelaySeconds`.
    /// On-device generated captions are already aligned to decoded audio and ignore manual offset.
    private(set) var primaryAppliesDelay = true
    private(set) var secondaryAppliesDelay = true

    /// The overlay evaluates cues at `sourceTime - delay`; this is the same delay it is given.
    private var subtitleDelaySeconds: Double = 0
    /// Ids of the cues the overlay shows at `sourceTime`, in cue order.
    private var visibleCueIDs: [Int] = []
    private var visibleSecondaryCueIDs: [Int] = []

    /// Whether the overlay draws a channel's cues itself. While libass draws one, its cues are
    /// the ASS track's events, which the overlay neither draws as text nor holds pictures for.
    /// Heavy typesetting has thousands of them, and lines that change every frame: tracking which
    /// are on screen woke the overlay ten times a second, and each time it filtered every event
    /// of the track again, on the main thread, the one that also shows the libass frames.
    var drawsPrimaryCues: Bool { assRenderer == nil }
    var drawsSecondaryCues: Bool { secondaryASSRenderer == nil }

    func updateCues(_ cues: [SubtitleCue], appliesDelay: Bool = true) {
        if drawsPrimaryCues { objectWillChange.send() }
        self.cues = cues
        self.primaryAppliesDelay = appliesDelay
        visibleCueIDs = primaryVisibleCueIDs()
    }

    func updateSecondaryCues(_ cues: [SubtitleCue], appliesDelay: Bool = true) {
        if drawsSecondaryCues { objectWillChange.send() }
        self.secondaryCues = cues
        self.secondaryAppliesDelay = appliesDelay
        visibleSecondaryCueIDs = secondaryVisibleCueIDs()
    }

    func updateSourceTime(_ seconds: Double) {
        let time = seconds.isFinite ? max(0, seconds) : 0
        sourceTime = time
        let visible = primaryVisibleCueIDs()
        let visibleSecondary = secondaryVisibleCueIDs()
        if visible != visibleCueIDs || visibleSecondary != visibleSecondaryCueIDs {
            objectWillChange.send()
            visibleCueIDs = visible
            visibleSecondaryCueIDs = visibleSecondary
        }
    }

    func updateSubtitleDelay(_ seconds: Double) {
        let delay = seconds.isFinite ? seconds : 0
        guard delay != subtitleDelaySeconds else { return }
        objectWillChange.send()
        subtitleDelaySeconds = delay
        visibleCueIDs = primaryVisibleCueIDs()
        visibleSecondaryCueIDs = secondaryVisibleCueIDs()
    }

    /// The cues the overlay draws at `sourceTime`; none while libass draws the channel.
    private func primaryVisibleCueIDs() -> [Int] {
        guard drawsPrimaryCues else { return [] }
        return Self.visibleCueIDs(in: cues, at: primaryAppliesDelay ? sourceTime - subtitleDelaySeconds : sourceTime)
    }

    private func secondaryVisibleCueIDs() -> [Int] {
        guard drawsSecondaryCues else { return [] }
        return Self.visibleCueIDs(in: secondaryCues, at: secondaryAppliesDelay ? sourceTime - subtitleDelaySeconds : sourceTime)
    }

    /// Same test as `PlayerSubtitleOverlay.activeCues`, so the two never disagree on a boundary.
    static func visibleCueIDs(in cues: [SubtitleCue], at time: Double) -> [Int] {
        var ids: [Int] = []
        for cue in cues where time >= cue.startTime && time <= cue.endTime {
            ids.append(cue.id)
        }
        return ids
    }

    func updateNativeVideoRect(_ rect: CGRect?) {
        let validRect = rect.flatMap { $0.width > 1 && $0.height > 1 ? $0 : nil }
        guard nativeVideoRect != validRect else { return }
        nativeVideoRect = validRect
    }

    func updateFillPictureArea(_ area: CGRect?) {
        guard fillPictureArea != area else { return }
        fillPictureArea = area
    }

    /// Called on every refresh of the track list (four times a second while playing). Setting a
    /// published value announces a change even when it is equal, and each announcement made the
    /// subtitle overlay re-evaluate, so only changes are set.
    func updateASS(renderer: LibassSubtitleRenderer?, isActive: Bool) {
        if assRenderer !== renderer { assRenderer = renderer }
        if isASSActive != isActive { isASSActive = isActive }
        visibleCueIDs = primaryVisibleCueIDs()
    }

    func updateSecondaryASS(renderer: LibassSubtitleRenderer?, isActive: Bool) {
        if secondaryASSRenderer !== renderer { secondaryASSRenderer = renderer }
        if isSecondaryASSActive != isActive { isSecondaryASSActive = isActive }
        visibleSecondaryCueIDs = secondaryVisibleCueIDs()
    }

    func reset() {
        objectWillChange.send()
        cues = []
        secondaryCues = []
        sourceTime = 0
        visibleCueIDs = []
        visibleSecondaryCueIDs = []
        primaryAppliesDelay = true
        secondaryAppliesDelay = true
        nativeVideoRect = nil
        fillPictureArea = nil
        assRenderer = nil
        isASSActive = false
        secondaryASSRenderer = nil
        isSecondaryASSActive = false
    }
}

/// Keeps enough translated dialogue ready to absorb provider latency without
/// continuously translating far beyond the viewer's playback position.
enum AISubtitleAdaptiveBuffer {
    static let lowWatermark: TimeInterval = 20
    static let highWatermark: TimeInterval = 60

    static func shouldRefill(nextUntranslatedStart: Double, sourceTime: Double) -> Bool {
        max(0, nextUntranslatedStart - sourceTime) <= lowWatermark
    }

    static func isInsideRefillWindow(cueStart: Double, sourceTime: Double) -> Bool {
        cueStart <= sourceTime + highWatermark
    }
}

/// Keeps translation separate from the renderer's timing state: new text is
/// swapped in only after Gemini answers, so a slow/network-failed request
/// continues to show the original cue rather than delaying or hiding it.
@MainActor
final class AISubtitleTranslationState: ObservableObject {
    @Published private var translatedTextByCueID: [Int: String] = [:]
    @Published private var translatedTextBySource: [String: String] = [:]
    @Published private var translatingCueIDs: Set<Int> = []

    /// Delivers the first successful translation and the first later failure
    /// separately, so quota errors are not hidden by an earlier success toast.
    var onFirstOutcome: ((Result<Void, Error>) -> Void)?
    /// Lets Aether release its one-time cold-start playback hold when the
    /// active cue finishes translating (or definitively fails).
    var onCueTranslationResolved: ((Int) -> Void)?

    private struct PendingCue: Sendable {
        let id: Int
        let source: String
        let sourceIdentity: String
        let startTime: Double
        let endTime: Double
    }

    private var batchTask: Task<Void, Never>?
    private var delayedBatchTask: Task<Void, Never>?
    private var priorityTasks: [Int: Task<Void, Never>] = [:]
    private var sessionID = UUID()
    private var didReportSuccess = false
    private var didReportFailure = false
    private var failedCueIDs: Set<Int> = []
    private var hasPermanentProviderFailure = false
    private var manualActivation = false
    private var lastCues: [SubtitleCue] = []
    private var lastSourceTime: Double = 0
    private var currentSettings: AISubtitleTranslationSettings?
    private var nextBatchStartAt = Date.distantPast
    // Translate the urgent cue alone while one nearby lookahead batch runs in
    // parallel. This keeps first-text latency low without spending eight
    // requests on the startup/seek window.
    private let priorityLookaheadDuration: TimeInterval = 25
    private let maximumPriorityLookaheadCueCount = 12
    private let maximumConcurrentPriorityRequests = 1
    private var remainingPriorityCueIDs: [Int] = []
    private var urgentPriorityCueID: Int?
    private var needsPriorityPrefetch = true
    private let catchUpBatchInterval: TimeInterval = 0.35

    var isConfigured: Bool {
        let settings = AISubtitleTranslationSettings.current()
        return settings.isEnabled && !settings.apiKey.isEmpty
    }

    var isActive: Bool {
        guard Self.isEnabledInSettings else { return false }
        let settings = AISubtitleTranslationSettings.current()
        return settings.isEnabled && !settings.apiKey.isEmpty && (settings.autoSelect || manualActivation)
    }

    /// The one setting that decides whether anything here runs. The playback clock asks ten
    /// times a second, so the off case (the default) answers from this single read instead of
    /// assembling the whole settings value (language lists, model names, the key lookup).
    private static var isEnabledInSettings: Bool {
        ProfileSettings.current.bool(forKey: SettingsKey.aiSubtitlesEnabled)
    }

    func translatedText(for cue: SubtitleCue) -> String? {
        guard isActive else { return nil }
        let settings = currentSettings ?? AISubtitleTranslationSettings.current()
        return translation(for: cue, settings: settings)
    }

    func isTranslating(cueIDs: some Sequence<Int>) -> Bool {
        cueIDs.contains { translatingCueIDs.contains($0) }
    }

    func setManualActivation(_ enabled: Bool) {
        manualActivation = enabled
        if !enabled && !AISubtitleTranslationSettings.current().autoSelect {
            deactivate()
            return
        }
        update(cues: lastCues, at: lastSourceTime)
    }

    func update(cues: [SubtitleCue], at sourceTime: Double) {
        let didSeek = abs(sourceTime - lastSourceTime) > 10
        lastCues = cues
        lastSourceTime = sourceTime
        if didSeek {
            cancelTranslationWork()
            translatingCueIDs = []
            failedCueIDs = []
            sessionID = UUID()
            nextBatchStartAt = .distantPast
            remainingPriorityCueIDs = []
            urgentPriorityCueID = nil
            needsPriorityPrefetch = true
        }

        guard Self.isEnabledInSettings else {
            deactivateIfNeeded()
            return
        }
        let settings = AISubtitleTranslationSettings.current()
        guard settings.isEnabled else {
            deactivate()
            return
        }
        guard cues.contains(where: { cue in
            guard let text = cue.text else { return false }
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else {
            // Do not validate credentials or announce AI translation until the
            // selected track has supplied actual text cues.
            deactivate()
            return
        }
        guard !settings.apiKey.isEmpty else {
            deactivate()
            report(.failure(AISubtitleTranslationError.missingAPIKey))
            return
        }
        guard settings.autoSelect || manualActivation else {
            deactivate()
            return
        }
        if currentSettings != settings {
            cancelTranslationWork()
            translatedTextByCueID = [:]
            translatedTextBySource = [:]
            translatingCueIDs = []
            failedCueIDs = []
            hasPermanentProviderFailure = false
            sessionID = UUID()
            currentSettings = settings
            nextBatchStartAt = .distantPast
            remainingPriorityCueIDs = []
            urgentPriorityCueID = nil
            needsPriorityPrefetch = true
        }

        startNextBatchIfNeeded(settings: settings)
    }

    func reset() {
        cancelTranslationWork()
        translatedTextByCueID = [:]
        translatedTextBySource = [:]
        translatingCueIDs = []
        sessionID = UUID()
        didReportSuccess = false
        didReportFailure = false
        failedCueIDs = []
        hasPermanentProviderFailure = false
        manualActivation = false
        lastCues = []
        lastSourceTime = 0
        currentSettings = nil
        nextBatchStartAt = .distantPast
        remainingPriorityCueIDs = []
        urgentPriorityCueID = nil
        needsPriorityPrefetch = true
    }

    private func startNextBatchIfNeeded(settings: AISubtitleTranslationSettings) {
        guard !hasPermanentProviderFailure,
              batchTask == nil,
              delayedBatchTask == nil else { return }
        let now = Date()
        guard now >= nextBatchStartAt else {
            scheduleNextBatch(at: nextBatchStartAt, settings: settings)
            return
        }

        let candidateCues = lastCues
            .filter { cue in
                cue.endTime >= lastSourceTime &&
                translation(for: cue, settings: settings) == nil &&
                    !failedCueIDs.contains(cue.id) &&
                    cue.text != nil
            }
            .sorted { lhs, rhs in
                let lhsDistance = max(0, lhs.startTime - lastSourceTime)
                let rhsDistance = max(0, rhs.startTime - lastSourceTime)
                if lhsDistance != rhsDistance { return lhsDistance < rhsDistance }
                return lhs.startTime < rhs.startTime
            }
            .compactMap { cue -> PendingCue? in
                guard let text = cue.text else { return nil }
                let source = Self.cleaned(text, stripHearingImpaired: settings.stripHearingImpaired)
                guard !source.isEmpty else {
                    translatedTextByCueID[cue.id] = ""
                    return nil
                }
                return PendingCue(
                    id: cue.id,
                    source: source,
                    sourceIdentity: Self.normalizedSource(source),
                    startTime: cue.startTime,
                    endTime: cue.endTime
                )
            }
        guard !candidateCues.isEmpty else { return }

        if needsPriorityPrefetch && remainingPriorityCueIDs.isEmpty {
            var lookaheadCues = candidateCues
                .filter { $0.startTime <= lastSourceTime + priorityLookaheadDuration }
            if lookaheadCues.isEmpty, let first = candidateCues.first {
                lookaheadCues = [first]
            }
            lookaheadCues = Array(lookaheadCues.prefix(maximumPriorityLookaheadCueCount))
            remainingPriorityCueIDs = lookaheadCues.map(\.id)
            urgentPriorityCueID = lookaheadCues.first(where: {
                $0.startTime <= lastSourceTime && $0.endTime >= lastSourceTime
            })?.id ?? lookaheadCues.first?.id
            needsPriorityPrefetch = false
        }
        let candidateCueIDs = Set(candidateCues.map(\.id))
        remainingPriorityCueIDs.removeAll { !candidateCueIDs.contains($0) }
        if let urgentPriorityCueID,
           !candidateCueIDs.contains(urgentPriorityCueID) {
            self.urgentPriorityCueID = nil
        }
        let availableCues = candidateCues.filter { !translatingCueIDs.contains($0.id) }

        if !remainingPriorityCueIDs.isEmpty {
            if let urgentPriorityCueID,
               let urgentCue = availableCues.first(where: { $0.id == urgentPriorityCueID }) {
                startPriorityTranslations(from: [urgentCue], settings: settings)
            }

            let lookaheadCues = availableCues.filter {
                remainingPriorityCueIDs.contains($0.id) && $0.id != urgentPriorityCueID
            }
            let lookaheadIDs = Set(
                AISubtitleBatching.batches(
                    lookaheadCues.map { .init(id: $0.id, text: $0.source) }
                )
                .first?
                .map(\.id) ?? []
            )
            let pendingLookaheadCues = lookaheadCues.filter { lookaheadIDs.contains($0.id) }
            if !pendingLookaheadCues.isEmpty {
                startBatchTranslation(pendingLookaheadCues, settings: settings)
            }
            return
        }

        guard let nextUntranslatedCue = availableCues.first,
              AISubtitleAdaptiveBuffer.shouldRefill(
                nextUntranslatedStart: nextUntranslatedCue.startTime,
                sourceTime: lastSourceTime
              ) else { return }
        let refillCues = availableCues.filter {
            AISubtitleAdaptiveBuffer.isInsideRefillWindow(
                cueStart: $0.startTime,
                sourceTime: lastSourceTime
            )
        }
        let pendingIDs = Set(
            AISubtitleBatching.batches(
                refillCues.map { .init(id: $0.id, text: $0.source) }
            )
            .first?
            .map(\.id) ?? []
        )
        let pendingCues = refillCues.filter { pendingIDs.contains($0.id) }
        guard !pendingCues.isEmpty else { return }

        startBatchTranslation(pendingCues, settings: settings)
    }

    private func startBatchTranslation(
        _ pendingCues: [PendingCue],
        settings: AISubtitleTranslationSettings
    ) {
        guard batchTask == nil, !pendingCues.isEmpty else { return }
        translatingCueIDs.formUnion(pendingCues.map(\.id))
        let activeSession = sessionID
        let profileScope = ProfileSettings.activeProfileScope
        batchTask = Task { [weak self] in
            do {
                var translations: [Int: String] = [:]
                var uncachedCues: [PendingCue] = []
                for cue in pendingCues {
                    if let cached = await AISubtitleTranslationCache.shared.translation(
                        for: cue.source,
                        targetLanguage: settings.targetLanguage,
                        model: settings.cacheModelIdentifier,
                        stripHearingImpaired: settings.stripHearingImpaired,
                        profileScope: profileScope
                    ) {
                        translations[cue.id] = cached
                    } else {
                        uncachedCues.append(cue)
                    }
                }

                if !uncachedCues.isEmpty {
                    let translated = try await AISubtitleBatchRecovery.translate(
                        uncachedCues.map { .init(id: $0.id, text: $0.source) }
                    ) { items in
                        try await AISubtitleTranslator.translateBatch(items, settings: settings)
                    }
                    var cacheEntries: [AISubtitleTranslationCache.PendingTranslation] = []
                    for cue in uncachedCues {
                        guard let text = translated[cue.id] else {
                            throw AISubtitleTranslationError.invalidResponse
                        }
                        let cleaned = Self.cleaned(
                            text,
                            stripHearingImpaired: settings.stripHearingImpaired
                        )
                        translations[cue.id] = cleaned
                        cacheEntries.append(
                            .init(translatedText: cleaned, source: cue.source)
                        )
                    }
                    await AISubtitleTranslationCache.shared.store(
                        cacheEntries,
                        targetLanguage: settings.targetLanguage,
                        model: settings.cacheModelIdentifier,
                        stripHearingImpaired: settings.stripHearingImpaired,
                        profileScope: profileScope
                    )
                }
                guard !Task.isCancelled,
                      let self,
                      self.sessionID == activeSession else { return }
                self.finishBatch(
                    cues: pendingCues,
                    translations: translations,
                    outcome: .success(())
                )
            } catch is CancellationError {
                guard let self, self.sessionID == activeSession else { return }
                self.batchTask = nil
                self.translatingCueIDs.subtract(pendingCues.map(\.id))
            } catch {
                guard !Task.isCancelled,
                      let self,
                      self.sessionID == activeSession else { return }
                self.finishBatch(
                    cues: pendingCues,
                    translations: [:],
                    outcome: .failure(error)
                )
            }
        }
    }

    private func startPriorityTranslations(
        from availableCues: [PendingCue],
        settings: AISubtitleTranslationSettings
    ) {
        let availablePriorityCues = availableCues.filter { cue in
            remainingPriorityCueIDs.contains(cue.id) && priorityTasks[cue.id] == nil
        }
        let slots = maximumConcurrentPriorityRequests - priorityTasks.count
        guard slots > 0 else { return }

        let activeSession = sessionID
        let profileScope = ProfileSettings.activeProfileScope
        for cue in availablePriorityCues.prefix(slots) {
            translatingCueIDs.insert(cue.id)
            priorityTasks[cue.id] = Task { [weak self] in
                do {
                    let translated: String
                    if let cached = await AISubtitleTranslationCache.shared.translation(
                        for: cue.source,
                        targetLanguage: settings.targetLanguage,
                        model: settings.cacheModelIdentifier,
                        stripHearingImpaired: settings.stripHearingImpaired,
                        profileScope: profileScope
                    ) {
                        translated = cached
                    } else {
                        let response = try await AISubtitleTranslator.translate(cue.source, settings: settings)
                        translated = Self.cleaned(
                            response,
                            stripHearingImpaired: settings.stripHearingImpaired
                        )
                        await AISubtitleTranslationCache.shared.store(
                            translated,
                            for: cue.source,
                            targetLanguage: settings.targetLanguage,
                            model: settings.cacheModelIdentifier,
                            stripHearingImpaired: settings.stripHearingImpaired,
                            profileScope: profileScope
                        )
                    }
                    guard !Task.isCancelled,
                          let self,
                          self.sessionID == activeSession else { return }
                    self.finishPriorityCue(cue, translated: translated, outcome: .success(()))
                } catch is CancellationError {
                    guard let self, self.sessionID == activeSession else { return }
                    self.priorityTasks[cue.id] = nil
                    self.translatingCueIDs.remove(cue.id)
                    self.startNextBatchIfNeeded(
                        settings: self.currentSettings ?? AISubtitleTranslationSettings.current()
                    )
                } catch {
                    guard !Task.isCancelled,
                          let self,
                          self.sessionID == activeSession else { return }
                    self.finishPriorityCue(cue, translated: nil, outcome: .failure(error))
                }
            }
        }
    }

    private func finishPriorityCue(
        _ cue: PendingCue,
        translated: String?,
        outcome: Result<Void, Error>
    ) {
        priorityTasks[cue.id] = nil
        translatingCueIDs.remove(cue.id)
        if urgentPriorityCueID == cue.id { urgentPriorityCueID = nil }
        switch outcome {
        case .success:
            if let translated {
                translatedTextByCueID[cue.id] = translated
                translatedTextBySource[cue.sourceIdentity] = translated
            }
            remainingPriorityCueIDs.removeAll { $0 == cue.id }
            report(outcome)
            startNextBatchIfNeeded(settings: currentSettings ?? AISubtitleTranslationSettings.current())
        case .failure(let error):
            failedCueIDs.insert(cue.id)
            remainingPriorityCueIDs.removeAll { $0 == cue.id }
            if (error as? AISubtitleTranslationError)?.isPermanentLimitError == true {
                stopTranslationAfterPermanentProviderFailure()
            }
            report(outcome)
            if !hasPermanentProviderFailure {
                startNextBatchIfNeeded(settings: currentSettings ?? AISubtitleTranslationSettings.current())
            }
        }
        onCueTranslationResolved?(cue.id)
    }

    private func finishBatch(
        cues: [PendingCue],
        translations: [Int: String],
        outcome: Result<Void, Error>
    ) {
        batchTask = nil
        translatingCueIDs.subtract(cues.map(\.id))
        let completedIDs = Set(cues.map(\.id))
        remainingPriorityCueIDs.removeAll { completedIDs.contains($0) }
        switch outcome {
        case .success:
            translatedTextByCueID.merge(translations) { _, replacement in replacement }
            for cue in cues {
                if let translated = translations[cue.id] {
                    translatedTextBySource[cue.sourceIdentity] = translated
                }
            }
            if let nextStart = nextUntranslatedCueStart(settings: currentSettings),
               AISubtitleAdaptiveBuffer.shouldRefill(
                nextUntranslatedStart: nextStart,
                sourceTime: lastSourceTime
               ) {
                nextBatchStartAt = Date().addingTimeInterval(catchUpBatchInterval)
            } else {
                nextBatchStartAt = .distantPast
            }
            report(outcome)
            startNextBatchIfNeeded(settings: currentSettings ?? AISubtitleTranslationSettings.current())
        case .failure(let error):
            failedCueIDs.formUnion(cues.map(\.id))
            if (error as? AISubtitleTranslationError)?.isPermanentLimitError == true {
                stopTranslationAfterPermanentProviderFailure()
            }
            report(outcome)
            if !hasPermanentProviderFailure {
                startNextBatchIfNeeded(settings: currentSettings ?? AISubtitleTranslationSettings.current())
            }
        }
        cues.forEach { onCueTranslationResolved?($0.id) }
    }

    private func nextUntranslatedCueStart(
        settings: AISubtitleTranslationSettings?
    ) -> Double? {
        guard let settings else { return nil }
        return lastCues.lazy
            .filter { cue in
                cue.endTime >= self.lastSourceTime &&
                    !self.failedCueIDs.contains(cue.id) &&
                    cue.text != nil &&
                    self.translation(for: cue, settings: settings) == nil
            }
            .compactMap { cue -> Double? in
                guard let text = cue.text else { return nil }
                let source = Self.cleaned(
                    text,
                    stripHearingImpaired: settings.stripHearingImpaired
                )
                return source.isEmpty ? nil : cue.startTime
            }
            .min()
    }

    private func scheduleNextBatch(at date: Date, settings: AISubtitleTranslationSettings) {
        delayedBatchTask?.cancel()
        let activeSession = sessionID
        let delay = max(0, date.timeIntervalSinceNow)
        delayedBatchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled,
                  let self,
                  self.sessionID == activeSession else { return }
            self.delayedBatchTask = nil
            self.startNextBatchIfNeeded(settings: settings)
        }
    }

    private func report(_ outcome: Result<Void, Error>) {
        switch outcome {
        case .success where !didReportSuccess:
            didReportSuccess = true
            onFirstOutcome?(outcome)
        case .failure where !didReportFailure:
            didReportFailure = true
            onFirstOutcome?(outcome)
        default:
            break
        }
    }

    private func deactivate() {
        cancelTranslationWork()
        failedCueIDs = []
        hasPermanentProviderFailure = false
        currentSettings = nil
        sessionID = UUID()
        nextBatchStartAt = .distantPast
        remainingPriorityCueIDs = []
        urgentPriorityCueID = nil
        needsPriorityPrefetch = true
        if !translatedTextByCueID.isEmpty { translatedTextByCueID = [:] }
        if !translatedTextBySource.isEmpty { translatedTextBySource = [:] }
        if !translatingCueIDs.isEmpty { translatingCueIDs = [] }
    }

    /// `deactivate()` for the per-tick path. A session that never activated has nothing to clear,
    /// and the next activation resets the remaining bookkeeping itself (`currentSettings != settings`).
    private func deactivateIfNeeded() {
        guard currentSettings != nil
            || batchTask != nil || delayedBatchTask != nil || !priorityTasks.isEmpty
            || !translatedTextByCueID.isEmpty || !translatedTextBySource.isEmpty
            || !translatingCueIDs.isEmpty || !failedCueIDs.isEmpty
            || hasPermanentProviderFailure else { return }
        deactivate()
    }

    private func cancelTranslationWork() {
        batchTask?.cancel()
        delayedBatchTask?.cancel()
        priorityTasks.values.forEach { $0.cancel() }
        batchTask = nil
        delayedBatchTask = nil
        priorityTasks = [:]
    }

    private func stopTranslationAfterPermanentProviderFailure() {
        hasPermanentProviderFailure = true
        cancelTranslationWork()
        translatingCueIDs = []
        remainingPriorityCueIDs = []
        urgentPriorityCueID = nil
        nextBatchStartAt = .distantPast
    }

    /// Removes the common SDH / hearing-impaired annotations before the cue is
    /// sent and after the model responds. Dialogue on the same cue is retained.
    static func cleaned(_ text: String, stripHearingImpaired: Bool) -> String {
        var result = text
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(
                of: #"\{(\\(?:an\d+|pos\([^)]*\)|fn[^{}\\\s]+|r[^{}\\\s]+|fad\([^)]*\)|fade\([^)]*\)|[1-4]?c&[Hh]?[0-9A-Fa-f]+&?|[1-4]?a&[Hh]?[0-9A-Fa-f]+&?|alpha&[Hh]?[0-9A-Fa-f]+&?|[biuso]\d+|fs\d+|fsc[xy]\d+|fsp\d+|fr[xyz]?\d+|fe\d+|k[f|o]?\d+|q\d+|p\d+|pbo\d+|bord\d+|shad\d+|blur\d+|be\d+|clip\([^)]*\)|iclip\([^)]*\)|t\([^)]*\)|move\([^)]*\)|org\([^)]*\))[^{}\\]*)+\}"#,
                with: "",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard stripHearingImpaired else { return result }
        result = result
            .replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\([^\)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "[♪♫]", with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    /// Aether can recreate a cue with a new ID after seeking. Keep the
    /// on-screen translation associated with its normalized source text too.
    static func normalizedSource(_ text: String) -> String {
        text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func translation(
        for cue: SubtitleCue,
        settings: AISubtitleTranslationSettings
    ) -> String? {
        if let translated = translatedTextByCueID[cue.id] {
            return translated
        }
        guard let source = cue.text else { return nil }
        let cleaned = Self.cleaned(source, stripHearingImpaired: settings.stripHearingImpaired)
        return translatedTextBySource[Self.normalizedSource(cleaned)]
    }
}

enum AISubtitleTranslationError: LocalizedError {
    case missingAPIKey
    case invalidResponse
    case service(statusCode: Int, message: String, retryAfter: TimeInterval?)

    var isRetryable: Bool {
        switch self {
        case .service(let statusCode, _, _):
            return !isPermanentLimitError
                && (statusCode == 429 || (500...599).contains(statusCode))
        case .missingAPIKey, .invalidResponse:
            return false
        }
    }

    var isPermanentLimitError: Bool {
        guard case .service(_, let message, let retryAfter) = self else { return false }
        // Providers commonly describe temporary RPM/TPM throttles as a
        // "quota" error. A retry hint means the condition is temporary.
        guard retryAfter == nil else { return false }
        return Self.isPermanentQuotaOrBillingLimit(message)
    }

    var shouldSplitBatch: Bool {
        switch self {
        case .invalidResponse:
            return true
        case .service(let statusCode, let message, _):
            let normalized = message.lowercased()
            return statusCode == 413
                || ((400...499).contains(statusCode)
                    && ["too large", "context length", "token limit", "maximum tokens", "request size"]
                        .contains { normalized.contains($0) })
        case .missingAPIKey:
            return false
        }
    }

    var retryAfter: TimeInterval? {
        guard case .service(_, _, let retryAfter) = self else { return nil }
        return retryAfter
    }

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Add an API key for the selected provider in Settings → Integrations → AI Subtitles."
        case .invalidResponse:
            return "The AI subtitle provider returned no translated text. Original subtitles will remain visible."
        case .service where isPermanentLimitError:
            return "AI subtitle translation stopped because the provider reported a quota, billing, credit, or daily limit. Original subtitles will remain visible."
        case .service(_, let message, _):
            return message
        }
    }

    private static func isPermanentQuotaOrBillingLimit(_ message: String) -> Bool {
        let normalized = message.lowercased()
        return [
            "billing",
            "credit",
            "daily limit",
            "daily-limit",
            "daily quota",
            "quota exhausted",
            "quota_exhausted",
            "insufficient quota",
            "insufficient funds",
            "payment required",
        ].contains { normalized.contains($0) }
    }
}

struct AISubtitleTranslationItem: Sendable {
    let id: Int
    let text: String
}

/// Batches always end at a cue boundary. The estimates deliberately reserve
/// room for the translation prompt, JSON envelope, and a longer translated
/// response, not just the source text sent to the provider.
enum AISubtitleBatching {
    static let maximumCueCount = 40
    static let maximumEstimatedRequestBytes = 24_000
    static let maximumEstimatedRequestTokens = 6_000

    static func batches(_ items: [AISubtitleTranslationItem]) -> [[AISubtitleTranslationItem]] {
        guard !items.isEmpty else { return [] }
        var result: [[AISubtitleTranslationItem]] = []
        var batch: [AISubtitleTranslationItem] = []

        for item in items {
            let candidate = batch + [item]
            if !batch.isEmpty && !fits(candidate) {
                result.append(batch)
                batch = [item]
            } else {
                batch = candidate
            }
        }
        if !batch.isEmpty { result.append(batch) }
        return result
    }

    static func splitInHalf(_ items: [AISubtitleTranslationItem]) -> (
        [AISubtitleTranslationItem], [AISubtitleTranslationItem]
    ) {
        let midpoint = items.count / 2
        return (Array(items[..<midpoint]), Array(items[midpoint...]))
    }

    static func estimatedInputTokens(for items: [AISubtitleTranslationItem]) -> Int {
        let sourceBytes = items.reduce(0) { $0 + $1.text.utf8.count }
        // Subtitle text is mostly Latin but names and CJK content can cost
        // more; three bytes per token is a conservative lightweight estimate.
        return (sourceBytes + 2) / 3
    }

    static func estimatedRequestBytes(for items: [AISubtitleTranslationItem]) -> Int {
        let sourceBytes = items.reduce(0) { $0 + $1.text.utf8.count }
        let jsonAndIDOverhead = items.count * 48
        let promptReserve = 1_800
        let outputReserve = Int(Double(sourceBytes) * 1.8) + items.count * 64
        return promptReserve + sourceBytes + jsonAndIDOverhead + outputReserve
    }

    static func estimatedRequestTokens(for items: [AISubtitleTranslationItem]) -> Int {
        let input = estimatedInputTokens(for: items)
        let promptAndJSONReserve = 420 + items.count * 12
        let translatedOutputReserve = Int(Double(input) * 1.8)
        return promptAndJSONReserve + input + translatedOutputReserve
    }

    static func outputTokenLimit(for items: [AISubtitleTranslationItem]) -> Int {
        let sourceTokens = estimatedInputTokens(for: items)
        let jsonOverhead = items.count * 8 + 160
        let output = Int(Double(sourceTokens) * 1.8) + jsonOverhead
        return min(2_048, max(512, output))
    }

    private static func fits(_ items: [AISubtitleTranslationItem]) -> Bool {
        // A single cue cannot be split further. Send it by itself so a
        // provider-specific size error can be surfaced without dropping it.
        guard items.count > 1 else { return true }
        return items.count <= maximumCueCount
            && estimatedRequestBytes(for: items) <= maximumEstimatedRequestBytes
            && estimatedRequestTokens(for: items) <= maximumEstimatedRequestTokens
    }
}

enum AISubtitleBatchRecovery {
    static let maximumInvalidResponseSplitDepth = 2

    static func translate(
        _ items: [AISubtitleTranslationItem],
        operation: @escaping ([AISubtitleTranslationItem]) async throws -> [Int: String]
    ) async throws -> [Int: String] {
        try await translate(
            items,
            invalidResponseSplitDepth: 0,
            operation: operation
        )
    }

    private static func translate(
        _ items: [AISubtitleTranslationItem],
        invalidResponseSplitDepth: Int,
        operation: @escaping ([AISubtitleTranslationItem]) async throws -> [Int: String]
    ) async throws -> [Int: String] {
        do {
            let translations = try await operation(items)
            try validate(translations, for: items)
            return translations
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard items.count > 1,
                  let translationError = error as? AISubtitleTranslationError,
                  translationError.shouldSplitBatch else {
                throw error
            }
            let nextInvalidResponseSplitDepth: Int
            if case .invalidResponse = translationError {
                guard invalidResponseSplitDepth < maximumInvalidResponseSplitDepth else {
                    throw error
                }
                nextInvalidResponseSplitDepth = invalidResponseSplitDepth + 1
            } else {
                // Explicit request-size/context errors may keep splitting down
                // to one cue; malformed model output gets only a small budget.
                nextInvalidResponseSplitDepth = invalidResponseSplitDepth
            }
            let (first, second) = AISubtitleBatching.splitInHalf(items)
            let firstTranslations = try await translate(
                first,
                invalidResponseSplitDepth: nextInvalidResponseSplitDepth,
                operation: operation
            )
            let secondTranslations = try await translate(
                second,
                invalidResponseSplitDepth: nextInvalidResponseSplitDepth,
                operation: operation
            )
            var combined = firstTranslations
            for (id, text) in secondTranslations {
                guard combined[id] == nil else {
                    throw AISubtitleTranslationError.invalidResponse
                }
                combined[id] = text
            }
            try validate(combined, for: items)
            return combined
        }
    }

    private static func validate(
        _ translations: [Int: String],
        for items: [AISubtitleTranslationItem]
    ) throws {
        let expectedIDs = Set(items.map(\.id))
        guard expectedIDs.count == items.count,
              translations.count == expectedIDs.count,
              Set(translations.keys) == expectedIDs,
              translations.values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw AISubtitleTranslationError.invalidResponse
        }
    }
}

enum AISubtitleRetryPolicy {
    static let maximumAttempts = 5

    /// `completedAttempts` includes the failed request that just completed.
    static func delay(
        for error: Error,
        completedAttempts: Int,
        jitterMultiplier: Double? = nil
    ) -> TimeInterval? {
        guard completedAttempts < maximumAttempts else { return nil }
        if let error = error as? AISubtitleTranslationError,
           error.isRetryable {
            if let retryAfter = error.retryAfter { return retryAfter }
        } else if let error = error as? URLError,
                  error.code != .cancelled {
            // Network transport errors have no server retry hint.
        } else {
            return nil
        }
        let baseDelay = min(60, pow(2, Double(completedAttempts - 1)) * 4)
        let jitter = jitterMultiplier ?? Double.random(in: 0.85...1.15)
        return min(60, baseDelay * min(1.15, max(0.85, jitter)))
    }

    static func retryAfter(from headerValue: String, now: Date = Date()) -> TimeInterval? {
        let trimmed = headerValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let seconds = TimeInterval(trimmed), seconds >= 0 { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: trimmed) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }
}

actor AISubtitleRequestPacer {
    struct Scope: Hashable, Sendable {
        let provider: String
        let model: String
    }

    static let shared = AISubtitleRequestPacer()

    private let minimumSpacing: TimeInterval
    private var nextStartByScope: [Scope: Date] = [:]
    private var acquisitionCountByScope: [Scope: Int] = [:]

    init(minimumSpacing: TimeInterval = 0.35) {
        self.minimumSpacing = max(0, minimumSpacing)
    }

    func acquire(provider: String, model: String) async throws {
        let scope = Scope(provider: provider.lowercased(), model: model.lowercased())
        let now = Date()
        let scheduled = max(now, nextStartByScope[scope] ?? now)
        nextStartByScope[scope] = scheduled.addingTimeInterval(minimumSpacing)
        acquisitionCountByScope[scope, default: 0] += 1
        let delay = scheduled.timeIntervalSince(now)
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        try Task.checkCancellation()
    }

    func acquisitionCount(provider: String, model: String) -> Int {
        acquisitionCountByScope[
            Scope(provider: provider.lowercased(), model: model.lowercased())
        ] ?? 0
    }
}

enum AISubtitleTranslator {
    static func translate(
        _ source: String,
        settings: AISubtitleTranslationSettings,
        session: URLSession = .shared,
        pacer: AISubtitleRequestPacer = .shared
    ) async throws -> String {
        guard !settings.apiKey.isEmpty else { throw AISubtitleTranslationError.missingAPIKey }
        return try await execute(settings: settings, pacer: pacer) {
            switch settings.provider {
            case .gemini:
                return try await GeminiSubtitleTranslator.translate(
                    source,
                    to: settings.targetLanguage,
                    model: settings.model,
                    apiKey: settings.apiKey,
                    session: session
                )
            case .openRouter:
                return try await OpenRouterSubtitleTranslator.translate(
                    source,
                    to: settings.targetLanguage,
                    model: settings.model,
                    apiKey: settings.apiKey,
                    session: session
                )
            }
        }
    }

    static func translateBatch(
        _ items: [AISubtitleTranslationItem],
        settings: AISubtitleTranslationSettings,
        session: URLSession = .shared,
        pacer: AISubtitleRequestPacer = .shared
    ) async throws -> [Int: String] {
        guard !settings.apiKey.isEmpty else { throw AISubtitleTranslationError.missingAPIKey }
        return try await execute(settings: settings, pacer: pacer) {
            switch settings.provider {
            case .gemini:
                return try await GeminiSubtitleTranslator.translateBatch(
                    items,
                    to: settings.targetLanguage,
                    model: settings.model,
                    apiKey: settings.apiKey,
                    session: session
                )
            case .openRouter:
                return try await OpenRouterSubtitleTranslator.translateBatch(
                    items,
                    to: settings.targetLanguage,
                    model: settings.model,
                    apiKey: settings.apiKey,
                    session: session
                )
            }
        }
    }

    private static func execute<T>(
        settings: AISubtitleTranslationSettings,
        pacer: AISubtitleRequestPacer,
        operation: @escaping () async throws -> T
    ) async throws -> T {
        var completedAttempts = 0
        while true {
            try Task.checkCancellation()
            try await pacer.acquire(provider: settings.provider.rawValue, model: settings.model)
            do {
                return try await operation()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                completedAttempts += 1
                guard let delay = AISubtitleRetryPolicy.delay(
                    for: error,
                    completedAttempts: completedAttempts
                ) else {
                    throw error
                }
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }
}

enum GeminiSubtitleTranslator {
    typealias BatchItem = AISubtitleTranslationItem

    private struct RequestBody: Encodable {
        let contents: [Content]
        let generationConfig: GenerationConfig
    }

    private struct Content: Encodable {
        let parts: [Part]
    }

    private struct Part: Encodable {
        let text: String
    }

    private struct GenerationConfig: Encodable {
        let temperature: Double
        let topP: Double?
        let topK: Int?
        let maxOutputTokens: Int
        let responseMimeType: String?
        let thinkingConfig: ThinkingConfig

        private enum CodingKeys: String, CodingKey {
            case temperature
            case topP
            case topK
            case maxOutputTokens
            case responseMimeType
            case thinkingConfig
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(temperature, forKey: .temperature)
            try container.encodeIfPresent(topP, forKey: .topP)
            try container.encodeIfPresent(topK, forKey: .topK)
            try container.encode(maxOutputTokens, forKey: .maxOutputTokens)
            try container.encodeIfPresent(responseMimeType, forKey: .responseMimeType)
            try container.encode(thinkingConfig, forKey: .thinkingConfig)
        }
    }

    private struct ThinkingConfig: Encodable {
        /// Gemini 3's minimum level is the closest supported equivalent to
        /// disabling reasoning; its API does not permit turning it fully off.
        let thinkingLevel: String
    }

    private struct ResponseBody: Decodable {
        let candidates: [Candidate]?
    }

    private struct Candidate: Decodable {
        let content: ResponseContent?
    }

    private struct ResponseContent: Decodable {
        let parts: [ResponsePart]?
    }

    private struct ResponsePart: Decodable {
        let text: String?
        let thought: Bool?
    }

    private struct ErrorBody: Decodable {
        let error: APIError?
    }

    private struct APIError: Decodable {
        let message: String?
    }

    private struct BatchInput: Encodable {
        let id: Int
        let text: String
    }

    private struct BatchOutput: Decodable {
        let id: Int
        let text: String
    }

    static func translate(
        _ source: String,
        to targetLanguage: String,
        model: String,
        apiKey: String,
        session: URLSession = .shared
    ) async throws -> String {
        let prompt = """
        Translate the film or television subtitle enclosed in <subtitle> into \(targetLanguage).
        Return only natural subtitle text. Preserve meaning, dialogue tone, character voice, proper names, and line breaks; do not add labels, explanations, quotation marks, or annotations.
        <subtitle>
        \(source)
        </subtitle>
        """
        let body = RequestBody(
            contents: [Content(parts: [Part(text: prompt)])],
            generationConfig: generationConfig(
                model: model,
                maxOutputTokens: 256,
                responseMimeType: nil
            )
        )
        let text = try await generate(
            body,
            model: model,
            apiKey: apiKey,
            timeout: 12,
            session: session
        )
        guard !text.isEmpty else { throw AISubtitleTranslationError.invalidResponse }
        return text
    }

    static func translateBatch(
        _ items: [BatchItem],
        to targetLanguage: String,
        model: String,
        apiKey: String,
        session: URLSession = .shared
    ) async throws -> [Int: String] {
        guard !items.isEmpty else { return [:] }
        let source = try String(
            decoding: JSONEncoder().encode(items.map { BatchInput(id: $0.id, text: $0.text) }),
            as: UTF8.self
        )
        let prompt = """
        Translate every film or television subtitle in the JSON array into \(targetLanguage).
        Return only a JSON array. Each output object must contain the original integer `id` and its translated `text`.
        Include every input id exactly once. Use neighbouring cues only to resolve dialogue context. Preserve meaning, tone, character voice, proper names, and line breaks. Do not add labels, explanations, quotation marks, or annotations.
        <subtitles>
        \(source)
        </subtitles>
        """
        let body = RequestBody(
            contents: [Content(parts: [Part(text: prompt)])],
            generationConfig: generationConfig(
                model: model,
                maxOutputTokens: AISubtitleBatching.outputTokenLimit(for: items),
                // Gemma 4 supports generateContent, but it is not listed for
                // Gemini structured output. Its prompt still requests JSON.
                responseMimeType: isGemma4(model) ? nil : "application/json"
            )
        )
        let response = try await generate(
            body,
            model: model,
            apiKey: apiKey,
            timeout: 30,
            session: session
        )
        guard let outputs = try? JSONDecoder().decode(
            [BatchOutput].self,
            from: Data(stripMarkdownCodeFence(from: response).utf8)
        ) else {
            throw AISubtitleTranslationError.invalidResponse
        }
        let expectedIDs = Set(items.map(\.id))
        var translations: [Int: String] = [:]
        for output in outputs {
            let text = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard expectedIDs.contains(output.id), !text.isEmpty, translations[output.id] == nil else {
                throw AISubtitleTranslationError.invalidResponse
            }
            translations[output.id] = text
        }
        guard translations.count == expectedIDs.count else {
            throw AISubtitleTranslationError.invalidResponse
        }
        return translations
    }

    private static func generate(
        _ body: RequestBody,
        model: String,
        apiKey: String,
        timeout: TimeInterval,
        session: URLSession
    ) async throws -> String {
        guard let url = URL(
            string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
        ) else {
            throw AISubtitleTranslationError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = timeout
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AISubtitleTranslationError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let serviceError = try? JSONDecoder().decode(ErrorBody.self, from: data)
            throw AISubtitleTranslationError.service(
                statusCode: http.statusCode,
                message: serviceError?.error?.message ?? "Gemini request failed (HTTP \(http.statusCode)).",
                retryAfter: retryAfter(from: http)
            )
        }
        let decoded = try JSONDecoder().decode(ResponseBody.self, from: data)
        let text = decoded.candidates?
            .flatMap { $0.content?.parts ?? [] }
            .filter { $0.thought != true }
            .compactMap(\.text)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stripGemmaThoughtChannel(from: text, model: model)
    }

    private static func generationConfig(
        model: String,
        maxOutputTokens: Int,
        responseMimeType: String?
    ) -> GenerationConfig {
        let gemma4 = isGemma4(model)
        return GenerationConfig(
            temperature: gemma4 ? 1.0 : 0.1,
            topP: gemma4 ? 0.95 : nil,
            topK: gemma4 ? 64 : nil,
            maxOutputTokens: maxOutputTokens,
            responseMimeType: responseMimeType,
            thinkingConfig: ThinkingConfig(thinkingLevel: "minimal")
        )
    }

    private static func isGemma4(_ model: String) -> Bool {
        model.lowercased().hasPrefix("gemma-4-")
    }

    private static func stripGemmaThoughtChannel(from text: String, model: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isGemma4(model),
              let marker = trimmed.range(of: "<channel|>", options: .backwards) else {
            return trimmed
        }
        return String(trimmed[marker.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripMarkdownCodeFence(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        let withoutOpeningFence = trimmed.drop { $0 != "\n" }.dropFirst()
        return String(withoutOpeningFence)
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        return AISubtitleRetryPolicy.retryAfter(from: value)
    }
}

enum OpenRouterSubtitleTranslator {
    private static let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    private static let systemPrompt = "You are an expert film and television subtitle translator. Translate only dialogue and on-screen text. Preserve meaning, tone, character voice, proper names, and subtitle line breaks. Do not add explanations, summaries, censoring, or annotations. Follow the requested output format exactly."

    private struct RequestBody: Encodable {
        let model: String
        let messages: [Message]
        let temperature: Double
        let maxTokens: Int
        let reasoning: Reasoning?

        private enum CodingKeys: String, CodingKey {
            case model, messages, temperature, reasoning
            case maxTokens = "max_tokens"
        }
    }

    struct Reasoning: Encodable, Equatable {
        let effort: String?
        let enabled: Bool?

        static let minimal = Reasoning(effort: "minimal", enabled: nil)
        static let disabled = Reasoning(effort: nil, enabled: false)

        private enum CodingKeys: String, CodingKey {
            case effort, enabled
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(effort, forKey: .effort)
            try container.encodeIfPresent(enabled, forKey: .enabled)
        }
    }

    private struct Message: Encodable {
        let role: String
        let content: String
    }

    private struct ResponseBody: Decodable {
        let choices: [Choice]?
    }

    private struct Choice: Decodable {
        let message: ResponseMessage?
    }

    private struct ResponseMessage: Decodable {
        let content: String?
    }

    private struct ErrorBody: Decodable {
        let error: APIError?
    }

    private struct APIError: Decodable {
        let message: String?
    }

    private struct BatchInput: Encodable {
        let id: Int
        let text: String
    }

    private struct BatchOutput: Decodable {
        let id: Int
        let text: String
    }

    static func translate(
        _ source: String,
        to targetLanguage: String,
        model: String,
        apiKey: String,
        session: URLSession = .shared
    ) async throws -> String {
        let prompt = """
        Translate the film or television subtitle enclosed in <subtitle> into \(targetLanguage).
        Return only natural subtitle text. Preserve meaning, dialogue tone, character voice, proper names, and line breaks; do not add labels, explanations, quotation marks, or annotations.
        <subtitle>
        \(source)
        </subtitle>
        """
        let text = try await complete(
            model: model,
            prompt: prompt,
            apiKey: apiKey,
            maxTokens: 256,
            timeout: 12,
            session: session
        )
        guard !text.isEmpty else { throw AISubtitleTranslationError.invalidResponse }
        return text
    }

    static func translateBatch(
        _ items: [AISubtitleTranslationItem],
        to targetLanguage: String,
        model: String,
        apiKey: String,
        session: URLSession = .shared
    ) async throws -> [Int: String] {
        guard !items.isEmpty else { return [:] }
        let source = try String(
            decoding: JSONEncoder().encode(items.map { BatchInput(id: $0.id, text: $0.text) }),
            as: UTF8.self
        )
        let prompt = """
        Translate every film or television subtitle in the JSON array into \(targetLanguage).
        Return only a JSON array. Each output object must contain the original integer `id` and its translated `text`.
        Include every input id exactly once. Use neighbouring cues only to resolve dialogue context. Preserve meaning, tone, character voice, proper names, and line breaks. Do not add labels, explanations, quotation marks, or annotations.
        <subtitles>
        \(source)
        </subtitles>
        """
        let response = try await complete(
            model: model,
            prompt: prompt,
            apiKey: apiKey,
            maxTokens: batchOutputTokenLimit(for: items),
            timeout: 30,
            session: session
        )
        guard let outputs = try? JSONDecoder().decode(
            [BatchOutput].self,
            from: Data(stripMarkdownCodeFence(from: response).utf8)
        ) else {
            throw AISubtitleTranslationError.invalidResponse
        }
        let expectedIDs = Set(items.map(\.id))
        var translations: [Int: String] = [:]
        for output in outputs {
            let text = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard expectedIDs.contains(output.id), !text.isEmpty, translations[output.id] == nil else {
                throw AISubtitleTranslationError.invalidResponse
            }
            translations[output.id] = text
        }
        guard translations.count == expectedIDs.count else {
            throw AISubtitleTranslationError.invalidResponse
        }
        return translations
    }

    static func reasoning(for model: String) -> Reasoning {
        requiresMandatoryReasoning(model) ? .minimal : .disabled
    }

    static func requiresMandatoryReasoning(_ model: String) -> Bool {
        let lower = model.lowercased()
        if lower.contains("gemini-2.5-pro") {
            return true
        }
        if lower.contains("gemini-pro-latest") || lower.contains("gemini-flash-latest") || lower.contains("gemini-omni") {
            return true
        }
        if let geminiRange = lower.range(of: "gemini-") {
            let after = lower[geminiRange.upperBound...]
            if let major = after.first, major.isNumber, (major.wholeNumberValue ?? 0) >= 3 {
                return true
            }
        }
        if lower.contains("-thinking")
            || lower.contains("deepseek-r1")
            || lower.contains("deepseek/r1")
            || lower.contains("/o1") || lower.hasPrefix("o1-") || lower.hasPrefix("o1/")
            || lower.contains("/o3") || lower.hasPrefix("o3-") || lower.hasPrefix("o3/")
            || lower.contains("/o4") || lower.hasPrefix("o4-") || lower.hasPrefix("o4/")
            || lower.contains("claude-fable")
            || lower.contains("claude-sonnet-5.5")
            || lower.contains("claude-opus-5.5") {
            return true
        }
        return false
    }

    private static func complete(
        model: String,
        prompt: String,
        apiKey: String,
        maxTokens: Int,
        timeout: TimeInterval,
        session: URLSession
    ) async throws -> String {
        try await complete(
            model: model,
            prompt: prompt,
            apiKey: apiKey,
            maxTokens: maxTokens,
            reasoning: reasoning(for: model),
            timeout: timeout,
            session: session
        )
    }

    private static func complete(
        model: String,
        prompt: String,
        apiKey: String,
        maxTokens: Int,
        reasoning: Reasoning,
        timeout: TimeInterval,
        session: URLSession
    ) async throws -> String {
        let body = RequestBody(
            model: model,
            messages: [
                Message(role: "system", content: systemPrompt),
                Message(role: "user", content: prompt),
            ],
            temperature: 0.1,
            maxTokens: maxTokens,
            reasoning: reasoning
        )
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = timeout
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AISubtitleTranslationError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let serviceError = try? JSONDecoder().decode(ErrorBody.self, from: data)
            let errorMessage = serviceError?.error?.message ?? "OpenRouter request failed (HTTP \(http.statusCode))."
            if reasoning != .minimal,
               http.statusCode == 400,
               errorMessage.localizedCaseInsensitiveContains("reasoning is mandatory") {
                return try await complete(
                    model: model,
                    prompt: prompt,
                    apiKey: apiKey,
                    maxTokens: maxTokens,
                    reasoning: .minimal,
                    timeout: timeout,
                    session: session
                )
            }
            throw AISubtitleTranslationError.service(
                statusCode: http.statusCode,
                message: errorMessage,
                retryAfter: retryAfter(from: http)
            )
        }
        let decoded = try JSONDecoder().decode(ResponseBody.self, from: data)
        return decoded.choices?
            .compactMap { $0.message?.content }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Translation does not benefit from hidden reasoning. For models that
    /// support turning it off, reasoning is disabled. For models where reasoning
    /// is mandatory (such as Gemini 3 and Gemini 2.5 Pro), we request minimal
    /// effort instead. The dynamic completion cap also prevents a short batch
    /// from consuming the former blanket 4,096-token allowance.
    static func batchOutputTokenLimit(for items: [AISubtitleTranslationItem]) -> Int {
        AISubtitleBatching.outputTokenLimit(for: items)
    }

    private static func stripMarkdownCodeFence(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        let withoutOpeningFence = trimmed.drop { $0 != "\n" }.dropFirst()
        return String(withoutOpeningFence)
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        return AISubtitleRetryPolicy.retryAfter(from: value)
    }
}

@MainActor
enum AetherExternalSubtitleIdentity {
    static func accepted(
        _ subtitles: [NuvioSubtitle]
    ) -> [(subtitle: NuvioSubtitle, url: URL)] {
        subtitles.compactMap { subtitle in
            guard !subtitle.url.isEmpty, let url = URL(string: subtitle.url) else { return nil }
            return (subtitle, url)
        }
    }
}

@MainActor
struct AetherExternalSubtitleRegistration {
    let tracks: [ExternalSubtitleTrack]
    let urlsByTrackID: [Int: String]

    static func make(
        subtitles: [NuvioSubtitle],
        sourceURL: URL? = nil,
        httpHeaders: [String: String] = [:]
    ) -> AetherExternalSubtitleRegistration {
        var tracks: [ExternalSubtitleTrack] = []
        var urlsByTrackID: [Int: String] = [:]
        for (subtitle, url) in AetherExternalSubtitleIdentity.accepted(subtitles) {
            let language = subtitle.language
            let id = AetherEngine.externalSubtitleTrackIDBase + tracks.count
            tracks.append(
                ExternalSubtitleTrack(
                    url: url,
                    name: subtitle.label ?? (language.isEmpty ? nil : language),
                    language: language.isEmpty ? nil : language,
                    httpHeaders: headers(for: url, matching: sourceURL, from: httpHeaders)
                )
            )
            urlsByTrackID[id] = subtitle.url
        }
        return AetherExternalSubtitleRegistration(tracks: tracks, urlsByTrackID: urlsByTrackID)
    }

    func preferredInitialTrackID(
        for preferredLanguages: [String],
        preferExternalSubtitles: Bool,
        preferredSubtitleFormat: SubtitleFormatPreference = .auto,
        preferredAudioLanguages: [String]
    ) -> Int? {
        guard preferExternalSubtitles, let primary = preferredLanguages.first else { return nil }
        let mayPreferForcedOnly = PlayerViewModel.allowsAutomaticForcedSubtitles
            && preferredAudioLanguages.contains { SubtitleLanguagePreferences.matches($0, target: primary) }
        guard !mayPreferForcedOnly else { return nil }
        var firstMatchID: Int?
        for (offset, track) in tracks.enumerated() {
            if !PlayerViewModel.isForcedSubtitleLabel(track.name),
               (SubtitleLanguagePreferences.matches(track.language, target: primary) ||
                SubtitleLanguagePreferences.matches(track.name, target: primary)) {
                let id = AetherEngine.externalSubtitleTrackIDBase + offset
                if preferredSubtitleFormat != .auto {
                    let candidate = SubtitleTrack(
                        id: "\(id)",
                        name: track.name ?? "",
                        language: track.language ?? "",
                        isSelected: false,
                        externalFilename: track.url.absoluteString,
                        codec: track.formatHint ?? ""
                    )
                    if preferredSubtitleFormat.matches(candidate) {
                        return id
                    }
                }
                if firstMatchID == nil { firstMatchID = id }
            }
        }
        return firstMatchID
    }

    /// Reuse video request headers only for subtitles on that same HTTP origin.
    static func headers(for subtitleURL: URL, matching sourceURL: URL?, from headers: [String: String]) -> [String: String] {
        guard !headers.isEmpty,
              let sourceURL,
              let subtitleScheme = subtitleURL.scheme?.lowercased(),
              let sourceScheme = sourceURL.scheme?.lowercased(),
              let subtitleHost = subtitleURL.host,
              let sourceHost = sourceURL.host,
              ["http", "https"].contains(subtitleScheme),
              subtitleScheme == sourceScheme,
              subtitleHost.caseInsensitiveCompare(sourceHost) == .orderedSame else {
            return [:]
        }
        let defaultPort = sourceScheme == "https" ? 443 : 80
        guard (subtitleURL.port ?? defaultPort) == (sourceURL.port ?? defaultPort) else {
            return [:]
        }
        return headers
    }
}

enum AetherPlaybackLifecyclePolicy {
    static let maximumActiveCancellationRetries = 1
    /// Brief Control Center / Siri / alert dismissals last a few seconds; tvOS Aerial screensaver
    /// requires >= 2 minutes of idle time and can invalidate AVPlayer items, Hardware decoders,
    /// or upstream sockets while paused.
    static let pausedInactiveReloadThreshold: TimeInterval = 15

    static func shouldReloadAfterBackground(state: PlaybackState) -> Bool {
        switch state {
        case .playing, .paused, .loading, .seeking:
            return true
        default:
            return false
        }
    }

    static func shouldResumeAfterBackground(
        state: PlaybackState,
        isPlayerPlaying: Bool,
        isTransportPlaying: Bool,
        previousIntent: Bool
    ) -> Bool {
        previousIntent
            || state == .playing
            || (state != .paused && (isPlayerPlaying || isTransportPlaying))
    }

    static func isPausedForInactiveTracking(
        state: PlaybackState,
        isPlayerPlaying: Bool,
        isTransportPlaying: Bool,
        isEnded: Bool
    ) -> Bool {
        guard !isEnded else { return false }
        if case .paused = state { return true }
        if case .loading = state { return false }
        if case .seeking = state { return false }
        return !isPlayerPlaying && !isTransportPlaying && state != .idle && !isErrorState(state)
    }

    static func shouldReloadOnBecomeActive(
        hasReloadableSession: Bool,
        needsForegroundReload: Bool,
        engineNeedsSessionRecovery: Bool,
        sawMediaServicesReset: Bool,
        wasPausedAtResign: Bool,
        inactiveDuration: TimeInterval?,
        thresholdSeconds: TimeInterval = pausedInactiveReloadThreshold
    ) -> Bool {
        guard hasReloadableSession else { return false }
        if needsForegroundReload || engineNeedsSessionRecovery || sawMediaServicesReset {
            return true
        }
        if wasPausedAtResign, let inactiveDuration, inactiveDuration >= thresholdSeconds {
            return true
        }
        return false
    }

    static func shouldRecoverOnTransportCommand(
        hasReloadableSession: Bool,
        needsForegroundReload: Bool,
        engineNeedsSessionRecovery: Bool,
        sawMediaServicesReset: Bool,
        engineState: PlaybackState
    ) -> Bool {
        guard hasReloadableSession else { return false }
        return needsForegroundReload
            || engineNeedsSessionRecovery
            || sawMediaServicesReset
            || engineState == .idle
            || isErrorState(engineState)
    }

    private static func isErrorState(_ state: PlaybackState) -> Bool {
        if case .error = state { return true }
        return false
    }

    enum ReloadFailureDisposition: Equatable {
        case ignore
        case keepPending
        case retryAfterTaskClears
        case report
    }

    static func reloadFailureDisposition(
        isCancellation: Bool,
        tokenIsCurrent: Bool,
        applicationIsActive: Bool,
        activeCancellationRetryCount: Int
    ) -> ReloadFailureDisposition {
        guard tokenIsCurrent else { return .ignore }
        guard applicationIsActive else { return .keepPending }
        if isCancellation {
            return activeCancellationRetryCount < maximumActiveCancellationRetries
                ? .retryAfterTaskClears
                : .report
        }
        return .report
    }
}

/// Pure sampling and lookup rules for the bounded seek-thumbnail index.
enum HybridSeekThumbnailPolicy {
    static let fineBucketSeconds: Double = 0.5
    static let coarseIntervalSeconds: Double = 60
    static let maximumCoarseSamples = 120
    static let maximumPreviewTimeError: Double = 0.5
    /// How far before the requested time the keyframe of a fast preview may be. While the
    /// user is moving, that keyframe is shown at once; the exact frame follows when they stop.
    static let maximumKeyframePreviewLead: Double = 12

    /// Whether a decoded still may be shown for `requestedSeconds`: exact requests within
    /// `maximumPreviewTimeError`, fast ones also from the keyframe before it.
    static func acceptsPreview(actualSeconds: Double?, requestedSeconds: Double, precise: Bool) -> Bool {
        guard let actualSeconds, actualSeconds.isFinite, requestedSeconds.isFinite else { return false }
        if abs(actualSeconds - requestedSeconds) <= maximumPreviewTimeError { return true }
        guard !precise else { return false }
        return actualSeconds < requestedSeconds
            && requestedSeconds - actualSeconds <= maximumKeyframePreviewLead
    }

    static func fineBucket(for seconds: Double) -> Int? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return Int(floor(seconds / fineBucketSeconds))
    }

    static func coarseSampleTimes(
        duration: Double,
        interval: Double = coarseIntervalSeconds,
        maximumSamples: Int = maximumCoarseSamples
    ) -> [Double] {
        guard duration.isFinite, duration >= interval, interval >= coarseIntervalSeconds,
              maximumSamples > 0 else { return [] }
        let count = min(maximumSamples, max(1, Int(ceil(duration / interval))))
        let chronological = (0..<count).map { (Double($0) + 0.5) * duration / Double(count) }
        var ordered: [Double] = []
        ordered.reserveCapacity(count)

        // Breadth-first subdivision: midpoint, quarters, eighths, ... gives
        // useful coverage across the whole title before local refinement.
        var ranges: [(Int, Int)] = [(0, count - 1)]
        while !ranges.isEmpty {
            let (lower, upper) = ranges.removeFirst()
            guard lower <= upper else { continue }
            let middle = (lower + upper) / 2
            ordered.append(chronological[middle])
            if lower < middle { ranges.append((lower, middle - 1)) }
            if middle < upper { ranges.append((middle + 1, upper)) }
        }
        return ordered.filter { $0 > 0 && $0 < duration }
    }

    static func coarseLookupTolerance(
        duration: Double,
        interval: Double = coarseIntervalSeconds,
        maximumSamples: Int = maximumCoarseSamples
    ) -> Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        // Coarse entries provide nearest-neighbor fallback coverage within a tight bounds
        // (<= 10 seconds) so distant frames are never shown as misleading matches.
        return min(10.0, max(2.0, duration / Double(max(1, maximumSamples * 6))))
    }

    static func acceptsCoarse(
        sampleSeconds: Double,
        targetSeconds: Double,
        duration: Double,
        interval: Double = coarseIntervalSeconds
    ) -> Bool {
        guard sampleSeconds.isFinite, targetSeconds.isFinite else { return false }
        return abs(sampleSeconds - targetSeconds)
            <= coarseLookupTolerance(duration: duration, interval: interval)
    }
}

// MARK: - Trickplay Protocol & Caching

/// Common interface for trickplay thumbnail providers (WebVTT, BIF, or custom sprite sheets).
protocol TrickplayProviding: AnyObject, Sendable {
    func thumbnail(at seconds: Double) async -> CGImage?
}

/// High-performance persistent disk cache for video seek preview stills.
/// Stores lightweight compressed JPEGs (~15 KB) under `Caches/Trickplay/<streamKey>/`.
/// Uses memory-mapped reads (`.mappedIfSafe`) to return `CGImage` in ~0.5 ms.
actor TrickplayDiskCache {
    static let shared = TrickplayDiskCache()

    private let fileManager = FileManager.default
    private let baseDirectory: URL
    private let maxDiskBytes: Int64 = 100 * 1024 * 1024 // 100 MB budget
    private var lastPruneTime = Date.distantPast

    init(directoryOverride: URL? = nil) {
        if let override = directoryOverride {
            self.baseDirectory = override
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.baseDirectory = caches.appendingPathComponent("Trickplay", isDirectory: true)
        }
        try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }

    /// Fast, deterministic identifier for a stream source.
    static func streamKey(for urlString: String, duration: Double = 0) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "default" }
        let seed = trimmed + (duration > 0 ? "_\(Int(duration))" : "")
        var hash: UInt64 = 5381
        for byte in seed.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return String(format: "%016llx", hash)
    }

    /// Canonical content identifier hashing IMDb/Cinemeta ID, season, episode, and duration bucket.
    /// Uses 10-second duration buckets like VortX to prevent different cuts/releases from sharing previews.
    /// `fileIdentity` names the exact file (torrent hash and file index, or the release file
    /// name): two releases of one episode share id, episode and often the runtime bucket, and
    /// must not share stills.
    static func canonicalKey(
        contentId: String?,
        season: Int? = nil,
        episode: Int? = nil,
        duration: Double? = nil,
        fileIdentity: String? = nil,
        fallbackURL: String = ""
    ) -> String {
        let id = (contentId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !id.isEmpty {
            let s = season ?? 0
            let e = episode ?? 0
            let durBucket = duration.map { Int(floor($0 / 10.0)) * 10 } ?? 0
            var raw = "\(id):\(s):\(e):\(durBucket)"
            let file = (fileIdentity ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !file.isEmpty { raw += "|file:\(file)" }
            let digest = SHA256.hash(data: Data(raw.utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            return "canon_\(hex.prefix(16))"
        }
        return streamKey(for: fallbackURL, duration: duration ?? 0)
    }

    private func itemDirectory(for streamKey: String) -> URL {
        baseDirectory.appendingPathComponent(streamKey, isDirectory: true)
    }

    /// Looks up a cached frame and its true timestamp for a given stream key.
    func lookupWithTimestamp(streamKey: String, seconds: Double, tolerance: Double = 2.0) -> (image: CGImage, seconds: Double)? {
        guard !streamKey.isEmpty, seconds.isFinite, seconds >= 0 else { return nil }
        let targetBucket = Int(seconds.rounded())
        let dir = itemDirectory(for: streamKey)

        // 1. Direct hit on exact rounded second
        let exactFile = dir.appendingPathComponent("\(targetBucket).jpg")
        if let image = loadImage(at: exactFile) {
            return (image, Double(targetBucket))
        }

        // 2. Tolerance search for nearest neighbor within tolerance
        let maxDelta = max(0, Int(ceil(tolerance)))
        if maxDelta > 0 {
            for delta in 1...maxDelta {
                let minusFile = dir.appendingPathComponent("\(targetBucket - delta).jpg")
                if let image = loadImage(at: minusFile) {
                    return (image, Double(targetBucket - delta))
                }
                let plusFile = dir.appendingPathComponent("\(targetBucket + delta).jpg")
                if let image = loadImage(at: plusFile) {
                    return (image, Double(targetBucket + delta))
                }
            }
        }
        return nil
    }

    /// Looks up a cached frame for a given stream key and timestamp.
    /// Returns immediately via memory mapping if found on disk.
    func lookup(streamKey: String, seconds: Double, tolerance: Double = 2.0) -> CGImage? {
        lookupWithTimestamp(streamKey: streamKey, seconds: seconds, tolerance: tolerance)?.image
    }

    /// Asynchronously stores an image to the persistent trickplay disk store.
    func store(image: CGImage, streamKey: String, seconds: Double) {
        guard !streamKey.isEmpty, seconds.isFinite, seconds >= 0 else { return }
        let bucket = Int(seconds.rounded())
        let dir = itemDirectory(for: streamKey)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(bucket).jpg")

        guard let data = encodeJPEG(image: image, quality: 0.72) else { return }
        try? data.write(to: file, options: .atomic)

        let now = Date()
        if now.timeIntervalSince(lastPruneTime) > 300 {
            lastPruneTime = now
            pruneIfNeeded()
        }
    }

    private func loadImage(at url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return image
    }

    private func encodeJPEG(image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        let type = "public.jpeg" as CFString
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, type, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Marks a title's stills as recently used, so the size budget evicts other titles first.
    func touch(streamKey: String) {
        guard !streamKey.isEmpty else { return }
        let dir = itemDirectory(for: streamKey)
        guard fileManager.fileExists(atPath: dir.path) else { return }
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)
    }

    /// Clears frames for a specific stream.
    func clear(streamKey: String) {
        let dir = itemDirectory(for: streamKey)
        try? fileManager.removeItem(at: dir)
    }

    /// Lists all stored JPEG frames for a given stream key, sorted by timestamp.
    func listStoredFrames(streamKey: String) -> [(seconds: Double, fileURL: URL)] {
        guard !streamKey.isEmpty else { return [] }
        let dir = itemDirectory(for: streamKey)
        guard let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        var result: [(seconds: Double, fileURL: URL)] = []
        for file in files where file.pathExtension.lowercased() == "jpg" {
            let name = file.deletingPathExtension().lastPathComponent
            if let sec = Double(name) {
                result.append((seconds: sec, fileURL: file))
            }
        }
        return result.sorted(by: { $0.seconds < $1.seconds })
    }

    /// Enforces total cache budget by evicting oldest modified directories.
    private func pruneIfNeeded() {
        guard let enumerator = fileManager.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsSubdirectoryDescendants]
        ) else { return }

        var itemDirs: [(url: URL, modified: Date, size: Int64)] = []
        var totalSize: Int64 = 0

        for case let fileURL as URL in enumerator {
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDir), isDir.boolValue {
                let mod = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let dirSize = calculateDirectorySize(at: fileURL)
                totalSize += dirSize
                itemDirs.append((url: fileURL, modified: mod, size: dirSize))
            }
        }

        if totalSize > maxDiskBytes {
            itemDirs.sort { $0.modified < $1.modified }
            for item in itemDirs {
                try? fileManager.removeItem(at: item.url)
                totalSize -= item.size
                if totalSize <= maxDiskBytes * 3 / 4 {
                    break
                }
            }
        }
    }

    private func calculateDirectorySize(at url: URL) -> Int64 {
        guard let files = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var size: Int64 = 0
        for file in files {
            size += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return size
    }
}

/// WebVTT storyboard trickplay provider.
/// Parses WebVTT cue playlists with `#xywh=x,y,w,h` sprite coordinates
/// and crops thumbnail sub-rectangles with 0% video decoder overhead.
actor WebVTTStoryboardProvider: TrickplayProviding {
    struct Cue: Sendable {
        let startSeconds: Double
        let endSeconds: Double
        let imageURL: URL
        let rect: CGRect
    }

    private let cues: [Cue]
    private var spriteCache: [URL: CGImage] = [:]
    /// The cached sheets in the order they were stored: a dictionary has none.
    private var spriteOrder: [URL] = []

    init(cues: [Cue]) {
        self.cues = cues.sorted(by: { $0.startSeconds < $1.startSeconds })
    }

    /// Parses a standard WebVTT storyboard string and a base URL for resolving relative sprite sheet paths.
    nonisolated static func parse(vttContent: String, baseURL: URL) -> WebVTTStoryboardProvider? {
        var parsedCues: [Cue] = []
        let lines = vttContent.components(separatedBy: .newlines)
        var i = 0

        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if line.contains("-->") {
                let parts = line.components(separatedBy: "-->")
                if parts.count == 2,
                   let start = parseTimestamp(parts[0].trimmingCharacters(in: .whitespaces)),
                   let end = parseTimestamp(parts[1].trimmingCharacters(in: .whitespaces)) {
                    if i + 1 < lines.count {
                        let payload = lines[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                        if let cue = parseCuePayload(payload, start: start, end: end, baseURL: baseURL) {
                            parsedCues.append(cue)
                            i += 1
                        }
                    }
                }
            }
            i += 1
        }

        guard !parsedCues.isEmpty else { return nil }
        return WebVTTStoryboardProvider(cues: parsedCues)
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let components = raw.components(separatedBy: ":")
        guard !components.isEmpty else { return nil }
        var seconds: Double = 0
        if components.count == 3 {
            guard let h = Double(components[0]),
                  let m = Double(components[1]),
                  let s = Double(components[2]) else { return nil }
            seconds = h * 3600 + m * 60 + s
        } else if components.count == 2 {
            guard let m = Double(components[0]),
                  let s = Double(components[1]) else { return nil }
            seconds = m * 60 + s
        } else {
            return Double(raw)
        }
        return seconds
    }

    private static func parseCuePayload(
        _ payload: String,
        start: Double,
        end: Double,
        baseURL: URL
    ) -> Cue? {
        let parts = payload.components(separatedBy: "#xywh=")
        guard parts.count == 2 else { return nil }
        let urlPart = parts[0].trimmingCharacters(in: .whitespaces)
        let coordPart = parts[1].trimmingCharacters(in: .whitespaces)

        let coords = coordPart.components(separatedBy: ",").compactMap { Double($0) }
        guard coords.count == 4 else { return nil }
        let rect = CGRect(x: coords[0], y: coords[1], width: coords[2], height: coords[3])

        let imageURL: URL
        if let direct = URL(string: urlPart), direct.scheme != nil {
            imageURL = direct
        } else {
            imageURL = baseURL.deletingLastPathComponent().appendingPathComponent(urlPart)
        }

        return Cue(startSeconds: start, endSeconds: end, imageURL: imageURL, rect: rect)
    }

    func thumbnail(at seconds: Double) async -> CGImage? {
        guard !cues.isEmpty, seconds.isFinite, seconds >= 0 else { return nil }
        var low = 0
        var high = cues.count - 1
        var matched: Cue?

        while low <= high {
            let mid = (low + high) / 2
            let cue = cues[mid]
            if seconds < cue.startSeconds {
                high = mid - 1
            } else if seconds >= cue.endSeconds {
                low = mid + 1
            } else {
                matched = cue
                break
            }
        }

        guard let targetCue = matched ?? cues.last(where: { $0.startSeconds <= seconds }) ?? cues.first else {
            return nil
        }

        let spriteSheet = await loadSpriteSheet(for: targetCue.imageURL)
        return spriteSheet?.cropping(to: targetCue.rect)
    }

    private func loadSpriteSheet(for url: URL) async -> CGImage? {
        if let cached = spriteCache[url] {
            return cached
        }

        guard let data = try? await URLSession.shared.data(from: url).0,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        // Two requests can load the same sheet at once: it is listed once.
        if spriteCache.updateValue(image, forKey: url) == nil {
            spriteOrder.append(url)
        }
        if spriteOrder.count > 10 {
            spriteCache.removeValue(forKey: spriteOrder.removeFirst())
        }

        return image
    }
}

/// Resolves remote WebVTT storyboards and sprite sheets asynchronously.
actor TrickplayResolver {
    static let shared = TrickplayResolver()

    /// Checks direct trickplay URL or community trickplay endpoints.
    func resolve(
        contentId: String?,
        season: Int? = nil,
        episode: Int? = nil,
        duration: Double? = nil,
        directTrickplayURL: URL? = nil
    ) async -> (any TrickplayProviding)? {
        // 1. Direct trickplay URL from stream add-on metadata
        if let direct = directTrickplayURL {
            if let provider = await fetchStoryboard(from: direct) {
                return provider
            }
        }

        // 2. Canonical content identity lookup
        let id = (contentId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return nil }

        let s = season ?? 0
        let e = episode ?? 0
        let server = await MainActor.run {
            ProfileSettings.current.string(forKey: SettingsKey.trickplayServer)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        guard !server.isEmpty, let baseURL = URL(string: server) else { return nil }

        var bucketsToTry: [Int] = []
        if let dur = duration, dur > 0 {
            let baseBucket = Int(floor(dur / 10.0)) * 10
            bucketsToTry = [baseBucket, max(0, baseBucket - 10), baseBucket + 10]
        } else {
            bucketsToTry = [0]
        }

        for durBucket in bucketsToTry {
            let raw = "\(id):\(s):\(e):\(durBucket)"
            let digest = SHA256.hash(data: Data(raw.utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            let shortHash = String(hex.prefix(16))

            let candidateKeys = [shortHash, "canon_\(shortHash)", hex]
            for key in candidateKeys {
                let manifestURL = baseURL
                    .appendingPathComponent("tp", isDirectory: true)
                    .appendingPathComponent(key, isDirectory: true)
                    .appendingPathComponent("index.vtt", isDirectory: false)
                if let provider = await fetchStoryboard(from: manifestURL) {
                    return provider
                }
            }
        }

        return nil
    }

    func fetchStoryboard(from vttURL: URL) async -> WebVTTStoryboardProvider? {
        var request = URLRequest(url: vttURL)
        request.timeoutInterval = 8.0
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode),
              let vttString = String(data: data, encoding: .utf8) else {
            return nil
        }
        return WebVTTStoryboardProvider.parse(vttContent: vttString, baseURL: vttURL)
    }
}

/// Generates WebVTT cue playlists and combined sprite sheet images from locally harvested frames.
enum TrickplayStoryboardBuilder {
    struct StoryboardBundle: Sendable {
        let vttContent: String
        let spriteJPEGData: Data
        let frameCount: Int
    }

    /// Builds a sprite sheet and WebVTT cue manifest from cached frames if coverage threshold is reached.
    static func buildStoryboard(
        frames: [(seconds: Double, fileURL: URL)],
        duration: Double,
        columns: Int = 10,
        thumbWidth: CGFloat = 160,
        thumbHeight: CGFloat = 90
    ) -> StoryboardBundle? {
        guard frames.count >= 15 else { return nil }
        let totalCount = frames.count
        let rows = Int(ceil(Double(totalCount) / Double(columns)))
        let totalWidth = CGFloat(columns) * thumbWidth
        let totalHeight = CGFloat(rows) * thumbHeight

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: totalWidth, height: totalHeight), format: format)

        var loadedImages: [(index: Int, rect: CGRect, image: UIImage)] = []
        for (i, frame) in frames.enumerated() {
            let col = i % columns
            let row = i / columns
            let rect = CGRect(
                x: CGFloat(col) * thumbWidth,
                y: CGFloat(row) * thumbHeight,
                width: thumbWidth,
                height: thumbHeight
            )
            if let image = UIImage(contentsOfFile: frame.fileURL.path) {
                loadedImages.append((index: i, rect: rect, image: image))
            }
        }

        guard !loadedImages.isEmpty else { return nil }

        let spriteImage = renderer.image { _ in
            for item in loadedImages {
                item.image.draw(in: item.rect)
            }
        }

        guard let jpegData = spriteImage.jpegData(compressionQuality: 0.75) else {
            return nil
        }

        var vtt = "WEBVTT\n\n"
        for (i, frame) in frames.enumerated() {
            let col = i % columns
            let row = i / columns
            let x = Int(CGFloat(col) * thumbWidth)
            let y = Int(CGFloat(row) * thumbHeight)
            let w = Int(thumbWidth)
            let h = Int(thumbHeight)

            let start = frame.seconds
            let end: Double
            if i + 1 < frames.count {
                end = frames[i + 1].seconds
            } else {
                end = min(start + 10.0, max(start + 1.0, duration))
            }

            let startStr = formatVTTTimestamp(start)
            let endStr = formatVTTTimestamp(end)
            vtt += "\(startStr) --> \(endStr)\n"
            vtt += "sprite.jpg#xywh=\(x),\(y),\(w),\(h)\n\n"
        }

        return StoryboardBundle(
            vttContent: vtt,
            spriteJPEGData: jpegData,
            frameCount: loadedImages.count
        )
    }

    private static func formatVTTTimestamp(_ seconds: Double) -> String {
        let totalSeconds = max(0, seconds)
        let hours = Int(totalSeconds / 3600)
        let minutes = Int((totalSeconds.truncatingRemainder(dividingBy: 3600)) / 60)
        let secs = Int(totalSeconds.truncatingRemainder(dividingBy: 60))
        let millis = Int((totalSeconds - floor(totalSeconds)) * 1000)
        return String(format: "%02d:%02d:%02d.%03d", hours, minutes, secs, millis)
    }
}

/// Manages community storyboard generation and background upload to VortX / community trickplay servers.
actor TrickplayUploader {
    static let shared = TrickplayUploader()

    private var uploadedKeys: Set<String> = []
    private var inFlightKeys: Set<String> = []

    func uploadIfEligible(
        canonicalKey: String,
        duration: Double
    ) async {
        guard !canonicalKey.isEmpty, duration > 30 else { return }
        guard !uploadedKeys.contains(canonicalKey) else { return }
        guard !inFlightKeys.contains(canonicalKey) else { return }

        let server = await MainActor.run {
            ProfileSettings.current.string(forKey: SettingsKey.trickplayServer)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        guard !server.isEmpty, let baseURL = URL(string: server) else { return }

        let frames = await TrickplayDiskCache.shared.listStoredFrames(streamKey: canonicalKey)
        guard frames.count >= 15 else { return }

        guard let bundle = TrickplayStoryboardBuilder.buildStoryboard(
            frames: frames,
            duration: duration
        ) else { return }

        inFlightKeys.insert(canonicalKey)
        defer { inFlightKeys.remove(canonicalKey) }

        let uploadURL = baseURL
            .appendingPathComponent("tp", isDirectory: true)
            .appendingPathComponent(canonicalKey, isDirectory: false)

        var request = URLRequest(url: uploadURL)
        request.httpMethod = "POST"
        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        if let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"vtt\"; filename=\"index.vtt\"\r\nContent-Type: text/vtt\r\n\r\n".data(using: .utf8),
           let footer = "\r\n".data(using: .utf8),
           let vttData = bundle.vttContent.data(using: .utf8) {
            body.append(header)
            body.append(vttData)
            body.append(footer)
        }

        if let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"sprite\"; filename=\"sprite.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".data(using: .utf8),
           let footer = "\r\n--\(boundary)--\r\n".data(using: .utf8) {
            body.append(header)
            body.append(bundle.spriteJPEGData)
            body.append(footer)
        }

        request.httpBody = body
        request.timeoutInterval = 30.0

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) {
                uploadedKeys.insert(canonicalKey)
            }
        } catch {
            // Upload failure is non-fatal; will retry on subsequent sessions
        }
    }
}

/// Session-scoped, bounded hybrid cache. Fine entries use half-second buckets;
/// coarse entries are nearest-neighbor fallbacks within the same precision bound.
actor HybridSeekThumbnailIndex {
    /// `approximate`: a keyframe-snapped still decoded for a target whose real timestamp is
    /// unknown. It stands in for a nearby target only (`nearest`), never answers an exact lookup
    /// and never reaches disk, where it would read as the target's own still in later sessions.
    enum Kind: Sendable { case fine, coarse, approximate }

    private struct Entry {
        let image: CGImage
        let seconds: Double
        let kind: Kind
        let cost: Int
        var lastAccess: UInt64
    }

    private let byteLimit = 32 * 1024 * 1024
    private let entryLimit = 256
    private var fine: [Int: Entry] = [:]
    private var coarse: [Int: Entry] = [:]
    private var totalCost = 0
    private var accessCounter: UInt64 = 0
    private var generation: UInt64 = 0
    private var streamKey: String = ""
    private var externalTrickplayProvider: (any TrickplayProviding)?

    func setExternalTrickplayProvider(_ provider: (any TrickplayProviding)?) {
        self.externalTrickplayProvider = provider
    }

    func reset(generation: UInt64, streamKey: String = "") {
        guard generation >= self.generation else { return }
        fine.removeAll(keepingCapacity: true)
        coarse.removeAll(keepingCapacity: true)
        totalCost = 0
        accessCounter = 0
        self.generation = generation
        self.streamKey = streamKey
        self.externalTrickplayProvider = nil
        if !streamKey.isEmpty {
            // Pruning evicts the least recently modified title first; opening one counts as use.
            Task {
                await TrickplayDiskCache.shared.touch(streamKey: streamKey)
                await TrickplayDiskCache.shared.touch(streamKey: SeekPreviewLane.diskKey(for: streamKey))
            }
        }
    }

    /// `exactOnly` returns only a still that belongs to `seconds` (within the half-second preview
    /// bound, or the whole-second disk bucket next to it), never a neighbour seconds away: scrubbing
    /// shows the right still once instead of a nearby one replaced a moment later.
    func lookup(seconds: Double, duration: Double, generation: UInt64, exactOnly: Bool = false) async -> CGImage? {
        guard self.generation == generation, duration.isFinite, duration > 0 else { return nil }

        // Tier 1: External Storyboard / BIF (0ms instant crop)
        if let external = externalTrickplayProvider {
            if let image = await external.thumbnail(at: seconds) {
                return image
            }
        }

        // Tier 2: In-memory fine bucket
        if let bucket = HybridSeekThumbnailPolicy.fineBucket(for: seconds),
           var entry = fine[bucket] {
            guard abs(entry.seconds - seconds)
                    <= HybridSeekThumbnailPolicy.maximumPreviewTimeError else { return nil }
            accessCounter &+= 1
            entry.lastAccess = accessCounter
            fine[bucket] = entry
            return entry.image
        }

        // Tier 3: In-memory nearest RAM thumbnail (coarse bucket fallback)
        let coarseCandidates = exactOnly ? coarse.filter { $0.value.kind != .approximate } : coarse
        if let nearest = coarseCandidates.min(by: {
            abs($0.value.seconds - seconds) < abs($1.value.seconds - seconds)
        }), (exactOnly
            ? abs(nearest.value.seconds - seconds) <= HybridSeekThumbnailPolicy.maximumPreviewTimeError
            : HybridSeekThumbnailPolicy.acceptsCoarse(
                sampleSeconds: nearest.value.seconds,
                targetSeconds: seconds,
                duration: duration
            )) {
            accessCounter &+= 1
            var entry = nearest.value
            entry.lastAccess = accessCounter
            coarse[nearest.key] = entry
            return entry.image
        }

        // Tier 4: Persistent Disk Cache (~0.5ms memory-mapped read)
        if !streamKey.isEmpty {
            // Disk stills are bucketed by whole seconds, so "exact" admits the neighbouring bucket.
            let tolerance = exactOnly ? 1 : HybridSeekThumbnailPolicy.coarseLookupTolerance(duration: duration)
            if let diskHit = await TrickplayDiskCache.shared.lookupWithTimestamp(streamKey: streamKey, seconds: seconds, tolerance: tolerance) {
                SeekPreviewOriginTags.shared.tag(diskHit.image, "disk", seconds: diskHit.seconds)
                // Promote to in-memory cache using actual disk frame timestamp
                let kind: Kind = abs(diskHit.seconds - seconds) <= HybridSeekThumbnailPolicy.maximumPreviewTimeError ? .fine : .coarse
                self.store(diskHit.image, seconds: diskHit.seconds, kind: kind, generation: generation, persistToDisk: false)
                return diskHit.image
            }
        }

        return nil
    }

    func hasCoarse(at seconds: Double, generation: UInt64) -> Bool {
        guard self.generation == generation else { return false }
        return coarse.values.contains { $0.kind != .approximate && abs($0.seconds - seconds) < 0.01 }
    }

    /// The closest still in memory within `maxDistance`, fine or coarse. For a preview that would
    /// otherwise show nothing: an approximate picture beats an empty card.
    func nearest(seconds: Double, maxDistance: Double, generation: UInt64) -> CGImage? {
        guard self.generation == generation, seconds.isFinite, maxDistance > 0 else { return nil }
        var best: Entry?
        for entry in fine.values where abs(entry.seconds - seconds) <= maxDistance {
            if best.map({ abs(entry.seconds - seconds) < abs($0.seconds - seconds) }) ?? true { best = entry }
        }
        for entry in coarse.values where abs(entry.seconds - seconds) <= maxDistance {
            if best.map({ abs(entry.seconds - seconds) < abs($0.seconds - seconds) }) ?? true { best = entry }
        }
        return best?.image
    }

    func store(
        _ image: CGImage,
        seconds: Double,
        kind: Kind,
        generation: UInt64,
        persistToDisk: Bool = true
    ) {
        guard self.generation == generation, seconds.isFinite else { return }
        let cost = max(1, image.width * image.height * 4)
        guard cost <= byteLimit else { return }
        accessCounter &+= 1
        let entry = Entry(image: image, seconds: seconds, kind: kind, cost: cost, lastAccess: accessCounter)
        switch kind {
        case .fine:
            guard let bucket = HybridSeekThumbnailPolicy.fineBucket(for: seconds) else { return }
            if let old = fine.updateValue(entry, forKey: bucket) { totalCost -= old.cost }
        case .coarse, .approximate:
            let key = Int((seconds * 1000).rounded())
            if let old = coarse.updateValue(entry, forKey: key) { totalCost -= old.cost }
        }
        totalCost += cost
        evictIfNeeded()

        if persistToDisk, kind != .approximate, !streamKey.isEmpty {
            let key = streamKey
            Task {
                await TrickplayDiskCache.shared.store(image: image, streamKey: key, seconds: seconds)
            }
        }
    }

    private func evictIfNeeded() {
        while totalCost > byteLimit || fine.count + coarse.count > entryLimit {
            let fineCandidate = fine.min { $0.value.lastAccess < $1.value.lastAccess }
            let coarseCandidate = coarse.min { $0.value.lastAccess < $1.value.lastAccess }
            guard let fineCandidate, let coarseCandidate else {
                if let fineCandidate {
                    totalCost -= fine.removeValue(forKey: fineCandidate.key)?.cost ?? 0
                } else if let coarseCandidate {
                    totalCost -= coarse.removeValue(forKey: coarseCandidate.key)?.cost ?? 0
                }
                continue
            }
            if fineCandidate.value.lastAccess <= coarseCandidate.value.lastAccess {
                totalCost -= fine.removeValue(forKey: fineCandidate.key)?.cost ?? 0
            } else {
                totalCost -= coarse.removeValue(forKey: coarseCandidate.key)?.cost ?? 0
            }
        }
    }
}

/// Long-lived wrapper around a single `AetherEngine` instance (reused across titles).
private final class StartupProgressGenerationObserver: @unchecked Sendable {
    private let lock = NSLock()
    private var latestGeneration: UInt64?

    var generation: UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return latestGeneration
    }

    func record(_ progress: StartupProgress?) {
        guard let generation = progress?.generation else { return }
        lock.lock()
        latestGeneration = max(latestGeneration ?? generation, generation)
        lock.unlock()
    }
}

enum AetherStartupLoadPresentationPolicy {
    static func isPresented(
        expectedLoadGeneration: UInt64,
        ownerLoadGeneration: UInt64?,
        engineGenerationFloor: UInt64?,
        progressGeneration: UInt64?,
        checkpointIsPresenting: Bool
    ) -> Bool {
        guard ownerLoadGeneration == expectedLoadGeneration,
              let engineGenerationFloor,
              let progressGeneration,
              progressGeneration >= engineGenerationFloor,
              checkpointIsPresenting else { return false }
        return true
    }
}

struct AetherStartupLoadCheckpointWitness {
    let ownerLoadGeneration: UInt64?
    let engineGenerationFloor: UInt64?
    let progressGeneration: UInt64?
    let checkpoint: StartupCheckpoint?
}

enum AetherDiscStartupWatchdogGracePolicy {
    /// The URL or filename hint scopes the exception; sourceOpened does not
    /// claim that the engine has positively identified a disc container.
    static func shouldGrantGrace(
        request: PlaybackLoadRequest?,
        backend: PlayerBackendKind,
        loadGeneration: UInt64,
        dispatchedLoadGeneration: UInt64?,
        progress: AetherStartupLoadCheckpointWitness?,
        graceAlreadyGranted: Bool,
        localStreamSourceURL: URL? = nil,
        isPlayerEnded: Bool = false,
        currentErrorMessage: String = ""
    ) -> Bool {
        guard !graceAlreadyGranted,
              !isPlayerEnded,
              currentErrorMessage.isEmpty,
              backend == .aether,
              dispatchedLoadGeneration == loadGeneration,
              let request,
              !request.isLiveStream,
              PlaybackSessionCoordinator.isWatchdogGraceEligibleURL(
                request.videoURL,
                localStreamSourceURL: localStreamSourceURL
              ),
              PlaybackBackendPolicy.isDiscImage(request.videoURL.absoluteString, filename: request.filename),
              let progress,
              progress.ownerLoadGeneration == loadGeneration,
              let generationFloor = progress.engineGenerationFloor,
              let progressGeneration = progress.progressGeneration,
              progressGeneration >= generationFloor,
              let checkpoint = progress.checkpoint,
              checkpoint >= .sourceOpened else {
            return false
        }
        return true
    }
}

enum AetherRemoteStartupWatchdogGracePolicy {
    static func shouldGrantGrace(
        progress: AetherStartupLoadCheckpointWitness?,
        loadGeneration: UInt64,
        isPlayerEnded: Bool,
        currentErrorMessage: String
    ) -> Bool {
        guard !isPlayerEnded,
              currentErrorMessage.isEmpty,
              let progress,
              progress.ownerLoadGeneration == loadGeneration,
              let floor = progress.engineGenerationFloor,
              let pGen = progress.progressGeneration,
              pGen >= floor,
              let cp = progress.checkpoint,
              cp >= .containerOpened else {
            return false
        }
        return true
    }
}

/// Bidirectional single-shot handoff allowing a live IPTV `AetherEngine`
/// to transfer seamlessly from `IPTVLiveView` inline preview into fullscreen
/// `PlayerView` and back into the inline preview on exit with zero reconnect
/// and no second loading screen.
@MainActor
final class IPTVLivePreviewHandoffStore: ObservableObject {
    struct Session {
        let engine: AetherEngine
        let url: URL
        let headers: [String: String]
        let probe: SourceProbe?
        let startedAt: Date
    }

    struct ReturnSession {
        let channelID: String
        let engine: AetherEngine
        let url: URL
        let headers: [String: String]
        let probe: SourceProbe?
        let startedAt: Date
    }

    static let shared = IPTVLivePreviewHandoffStore()
    private var pending: Session?
    private var pendingReturn: ReturnSession?
    private var returnExpirationTask: Task<Void, Never>?

    /// Channel ID currently handed off to fullscreen `PlayerView`, so `IPTVLiveView`
    /// waits for fullscreen teardown instead of opening a duplicate live stream.
    private(set) var activeFullscreenChannelID: String?

    /// Incremented whenever fullscreen hands back a live engine or exits without one.
    @Published private(set) var returnGeneration: UInt64 = 0

    func stage(_ session: Session) {
        if let old = pending, old.engine !== session.engine {
            old.engine.stop(resetDisplayCriteria: false)
        }
        pending = session
    }

    func hasPending(matching url: URL) -> Bool {
        pending?.url == url
    }

    func consume(matching url: URL) -> Session? {
        guard let session = pending, session.url == url else { return nil }
        pending = nil
        return session
    }

    func discard() {
        if let old = pending {
            old.engine.stop(resetDisplayCriteria: false)
            pending = nil
        }
    }

    func beginFullscreenSession(channelID: String) {
        discardReturn(notify: false)
        activeFullscreenChannelID = channelID
    }

    func stageReturn(_ session: ReturnSession, expirationSeconds: TimeInterval = 2.0) {
        discardReturn(notify: false)
        activeFullscreenChannelID = nil
        pendingReturn = session
        returnGeneration &+= 1
        let expectedGeneration = returnGeneration
        let clampedSeconds = max(0.2, expirationSeconds)
        returnExpirationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(clampedSeconds * 1_000_000_000))
            guard let self, self.returnGeneration == expectedGeneration else { return }
            self.discardReturn(notify: false)
        }
    }

    func endFullscreenSessionWithoutReturn(channelID: String? = nil) {
        if let channelID, activeFullscreenChannelID != channelID {
            return
        }
        guard activeFullscreenChannelID != nil else { return }
        activeFullscreenChannelID = nil
        returnGeneration &+= 1
    }

    func hasPendingReturn(for channelID: String) -> Bool {
        pendingReturn?.channelID == channelID
    }

    func consumeReturn(for channelID: String) -> ReturnSession? {
        guard let session = pendingReturn, session.channelID == channelID else { return nil }
        returnExpirationTask?.cancel()
        returnExpirationTask = nil
        pendingReturn = nil
        return session
    }

    func discardReturn(notify: Bool = false) {
        returnExpirationTask?.cancel()
        returnExpirationTask = nil
        let hadPendingReturn = pendingReturn != nil
        if let old = pendingReturn {
            old.engine.stop(resetDisplayCriteria: true)
            pendingReturn = nil
        }
        if notify && hadPendingReturn {
            returnGeneration &+= 1
        }
    }
}

/// The engine publishes several clock values for one tick, all before the main queue runs the
/// hop of the first: that hop copies them all, and the values behind it ask for no hop of their own.
enum AetherClockCopy {
    @MainActor
    static func observe<Changes: Publisher>(
        _ changes: Changes,
        copy: @escaping () -> Void
    ) -> AnyCancellable where Changes.Failure == Never {
        var isCopyPending = false
        return changes
            .filter { _ in
                guard !isCopyPending else { return false }
                isCopyPending = true
                return true
            }
            .receive(on: DispatchQueue.main)
            .sink { _ in
                isCopyPending = false
                copy()
            }
    }
}

@MainActor
final class AetherPlaybackController: UIViewController, PlaybackEngineControlling, ScrubThumbnailProviding {
    /// Forces AVKit to stay linked so `UIWindow.avDisplayManager` is always available at runtime.
    private static let avKitLinkAnchor: AnyClass = AVDisplayManager.self

    private struct StartupBenchmarkLoadOwner {
        let loadGeneration: UInt64
        let engineGenerationFloor: UInt64
        let token: UUID?
        var engineGeneration: UInt64?
    }

    var onPlaybackSuspended: ((Int64, Int64) -> Void)?
    var onWillSuspendPlayback: (() -> Void)?
    var onDidRestorePlayback: (() -> Void)?
    /// Terminal load/runtime failures the coordinator may use for MPV fallback.
    var onTerminalError: ((String) -> Void)?

    let engine: AetherEngine
    let playerView = AetherPlayerView()
    let subtitleOverlayState = AetherSubtitleOverlayState()
    let subtitleTranslationState = AISubtitleTranslationState()
    enum GeneratedSubtitleChannel: Equatable {
        case none
        case primary
        case secondary
    }

    private let assItemFrameTimes = ASSItemFrameTimes()
    private lazy var assCoordinator = ASSRenderCoordinator(
        player: engine, channel: .primary, itemFrames: assItemFrameTimes
    )
    private lazy var secondaryASSCoordinator = ASSRenderCoordinator(
        player: engine, channel: .secondary, itemFrames: assItemFrameTimes
    )
    private var activeASSTrackID: Int?
    private var activeASSHeader: String?
    private var activeSecondaryASSTrackID: Int?
    private var activeSecondaryASSHeader: String?
    private var resolvedASSHeaders = ASSHeaderResolver()
    private var secondarySubtitleCues: [SubtitleCue] = []
    private var generatedSubtitleChannel: GeneratedSubtitleChannel = .none
    private var generatedSubtitleCues: [SubtitleCue] = []

    private var cancellables = Set<AnyCancellable>()
    private var adaptiveTimer: AnyCancellable?
    private var adaptiveVODBufferPolicy = AdaptiveVODBufferPolicy()
    private var loadGeneration: UInt64 = 0
    private var lastKnownPositionMs: Int64 = 0
    private var lastKnownDurationMs: Int64 = 0
    private var lastKnownSourceTimeSeconds: Double = 0
    private var externalSubtitleURLsByTrackID: [Int: String] = [:]
    private var currentHTTPHeaders: [String: String] = [:]
    private var currentHTTPHeaderSourceURL: URL?
    private var didReportTerminalError = false
    private var sourceProbe: SourceProbe?
    private var subtitleDelaySeconds: Double = 0
    private var lastPassiveCaptureTime: Double = -100
    private var isPerformingPassiveCapture = false
    private(set) var contentCanonicalKey: String?
    private var currentStreamKey: String = ""
    private var aiSubtitleStartupHoldCueID: Int?
    private var aiSubtitleStartupHoldTimeoutTask: Task<Void, Never>?
    private var didAttemptAISubtitleStartupHold = false
    private let aiSubtitleStartupHoldTimeout: TimeInterval = 6
    private var needsForegroundReload = false
    private var playbackWasPlayingBeforeBackground = false
    private var foregroundReloadTask: Task<Void, Never>?
    private var foregroundReloadActiveCancellationRetryCount = 0
    private var resignedActiveAt: Date?
    private var wasPausedAtResign = false
    private var sawMediaServicesReset = false
    private var needsPostWakePlaybackVerification = false
    private var pendingReloadSeekTarget: (ms: Int64, exact: Bool)?
    private var postWakePlayVerifyTask: Task<Void, Never>?
    private var artworkLoadTask: Task<Void, Never>?
    private var nowPlayingInfo: [String: Any] = [:]
    private var lifecycleReloadToken: UInt64 = 0
    /// Software playback has no SegmentCache-backed still source. Keep one
    /// session-scoped extractor for that route instead of creating a decoder
    /// for every scrub target.
    private var softwareFrameExtractor: FrameExtractor?
    private var didPrewarmSoftwareFrameExtractor = false
    private var didLogSoftwareThumbnailResult = false
    private var softwareFrameExtractorCleanupTask: Task<Void, Never>?
    private var softwareFrameExtractorCleanupGeneration: UInt64 = 0
    private var currentDialogueMode: EnhanceDialogueMode = .remembered
    private var currentReduceLoud: Bool = false
    private let hybridThumbnailIndex = HybridSeekThumbnailIndex()
    private let seekPreviewLaneHost = SeekPreviewLaneHost()
    private weak var openingSampler: SoundSampler?
    /// The fastest the playing file has come so far.
    private var openingLinkMbps = 0.0
    private var creditsLinkMbps = 0.0
    private var creditsLinkContext: PlaybackThumbnailSourceContext?
    /// When the current pause began; Aether releases its held source connection 5 s into one.
    private var previewPausedSince: Date?
    private var thumbnailSourceContext: PlaybackThumbnailSourceContext?
    private var thumbnailIndexResetTask: Task<Void, Never>?
    private var externalTrickplayProvider: (any TrickplayProviding)?
    private var thumbnailRequestSequence: UInt64 = 0
    private var activeThumbnailCancellation: PlaybackThumbnailRequestCancellation?
    private var activeThumbnailTask: Task<CGImage?, Never>?
    private var activeThumbnailTaskRequestID: UInt64?
    private var externalProviderGeneration: UInt64 = 0
    private var engineAuxiliaryCleanupTask: Task<Void, Never>?
    private var engineAuxiliaryCleanupRequestID: UInt64 = 0
    var coarseThumbnailTask: Task<Void, Never>?
    private var coarseThumbnailTaskToken: UInt64 = 0
    private var coarseSampleTimes: [Double] = []
    private var coarseSampleCursor = 0
    private var coarseResumeNotBefore = Date.distantPast
    private var coarseThumbnailUnavailable = false
    private var coarseThumbnailComplete = false
    private var isRemoteStream = false
    private var isLocalPlaybackCache = false
    private var activePlaybackRequest: PlaybackLoadRequest?
    private var didRecoverWithSequentialOrigin = false
    private var pictureAreaTask: Task<Void, Never>?
    private var pictureAreaExtractor: FrameExtractor?
    private var pictureAreaScanner: PictureAreaScanner?
    private var pictureAreaAdvanceInFlight = false
    private var activePictureArea: PictureArea?
    private var pictureAreaScanAttempted = false
    private var lastPictureAreaAdvanceSourceTime: Double = -.infinity
    private var pictureAreaCache: [String: PictureArea] = [:]

    // MARK: PlaybackEngineControlling surface

    private var isAwaitingEngineLoad = false
    private var engineLoadInitialPhase: PlaybackPhase? = nil
    private var lastAppliedPlaybackPhase: PlaybackPhase?
    private var lastDiagnosticSnapshotUptime: TimeInterval = 0
    private var diagnosticPlayIntent = "unknown"

    var onFirstFrameReady: (() -> Void)?
    var onExternalSubtitleLoadFailed: ((String) -> Void)?
    var onSubtitleSelectionRefused: ((String) -> Void)?
    var onRebufferProgressChanged: ((PlaybackRebufferProgress?) -> Void)?
    private(set) var isSubtitleLoading: Bool = false
    private(set) var rebufferProgress: PlaybackRebufferProgress?
    private var lastRefusedNativeSubtitleOrdinal: Int?
    var hasFirstFrameReadyForDisplay: Bool {
        guard !isAwaitingEngineLoad else { return false }
        return engine.hasFirstFrameReadyForDisplay
    }
    private(set) var audioTracks: [PlaybackTrackInfo] = []
    private(set) var externalAudioTracks: [PlaybackTrackInfo] = []
    private(set) var subtitleTracks: [PlaybackTrackInfo] = []
    /// Matroska / MP4 chapters, already on the playback axis (`seek(to:)`).
    var chapters: [PlaybackChapter] {
        guard !isAwaitingEngineLoad else { return [] }
        return PlaybackChapters.chapters(
            from: engine.mediaChapters.map {
                (id: $0.id, name: $0.name, start: $0.startSeconds, duration: $0.durationSeconds)
            },
            totalDuration: engine.duration
        )
    }
    var discTitles: [PlaybackDiscTitleInfo] {
        engine.discTitles.map {
            PlaybackDiscTitleInfo(
                id: $0.id,
                name: $0.name,
                durationSeconds: $0.durationSeconds,
                chapterCount: $0.chapterCount
            )
        }
    }
    var selectedDiscTitleId: Int? {
        engine.selectedDiscTitle?.id
    }
    private(set) var isPlayerLoading = true
    private(set) var isPlayerPlaying = false
    var isTransportPlaying: Bool {
        guard !isAwaitingEngineLoad else { return false }
        return engine.isTransportPlaying
    }
    private(set) var isPlayerEnded = false
    private(set) var isAtEndOfFile = false
    private(set) var hasCoherentTimeSample = false
    var isConfirmedVODPlaylist: Bool { engine.isConfirmedVODPlaylist }
    private(set) var durationMs: Int64 = 0
    private(set) var positionMs: Int64 = 0
    private(set) var bufferedMs: Int64 = 0
    private(set) var currentSpeed: Float = 1
    private(set) var currentErrorMessage = ""
    private(set) var videoFrameSize: CGSize = .zero
    private(set) var currentAspectMode: PlayerAspectMode = .fit
    /// Subtitle evaluation clock (Aether `sourceTime`).
    private(set) var sourceTimeSeconds: Double = 0
    /// AVPlayer loads this stream by itself, so whoever listens to its sound downloads it again.
    var playsRemoteHLS = false

    private(set) var subtitleCues: [SubtitleCue] = []
    
    func currentSubtitleText(at time: Double) -> String? {
        let active = subtitleCues.filter { cue in
            time >= cue.startTime && time <= cue.endTime
        }
        let texts = active.compactMap(\.text).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !texts.isEmpty else { return nil }
        return texts.joined(separator: "\n")
    }
    private(set) var capabilities = PlaybackEngineCapabilities.aether
    var isPictureInPictureActive: Bool { engine.pictureInPictureActive }

    @Published private(set) var startupProgress: StartupProgress?
    var onStartupProgressChanged: ((StartupProgress?) -> Void)?
    public var isAwaitingDisplaySwitch: Bool { engine.isAwaitingDisplaySwitch }
    public var onAwaitingDisplaySwitchChanged: ((Bool) -> Void)?
    var onDynamicRangeStateChanged: (() -> Void)?
    private let startupProgressGenerationObserver = StartupProgressGenerationObserver()
    private var startupBenchmarkLoadOwner: StartupBenchmarkLoadOwner?
    private var adoptedLiveGeneration: UInt64?

    func hasPresentedCurrentLoad(generation: UInt64) -> Bool {
        if adoptedLiveGeneration == generation, engine.hasFirstFrameReadyForDisplay {
            return true
        }
        let progress = engine.startupProgress
        let owner = startupBenchmarkLoadOwner
        return AetherStartupLoadPresentationPolicy.isPresented(
            expectedLoadGeneration: generation,
            ownerLoadGeneration: owner?.loadGeneration,
            engineGenerationFloor: owner?.engineGenerationFloor,
            progressGeneration: progress?.generation,
            checkpointIsPresenting: progress?.checkpoint == .presenting
        )
    }

    var startupLoadCheckpointWitness: AetherStartupLoadCheckpointWitness {
        let progress = engine.startupProgress
        let owner = startupBenchmarkLoadOwner
        return AetherStartupLoadCheckpointWitness(
            ownerLoadGeneration: owner?.loadGeneration,
            engineGenerationFloor: owner?.engineGenerationFloor,
            progressGeneration: progress?.generation,
            checkpoint: progress?.checkpoint
        )
    }

    var loadingStepMessage: String? {
        if engine.isAwaitingDisplaySwitch {
            return L10n.string("player_matching_display_mode", fallback: "Matching display mode…")
        }
        guard let stage = engine.startupProgress?.stage else {
            return isPlayerLoading ? L10n.string("player_loading_buffering", fallback: "Buffering…") : nil
        }
        switch stage {
        case .connecting:
            return L10n.string("player_loading_preparing", fallback: "Connecting to stream…")
        case .openingContainer:
            return L10n.string("player_loading_detecting_format", fallback: "Detecting stream format…")
        case .analyzingStreams:
            return L10n.string("player_loading_detecting_format", fallback: "Analyzing streams…")
        case .preparingDisplay:
            return L10n.string("player_matching_display_mode", fallback: "Matching display mode…")
        case .selectingRoute:
            return L10n.string("player_loading_building", fallback: "Selecting playback decoder…")
        case .buildingSession:
            return L10n.string("player_loading_building", fallback: "Building player engine…")
        case .preparingPlayback:
            return L10n.string("player_loading_buffering", fallback: "Buffering stream…")
        case .awaitingFirstFrame, .presenting:
            return L10n.string("player_loading_starting", fallback: "Starting stream…")
        }
    }

    /// True when the active Aether session can provide a scrub still. Native
    /// cache-backed stills stay the first choice; software video and local/hybrid-cached
    /// sessions use one retained independent FrameExtractor.
    var supportsScrubThumbnails: Bool {
        engine.supportsCacheBackedStills
            || isLocalPlaybackCache
            || (!isRemoteStream && engine.playbackBackend == .software)
            || SeekPreviewLaneHost.mayServe(thumbnailSourceContext)
    }

    static func shouldUseBoundedProgressiveScrubPreview(
        requestIsLive: Bool,
        engineIsLive: Bool,
        route: VideoRoute,
        isKnownHLS: Bool,
        sourceURL: URL?,
        sourceContainerFormat: String?
    ) -> Bool {
        guard !requestIsLive, !engineIsLive, route != .remoteBypass, !isKnownHLS,
              let sourceURL,
              let scheme = sourceURL.scheme?.lowercased(),
              ["file", "http", "https"].contains(scheme) else { return false }
        let fileExtension = sourceURL.pathExtension.lowercased()
        guard !["iso", "img", "udf"].contains(fileExtension) else { return false }
        guard !PlaybackThumbnailSourceFallback.isKnownHLSURL(sourceURL) else { return false }

        let knownVideoExtensions: Set<String> = [
            "3gp", "avi", "flv", "m4v", "mkv", "mov", "mp4", "mpeg", "mpg", "m2ts", "mts", "ts", "webm"
        ]
        if knownVideoExtensions.contains(fileExtension) { return true }

        // Suffixless direct-download URLs are common. Use the already-loaded demuxer identity to
        // admit known progressive containers while leaving unknown manifest-like sources legacy.
        let knownContainers: Set<String> = [
            "asf", "avi", "flv", "matroska", "mov", "mpeg", "mpegts", "mp4", "ogg", "webm"
        ]
        let containers = (sourceContainerFormat ?? "").lowercased().split(separator: ",")
        return containers.contains { knownContainers.contains(String($0).trimmingCharacters(in: .whitespaces)) }
    }

    static func acceptsBoundedScrubFrame(_ frame: ScrubFrame?, at seconds: Double, precise: Bool = true) -> Bool {
        guard let frame, seconds.isFinite,
              HybridSeekThumbnailPolicy.acceptsPreview(
                actualSeconds: frame.actualSeconds, requestedSeconds: seconds, precise: precise) else { return false }
        return frame.validRange?.contains(seconds) ?? true
    }

    @MainActor
    static func boundedProgressiveScrubFrame(
        at seconds: Double,
        precise: Bool = true,
        resident: @MainActor () async -> ScrubFrame?,
        ownsSource: @MainActor () -> Bool,
        cleanup: @MainActor () async -> Void,
        isCurrent: @MainActor () -> Bool,
        fallback: @MainActor () async -> BoundedStillFrame?
    ) async -> BoundedStillFrame? {
        let frame = await resident()
        // A source replacement owns the engine's new auxiliary contexts; the old request must not close them.
        guard ownsSource() else { return nil }
        await cleanup()
        // Superseded requests on the same source still drain their decoder, then stop before publication/fallback.
        guard isCurrent() else { return nil }
        if acceptsBoundedScrubFrame(frame, at: seconds, precise: precise), let frame {
            return BoundedStillFrame(image: frame.image, actualSeconds: frame.actualSeconds)
        }
        return await fallback()
    }

    private static var isSeekPreviewSettingEnabled: Bool {
        ProfileSettings.current.object(forKey: SettingsKey.seekPreviewEnabled) as? Bool ?? true
    }

    private func usesBoundedProgressiveScrubPreview(_ context: PlaybackThumbnailSourceContext?) -> Bool {
        guard let context, context.generation == loadGeneration, !isAwaitingEngineLoad else { return false }
        // Usenet and torrent: previews only from what playback already buffered.
        guard !UsenetStreamServer.isStreamURL(context.playbackURL),
              !TorrentStreamServer.isStreamURL(context.playbackURL) else { return false }
        return Self.shouldUseBoundedProgressiveScrubPreview(
            requestIsLive: context.isLive,
            engineIsLive: engine.isLive,
            route: engine.videoRoute,
            isKnownHLS: context.isKnownHLS,
            sourceURL: context.headerSourceURL ?? context.playbackURL,
            sourceContainerFormat: engine.sourceContainerFormat
        )
    }

    private func getOrCreateFrameExtractor() -> FrameExtractor? {
        if let softwareFrameExtractor {
            return softwareFrameExtractor
        }
        guard let created = engine.makeFrameExtractor() else {
            print("[Aether] Scrub thumbnail fallback extractor unavailable")
            return nil
        }
        softwareFrameExtractor = created
        didLogSoftwareThumbnailResult = false
        print("[Aether] Created scrub thumbnail fallback extractor")
        return created
    }

    /// Lazily opens the retained extractor so the first visible scrub
    /// request does not pay the demuxer-open cost.
    func prepareScrubThumbnailExtractor() {
        guard Self.isSeekPreviewSettingEnabled else { return }
        guard !isAwaitingEngineLoad else { return }
        if usesBoundedProgressiveScrubPreview(thumbnailSourceContext) { return }
        guard isLocalPlaybackCache || (!isRemoteStream && engine.playbackBackend == .software) else { return }
        guard engine.playbackPhase == .paused, !isTransportPlaying else { return }
        guard !didPrewarmSoftwareFrameExtractor else { return }
        guard let extractor = getOrCreateFrameExtractor() else { return }
        didPrewarmSoftwareFrameExtractor = true
        let generation = loadGeneration
        Task { @MainActor [weak self] in
            await extractor.prewarm()
            guard let self, self.loadGeneration == generation else { return }
        }
    }

    func cachedScrubThumbnail(atSeconds seconds: Double, duration: Double) async -> CGImage? {
        let generation = loadGeneration
        let requestID = beginScrubThumbnailRequest()
        let providerGeneration = externalProviderGeneration
        guard !isAwaitingEngineLoad else { return nil }
        if let externalTrickplayProvider {
            let image = await externalTrickplayProvider.thumbnail(at: seconds)
            guard isCurrentScrubThumbnailRequest(
                requestID, generation: generation, providerGeneration: providerGeneration) else { return nil }
            if let image { return image }
        }
        let image = await hybridThumbnailIndex.lookup(
            seconds: seconds,
            duration: duration,
            generation: generation,
            exactOnly: true
        )
        guard isCurrentScrubThumbnailRequest(
            requestID, generation: generation, providerGeneration: providerGeneration) else { return nil }
        // No lane cell here: inside the buffer the exact resident still follows, and showing the
        // cell's keyframe first would swap pictures. generateScrubThumbnail reaches the lane.
        return image
    }

    func scrubThumbnail(
        atSeconds seconds: Double,
        maxWidth: Int = 360,
        precise: Bool = true
    ) async -> CGImage? {
        guard Self.isSeekPreviewSettingEnabled else { return nil }
        let generation = loadGeneration
        let sourceContext = thumbnailSourceContext
        let previousTask = activeThumbnailTask
        let cleanupTask = softwareFrameExtractorCleanupTask
        let cleanupGeneration = softwareFrameExtractorCleanupGeneration
        let engineCleanupTask = engineAuxiliaryCleanupTask
        let engineCleanupRequestID = engineAuxiliaryCleanupRequestID
        let requestID = beginScrubThumbnailRequest()
        let providerGeneration = externalProviderGeneration
        let cancellation = PlaybackThumbnailRequestCancellation()
        activeThumbnailCancellation = cancellation
        let work: Task<CGImage?, Never> = Task {
            @MainActor [weak self, previousTask, cleanupTask, engineCleanupTask] in
            _ = await previousTask?.value
            _ = await cleanupTask?.value
            _ = await engineCleanupTask?.value
            guard let self,
                  self.isCurrentScrubThumbnailRequest(
                    requestID, generation: generation, providerGeneration: providerGeneration,
                    cancellation: cancellation) else { return nil }
            if self.softwareFrameExtractorCleanupGeneration == cleanupGeneration {
                self.softwareFrameExtractorCleanupTask = nil
            }
            if self.engineAuxiliaryCleanupRequestID == engineCleanupRequestID {
                self.engineAuxiliaryCleanupTask = nil
            }
            return await withTaskCancellationHandler {
                await self.generateScrubThumbnail(
                    atSeconds: seconds,
                    maxWidth: maxWidth,
                    precise: precise,
                    generation: generation,
                    requestID: requestID,
                    providerGeneration: providerGeneration,
                    sourceContext: sourceContext,
                    cancellation: cancellation
                )
            } onCancel: {
                cancellation.cancel()
            }
        }
        activeThumbnailTask = work
        activeThumbnailTaskRequestID = requestID
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            cancellation.cancel()
            work.cancel()
        }
        if activeThumbnailTaskRequestID == requestID {
            activeThumbnailTask = nil
            activeThumbnailTaskRequestID = nil
        }
        if thumbnailRequestSequence == requestID,
           activeThumbnailCancellation === cancellation {
            activeThumbnailCancellation = nil
        }
        return result
    }

    /// Scene adapter preserves primary capture results and permits only the DV5 resident failure
    /// allowlist to use the bounded, mandatory-RPU original-source path.
    func captureSceneFrameForAnalysis(maxWidth: Int = 1920) async -> AetherEngine.VideoFrameAnalysisCapture {
        let generation = loadGeneration
        let engineSnapshot = engine
        let captureIdentity = sceneFrameAnalysisIdentity(for: engineSnapshot, hostGeneration: generation)
        let sourceContext = thumbnailSourceContext
        let previousTask = activeThumbnailTask
        let softwareCleanupTask = softwareFrameExtractorCleanupTask
        let softwareCleanupGeneration = softwareFrameExtractorCleanupGeneration
        let engineCleanupTask = engineAuxiliaryCleanupTask
        let engineCleanupRequestID = engineAuxiliaryCleanupRequestID
        let requestID = beginScrubThumbnailRequest()
        let providerGeneration = externalProviderGeneration
        let cancellation = PlaybackThumbnailRequestCancellation()
        activeThumbnailCancellation = cancellation
        let captureBox = SceneFrameAnalysisResultBox()
        let width = min(1920, max(1, maxWidth))

        let work: Task<CGImage?, Never> = Task { @MainActor
            [weak self, previousTask, softwareCleanupTask, engineCleanupTask] in
            _ = await previousTask?.value
            _ = await softwareCleanupTask?.value
            _ = await engineCleanupTask?.value
            guard let self,
                  self.isCurrentSceneFrameRequest(
                    requestID, generation: generation, providerGeneration: providerGeneration,
                    sourceContext: sourceContext, engine: engineSnapshot,
                    captureIdentity: captureIdentity, cancellation: cancellation) else {
                return nil
            }
            if self.softwareFrameExtractorCleanupGeneration == softwareCleanupGeneration {
                self.softwareFrameExtractorCleanupTask = nil
            }
            if self.engineAuxiliaryCleanupRequestID == engineCleanupRequestID {
                self.engineAuxiliaryCleanupTask = nil
            }
            let capture = await self.generateSceneFrameAnalysisCapture(
                engine: engineSnapshot,
                sourceContext: sourceContext,
                maxWidth: width,
                requestID: requestID,
                generation: generation,
                providerGeneration: providerGeneration,
                captureIdentity: captureIdentity,
                cancellation: cancellation
            )
            captureBox.capture = capture
            return capture.image
        }
        activeThumbnailTask = work
        activeThumbnailTaskRequestID = requestID
        _ = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            cancellation.cancel()
            work.cancel()
        }
        if activeThumbnailTaskRequestID == requestID {
            activeThumbnailTask = nil
            activeThumbnailTaskRequestID = nil
        }
        if thumbnailRequestSequence == requestID,
           activeThumbnailCancellation === cancellation {
            activeThumbnailCancellation = nil
        }
        return captureBox.capture ?? AetherEngine.VideoFrameAnalysisCapture(
            image: nil, sourceTime: engineSnapshot.clock.currentTime,
            diagnostics: "route=scene-adapter reason=cancelled-or-superseded")
    }

    private func generateSceneFrameAnalysisCapture(
        engine engineSnapshot: AetherEngine,
        sourceContext: PlaybackThumbnailSourceContext?,
        maxWidth: Int,
        requestID: UInt64,
        generation: UInt64,
        providerGeneration: UInt64,
        captureIdentity: AetherSceneFrameAnalysisIdentity,
        cancellation: PlaybackThumbnailRequestCancellation
    ) async -> AetherEngine.VideoFrameAnalysisCapture {
        let primary = await engineSnapshot.captureVideoFrameForAnalysis(maxWidth: maxWidth)
        guard isCurrentSceneFrameRequest(
            requestID, generation: generation, providerGeneration: providerGeneration,
            sourceContext: sourceContext, engine: engineSnapshot,
            captureIdentity: captureIdentity, cancellation: cancellation) else {
            return AetherEngine.VideoFrameAnalysisCapture(
                image: nil, sourceTime: primary.sourceTime,
                diagnostics: "route=scene-adapter reason=cancelled-or-superseded primary={\(primary.diagnostics)}")
        }
        let sourceProfile = engineSnapshot.sourceDVProfile
        let sourceEligible = sourceContext != nil && usesBoundedProgressiveScrubPreview(sourceContext)
        let yieldLatch = SceneAnalysisYieldLatch(signal: engineSnapshot.frameAnalysisYieldSignal())
        // This is sampled only after the primary capture attempt. Scene time is elapsed Aether time.
        let targetSeconds = engineSnapshot.clock.currentTime
        let limits = ProbeLimits(
            maxInputBytes: 64 * 1024 * 1024,
            maxPackets: 4_096,
            maxPacketBytes: 16 * 1024 * 1024,
            timeBudget: 3)
        return await Self.resolveSceneCaptureAfterPrimary(
            primary,
            sourceDVProfile: sourceProfile,
            sourceEligible: sourceEligible,
            targetSeconds: targetSeconds,
            shouldYield: { yieldLatch.check() },
            didYield: { yieldLatch.didYield },
            isCurrent: {
                self.isCurrentSceneFrameRequest(
                    requestID, generation: generation, providerGeneration: providerGeneration,
                    sourceContext: sourceContext, engine: engineSnapshot,
                    captureIdentity: captureIdentity, cancellation: cancellation)
            },
            fallback: {
                guard let sourceContext else { return nil }
                return await PlaybackThumbnailSourceFallback.boundedSnapshot(
                    sourceContext: sourceContext,
                    atSeconds: targetSeconds,
                    maxWidth: min(960, maxWidth),
                    cancellation: cancellation,
                    isCurrent: {
                        self.isCurrentSceneFrameRequest(
                            requestID, generation: generation, providerGeneration: providerGeneration,
                            sourceContext: sourceContext, engine: engineSnapshot,
                            captureIdentity: captureIdentity, cancellation: cancellation)
                    },
                    requiredDolbyVisionReshaping: true,
                    limits: limits,
                    yieldWhile: { yieldLatch.check() })
            })
    }

    @MainActor
    static func resolveSceneCaptureAfterPrimary(
        _ primary: AetherEngine.VideoFrameAnalysisCapture,
        sourceDVProfile: Int?,
        sourceEligible: Bool,
        targetSeconds: Double,
        shouldYield: (@Sendable () -> Bool)? = nil,
        didYield: (@Sendable () -> Bool)? = nil,
        isCurrent: @MainActor () -> Bool,
        fallback: @MainActor () async -> BoundedStillFrame?
    ) async -> AetherEngine.VideoFrameAnalysisCapture {
        guard isCurrent() else {
            return AetherEngine.VideoFrameAnalysisCapture(
                image: nil, sourceTime: targetSeconds,
                diagnostics: "route=scene-adapter reason=cancelled-or-superseded primary={\(primary.diagnostics)}")
        }
        guard primary.image == nil,
              (sourceDVProfile == 5 || sourceDVProfile == nil),
              sourceEligible,
              Self.isRecoverableDV5ResidentCaptureFailure(primary.diagnostics) else { return primary }
        guard targetSeconds.isFinite, targetSeconds >= 0 else {
            return AetherEngine.VideoFrameAnalysisCapture(
                image: nil, sourceTime: primary.sourceTime,
                diagnostics: "route=bounded-dovi-source reason=invalid-target primary={\(primary.diagnostics)}")
        }
        guard shouldYield?() != true, didYield?() != true else {
            return AetherEngine.VideoFrameAnalysisCapture(
                image: nil, sourceTime: targetSeconds,
                diagnostics: "route=bounded-dovi-source reason=playback-priority-yield primary={\(primary.diagnostics)}")
        }
        let still = await fallback()
        guard isCurrent() else {
            return AetherEngine.VideoFrameAnalysisCapture(
                image: nil, sourceTime: targetSeconds,
                diagnostics: "route=bounded-dovi-source reason=cancelled-or-superseded primary={\(primary.diagnostics)}")
        }
        guard shouldYield?() != true, didYield?() != true else {
            return AetherEngine.VideoFrameAnalysisCapture(
                image: nil, sourceTime: targetSeconds,
                diagnostics: "route=bounded-dovi-source reason=playback-priority-yield primary={\(primary.diagnostics)}")
        }
        guard let still, let actualSeconds = still.actualSeconds, actualSeconds.isFinite,
              abs(actualSeconds - targetSeconds) <= HybridSeekThumbnailPolicy.maximumPreviewTimeError else {
            return AetherEngine.VideoFrameAnalysisCapture(
                image: nil, sourceTime: targetSeconds,
                diagnostics: "route=bounded-dovi-source reason=bounded-source-unavailable primary={\(primary.diagnostics)} targetTime=\(String(format: "%.3f", targetSeconds))")
        }
        return AetherEngine.VideoFrameAnalysisCapture(
            image: still.image,
            sourceTime: actualSeconds,
            diagnostics: "route=bounded-dovi-source reason=ok actualTime=\(String(format: "%.3f", actualSeconds)) primary={\(primary.diagnostics)}"
        )
    }

    private func isCurrentSceneFrameRequest(
        _ requestID: UInt64,
        generation: UInt64,
        providerGeneration: UInt64,
        sourceContext: PlaybackThumbnailSourceContext?,
        engine engineSnapshot: AetherEngine,
        captureIdentity: AetherSceneFrameAnalysisIdentity,
        cancellation: PlaybackThumbnailRequestCancellation
    ) -> Bool {
        guard isCurrentScrubThumbnailRequest(
            requestID, generation: generation, providerGeneration: providerGeneration,
            cancellation: cancellation),
              thumbnailSourceContext == sourceContext,
              engine === engineSnapshot,
              sceneFrameAnalysisIdentity(for: engineSnapshot, hostGeneration: generation) == captureIdentity
        else { return false }
        return true
    }

    private func sceneFrameAnalysisIdentity(
        for engine: AetherEngine,
        hostGeneration: UInt64
    ) -> AetherSceneFrameAnalysisIdentity {
        let player = engine.nativePlayerLayer?.player ?? engine.currentAVPlayer
        return AetherSceneFrameAnalysisIdentity(
            hostGeneration: hostGeneration,
            engineStartupGeneration: engine.startupProgress?.generation,
            nativePlayer: player,
            nativeItem: player?.currentItem
        )
    }

    static func sceneFrameAnalysisIdentityMatches(
        _ captured: AetherSceneFrameAnalysisIdentity,
        current: AetherSceneFrameAnalysisIdentity
    ) -> Bool {
        captured == current
    }

    private static func isRecoverableDV5ResidentCaptureFailure(_ diagnostics: String) -> Bool {
        var route: String?
        var reason: String?
        for field in diagnostics.split(whereSeparator: \.isWhitespace) {
            if field.hasPrefix("route=") { route = String(field.dropFirst("route=".count)) }
            if field.hasPrefix("reason=") { reason = String(field.dropFirst("reason=".count)) }
        }
        guard route == "resident-dovi-rpu" else { return false }
        return [
            "resident-dv-decode-failed-or-budget-expired",
            "resident-decode-budget-expired",
            "resident-segment-cache-miss",
            "resident-segment-read-failed",
        ].contains(reason ?? "")
    }

    private func generateScrubThumbnail(
        atSeconds seconds: Double,
        maxWidth: Int,
        precise: Bool,
        generation: UInt64,
        requestID: UInt64,
        providerGeneration: UInt64,
        sourceContext: PlaybackThumbnailSourceContext?,
        cancellation: PlaybackThumbnailRequestCancellation
    ) async -> CGImage? {
        guard !isAwaitingEngineLoad,
              isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                            providerGeneration: providerGeneration,
                                            cancellation: cancellation) else { return nil }
        if let external = externalTrickplayProvider {
            let externalImage = await external.thumbnail(at: seconds)
            guard isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                                 providerGeneration: providerGeneration,
                                                 cancellation: cancellation) else { return nil }
            if let externalImage { return externalImage }
        }
        let cached = await hybridThumbnailIndex.lookup(
            seconds: seconds,
            duration: durationMs > 0 ? Double(durationMs) / 1000.0 : 3600.0,
            generation: generation,
            exactOnly: true
        )
        guard isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                             providerGeneration: providerGeneration,
                                             cancellation: cancellation) else { return nil }
        if let cached { return cached }
        // Remote sources read the origin only through the preview lane (its own paced connection,
        // admitted by SeekPreviewNetworkPolicy), never through a one-shot extractor per request.
        let usesPreviewLane = SeekPreviewLaneHost.mayServe(sourceContext)
        if usesBoundedProgressiveScrubPreview(sourceContext) {
            // Fast and exact requests both decode the exact frame: a keyframe some seconds
            // early, replaced by the exact one a moment later, read as a wrong preview.
            var residentHoldsTarget = false
            let still = await Self.boundedProgressiveScrubFrame(
                at: seconds,
                precise: true,
                resident: {
                    let frame = await engine.scrubPreviewFrame(
                        atSeconds: seconds,
                        refined: true,
                        maxWidth: maxWidth,
                        isCancelled: { cancellation.isCancelled })
                    if let frame {
                        SeekPreviewOriginTags.shared.tag(
                            frame.image, frame.validRange == nil ? "resident" : "resident-rung",
                            seconds: frame.actualSeconds)
                    }
                    // A frame without a valid range comes from the segment holding the target
                    // (a ladder rung has one): the exact still is reachable, it only ran out of
                    // time. The next request gets it; the lane's nearby keyframe must not stand in.
                    residentHoldsTarget = frame != nil && frame?.validRange == nil
                    return frame
                },
                ownsSource: {
                    loadGeneration == generation
                        && thumbnailSourceContext == sourceContext
                        && !isAwaitingEngineLoad
                },
                cleanup: {
                    await engine.closeAuxiliaryScrubExtractorsAndWait()
                },
                isCurrent: {
                    isCurrentScrubThumbnailRequest(
                        requestID, generation: generation, providerGeneration: providerGeneration,
                        cancellation: cancellation)
                },
                fallback: {
                    guard let sourceContext else { return nil }
                    let snapshot = await PlaybackThumbnailSourceFallback.boundedSnapshot(
                        sourceContext: sourceContext,
                        atSeconds: seconds,
                        maxWidth: maxWidth,
                        allowsOrigin: !usesPreviewLane,
                        cancellation: cancellation,
                        isCurrent: {
                            self.isCurrentScrubThumbnailRequest(
                                requestID, generation: generation, providerGeneration: providerGeneration,
                                cancellation: cancellation)
                        })
                    SeekPreviewOriginTags.shared.tag(snapshot?.image, "snapshot", seconds: snapshot?.actualSeconds)
                    return snapshot
                })
            guard isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                                 providerGeneration: providerGeneration,
                                                 cancellation: cancellation) else { return nil }
            if let still, let actual = still.actualSeconds, actual.isFinite {
                // A keyframe some seconds off the target stays in memory only: the disk lookup
                // matches within seconds and would hand it to the exact request that follows.
                await hybridThumbnailIndex.store(
                    still.image, seconds: actual, kind: .fine, generation: generation,
                    persistToDisk: abs(actual - seconds) <= HybridSeekThumbnailPolicy.maximumPreviewTimeError)
                guard isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                                     providerGeneration: providerGeneration,
                                                     cancellation: cancellation) else { return nil }
                return still.image
            }
            guard usesPreviewLane, !residentHoldsTarget else { return nil }
            return await previewLaneThumbnail(
                atSeconds: seconds, sourceContext: sourceContext, generation: generation,
                requestID: requestID, providerGeneration: providerGeneration, cancellation: cancellation)
        }

        let legacy = await generateLegacyScrubThumbnail(
            atSeconds: seconds, maxWidth: maxWidth, precise: precise,
            generation: generation, requestID: requestID,
            providerGeneration: providerGeneration, cancellation: cancellation)
        guard legacy == nil, usesPreviewLane,
              isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                             providerGeneration: providerGeneration,
                                             cancellation: cancellation) else { return legacy }
        return await previewLaneThumbnail(
            atSeconds: seconds, sourceContext: sourceContext, generation: generation,
            requestID: requestID, providerGeneration: providerGeneration, cancellation: cancellation)
    }

    // MARK: Seek preview lane

    private func previewLaneThumbnail(
        atSeconds seconds: Double,
        sourceContext: PlaybackThumbnailSourceContext?,
        generation: UInt64,
        requestID: UInt64,
        providerGeneration: UInt64,
        cancellation: PlaybackThumbnailRequestCancellation
    ) async -> CGImage? {
        guard let sourceContext, let lane = await previewLane(for: sourceContext),
              isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                             providerGeneration: providerGeneration,
                                             cancellation: cancellation) else { return nil }
        let image = await lane.image(at: seconds, duration: previewDuration)
        guard isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                             providerGeneration: providerGeneration,
                                             cancellation: cancellation) else { return nil }
        return image
    }

    /// The playing file's sound in samples: a local file's directly, a Usenet stream's and a cached one's
    /// from what is downloaded already (a Usenet stream's up to `loadedUntil`, in seconds), another remote
    /// one's over a connection of its own, never the one playback holds. Nil for a torrent, whose pieces come in the
    /// order they are played, and for HLS.
    /// `forCredits`: as freely as the pictures of the credits are read, instead of which it is asked first.
    func makeOpeningSampler(forCredits: Bool = false, loadedUntil: @escaping @MainActor () -> Double = { 0 }) async -> OpeningSampler? {
        guard !isAwaitingEngineLoad, let context = thumbnailSourceContext, !context.isLive, !context.isKnownHLS else { return nil }
        if context.playbackURL?.isFileURL == true {
            return SoundSampler { [weak self] in self?.engine.makeAudioSampler().map { ($0, nil, nil) } }
        }
        if !forCredits, !OpeningSound.readsAhead(in: ProfileSettings.current), let url = context.playbackURL,
           let cached = await PlaybackStreamCacheManager.shared.thumbnailSource(for: url) {
            guard thumbnailSourceContext == context, durationMs > 0 else { return nil }
            let bytesPerSecond = Double(cached.fileLength) / (Double(durationMs) / 1000)
            return SoundSampler(cacheRanges: {
                await PlaybackStreamCacheManager.shared.currentCachedRanges()
            }) { [weak self] in
                let cacheReader = PlaybackStreamCacheIOReader(source: cached)
                return self?.engine.makeAudioSampler(reader: cacheReader).map { ($0, nil, cacheReader) }
            } mayRead: { [weak self] place in
                let ranges = await PlaybackStreamCacheManager.shared.currentCachedRanges()
                return self?.thumbnailSourceContext == context
                    && OpeningSamples.isCached(place, in: ranges, of: cached.fileLength, bytesPerSecond: bytesPerSecond)
            }
        }
        guard let origin = await SeekPreviewLaneHost.origin(of: context), thumbnailSourceContext == context else {
            // A torrent's credits are looked at like this too.
            return forCredits ? SoundSampler { [weak self] in self?.engine.makeAudioSampler().map { ($0, nil, nil) } } : nil
        }
        let transport = SeekPreviewRangeTransport(originURL: origin.url, headers: origin.headers)
        let isUsenet = UsenetStreamServer.isStreamURL(context.playbackURL)
        let sampler = SoundSampler(over: transport) { [weak self] in
            let reader = SeekPreviewRangeReader(
                transport: transport, maximumFetchBytes: OpeningSamples.requestBytes, cacheLimitBytes: OpeningSamples.keptBytes
            )
            return self?.engine.makeAudioSampler(reader: reader).map { ($0, reader, nil) }
        } mayRead: { [weak self] place in
            guard let self, self.thumbnailSourceContext == context else { return false }
            if forCredits { return self.mayReadCredits(of: context) }
            return (isUsenet && OpeningSamples.isLoaded(place, playing: self.engine.sourceTime, until: loadedUntil()))
                || self.mayReadBesidePlayback(context)
        }
        guard !forCredits else { return sampler }
        openingSampler = sampler
        openingLinkMbps = 0
        return sampler
    }

    /// With its buffer full playback reads no faster than it plays, which says nothing about the link.
    func noteLinkForCredits() {
        if creditsLinkContext != thumbnailSourceContext { (creditsLinkContext, creditsLinkMbps) = (thumbnailSourceContext, 0) }
        creditsLinkMbps = max(creditsLinkMbps, engine.liveTelemetry?.networkThroughputMbps ?? 0)
    }

    /// The playing film's pictures for the search of its credits, over a connection like the seek previews' and by
    /// their rule for reading beside playback. A file on this device has no such limits.
    func makeCreditsStills(isSparing: Bool = true) async -> CreditsStills? {
        guard let context = thumbnailSourceContext else { return nil }
        guard let origin = await SeekPreviewLaneHost.origin(of: context), thumbnailSourceContext == context else {
            return engine.makeFrameExtractor().map { CreditsStills(extractor: $0) }
        }
        let stills = CreditsStills(from: origin.url, headers: origin.headers, isSparing: isSparing)
        stills.mayRead = { [weak self] in self?.mayReadCredits(of: context) ?? false }
        return stills
    }

    private func mayReadCredits(of context: PlaybackThumbnailSourceContext) -> Bool {
        guard thumbnailSourceContext == context else { return false }
        return secondConnectionDecision(duringPlayback: true, linkMbps: creditsLinkMbps, forwardBufferSeconds: secondsLoadedAhead) == .allowed
    }

    /// Reading a few pictures beside playback can't make it wait then.
    var hasPlentyLoaded: Bool { secondsLoadedAhead > 20 }

    private var secondsLoadedAhead: Double {
        if let ahead = engine.liveTelemetry?.forwardBufferSeconds { return ahead }
        let ahead = engine.bufferedPosition - engine.currentTime
        guard ahead < 1, let bytes = engine.softwareBytesAhead else { return ahead }
        // VC-1 doesn't tell how far it is loaded in seconds.
        return Double(bytes) * 8 / (engine.sourceVideoBitrate > 0 ? Double(engine.sourceVideoBitrate) * 1.1 : 40_000_000)
    }

    /// The seek previews' rule for a second connection, with an option of its own.
    private func mayReadBesidePlayback(_ context: PlaybackThumbnailSourceContext) -> Bool {
        guard thumbnailSourceContext == context else { return false }
        // With its buffer full, the software route reads no faster than it plays, and then that speed
        // is measured. When the link itself gets slow, the buffer tells.
        openingLinkMbps = max(openingLinkMbps, engine.liveTelemetry?.networkThroughputMbps ?? 0)
        return secondConnectionDecision(
            duringPlayback: OpeningSound.readsAhead(in: ProfileSettings.current), linkMbps: openingLinkMbps,
            // The software route reports what it has loaded as a position.
            forwardBufferSeconds: engine.liveTelemetry?.forwardBufferSeconds ?? engine.bufferedPosition - engine.currentTime
        ) == .allowed
    }

    private var previewDuration: Double {
        durationMs > 0 ? Double(durationMs) / 1000.0 : 0
    }

    private func previewLane(for context: PlaybackThumbnailSourceContext) async -> SeekPreviewLane? {
        let generation = loadGeneration
        guard context.generation == generation, !isAwaitingEngineLoad else { return nil }
        let index = hybridThumbnailIndex
        return await seekPreviewLaneHost.lane(
            for: context,
            diskStreamKey: contentCanonicalKey ?? currentStreamKey,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return self.loadGeneration == generation && self.thumbnailSourceContext == context
            },
            admission: { [weak self] purpose in
                self?.seekPreviewNetworkDecision(for: purpose) ?? .busy
            },
            localFrame: { seconds, maxDistance in
                await index.nearest(seconds: seconds, maxDistance: maxDistance, generation: generation)
            })
    }

    private func seekPreviewNetworkDecision(for purpose: SeekPreviewLane.Purpose) -> SeekPreviewNetworkPolicy.Decision {
        guard !isAwaitingEngineLoad else { return .busy }
        if purpose == .chapter { return SeekPreviewNetworkPolicy.chapterThumbnails() }
        return secondConnectionDecision(
            duringPlayback: SeekPreviewNetworkPolicy.beyondBufferEnabled,
            forwardBufferSeconds: engine.liveTelemetry?.forwardBufferSeconds)
    }

    private func secondConnectionDecision(
        duringPlayback: Bool, linkMbps: Double = 0, forwardBufferSeconds: Double?
    ) -> SeekPreviewNetworkPolicy.Decision {
        guard !isAwaitingEngineLoad else { return .busy }
        let telemetry = engine.liveTelemetry
        let phase = engine.playbackPhase
        let containerBitrate = engine.sourceVideoBitrate > 0 ? Double(engine.sourceVideoBitrate) / 1_000_000 : nil
        return SeekPreviewNetworkPolicy.aether(
            beyondBuffer: duringPlayback,
            isPaused: phase == .paused && !isTransportPlaying,
            pausedFor: previewPausedSince.map { Date().timeIntervalSince($0) },
            isPlaying: phase == .playing,
            forwardBufferSeconds: forwardBufferSeconds,
            throughputMbps: telemetry?.networkThroughputMbps.map { max($0, linkMbps) },
            bitrateMbps: telemetry?.averageBitrateMbps ?? containerBitrate,
            // Only AVPlayer reports its buffer, and only AVPlayer keeps to this target.
            bufferTargetSeconds: telemetry?.forwardBufferSeconds.map { _ in adaptiveVODBufferPolicy.target },
            playbackHoldsConnection: !UsenetStreamServer.isStreamURL(thumbnailSourceContext?.playbackURL))
    }

    func nearestScrubThumbnail(atSeconds seconds: Double, maxDistance: Double) async -> CGImage? {
        let generation = loadGeneration
        guard !isAwaitingEngineLoad else { return nil }
        let fromIndex = await hybridThumbnailIndex.nearest(
            seconds: seconds, maxDistance: maxDistance, generation: generation)
        guard loadGeneration == generation else { return nil }
        return fromIndex ?? seekPreviewLaneHost.current?.nearestImage(to: seconds, maxDistance: maxDistance)
    }

    var prefetchesScrubThumbnailsInBackground: Bool {
        SeekPreviewLaneHost.mayServe(thumbnailSourceContext)
    }

    var chapterThumbnailsUnavailableForCurrentSource: Bool {
        externalTrickplayProvider == nil && seekPreviewLaneHost.current?.isDecodeDisabled == true
    }

    /// A chapter's still for the Chapters panel: the external storyboard's (the add-on's
    /// trickplay, the trickplay server or Seekr), else one held near it, else the preview
    /// lane's keyframe; sources the lane does not serve keep the ordinary preview path.
    func chapterThumbnail(atSeconds seconds: Double, duration: Double) async -> CGImage? {
        guard Self.isSeekPreviewSettingEnabled else { return nil }
        let generation = loadGeneration
        guard !isAwaitingEngineLoad, let context = thumbnailSourceContext else { return nil }
        if let external = externalTrickplayProvider, let image = await external.thumbnail(at: seconds) {
            return loadGeneration == generation ? image : nil
        }
        if let near = await hybridThumbnailIndex.nearest(seconds: seconds, maxDistance: 2.5, generation: generation) {
            return near
        }
        guard loadGeneration == generation else { return nil }
        guard SeekPreviewLaneHost.mayServe(context) else {
            if let cached = await cachedScrubThumbnail(atSeconds: seconds, duration: duration) { return cached }
            return await scrubThumbnail(atSeconds: seconds, maxWidth: 320, precise: false)
        }
        guard let lane = await previewLane(for: context), loadGeneration == generation else { return nil }
        return await lane.image(at: seconds, duration: duration, purpose: .chapter)
    }

    func prefetchScrubThumbnails(around seconds: Double, direction: Double, duration: Double) {
        seekPreviewLaneHost.current?.prefetch(around: seconds, direction: direction, duration: duration)
    }

    func pendingScrubThumbnailDelay() -> TimeInterval? {
        seekPreviewLaneHost.current?.admissionDelay(
            pausedFor: previewPausedSince.map { Date().timeIntervalSince($0) })
    }

    private func generateLegacyScrubThumbnail(
        atSeconds seconds: Double,
        maxWidth: Int,
        precise: Bool,
        generation: UInt64,
        requestID: UInt64,
        providerGeneration: UInt64,
        cancellation: PlaybackThumbnailRequestCancellation
    ) async -> CGImage? {
        guard Self.isSeekPreviewSettingEnabled else { return nil }
        if engine.supportsCacheBackedStills {
            let image = await engine.scrubThumbnail(atSeconds: seconds, maxWidth: maxWidth, precise: precise)
            SeekPreviewOriginTags.shared.tag(
                image, precise ? "engine-exact" : "engine-keyframe", seconds: precise ? seconds : nil)
            guard isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                                 providerGeneration: providerGeneration,
                                                 cancellation: cancellation) else { return nil }
            if let image {
                // A fast still is the keyframe before `seconds`, not the still at it.
                await hybridThumbnailIndex.store(
                    image, seconds: seconds, kind: precise ? .fine : .approximate, generation: generation)
                guard isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                                     providerGeneration: providerGeneration,
                                                     cancellation: cancellation) else { return nil }
                return image
            }
            guard isLocalPlaybackCache || !isRemoteStream else { return nil }
        }

        guard isLocalPlaybackCache || (!isRemoteStream && engine.playbackBackend == .software),
              isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                             providerGeneration: providerGeneration,
                                             cancellation: cancellation),
              let extractor = getOrCreateFrameExtractor() else { return nil }
        let image: CGImage?
        let outcomeUnavailable: Bool
        if precise {
            image = await extractor.preciseThumbnail(at: seconds, maxWidth: maxWidth)
            outcomeUnavailable = image == nil
        } else {
            let outcome = await extractor.thumbnailOutcome(at: seconds, maxWidth: maxWidth)
            image = outcome.image
            if case .unavailable = outcome {
                outcomeUnavailable = true
            } else {
                outcomeUnavailable = false
            }
        }
        SeekPreviewOriginTags.shared.tag(
            image, precise ? "extractor-exact" : "extractor-keyframe", seconds: precise ? seconds : nil)
        guard isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                             providerGeneration: providerGeneration,
                                             cancellation: cancellation),
              softwareFrameExtractor != nil else { return nil }
        if outcomeUnavailable, !didLogSoftwareThumbnailResult {
            print("[Aether] Scrub thumbnail fallback extraction produced nil at \(seconds)s")
            didLogSoftwareThumbnailResult = true
        }
        if let image {
            await hybridThumbnailIndex.store(
                image, seconds: seconds, kind: precise ? .fine : .approximate, generation: generation)
            guard isCurrentScrubThumbnailRequest(requestID, generation: generation,
                                                 providerGeneration: providerGeneration,
                                                 cancellation: cancellation) else { return nil }
        }
        return image
    }

    private func beginScrubThumbnailRequest() -> UInt64 {
        thumbnailRequestSequence &+= 1
        activeThumbnailTask?.cancel()
        activeThumbnailCancellation?.cancel()
        activeThumbnailCancellation = nil
        return thumbnailRequestSequence
    }

    private func isCurrentScrubThumbnailRequest(
        _ requestID: UInt64,
        generation: UInt64,
        providerGeneration: UInt64,
        cancellation: PlaybackThumbnailRequestCancellation? = nil
    ) -> Bool {
        guard !Task.isCancelled,
              !isAwaitingEngineLoad,
              thumbnailRequestSequence == requestID,
              loadGeneration == generation,
              externalProviderGeneration == providerGeneration,
              thumbnailSourceContext?.generation == generation else { return false }
        if let cancellation {
            guard !cancellation.isCancelled, activeThumbnailCancellation === cancellation else { return false }
        }
        return true
    }

    private func cancelScrubThumbnailWork() {
        thumbnailRequestSequence &+= 1
        activeThumbnailTask?.cancel()
        activeThumbnailCancellation?.cancel()
        activeThumbnailCancellation = nil
    }

    private func resetSoftwareFrameExtractor() {
        let extractor = softwareFrameExtractor
        softwareFrameExtractor = nil
        didPrewarmSoftwareFrameExtractor = false
        guard let extractor else { return }
        softwareFrameExtractorCleanupGeneration &+= 1
        let cleanupGeneration = softwareFrameExtractorCleanupGeneration
        let previousCleanup = softwareFrameExtractorCleanupTask
        softwareFrameExtractorCleanupTask = Task { [weak self] in
            await previousCleanup?.value
            await extractor.shutdown()
            guard let self,
                  self.softwareFrameExtractorCleanupGeneration == cleanupGeneration else { return }
            self.softwareFrameExtractorCleanupTask = nil
        }
    }

    private func resetHybridThumbnailState(generation: UInt64, streamKey: String = "") {
        lastPassiveCaptureTime = -100
        isPerformingPassiveCapture = false
        coarseThumbnailTaskToken &+= 1
        coarseThumbnailTask?.cancel()
        coarseThumbnailTask = nil
        coarseSampleTimes = []
        coarseSampleCursor = 0
        coarseResumeNotBefore = Date().addingTimeInterval(3)
        coarseThumbnailUnavailable = false
        coarseThumbnailComplete = false
        let index = hybridThumbnailIndex
        let resetTask = Task { await index.reset(generation: generation, streamKey: streamKey) }
        thumbnailIndexResetTask = resetTask
    }

    func setExternalTrickplayProvider(_ provider: (any TrickplayProviding)?) {
        cancelScrubThumbnailWork()
        externalProviderGeneration &+= 1
        let providerGeneration = externalProviderGeneration
        let generation = loadGeneration
        externalTrickplayProvider = provider
        let resetTask = thumbnailIndexResetTask
        Task { [weak self] in
            await resetTask?.value
            guard let self,
                  self.loadGeneration == generation,
                  self.externalProviderGeneration == providerGeneration else { return }
            await self.hybridThumbnailIndex.setExternalTrickplayProvider(provider)
        }
    }

    /// Passively harvests stills into the local trickplay cache during normal playback.
    /// Operates directly on the decoded presentation buffer in GPU/VRAM:
    /// 0 additional HTTP requests, 0 secondary demuxers, 0 secondary decoders.
    private func recordPassivePlaybackThumbnailIfNeeded(atSeconds sourceTime: Double) {
        guard sourceTime.isFinite, sourceTime >= 0 else { return }
        guard isTransportPlaying, isPlayerPlaying, !isPlayerLoading else { return }
        guard Date() >= coarseResumeNotBefore else { return }
        guard abs(sourceTime - lastPassiveCaptureTime) >= 10.0 else { return }
        guard !isPerformingPassiveCapture else { return }

        lastPassiveCaptureTime = sourceTime
        isPerformingPassiveCapture = true
        let generation = self.loadGeneration
        let targetSeconds = sourceTime

        // Capture already-decoded video frame directly from active display pipeline
        guard let capturedImage = engine.captureCurrentVideoFrame(maxWidth: 320) else {
            isPerformingPassiveCapture = false
            return
        }
        SeekPreviewOriginTags.shared.tag(capturedImage, "capture", seconds: targetSeconds)

        let key = self.contentCanonicalKey ?? self.currentStreamKey
        Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.isPerformingPassiveCapture = false
                }
            }
            guard let self, self.loadGeneration == generation else { return }

            // Store directly in RAM coarse cache
            await self.hybridThumbnailIndex.store(
                capturedImage,
                seconds: targetSeconds,
                kind: .coarse,
                generation: generation,
                persistToDisk: false
            )

            // Persist to disk store in background
            if !key.isEmpty {
                await TrickplayDiskCache.shared.store(
                    image: capturedImage,
                    streamKey: key,
                    seconds: targetSeconds
                )
            }
        }
    }

    /// Stop coarse work immediately when a user starts seeking. The software
    /// extractor is retained so its next foreground request supersedes the
    /// canceled coarse decode.
    func suspendCoarseThumbnailWork() {
        cancelScrubThumbnailWork()
        coarseThumbnailTaskToken &+= 1
        coarseThumbnailTask?.cancel()
        coarseThumbnailTask = nil
        coarseResumeNotBefore = Date().addingTimeInterval(2)
    }

    /// Release paused-only thumbnail decoders as soon as playback actually resumes,
    /// including engine-driven resumes that do not pass through playPlayback().
    private func releaseAuxiliaryThumbnailWorkForPlayback() {
        cancelScrubThumbnailWork()
        suspendCoarseThumbnailWork()
        // Playback takes the source back; the lane re-checks admission on its next request.
        seekPreviewLaneHost.revokeNetwork()
        openingSampler?.revokeNetwork()
        let generation = loadGeneration
        let sourceContext = thumbnailSourceContext
        let cleanupEngine = engine
        engineAuxiliaryCleanupRequestID &+= 1
        let cleanupRequestID = engineAuxiliaryCleanupRequestID
        let previousCleanup = engineAuxiliaryCleanupTask
        engineAuxiliaryCleanupTask = Task { @MainActor [weak self, cleanupEngine, previousCleanup] in
            _ = await previousCleanup?.value
            guard let self, self.engineAuxiliaryCleanupRequestID == cleanupRequestID else { return }
            guard self.loadGeneration == generation, !self.isAwaitingEngineLoad else {
                self.engineAuxiliaryCleanupTask = nil
                return
            }
            guard !Task.isCancelled, self.thumbnailSourceContext == sourceContext else {
                self.engineAuxiliaryCleanupTask = nil
                return
            }
            await cleanupEngine.closeAuxiliaryScrubExtractorsAndWait()
            if self.engineAuxiliaryCleanupRequestID == cleanupRequestID {
                self.engineAuxiliaryCleanupTask = nil
            }
        }
        didPrewarmSoftwareFrameExtractor = false
        if let extractor = softwareFrameExtractor {
            Task { await extractor.closeAuxiliaryContext() }
        }
    }

    static func shouldReleaseAuxiliaryThumbnailWork(
        for phase: PlaybackPhase,
        after previousPhase: PlaybackPhase?
    ) -> Bool {
        phase == .playing && previousPhase != .playing
    }

    func advanceCoarseThumbnailIfNeeded(duration: Double) {
        guard Self.isSeekPreviewSettingEnabled else { return }
        guard !isAwaitingEngineLoad else { return }
        if usesBoundedProgressiveScrubPreview(thumbnailSourceContext) { return }
        guard !isRemoteStream || isLocalPlaybackCache else { return }
        guard engine.playbackPhase == .paused, !isTransportPlaying else { return }
        guard duration >= HybridSeekThumbnailPolicy.coarseIntervalSeconds,
              Date() >= coarseResumeNotBefore,
              !coarseThumbnailUnavailable,
              coarseThumbnailTask == nil,
              (engine.playbackBackend == .software || isLocalPlaybackCache) else { return }
        let samples = HybridSeekThumbnailPolicy.coarseSampleTimes(duration: duration)
        guard !samples.isEmpty else { return }
        if coarseSampleTimes.count != samples.count ||
           coarseSampleTimes.last != samples.last {
            coarseSampleTimes = samples
            coarseSampleCursor = 0
            coarseThumbnailComplete = false
        }
        guard !coarseThumbnailComplete,
              coarseSampleCursor < coarseSampleTimes.count else {
            coarseThumbnailComplete = true
            return
        }
        let token = coarseThumbnailTaskToken
        let generation = loadGeneration
        coarseThumbnailTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.coarseThumbnailTaskToken == token {
                    self.coarseThumbnailTask = nil
                }
            }
            guard let self, self.engine.playbackPhase == .paused, !self.isTransportPlaying else { return }
            var cursor = self.coarseSampleCursor
            while cursor < self.coarseSampleTimes.count {
                let hasCoarse = await self.hybridThumbnailIndex.hasCoarse(
                    at: self.coarseSampleTimes[cursor], generation: generation
                )
                guard self.engine.playbackPhase == .paused, !self.isTransportPlaying else { return }
                if !hasCoarse { break }
                cursor += 1
            }
            self.coarseSampleCursor = cursor
            if cursor >= self.coarseSampleTimes.count {
                self.coarseThumbnailComplete = true
                return
            }
            guard cursor < self.coarseSampleTimes.count,
                  !Task.isCancelled,
                  self.engine.playbackPhase == .paused,
                  !self.isTransportPlaying,
                  self.coarseThumbnailTaskToken == token,
                  self.loadGeneration == generation else { return }
            let seconds = self.coarseSampleTimes[cursor]
            guard let extractor = self.getOrCreateFrameExtractor() else {
                self.coarseThumbnailUnavailable = true
                self.coarseResumeNotBefore = Date().addingTimeInterval(10)
                return
            }
            // The extractor cache keys omit output size; match the foreground
            // card so prefetch cannot leave a lower-resolution cached still.
            let image = await extractor.preciseThumbnail(at: seconds, maxWidth: 480)
            SeekPreviewOriginTags.shared.tag(image, "sample", seconds: seconds)
            guard !Task.isCancelled,
                  self.engine.playbackPhase == .paused,
                  !self.isTransportPlaying,
                  self.coarseThumbnailTaskToken == token,
                  self.loadGeneration == generation else { return }
            self.coarseResumeNotBefore = Date().addingTimeInterval(1)
            if let image {
                await self.hybridThumbnailIndex.store(
                    image, seconds: seconds, kind: .coarse, generation: generation
                )
            }
            // A nil is a completed attempt for this sample, not a reason to
            // retry forever; move on and let later samples provide coverage.
            self.coarseSampleCursor = cursor + 1
            if self.coarseSampleCursor >= self.coarseSampleTimes.count {
                self.coarseThumbnailComplete = true
            }
        }
    }

    var engineVersion: String? {
        AetherEngine.version
    }

    var supportsAudioProcessing: Bool {
        Self.supportsAudioProcessing(
            route: engine.videoRoute,
            backendAvailable: engine.playbackBackend != .none,
            shapingRebuildInFlight: engine.isAudioShapingRebuildInFlight
        )
    }

    static func supportsAudioProcessing(route: VideoRoute, backendAvailable: Bool, shapingRebuildInFlight: Bool) -> Bool {
        route != .remoteBypass && (backendAvailable || shapingRebuildInFlight)
    }

    var playbackDebugInfo: PlaybackDebugInfo {
        let width = Int(engine.sourceVideoWidth > 0 ? engine.sourceVideoWidth : sourceProbe?.videoWidth ?? 0)
        let height = Int(engine.sourceVideoHeight > 0 ? engine.sourceVideoHeight : sourceProbe?.videoHeight ?? 0)
        let fpsVal = engine.sourceVideoFrameRate ?? sourceProbe?.videoFrameRate
        let fpsStr = fpsVal.map { String(format: "%.3f fps", $0) } ?? ""
        let dynamicRangeInfo = Self.formattedDynamicRangeState(
            engine.dynamicRangeState,
            sourceFormat: engine.sourceVideoFormat,
            dolbyVisionProfile: engine.sourceDVProfile ?? sourceProbe?.dvProfile,
            compatID: engine.sourceDVBLCompatID
        )
        let sourceRange = dynamicRangeInfo.sourceLabel
        let range = dynamicRangeInfo.range
        let selectedAudio = audioTracks.first(where: \.selected) ?? audioTracks.first
        let audioDetail = selectedAudio.map {
            $0.detail.isEmpty ? $0.title : $0.detail
        } ?? "Unknown"
        let selectedSourceAudio = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex })
            ?? engine.audioTracks.first
        let audioSource = Self.audioSourceDiagnostics(
            for: selectedSourceAudio,
            activeDecoder: engine.activeAudioDecoder,
            isLoading: engine.state == .loading
        )

        let codecName = (sourceProbe?.videoCodecName ?? "hevc").lowercased()
        let isDV = engine.sourceDVProfile != nil || (sourceProbe?.dvProfile ?? 0) > 0 || engine.sourceVideoFormat == .dolbyVision
        let scanTag: String = {
            switch engine.sourceVideoScan {
            case .interlaced(let order):
                let orderStr = order == .bottomFieldFirst ? "bff" : "tff"
                return " · \(height)i (\(orderStr))"
            case .progressive:
                return height > 0 ? " · \(height)p" : ""
            case .unknown:
                return ""
            }
        }()
        let deinterlaceTag: String = {
            guard let deint = engine.decodedVideoFormat?.deinterlace else { return "" }
            let filterName = deint.filter
            let rateStr = deint.fieldRate == .field ? "double-rate" : "single-rate"
            return " · deint(\(filterName), \(rateStr))"
        }()
        let videoStr = width > 0 && height > 0
            ? "\(width)×\(height)\(scanTag)\(deinterlaceTag) · \(fpsStr) · \(isDV ? "dolby-vision" : codecName)"
            : "\(fpsStr)\(scanTag)\(deinterlaceTag) · \(isDV ? "dolby-vision" : codecName)"

        // Video Bitrate
        let telemetry = engine.liveTelemetry
        let avSyncGapMs = telemetry?.avSyncGapMs.flatMap { $0.isFinite ? $0 : nil }
        var vBitrateParts: [String] = []
        if engine.sourceVideoBitrate > 0 {
            vBitrateParts.append(String(format: "avg mux %.1f Mbit/s", Double(engine.sourceVideoBitrate) / 1_000_000.0))
        } else if let avgBitrate = telemetry?.averageBitrateMbps, avgBitrate > 0 {
            vBitrateParts.append(String(format: "avg %.1f Mbit/s", avgBitrate))
        }
        if let instBitrate = telemetry?.instantBitrateMbps, instBitrate > 0 {
            vBitrateParts.append(String(format: "now %.1f Mbit/s", instBitrate))
        } else if vBitrateParts.isEmpty {
            vBitrateParts.append("now -- Mbit/s")
        }
        let vBitrateStr = vBitrateParts.joined(separator: " · ")

        // Dolby Vision line
        let dvProfile = engine.sourceDVProfile ?? sourceProbe?.dvProfile
        let dvCompatID = engine.sourceDVBLCompatID
        let effectiveFELState = Self.resolvedDolbyVisionFELStateLabel(
            isDualLayerActive: engine.isDualLayerOutputRouteActive,
            felComposedFrameCount: engine.dolbyVisionFELComposedFrameCount,
            foldState: engine.dolbyVisionFoldState,
            fallbackLabel: engine.activeDolbyVisionFELStateLabel
        )
        let dvStr = Self.dolbyVisionRouteDescription(
            sourceProfile: dvProfile,
            compatID: dvCompatID,
            conversion: engine.dolbyVisionConversion,
            felComposedFrameCount: engine.dolbyVisionFELComposedFrameCount,
            elType: engine.sourceElType,
            felStateLabel: effectiveFELState,
            deliveryLabel: engine.activeDolbyVisionDeliveryLabel
        ) ?? (isDV ? "Dolby Vision" : "None")

        // DV HDR Metadata line
        let dvHdrStr: String
        if isDV {
            var parts = [String]()
            if let profile = dvProfile {
                let elStr = (profile == 7 && engine.sourceElType != nil) ? " \(engine.sourceElType!)" : ""
                let compatStr: String = {
                    guard let c = dvCompatID else { return "" }
                    switch c {
                    case 1: return " · HDR10 base"
                    case 2: return " · SDR base"
                    case 4: return " · HLG base"
                    case 6: return " · Blu-ray base"
                    default: return " · Base compat \(c)"
                    }
                }()
                parts.append("Profile \(profile)\(elStr)\(compatStr)")
            } else {
                parts.append("Dolby Vision")
            }
            if engine.sourceDolbyVisionBaseLayerPresentable {
                parts.append("BL presentable")
            }
            dvHdrStr = parts.joined(separator: " · ")
        } else {
            dvHdrStr = sourceRange.contains("HDR") ? "BT.2020 · PQ Transfer" : "BT.709 · Standard Dynamic Range"
        }

        // Decoder
        let decoderStr: String
        if engine.isDualLayerOutputRouteActive {
            decoderStr = "AVPlayer VideoOutput · DualLayer (Metal)"
        } else if let active = engine.activeVideoDecoder, !active.isEmpty {
            decoderStr = active
        } else if engine.playbackBackend == .native {
            decoderStr = isDV ? "c2.apple.dolby-vision.dvhe.decoder" : "com.apple.videotoolbox (Hardware)"
        } else {
            decoderStr = "Aether.\(sourceProbe?.videoCodecName ?? "libavcodec") (Software)"
        }

        // Dropped frames
        let droppedCount = telemetry?.droppedFrameCount ?? 0
        let droppedStr = "\(droppedCount) frames"

        // Frame lead / Cushion
        let frameLeadStr: String
        if let cushion = telemetry?.displayCushionSeconds {
            let base = String(format: "+%.1f ms", cushion * 1000.0)
            if let delay = telemetry?.accumulatedFrameDelaySeconds, delay > 0.0005 {
                frameLeadStr = "\(base) · late \(String(format: "%.0f ms", delay * 1000.0))"
            } else {
                frameLeadStr = base
            }
        } else if let avSyncGapMs {
            frameLeadStr = formattedAVSyncGap(avSyncGapMs)
        } else {
            frameLeadStr = "Unavailable"
        }

        // Display refresh rate
        var displayStr = PlaybackSystemMonitor.displayRefreshRate(nominalFps: fpsVal)
        if let systemMatch = systemMatchContentEnabled() {
            displayStr += systemMatch ? " · Match On" : " · Match Off"
        }
        if engine.isAwaitingDisplaySwitch {
            displayStr += " · Mode switch in flight"
        }
        let displayLatency = UIScreen.main.calibratedLatency
        if displayLatency.isFinite, displayLatency > 0 {
            displayStr += " · latency \(String(format: "%.0f", displayLatency * 1000)) ms"
        }

        let deliveryStr = Self.audioDeliveryDescription(
            engine.audioDelivery,
            decoder: audioSource.pipeline
        )
        let structuredAudioPipeline = engine.state == .loading || engine.audioDelivery == .none
            ? nil
            : deliveryStr

        // Audio format line
        let audioFormatted: String
        if let selectedAudio {
            let title = selectedAudio.title
            let detail = selectedAudio.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !detail.isEmpty && detail != title {
                audioFormatted = "\(title) · \(detail) · \(deliveryStr)"
            } else {
                audioFormatted = "\(title) · \(deliveryStr)"
            }
        } else {
            audioFormatted = audioDetail.isEmpty ? deliveryStr : "\(audioDetail) · \(deliveryStr)"
        }

        // Audio bitrate
        let aBitrateStr: String
        if let aRate = telemetry?.audioBridgeBitrateMbps, aRate > 0 {
            aBitrateStr = String(format: "meas %.2f Mbit/s", aRate)
        } else {
            aBitrateStr = ""
        }

        // Cached off-main-thread system telemetry (avoids Mach thread walk & AVAudioSession XPC on @MainActor)
        let sys = PlaybackSystemMonitor.cachedTelemetrySnapshot()

        // Audio route
        let routeStr = sys.audioRoute

        // Audio jitter
        let aJitterStr = formattedAVSyncGap(avSyncGapMs)

        // Network buffer
        let bufferSec: Double
        let bufferStr: String
        if bufferedMs > positionMs {
            bufferSec = Double(bufferedMs - positionMs) / 1000.0
            bufferStr = String(format: "%.1f s ahead", bufferSec)
        } else if let fwd = telemetry?.forwardBufferSeconds, fwd > 0 {
            bufferSec = fwd
            bufferStr = String(format: "%.1f s ahead", bufferSec)
        } else if engine.playbackBackend == .software {
            let cushion = telemetry?.displayCushionSeconds ?? 0.3
            bufferSec = cushion
            bufferStr = String(format: "%.1f s cushion (Direct queue)", cushion)
        } else {
            bufferSec = 0.0
            bufferStr = "0.0 s ahead"
        }

        // Network speed
        let speedStr: String
        if let tp = telemetry?.networkThroughputMbps, tp > 0 {
            speedStr = String(format: "est %.1f Mbit/s", tp)
        } else {
            speedStr = "est -- Mbit/s"
        }

        // Network loaded
        let loadedBytes = telemetry?.networkTransferredBytes ?? telemetry?.demuxerBytesFetched ?? telemetry?.cachedBytes ?? 0
        let loadedStr = loadedBytes > 0
            ? ByteCountFormatter.string(fromByteCount: loadedBytes, countStyle: .file)
            : "--"

        // Network stalls
        let stallsCount = telemetry?.producerRestartCount ?? 0

        // System
        let cpuPercent = sys.cpuPercent
        let appCpuStr = cpuPercent > 0 ? String(format: "%.0f %%", cpuPercent) : "-- %"

        let memStr = sys.residentMB > 0
            ? String(format: "heap %.0f/%.0f MB · native %.0f MB", sys.residentMB, max(0.0, sys.availableMB), max(0.0, sys.footprintMB))
            : "Unavailable"

        let socTempStr = sys.socTemp
        let isThermalElevated = sys.isThermalElevated
        let cpuClockStr = sys.cpuClock

        let resolutionStr = width > 0 && height > 0
            ? (engine.sourceVideoScan.isInterlaced ? "\(width)×\(height) (\(height)i)" : "\(width)×\(height)")
            : "Unknown"

        let audioOutput = engine.state == .loading || engine.audioDelivery == .none
            ? (outputFormat: String?.none, shapingDetail: String?.none, stereoFoldedWarning: false)
            : Self.audioOutputTelemetry(
                sourceChannels: audioSource.channels,
                delivery: engine.audioDelivery,
                pipeline: audioSource.pipeline,
                shaping: engine.audioShaping,
                shapingState: engine.audioShapingState,
                route: routeStr
            )

        return PlaybackDebugInfo(
            player: "AetherEngine",
            pipeline: engine.playbackBackend.rawValue.capitalized,
            videoCodec: Self.codecLabel(sourceProbe?.videoCodecName),
            dynamicRange: range,
            resolution: resolutionStr,
            frameRate: fpsStr,
            videoUpscaling: Self.upscaleSummary(
                engine.activeUpscale,
                holdsSoftwarePath: engine.upscalerHoldsSoftwarePath
            ),
            videoToneMapping: Self.videoProcessingSummary(
                engine.activeVideoProcessing,
                skipReason: engine.videoProcessingSkipReason,
                configuredTargetNits: Self.resolvedVideoProcessingOptions(
                    choice: ProfileSettings.current.string(forKey: SettingsKey.hdr10ToneMapTargetPeakNits)
                )?.targetPeakNits,
                isPlainHDR10Source: engine.sourceVideoFormat == .hdr10 && !isDV
            ),
            videoCrop: currentAspectMode == .autoCrop
                ? Self.formattedPictureAreaCrop(
                    activePictureArea,
                    isScanning: pictureAreaTask != nil,
                    isSupported: !isLivePlayback && (!pictureAreaScanAttempted || pictureAreaScanner != nil)
                )
                : nil,
            videoStereo: Self.formattedStereoLayout(engine.sourceVideoStereoLayout),
            audio: audioFormatted,
            audioSourceCodec: audioSource.codec,
            audioSourceChannels: audioSource.channels,
            audioSpatialFormat: audioSource.spatialFormat,
            audioPipeline: structuredAudioPipeline,
            audioOutputFormat: audioOutput.outputFormat,
            audioShapingDetail: audioOutput.shapingDetail,
            audioStereoFoldedWarning: audioOutput.stereoFoldedWarning,
            avSyncGapMs: avSyncGapMs,
            video: videoStr,
            hdr: sourceRange,
            vBitrate: vBitrateStr,
            dv: dvStr,
            dvHdr: dvHdrStr,
            decoder: decoderStr,
            dropped: droppedStr,
            droppedCount: droppedCount,
            frameLead: frameLeadStr,
            display: displayStr,
            aBitrate: aBitrateStr,
            underruns: "0 · native 0",
            underrunsCount: 0,
            route: routeStr,
            aJitter: aJitterStr,
            buffer: bufferStr,
            bufferSeconds: bufferSec,
            readerRunway: Self.formattedReaderRunway(telemetry?.readerWindowAheadBytes),
            speed: speedStr,
            speedMbps: max(0, telemetry?.networkThroughputMbps ?? 0),
            ping: "--",
            loaded: loadedStr,
            stalls: "\(stallsCount)",
            stallsCount: stallsCount,
            appCpu: appCpuStr,
            appCpuPercent: cpuPercent,
            memory: memStr,
            socTemp: socTempStr,
            isThermalElevated: isThermalElevated,
            cpuClock: cpuClockStr,
            diagnostics: displayDebugLines
        )
    }

    public var displayDebugLines: [String] {
        var lines = engine.displayDebugLines
        let routeFormat = engine.dynamicRangeState.videoFormat
        let isDV = engine.effectiveVideoFormat == .dolbyVision || (engine.sourceVideoFormat == .dolbyVision && routeFormat != .sdr)
        let dvProfile = engine.sourceDVProfile ?? sourceProbe?.dvProfile
        if isDV, dvProfile == 7 {
            if engine.isDualLayerOutputRouteActive {
                lines.append("DV ROUTE  Profile 7 FEL · Composed (Metal)")
            } else if engine.sourceElType == "FEL" {
                let felState = Self.resolvedDolbyVisionFELStateLabel(
                    isDualLayerActive: engine.isDualLayerOutputRouteActive,
                    felComposedFrameCount: engine.dolbyVisionFELComposedFrameCount,
                    foldState: engine.dolbyVisionFoldState,
                    fallbackLabel: engine.activeDolbyVisionFELStateLabel
                ) ?? "FEL Curve Fold"
                let deliverySuffix = engine.activeDolbyVisionDeliveryLabel.map { " · \($0)" } ?? ""
                lines.append("DV ROUTE  Profile 7 FEL · \(felState)\(deliverySuffix)")
            }
        }
        if engine.isAwaitingDisplaySwitch {
            lines.append("Display · HDMI mode switch in flight")
        }
        return lines
    }

    /// Creates an Aether host when the engine can be initialized. A failed
    /// construction is returned to the session coordinator so Auto can select
    /// MPVKit and an explicitly forced Aether session can show a recoverable
    /// error instead of crashing during view-model initialization.
    init?(engine: AetherEngine? = nil) {
        PlaybackDiagnosticLogStore.installAetherEngineHandlerIfNeeded()
        BitstreamDiagnosticOverrides.applyStoredIfNeeded()
        guard let resolvedEngine = engine ?? (try? AetherEngine()) else {
            return nil
        }
        self.engine = resolvedEngine
        // Release the shared AVAudioSession on final teardown (off-main, after stopping
        // RemoteIO and handing back sample-rate/channel preferences) so leaving passthrough
        // playback does not strand an active 8-channel HDMI session for downstream apps (#961).
        resolvedEngine.deactivatesAudioSessionOnStop = true
        super.init(nibName: nil, bundle: nil)
        subtitleOverlayState.onASSCanvasSizeChanged = { [weak self] renderer, size, scale in
            self?.assCoordinator.canvasDidChange(for: renderer, size: size, scale: scale)
        }
        subtitleOverlayState.onSecondaryASSCanvasSizeChanged = { [weak self] renderer, size, scale in
            self?.secondaryASSCoordinator.canvasDidChange(for: renderer, size: size, scale: scale)
        }
        subtitleOverlayState.onASSBottomLiftChanged = { [weak self] points in
            self?.assCoordinator.setBottomLift(points)
        }
        subtitleOverlayState.onSecondaryASSBottomLiftChanged = { [weak self] points in
            self?.secondaryASSCoordinator.setBottomLift(points)
        }
        subtitleOverlayState.assPresentationDrive = assCoordinator.presentationDrive
        subtitleOverlayState.secondaryASSPresentationDrive = secondaryASSCoordinator.presentationDrive
        // The times of the video's frames on either route, so libass subtitles show with the frames
        // they belong to (`ASSVideoTimedOutput`).
        let primaryDrive = assCoordinator.presentationDrive
        let secondaryDrive = secondaryASSCoordinator.presentationDrive
        resolvedEngine.setSoftwareVideoFrameTimeObserver { frame in
            primaryDrive.noteVideoFrame(presentation: frame.presentation, generation: frame.generation)
            secondaryDrive.noteVideoFrame(presentation: frame.presentation, generation: frame.generation)
        }
        let itemFrames = assItemFrameTimes
        resolvedEngine.setNativeVideoFrameTimeObserver { frame in
            itemFrames.note(source: frame.source, item: frame.item, epoch: frame.epoch)
        }
        assCoordinator.onRendererChanged = { [weak self] renderer in
            guard let self else { return }
            self.subtitleOverlayState.updateASS(renderer: renderer, isActive: self.activeASSTrackID != nil)
        }
        secondaryASSCoordinator.onRendererChanged = { [weak self] renderer in
            guard let self else { return }
            self.subtitleOverlayState.updateSecondaryASS(
                renderer: renderer,
                isActive: self.activeSecondaryASSTrackID != nil
            )
        }
        assCoordinator.reloadSignal
            .sink { [weak self] event in self?.subtitleOverlayState.assReloadSignal.send(event) }
            .store(in: &cancellables)
        secondaryASSCoordinator.reloadSignal
            .sink { [weak self] event in self?.subtitleOverlayState.secondaryASSReloadSignal.send(event) }
            .store(in: &cancellables)
        #if os(tvOS) || os(iOS)
        self.engine.ownsVideoNowPlayingSession = true
        // On the software route the engine binds the shared remote commands along with its card (see
        // `load`). `installRemoteCommands` already answers them, Watch Party included, so this keeps the
        // engine from performing each one a second time.
        self.engine.nowPlayingCommandInterceptor = { _ in true }
        self.engine.nativeAudioSessionActivationEnabled = true
        #endif
        subtitleTranslationState.onCueTranslationResolved = { [weak self] cueID in
            self?.releaseAISubtitleStartupHold(for: cueID)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        playerView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(playerView)
        NSLayoutConstraint.activate([
            playerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            playerView.topAnchor.constraint(equalTo: view.topAnchor),
            playerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        engine.bind(view: playerView)
        observeEngine()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        #if os(tvOS) || os(iOS)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaServicesReset),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaServicesReset),
            name: AVAudioSession.mediaServicesWereLostNotification,
            object: nil
        )
        #endif
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        rebindSurface()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        rebindSurface()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        playerView.setNeedsLayout()
        playerView.layoutIfNeeded()
    }

    func rebindSurface() {
        // `AetherPlayerView.attach` repairs a layer that AVKit/SwiftUI removed
        // or reparented while the controller was in PiP. Keep this operation
        // idempotent: PlayerView's representable update runs frequently, and
        // detaching on every update needlessly churns the render surface.
        engine.bind(view: playerView)
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    deinit {
        pendingSeekTask?.cancel()
        pendingSeekTask = nil
        postWakePlayVerifyTask?.cancel()
        postWakePlayVerifyTask = nil
        foregroundReloadTask?.cancel()
        activeThumbnailTask?.cancel()
        activeThumbnailCancellation?.cancel()
        coarseThumbnailTask?.cancel()
        if let extractor = softwareFrameExtractor {
            Task { await extractor.shutdown() }
        }
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func appWillResignActive() {
        if resignedActiveAt == nil {
            resignedActiveAt = Date()
            wasPausedAtResign = AetherPlaybackLifecyclePolicy.isPausedForInactiveTracking(
                state: engine.state,
                isPlayerPlaying: isPlayerPlaying,
                isTransportPlaying: isTransportPlaying,
                isEnded: isPlayerEnded
            )
        }
        screensaverDebugLog("[ScreensaverDebug][AetherController] appWillResignActive: wasPaused=\(wasPausedAtResign), state=\(engine.state)")
        // Control Center, Siri and system alerts make the app inactive without
        // leaving it. Keep playing, as the Apple TV app does;
        // only didEnterBackground (Home, another app, sleep) or prolonged paused
        // inactivity / media reset (screensaver) triggers foreground recovery.
    }

    @objc private func handleMediaServicesReset() {
        sawMediaServicesReset = true
        screensaverDebugLog("[ScreensaverDebug][AetherController] mediaServicesWereReset received: appState=\(UIApplication.shared.applicationState.rawValue), state=\(engine.state)")
        if !playbackWasPlayingBeforeBackground {
            playbackWasPlayingBeforeBackground = isTransportPlaying || isPlayerPlaying || diagnosticPlayIntent == "play"
        }
        guard UIApplication.shared.applicationState == .active,
              activePlaybackRequest != nil,
              !isPlayerEnded,
              !isAwaitingEngineLoad,
              !engine.pictureInPictureActive else { return }
        if foregroundReloadTask == nil {
            needsForegroundReload = true
            startForegroundReloadIfNeeded()
        }
    }

    @objc private func appDidEnterBackground() {
        let observedResumeIntent = AetherPlaybackLifecyclePolicy.shouldResumeAfterBackground(
            state: engine.state,
            isPlayerPlaying: isPlayerPlaying,
            isTransportPlaying: isTransportPlaying,
            previousIntent: playbackWasPlayingBeforeBackground
        )
        if !engine.pictureInPictureActive {
            let mark = lifecycleReloadToken
            onWillSuspendPlayback?()
            guard lifecycleReloadToken == mark else { return }
        }
        foregroundReloadActiveCancellationRetryCount = 0
        let pos = lastKnownPositionMs
        let dur = lastKnownDurationMs
        screensaverDebugLog("[ScreensaverDebug][AetherController] appDidEnterBackground: state=\(engine.state), isPlayerPlaying=\(isPlayerPlaying), pos=\(pos)ms, dur=\(dur)ms, clock=\(engine.clock.currentTime)")
        onPlaybackSuspended?(pos, dur)

        let interruptedReload = foregroundReloadTask != nil
        let shouldReload = AetherPlaybackLifecyclePolicy.shouldReloadAfterBackground(state: engine.state)
        screensaverDebugLog("[ScreensaverDebug][AetherController] appDidEnterBackground: shouldReload=\(shouldReload)")
        guard shouldReload || interruptedReload else { return }

        lifecycleReloadToken &+= 1
        if interruptedReload {
            needsForegroundReload = true
        }
        foregroundReloadTask?.cancel()
        foregroundReloadTask = nil
        needsForegroundReload = true
        if !playbackWasPlayingBeforeBackground {
            playbackWasPlayingBeforeBackground = observedResumeIntent
        }
        screensaverDebugLog("[ScreensaverDebug][AetherController] appDidEnterBackground: set needsForegroundReload=true, playbackWasPlayingBeforeBackground=\(playbackWasPlayingBeforeBackground)")
    }

    @objc private func appDidBecomeActive() {
        let inactiveDuration = resignedActiveAt.map { Date().timeIntervalSince($0) }
        let pausedAcrossResign = wasPausedAtResign
        screensaverDebugLog("[ScreensaverDebug][AetherController] appDidBecomeActive: appState=\(UIApplication.shared.applicationState.rawValue), needsReload=\(needsForegroundReload), engineRecovery=\(engine.needsForegroundSessionRecovery), mediaReset=\(sawMediaServicesReset), pausedAtResign=\(pausedAcrossResign), inactiveDuration=\(inactiveDuration.map { String(format: "%.1fs", $0) } ?? "nil"), hasTask=\(foregroundReloadTask != nil), wasPlaying=\(playbackWasPlayingBeforeBackground), pip=\(engine.pictureInPictureActive)")
        guard UIApplication.shared.applicationState == .active else { return }
        resignedActiveAt = nil
        wasPausedAtResign = false

        let hasReloadableSession = activePlaybackRequest != nil && !isPlayerEnded && !isAwaitingEngineLoad
        if AetherPlaybackLifecyclePolicy.shouldReloadOnBecomeActive(
            hasReloadableSession: hasReloadableSession,
            needsForegroundReload: needsForegroundReload,
            engineNeedsSessionRecovery: engine.needsForegroundSessionRecovery,
            sawMediaServicesReset: sawMediaServicesReset,
            wasPausedAtResign: pausedAcrossResign,
            inactiveDuration: inactiveDuration
        ) {
            needsForegroundReload = true
        } else if pausedAcrossResign && hasReloadableSession {
            needsPostWakePlaybackVerification = true
        }

        if !needsForegroundReload, foregroundReloadTask == nil {
            onDidRestorePlayback?()
            return
        }
        startForegroundReloadIfNeeded()
    }

    private func startForegroundReloadIfNeeded() {
        guard needsForegroundReload, foregroundReloadTask == nil else { return }

        // PiP keeps Aether's video pipeline alive across backgrounding. If PiP
        // is still active at foreground return, there is no torn down session
        // to reopen (it may have become active after the background event).
        guard !engine.pictureInPictureActive else {
            needsForegroundReload = false
            sawMediaServicesReset = false
            needsPostWakePlaybackVerification = false
            pendingReloadSeekTarget = nil
            playbackWasPlayingBeforeBackground = false
            onDidRestorePlayback?()
            return
        }

        needsForegroundReload = false
        sawMediaServicesReset = false
        needsPostWakePlaybackVerification = false
        postWakePlayVerifyTask?.cancel()
        postWakePlayVerifyTask = nil
        currentErrorMessage = ""
        didReportTerminalError = false
        let shouldResume = playbackWasPlayingBeforeBackground
        let token = lifecycleReloadToken
        screensaverDebugLog("[ScreensaverDebug][AetherController] startForegroundReloadIfNeeded: starting foreground reload task with shouldResume=\(shouldResume), token=\(token)")
        rebindSurface()
        var shouldRetryAfterTaskClears = false
        foregroundReloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.lifecycleReloadToken == token {
                    self.foregroundReloadTask = nil
                    if shouldRetryAfterTaskClears {
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.lifecycleReloadToken == token,
                                  self.foregroundReloadTask == nil,
                                  self.needsForegroundReload,
                                  UIApplication.shared.applicationState == .active,
                                  self.foregroundReloadActiveCancellationRetryCount == AetherPlaybackLifecyclePolicy.maximumActiveCancellationRetries else { return }
                            self.appDidBecomeActive()
                        }
                    }
                }
            }
            do {
                if self.engine.sessionReloadRefusal == .customSourceNotSeekable {
                    screensaverDebugLog("[ScreensaverDebug][AetherController] non-seekable custom stream detected; retuning source")
                    if let activeRequest = self.activePlaybackRequest {
                        var retuneRequest = activeRequest
                        retuneRequest.autoplay = shouldResume
                        retuneRequest.resumePositionSeconds = nil
                        self.loadGeneration += 1
                        self.load(retuneRequest, generation: self.loadGeneration)
                    }
                } else {
                    screensaverDebugLog("[ScreensaverDebug][AetherController] calling engine.reloadAtCurrentPosition()")
                    try await self.engine.reloadAtCurrentPosition()
                    screensaverDebugLog("[ScreensaverDebug][AetherController] engine.reloadAtCurrentPosition completed")
                }
            } catch {
                let disposition = AetherPlaybackLifecyclePolicy.reloadFailureDisposition(
                    isCancellation: error is CancellationError || Task.isCancelled,
                    tokenIsCurrent: self.lifecycleReloadToken == token,
                    applicationIsActive: UIApplication.shared.applicationState == .active,
                    activeCancellationRetryCount: self.foregroundReloadActiveCancellationRetryCount
                )
                switch disposition {
                case .ignore:
                    return
                case .keepPending:
                    self.needsForegroundReload = true
                    return
                case .retryAfterTaskClears:
                    self.needsForegroundReload = true
                    self.foregroundReloadActiveCancellationRetryCount += 1
                    shouldRetryAfterTaskClears = true
                    return
                case .report:
                    break
                }
                let message = error.localizedDescription
                screensaverDebugLog("[ScreensaverDebug][AetherController] engine.reloadAtCurrentPosition FAILED: \(message)")
                self.pendingReloadSeekTarget = nil
                self.currentErrorMessage = message
                self.isPlayerLoading = false
                if !self.didReportTerminalError {
                    self.didReportTerminalError = true
                    self.onTerminalError?(message)
                }
                return
            }

            guard self.lifecycleReloadToken == token,
                  !self.engine.pictureInPictureActive else {
                screensaverDebugLog("[ScreensaverDebug][AetherController] reload completed but token mismatch or pip active")
                return
            }
            guard !Task.isCancelled else {
                self.needsForegroundReload = true
                return
            }
            guard UIApplication.shared.applicationState == .active else {
                self.needsForegroundReload = true
                return
            }
            if let pendingSeek = self.pendingReloadSeekTarget {
                let targetSeconds = max(0, Double(pendingSeek.ms) / 1000.0)
                screensaverDebugLog("[ScreensaverDebug][AetherController] applying queued post-reload seek to \(pendingSeek.ms)ms")
                await self.engine.seek(to: targetSeconds, exact: pendingSeek.exact)
                guard self.lifecycleReloadToken == token,
                      !self.engine.pictureInPictureActive else {
                    return
                }
                guard !Task.isCancelled,
                      UIApplication.shared.applicationState == .active else {
                    self.needsForegroundReload = true
                    return
                }
                self.pendingReloadSeekTarget = nil
            }
            self.foregroundReloadActiveCancellationRetryCount = 0
            self.rebindSurface()
            let resumeAfterReload = shouldResume || self.playbackWasPlayingBeforeBackground
            screensaverDebugLog("[ScreensaverDebug][AetherController] reload completed, asserting post-reload state: resumeAfterReload=\(resumeAfterReload)")
            if resumeAfterReload && !self.isWatchPartyControlled {
                self.engine.play()
            } else {
                self.engine.pause()
            }
            guard self.lifecycleReloadToken == token,
                  !Task.isCancelled,
                  UIApplication.shared.applicationState == .active else {
                self.needsForegroundReload = true
                return
            }
            self.playbackWasPlayingBeforeBackground = false
            self.onDidRestorePlayback?()
        }
    }

    private func observeEngine() {
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshAdaptiveVODBuffer(memoryWarning: true)
            }
            .store(in: &cancellables)

        engine.$startupProgress
            .handleEvents(receiveOutput: { [startupProgressGenerationObserver] progress in
                startupProgressGenerationObserver.record(progress)
            })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] progress in
                guard let self else { return }
                self.startupProgress = progress
                self.onStartupProgressChanged?(progress)
                guard let progress,
                      progress.generation == self.engine.startupProgress?.generation else { return }
                guard var owner = self.startupBenchmarkLoadOwner,
                      owner.loadGeneration == self.loadGeneration,
                      let token = owner.token else { return }
                if owner.engineGeneration == nil {
                    guard progress.checkpoint == .dispatched,
                          progress.generation >= owner.engineGenerationFloor else { return }
                    owner.engineGeneration = progress.generation
                    self.startupBenchmarkLoadOwner = owner
                }
                guard owner.engineGeneration == progress.generation else { return }
                let cp = progress.checkpoint
                switch cp {
                case .dispatched:
                    PlaybackStartupBenchmark.shared.markEngineCheckpoint("dispatched", token: token)
                case .sourceOpened:
                    PlaybackStartupBenchmark.shared.markEngineCheckpoint("sourceOpened", token: token)
                case .streamsProbed:
                    PlaybackStartupBenchmark.shared.markEngineCheckpoint("streamsProbed", token: token)
                case .displayPrepared:
                    PlaybackStartupBenchmark.shared.markEngineCheckpoint("displayPrepared", token: token)
                case .sessionConstructed:
                    PlaybackStartupBenchmark.shared.markEngineCheckpoint("sessionConstructed", token: token)
                default:
                    break
                }
            }
            .store(in: &cancellables)

        // `.stalled` outranks `.rebuffering` in the engine's phase fold, so the buffer axis
        // has to be observed alongside it to tell a masked reconnect from a frozen picture.
        Publishers.CombineLatest(engine.$playbackPhase, engine.$isBuffering)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase, isBuffering in
                self?.applyPhase(phase, engineIsBuffering: isBuffering)
            }
            .store(in: &cancellables)

        engine.$rebufferProgress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] progress in
                guard let self, !self.isAwaitingEngineLoad else { return }
                self.updateRebufferProgress(Self.mapRebufferProgress(progress))
            }
            .store(in: &cancellables)

        engine.$hasFirstFrameReadyForDisplay
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isReady in
                guard let self, !self.isAwaitingEngineLoad else { return }
                if isReady {
                    if self.isPlayerLoading {
                        self.isPlayerLoading = false
                        self.isPlayerPlaying = true
                    }
                    self.startPictureAreaScanIfNeeded()
                    self.onFirstFrameReady?()
                }
            }
            .store(in: &cancellables)

        engine.$isAwaitingDisplaySwitch
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isAwaiting in
                guard let self else { return }
                self.onAwaitingDisplaySwitchChanged?(isAwaiting)
            }
            .store(in: &cancellables)

        engine.$dynamicRangeState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !self.isAwaitingEngineLoad else { return }
                self.onDynamicRangeStateChanged?()
            }
            .store(in: &cancellables)

        Publishers.Merge(
            NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification),
            NotificationCenter.default.publisher(for: AVAudioSession.spatialPlaybackCapabilitiesChangedNotification)
        )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self,
                      !self.isAwaitingEngineLoad,
                      self.activePlaybackRequest != nil else { return }
                self.reapplyRouteDependentAudioShaping()
            }
            .store(in: &cancellables)

        AetherClockCopy.observe(engine.clock.objectWillChange) { [weak self] in
            guard let self, !self.isAwaitingEngineLoad else { return }
            self.refreshClock()
        }
        .store(in: &cancellables)

        engine.clock.$sourceTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sourceTime in
                guard let self else { return }
                self.subtitleOverlayState.updateSourceTime(sourceTime)
                self.subtitleOverlayState.updateNativeVideoRect(self.engine.nativePlayerLayer?.videoRect)
                if self.activeASSTrackID == nil && self.generatedSubtitleChannel != .primary {
                    self.subtitleTranslationState.update(
                        cues: self.subtitleCues,
                        at: sourceTime - self.subtitleDelaySeconds
                    )
                    self.beginAISubtitleStartupHoldIfNeeded(
                        cues: self.subtitleCues,
                        sourceTime: sourceTime - self.subtitleDelaySeconds
                    )
                }
                self.recordPassivePlaybackThumbnailIfNeeded(atSeconds: sourceTime)
            }
            .store(in: &cancellables)

        engine.$audioTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracks in
                self?.mapAudioTracks(tracks)
            }
            .store(in: &cancellables)

        engine.$activeAudioTrackIndex
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.mapAudioTracks(self.engine.audioTracks)
            }
            .store(in: &cancellables)

        engine.$externalAudioTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracks in
                self?.mapExternalAudioTracks(tracks)
            }
            .store(in: &cancellables)

        engine.$activeExternalAudioTrackIndex
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.mapExternalAudioTracks(self.engine.externalAudioTracks)
            }
            .store(in: &cancellables)

        engine.$subtitleTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracks in
                self?.mapSubtitleTracks(tracks)
            }
            .store(in: &cancellables)

        engine.$activeSubtitleTrackIndex
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.mapSubtitleTracks(self.engine.subtitleTracks)
            }
            .store(in: &cancellables)

        engine.$activeSecondarySubtitleTrackIndex
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.mapSubtitleTracks(self.engine.subtitleTracks)
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(engine.$isLoadingSubtitles, engine.$nativeSubtitleSelectionState)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isLoading, selectionState in
                guard let self else { return }
                self.isSubtitleLoading = Self.subtitleLoadingState(
                    isLoadingSubtitles: isLoading,
                    nativeSelectionState: selectionState
                )
                if case .refused(let ordinal) = selectionState {
                    if self.lastRefusedNativeSubtitleOrdinal != ordinal {
                        self.lastRefusedNativeSubtitleOrdinal = ordinal
                        let title = Self.nativeRefusedTrackTitle(
                            ordinal: ordinal,
                            nativeTracks: self.engine.nativeSubtitleTracks,
                            subtitleTracks: self.subtitleTracks
                        )
                        self.onSubtitleSelectionRefused?(title)
                    }
                } else {
                    self.lastRefusedNativeSubtitleOrdinal = nil
                }
            }
            .store(in: &cancellables)

        engine.$isLoadingSubtitles
            .removeDuplicates()
            .filter { !$0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reportFailedExternalSubtitleIfNeeded() }
            .store(in: &cancellables)

        engine.$sidecarASSHeader
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.refreshASSRenderer(for: self.engine.subtitleTracks)
            }
            .store(in: &cancellables)

        engine.$secondarySidecarASSHeader
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.refreshSecondaryASSRenderer(for: self.engine.subtitleTracks)
            }
            .store(in: &cancellables)

        engine.$subtitleCues
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                guard let self else { return }
                self.subtitleCues = cues
                guard self.generatedSubtitleChannel != .primary else { return }
                self.subtitleOverlayState.updateCues(cues, appliesDelay: true)
                if self.activeASSTrackID == nil {
                    self.subtitleTranslationState.update(
                        cues: cues,
                        at: self.engine.clock.sourceTime - self.subtitleDelaySeconds
                    )
                    self.beginAISubtitleStartupHoldIfNeeded(
                        cues: cues,
                        sourceTime: self.engine.clock.sourceTime - self.subtitleDelaySeconds
                    )
                }
            }
            .store(in: &cancellables)

        engine.$secondarySubtitleCues
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                guard let self else { return }
                self.secondarySubtitleCues = cues
                guard self.generatedSubtitleChannel != .secondary else { return }
                self.subtitleOverlayState.updateSecondaryCues(cues, appliesDelay: true)
            }
            .store(in: &cancellables)

        engine.$duration
            .receive(on: DispatchQueue.main)
            .sink { [weak self] duration in
                guard let self else { return }
                self.durationMs = Int64((max(0, duration) * 1000).rounded())
                self.lastKnownDurationMs = self.durationMs
                if duration > 0 {
                    self.startPictureAreaScanIfNeeded()
                }
            }
            .store(in: &cancellables)

        engine.systemCaptionRequest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] request in
                guard let self, !self.isAwaitingEngineLoad else { return }
                if let trackID = Self.matchingSubtitleTrackID(for: request, tracks: self.subtitleTracks) {
                    self.selectSubtitle(trackID)
                }
            }
            .store(in: &cancellables)
    }

    func applyPhase(_ phase: PlaybackPhase, engineIsBuffering: Bool) {
        if isAwaitingEngineLoad {
            if phase != engineLoadInitialPhase {
                isAwaitingEngineLoad = false
                engineLoadInitialPhase = nil
            } else {
                isPlayerLoading = true
                isPlayerPlaying = false
                isPlayerEnded = false
                isAtEndOfFile = false
                refreshClock()
                return
            }
        }
        if Self.shouldReleaseAuxiliaryThumbnailWork(for: phase, after: lastAppliedPlaybackPhase) {
            releaseAuxiliaryThumbnailWorkForPlayback()
        }
        if phase == .paused {
            if previewPausedSince == nil { previewPausedSince = Date() }
        } else {
            previewPausedSince = nil
        }
        lastAppliedPlaybackPhase = phase
        switch phase {
        case .idle:
            isPlayerLoading = false
            isPlayerPlaying = false
            isPlayerEnded = false
        case .loading:
            if engine.hasFirstFrameReadyForDisplay || isTransportPlaying {
                isPlayerLoading = false
                isPlayerPlaying = true
            } else {
                isPlayerLoading = true
                isPlayerPlaying = false
            }
            isPlayerEnded = false
        case .playing:
            isPlayerLoading = false
            isPlayerPlaying = true
            isPlayerEnded = false
            needsPostWakePlaybackVerification = false
            postWakePlayVerifyTask?.cancel()
            postWakePlayVerifyTask = nil
            clearTerminalErrorAfterVerifiedRecovery()
        case .paused:
            isPlayerLoading = false
            isPlayerPlaying = false
            isPlayerEnded = false
        case .seeking:
            isPlayerLoading = true
            isPlayerPlaying = false
        case .rebuffering, .stalled:
            // Only flag loading if playback has actually halted / stopped while actively attempting to play.
            // If frames are still actively rolling (isTransportPlaying / isPlayerPlaying / hasFirstFrameReadyForDisplay),
            // keep loading hidden so the spinner does not obscure rolling video.
            // If the transport is intentionally paused, do NOT flag loading so pause doesn't show a spinner.
            if !isTransportPlaying && engine.state == .paused {
                isPlayerLoading = false
                isPlayerPlaying = false
            } else {
                let isActivelyPlaying = isTransportPlaying || isPlayerPlaying || engine.hasFirstFrameReadyForDisplay
                isPlayerLoading = !isActivelyPlaying
                isPlayerPlaying = isActivelyPlaying
            }
        case .ended:
            isPlayerLoading = false
            isPlayerPlaying = false
            isPlayerEnded = true
            isAtEndOfFile = true
        case .error(let message):
            if engine.errorInfo?.kind == .sourceFabricatesRanges,
               !didRecoverWithSequentialOrigin,
               let activeRequest = activePlaybackRequest {
                didRecoverWithSequentialOrigin = true
                screensaverDebugLog("[ScreensaverDebug][AetherController] Origin answers byte ranges with fabricated data; recovering with sequentialOrigin: true")
                let resumePos = (lastKnownPositionMs > 0 ? Double(lastKnownPositionMs) / 1000.0 : nil) ?? activeRequest.resumePositionSeconds
                var recoveryRequest = activeRequest
                recoveryRequest.resumePositionSeconds = resumePos
                recoveryRequest.forceSequentialOrigin = true
                load(recoveryRequest, generation: loadGeneration, forceSequentialOrigin: true)
                break
            }

            if needsForegroundReload || foregroundReloadTask != nil {
                // Aether may briefly report an error while its lifecycle
                // reload is being canceled or reopened. The reload task owns
                // the terminal result for this interval.
                isPlayerLoading = true
                isPlayerPlaying = false
                isPlayerEnded = false
                break
            }
            isPlayerLoading = false
            isPlayerPlaying = false
            isPlayerEnded = false
            currentErrorMessage = message
            if !didReportTerminalError {
                didReportTerminalError = true
                onTerminalError?(message)
            }
        }
        refreshClock()
    }

    @discardableResult
    func clearTerminalErrorAfterVerifiedRecovery() -> Bool {
        guard case .playing = engine.playbackPhase,
              isPlayerPlaying,
              !isPlayerLoading,
              engine.hasFirstFrameReadyForDisplay || engine.isTransportPlaying else { return false }
        currentErrorMessage = ""
        didReportTerminalError = false
        return true
    }

    private func refreshClock() {
        guard !isAwaitingEngineLoad else {
            positionMs = 0
            durationMs = 0
            bufferedMs = 0
            sourceTimeSeconds = 0
            lastKnownPositionMs = 0
            lastKnownDurationMs = 0
            lastKnownSourceTimeSeconds = 0
            hasCoherentTimeSample = false
            return
        }
        let current = engine.clock.currentTime
        let source = engine.clock.sourceTime
        let buffered = engine.clock.bufferedPosition
        sourceTimeSeconds = source.isFinite ? max(0, source) : 0
        let sampledPositionMs = Int64((max(0, current) * 1000).rounded())
        bufferedMs = Int64((max(0, buffered) * 1000).rounded())
        // A film whose file does not tell its length has a position all the same. An HLS playlist
        // without one is a live channel, even when nothing in its catalog entry says so. So is, most
        // often, a source that cannot seek: the time watched is not a place to ask it for again.
        let isFilmWithoutLength = durationMs == 0 && !isLivePlayback && !playsRemoteHLS && engine.isSourceSeekable != false
        if current.isFinite, current >= 0, engine.duration > 0 || isFilmWithoutLength {
            // Prevent teardown/suspension 0-clock sample from clobbering an established playback position
            if sampledPositionMs > 0 || lastKnownPositionMs == 0 || (engine.state == .seeking && engine.duration > 0) {
                lastKnownPositionMs = sampledPositionMs
                positionMs = sampledPositionMs
                hasCoherentTimeSample = true
            } else if lastKnownPositionMs > 0 {
                // When returning from background while paused or reconnecting, preserve the established position
                // rather than exposing a transient 0.0 clock sample.
                positionMs = lastKnownPositionMs
                hasCoherentTimeSample = true
            } else {
                positionMs = sampledPositionMs
                hasCoherentTimeSample = true
            }
        }
        if source.isFinite, source >= 0, engine.duration > 0 {
            lastKnownSourceTimeSeconds = source
        }
        if engine.duration > 0 {
            durationMs = Int64((engine.duration * 1000).rounded())
            lastKnownDurationMs = durationMs
        }
        if engine.sourceVideoWidth > 0, engine.sourceVideoHeight > 0 {
            videoFrameSize = Self.displayVideoSize(
                codedWidth: engine.sourceVideoWidth,
                codedHeight: engine.sourceVideoHeight,
                pixelAspectRatio: engine.sourceVideoPixelAspectRatio
            )
        }
        advancePictureAreaIfNeeded(sourceTime: source)
    }

    private func beginAISubtitleStartupHoldIfNeeded(
        cues: [SubtitleCue],
        sourceTime: Double
    ) {
        guard !didAttemptAISubtitleStartupHold,
              aiSubtitleStartupHoldCueID == nil,
              isPlayerPlaying,
              subtitleTranslationState.isActive,
              let activeCue = cues.first(where: {
                  $0.startTime <= sourceTime &&
                      $0.endTime >= sourceTime &&
                      !($0.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
              }),
              subtitleTranslationState.translatedText(for: activeCue) == nil,
              subtitleTranslationState.isTranslating(cueIDs: [activeCue.id]) else { return }

        didAttemptAISubtitleStartupHold = true
        aiSubtitleStartupHoldCueID = activeCue.id
        engine.pause()

        aiSubtitleStartupHoldTimeoutTask?.cancel()
        aiSubtitleStartupHoldTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64((self?.aiSubtitleStartupHoldTimeout ?? 0) * 1_000_000_000)
            )
            guard !Task.isCancelled else { return }
            self?.releaseAISubtitleStartupHold()
        }
    }

    private func releaseAISubtitleStartupHold(for cueID: Int? = nil, resume: Bool = true) {
        guard let heldCueID = aiSubtitleStartupHoldCueID,
              cueID == nil || cueID == heldCueID else { return }
        aiSubtitleStartupHoldTimeoutTask?.cancel()
        aiSubtitleStartupHoldTimeoutTask = nil
        aiSubtitleStartupHoldCueID = nil
        if resume { engine.play() }
    }

    private func resetAISubtitleStartupHold() {
        aiSubtitleStartupHoldTimeoutTask?.cancel()
        aiSubtitleStartupHoldTimeoutTask = nil
        aiSubtitleStartupHoldCueID = nil
        didAttemptAISubtitleStartupHold = false
    }

    static func displayVideoSize(
        codedWidth: Int32,
        codedHeight: Int32,
        pixelAspectRatio: Double
    ) -> CGSize {
        guard codedWidth > 0, codedHeight > 0 else { return .zero }
        let ratio = pixelAspectRatio.isFinite && pixelAspectRatio > 0 ? pixelAspectRatio : 1
        return CGSize(
            width: CGFloat(codedWidth) * CGFloat(ratio),
            height: CGFloat(codedHeight)
        )
    }

    private func mapAudioTracks(_ tracks: [TrackInfo]) {
        // AetherEngine.TrackInfo imported as TrackInfo — Nuvio uses PlaybackTrackInfo.
        let active = engine.activeAudioTrackIndex
        audioTracks = tracks.enumerated().map { offset, t in
            PlaybackTrackInfo(
                index: offset,
                id: t.id,
                type: "audio",
                title: t.name,
                lang: t.language ?? "",
                selected: active == t.id,
                externalFilename: "",
                languageName: t.language ?? "",
                detail: Self.audioDetail(t)
            )
        }
    }

    private func mapExternalAudioTracks(_ tracks: [TrackInfo]) {
        let active = engine.activeExternalAudioTrackIndex
        externalAudioTracks = tracks.enumerated().map { offset, t in
            PlaybackTrackInfo(
                index: offset,
                id: t.id,
                type: "audio",
                title: t.name,
                lang: t.language ?? "",
                selected: active == t.id,
                externalFilename: "",
                languageName: t.language ?? "",
                detail: Self.audioDetail(t)
            )
        }
    }

    private func mapSubtitleTracks(_ tracks: [TrackInfo]) {
        let active = engine.activeSubtitleTrackIndex
        let activeSecondary = engine.activeSecondarySubtitleTrackIndex
        subtitleTracks = tracks.enumerated().map { offset, t in
            PlaybackTrackInfo(
                index: offset,
                id: t.id,
                type: "sub",
                title: t.name,
                lang: t.language ?? "",
                selected: generatedSubtitleChannel != .primary && active == t.id,
                secondarySelected: generatedSubtitleChannel != .secondary && activeSecondary == t.id,
                externalFilename: t.isExternal ? (externalSubtitleURLsByTrackID[t.id] ?? "") : "",
                isForced: t.isForced,
                isNativelyRenderedSubtitle: t.isNativelyRenderedSubtitle,
                languageName: t.language ?? "",
                detail: t.codec
            )
        }
        refreshASSRenderer(for: tracks)
        refreshSecondaryASSRenderer(for: tracks)
    }

    /// Runs one main-queue hop after a load ended, so it reads the engine again: a newer
    /// selection may already have replaced the one that ended.
    private func reportFailedExternalSubtitleIfNeeded() {
        let active = engine.subtitleTracks.first { $0.id == engine.activeSubtitleTrackIndex }
        guard let id = active?.id, let url = externalSubtitleURLsByTrackID[id],
              Self.externalSubtitleLoadFailed(
                  isLoadingSubtitles: engine.isLoadingSubtitles,
                  activeTrack: active,
                  sidecarURL: URL(string: url),
                  mediaURL: currentHTTPHeaderSourceURL,
                  hasCues: !engine.subtitleCues.isEmpty,
                  hasASSHeader: engine.sidecarASSHeader != nil,
                  videoRoute: engine.videoRoute
              ) else { return }
        // The engine keeps a failed sidecar listed and selected, and the automatic pick would
        // keep it too. MPV never lists a file it could not add.
        engine.removeExternalSubtitleTrack(id: id)
        externalSubtitleURLsByTrackID[id] = nil
        mapSubtitleTracks(engine.subtitleTracks)
        onExternalSubtitleLoadFailed?(url)
    }

    private var activeASSDialogueFontScale: Double? {
        guard activePlaybackRequest?.assMode == .scale else { return nil }
        return SubtitleStyle.current.subScale
    }

    private func refreshASSRenderer(for tracks: [TrackInfo]) {
        let selected = generatedSubtitleChannel == .primary
            ? nil
            : tracks.first { $0.id == engine.activeSubtitleTrackIndex }
        let codec = selected?.codec.lowercased() ?? ""
        let isASS = codec.hasPrefix("ass") || codec.hasPrefix("ssa")
            || selected?.assHeader != nil
            || (selected?.isExternal == true && engine.sidecarASSHeader != nil)
        guard let selected,
              !selected.isNativelyRenderedSubtitle,
              isASS else {
            if activeASSTrackID != nil {
                activeASSTrackID = nil
                activeASSHeader = nil
                assCoordinator.deactivate()
                subtitleOverlayState.updateASS(renderer: nil, isActive: false)
            }
            return
        }
        let rawHeader = selected.isExternal ? engine.sidecarASSHeader : selected.assHeader
        let header = resolvedASSHeader(rawHeader)
        if activeASSTrackID != selected.id || activeASSHeader != header {
            assCoordinator.deactivate()
            activeASSTrackID = selected.id
            activeASSHeader = header
            resetAISubtitleStartupHold()
            subtitleTranslationState.reset()
            assCoordinator.activate(
                header: header,
                itemID: currentStreamKey,
                dialogueFontScale: activeASSDialogueFontScale
            )
        }
        subtitleOverlayState.updateASS(renderer: assCoordinator.renderer, isActive: true)
    }

    private func refreshSecondaryASSRenderer(for tracks: [TrackInfo]) {
        let selected = generatedSubtitleChannel == .secondary
            ? nil
            : tracks.first { $0.id == engine.activeSecondarySubtitleTrackIndex }
        let codec = selected?.codec.lowercased() ?? ""
        let isASS = codec.hasPrefix("ass") || codec.hasPrefix("ssa")
            || selected?.assHeader != nil
            || (selected?.isExternal == true && engine.secondarySidecarASSHeader != nil)
        guard let selected,
              !selected.isNativelyRenderedSubtitle,
              isASS else {
            if activeSecondaryASSTrackID != nil {
                activeSecondaryASSTrackID = nil
                activeSecondaryASSHeader = nil
                secondaryASSCoordinator.deactivate()
                subtitleOverlayState.updateSecondaryASS(renderer: nil, isActive: false)
            }
            return
        }
        let rawHeader = selected.isExternal ? engine.secondarySidecarASSHeader : selected.assHeader
        let header = resolvedASSHeader(rawHeader)
        if activeSecondaryASSTrackID != selected.id || activeSecondaryASSHeader != header {
            secondaryASSCoordinator.deactivate()
            activeSecondaryASSTrackID = selected.id
            activeSecondaryASSHeader = header
            secondaryASSCoordinator.activate(
                header: header,
                itemID: currentStreamKey,
                dialogueFontScale: activeASSDialogueFontScale
            )
        }
        subtitleOverlayState.updateSecondaryASS(renderer: secondaryASSCoordinator.renderer, isActive: true)
    }

    private func resolvedASSHeader(_ header: String?) -> String {
        let measuredSourceSize = videoFrameSize.width > 1 && videoFrameSize.height > 1
            ? videoFrameSize
            : CGSize(width: CGFloat(engine.sourceVideoWidth), height: CGFloat(engine.sourceVideoHeight))
        let sourceSize = measuredSourceSize.width > 1 && measuredSourceSize.height > 1
            ? measuredSourceSize
            : CGSize(width: 1920, height: 1080)
        return resolvedASSHeaders.resolved(header ?? "", sourceSize: sourceSize)
    }

    nonisolated static func dolbyVisionRouteDescription(
        sourceProfile: Int?,
        compatID: Int? = nil,
        conversion: DolbyVisionConversion?,
        felComposedFrameCount: Int?,
        elType: String? = nil,
        felStateLabel: String? = nil,
        deliveryLabel: String? = nil
    ) -> String? {
        let baseDescription: String?
        if let felComposedFrameCount {
            let el = elType ?? "FEL"
            baseDescription = felComposedFrameCount > 0
                ? "P7 \(el) · \(felComposedFrameCount) frames composed"
                : "P7 \(el) route · awaiting composition"
        } else if conversion == .profile7ToProfile81 {
            if let elType {
                if elType == "FEL" {
                    let felLabel = felStateLabel ?? "FEL Curve Fold"
                    baseDescription = "P7→8.1 (\(felLabel))"
                } else {
                    baseDescription = "P7→8.1 libdovi (\(elType))"
                }
            } else {
                baseDescription = "P7→8.1 libdovi"
            }
        } else if let sourceProfile, sourceProfile > 0 {
            switch sourceProfile {
            case 7:
                let elPart = elType.map { " \($0)" } ?? ""
                if let compatID, compatID == 6 {
                    baseDescription = "P7\(elPart) (Blu-ray)"
                } else {
                    baseDescription = "P7\(elPart)"
                }
            case 8:
                if let compatID {
                    switch compatID {
                    case 1: baseDescription = "P8.1 (HDR10)"
                    case 2: baseDescription = "P8.2 (SDR)"
                    case 4: baseDescription = "P8.4 (HLG)"
                    default: baseDescription = "P8.\(compatID)"
                    }
                } else {
                    baseDescription = "P8"
                }
            default:
                baseDescription = "P\(sourceProfile) (Single Track)"
            }
        } else {
            baseDescription = nil
        }

        guard let baseDescription else { return nil }
        if let deliveryLabel, !deliveryLabel.isEmpty {
            return "\(baseDescription) · \(deliveryLabel)"
        }
        return baseDescription
    }

    static func audioSourceDiagnostics(
        for track: TrackInfo?,
        activeDecoder: String?,
        isLoading: Bool = false
    ) -> (codec: String?, channels: Int?, spatialFormat: String?, pipeline: String?) {
        let codec = track?.codec.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = track?.profile?.lowercased() ?? ""
        let pipeline = activeDecoder?.trimmingCharacters(in: .whitespacesAndNewlines)
        let visiblePipeline = !isLoading && pipeline?.isEmpty == false ? pipeline : nil
        let pipelineEvidence = visiblePipeline?.lowercased() ?? ""
        let spatialFormat: String?
        if track?.isAtmos == true || profile.contains("atmos") || profile.contains("joc")
            || pipelineEvidence.contains("atmos") || pipelineEvidence.contains("joc") {
            spatialFormat = "Atmos"
        } else if profile.contains("dts:x") || pipelineEvidence.contains("dts:x") {
            spatialFormat = "DTS:X"
        } else {
            spatialFormat = nil
        }
        return (
            codec?.isEmpty == false ? codec : nil,
            track.flatMap { $0.channels > 0 ? $0.channels : nil },
            spatialFormat,
            visiblePipeline
        )
    }

    nonisolated static func audioOutputTelemetry(
        sourceChannels: Int?,
        delivery: AudioDelivery,
        pipeline: String?,
        shaping: AudioShaping,
        shapingState: AudioShapingState,
        route: String
    ) -> (outputFormat: String?, shapingDetail: String?, stereoFoldedWarning: Bool) {
        switch delivery {
        case .none, .noAudioInSource, .droppedNoPipeline:
            return (nil, nil, false)
        case .streamCopy, .bridged, .decoded, .playerManaged:
            break
        }

        let clamped = shaping.clamped
        let pipelineText = pipeline ?? ""
        let pipelineIndicatesShaped = pipelineText.localizedCaseInsensitiveContains("(shaped)")
        let shapingApplied = clamped.isActive && (shapingState == .applied || pipelineIndicatesShaped)

        let shapingDetail: String?
        if shapingApplied {
            var reasons: [String] = []
            if clamped.binaural {
                reasons.append("Binaural")
            }
            if let cap = clamped.maxChannels, cap < 8 {
                if cap == 2 && clamped.lfeMixDB != nil && !clamped.binaural {
                    reasons.append("Stereo + LFE fold")
                } else {
                    reasons.append("Max \(cap)ch")
                }
            }
            if clamped.dialogueGainDB > 0 {
                let db = clamped.dialogueGainDB
                let formatted = abs(db.rounded() - db) < 0.05
                    ? String(format: "%.0f", db)
                    : String(format: "%.1f", db)
                reasons.append("Dialogue +\(formatted) dB")
            }
            if let compressor = clamped.compressor {
                reasons.append(compressor == .night ? "Night mode" : "Compressor")
            }
            if let targetLUFS = clamped.loudnessTargetLUFS {
                reasons.append(String(format: "Loudness %.0f LUFS", targetLUFS))
            }
            shapingDetail = reasons.isEmpty ? clamped.summary : reasons.joined(separator: " · ")
        } else if clamped.isActive && shapingState == .unavailable {
            shapingDetail = "Unavailable (bypassed)"
        } else {
            shapingDetail = nil
        }

        let lowerRoute = route.lowercased()
        let isSpeakerOrHDMIRoute = !lowerRoute.isEmpty
            && !lowerRoute.contains("headphone")
            && !lowerRoute.contains("bluetooth")
            && !lowerRoute.contains("airpods")
            && !lowerRoute.contains("airplay")

        // Check spatial speaker bed layouts (e.g. "TrueHD Atmos → APAC 9.1.6", "EAC3 Atmos → PCM 7.1.4").
        let bedLayouts = ["9.1.6", "7.1.4", "5.1.4", "7.1.2", "5.1.2"]
        if let bed = bedLayouts.first(where: { pipelineText.contains($0) }) {
            if shapingApplied && clamped.binaural {
                return ("Stereo (2.0ch binaural)", shapingDetail, isSpeakerOrHDMIRoute)
            }
            return ("\(bed) Atmos bed", shapingDetail, false)
        }

        guard let source = sourceChannels, source > 0 else {
            if shapingApplied && clamped.binaural {
                return ("Stereo (2.0ch binaural)", shapingDetail, isSpeakerOrHDMIRoute)
            }
            if shapingApplied, let cap = clamped.maxChannels, cap == 2 {
                return ("Stereo (2.0ch)", shapingDetail, isSpeakerOrHDMIRoute)
            }
            return (nil, shapingDetail, false)
        }

        var outputChannels = source
        var isBinauralOutput = false
        if shapingApplied {
            if let cap = clamped.maxChannels, cap < 8 {
                outputChannels = min(outputChannels, cap)
            }
            if clamped.binaural && source > 2 && outputChannels > 2 {
                outputChannels = 2
                isBinauralOutput = true
            } else if clamped.binaural && source > 2 && outputChannels == 2 {
                isBinauralOutput = true
            }
        }

        if delivery == .bridged {
            if pipelineText.contains("→ EAC3 bridge") {
                outputChannels = min(outputChannels, 6)
            } else if pipelineText.contains("→ FLAC bridge") {
                outputChannels = min(outputChannels, 8)
            }
        }

        let baseLabel: String
        switch outputChannels {
        case 1: baseLabel = "Mono (1ch)"
        case 2: baseLabel = isBinauralOutput ? "Stereo (2.0ch binaural)" : "Stereo (2.0ch)"
        case 6: baseLabel = "Surround (5.1ch)"
        case 8: baseLabel = "Surround (7.1ch)"
        default: baseLabel = "Surround (\(outputChannels)ch)"
        }

        let foldedToStereo = outputChannels == 2 && source > 2
        let outputFormat = foldedToStereo ? "\(baseLabel) · folded from \(source)ch" : baseLabel
        let warning = foldedToStereo && isSpeakerOrHDMIRoute
        return (outputFormat, shapingDetail, warning)
    }

    nonisolated static func audioDeliveryDescription(_ delivery: AudioDelivery, decoder: String?) -> String {
        let activeDecoder = decoder?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch delivery {
        case .none:
            return "Unavailable"
        case .noAudioInSource:
            return "None (Silent Source)"
        case .streamCopy:
            guard let activeDecoder, !activeDecoder.isEmpty else {
                return "Stream-copy (fMP4 bitstream preserved)"
            }
            return activeDecoder
        case .bridged:
            guard let activeDecoder, !activeDecoder.isEmpty else { return "Bridged (re-encode)" }
            return "Bridged (\(activeDecoder))"
        case .decoded:
            guard let activeDecoder, !activeDecoder.isEmpty else { return "Decoded (Software PCM)" }
            return "Decoded (\(activeDecoder))"
        case .droppedNoPipeline:
            return "Dropped (Pipeline failure or unsupported codec)"
        case .playerManaged:
            return "Player-managed (AVFoundation)"
        }
    }

    static func audioDetail(_ t: TrackInfo) -> String {
        var parts: [String] = []
        if !t.codec.isEmpty { parts.append(t.codec.uppercased()) }
        let isTrueHDAtmos = t.codec.lowercased() == "truehd" && (
            t.trueHDAtmos == .atmos ||
            t.profile?.lowercased().contains("atmos") == true ||
            t.name.lowercased().contains("atmos")
        )
        if t.isAtmos || isTrueHDAtmos {
            parts.append("Atmos")
        } else if t.isDTSX || (t.codec.lowercased() == "dts" && (t.profile?.lowercased().contains("dts:x") == true || t.name.lowercased().contains("dts:x"))) {
            parts.append("DTS:X")
        } else if t.channels > 0 {
            parts.append("\(t.channels) ch")
        }
        return parts.joined(separator: " | ")
    }

    // MARK: Load

    func adoptRunningLiveSession(
        _ request: PlaybackLoadRequest,
        probe: SourceProbe?,
        generation: UInt64
    ) {
        stopAdaptiveVODBufferMonitor()
        activePlaybackRequest = request
        didRecoverWithSequentialOrigin = false
        cancelScrubThumbnailWork()
        thumbnailSourceContext = nil
        seekPreviewLaneHost.reset()
        previewPausedSince = nil
        externalProviderGeneration &+= 1
        externalTrickplayProvider = nil
        teardownRemoteCommands()
        remoteCommandsAllowed = true
        #if os(tvOS) || os(iOS)
        configureRemoteCommandsIfNeeded()
        #endif
        diagnosticPlayIntent = request.autoplay ? "play" : "pause"
        lastDiagnosticSnapshotUptime = 0

        let currentEngineGeneration = max(
            engine.startupProgress?.generation ?? 0,
            startupProgressGenerationObserver.generation ?? 0
        )
        startupBenchmarkLoadOwner = StartupBenchmarkLoadOwner(
            loadGeneration: generation,
            engineGenerationFloor: currentEngineGeneration,
            token: request.startupBenchmarkToken,
            engineGeneration: currentEngineGeneration
        )
        adoptedLiveGeneration = generation

        lifecycleReloadToken &+= 1
        needsForegroundReload = false
        foregroundReloadActiveCancellationRetryCount = 0
        playbackWasPlayingBeforeBackground = false
        foregroundReloadTask?.cancel()
        foregroundReloadTask = nil
        pendingSeekTask?.cancel()
        pendingSeekTask = nil
        shouldResumeAfterSeek = false
        resetLifecycleWakeState()
        resetAISubtitleStartupHold()
        loadGeneration = generation

        let isRemote = PlaybackBackendPolicy.isRemoteHTTP(request.videoURL.absoluteString)
        let isLocalPlaybackCache = request.videoURL.host == "127.0.0.1"
            && request.videoURL.path.hasPrefix("/stream/")
        let isUsenetStream = UsenetStreamServer.isStreamURL(request.videoURL)
        let isTorrentStream = TorrentStreamServer.isStreamURL(request.videoURL)
        self.isLocalPlaybackCache = isLocalPlaybackCache
        self.isRemoteStream = isRemote || isLocalPlaybackCache || isUsenetStream || isTorrentStream
            || PluginLoopbackServer.isResolveURL(request.videoURL)

        let streamKey = request.canonicalMediaKey
            ?? TrickplayDiskCache.streamKey(for: request.videoURL.absoluteString)
        self.currentStreamKey = streamKey
        self.contentCanonicalKey = request.canonicalMediaKey ?? streamKey
        currentHTTPHeaders = request.httpHeaders
        currentHTTPHeaderSourceURL = request.httpHeaderSourceURL ?? request.videoURL

        subtitleDelaySeconds = request.subtitleDelaySeconds
        assCoordinator.setSubtitleDelay(subtitleDelaySeconds)
        secondaryASSCoordinator.setSubtitleDelay(subtitleDelaySeconds)
        subtitleOverlayState.updateSubtitleDelay(subtitleDelaySeconds)
        didReportTerminalError = false
        isAwaitingEngineLoad = false
        engineLoadInitialPhase = nil
        resetPictureAreaScanner(clearFill: true, animated: false)
        isSubtitleLoading = false
        lastRefusedNativeSubtitleOrdinal = nil
        updateRebufferProgress(nil)
        setAspectMode(request.aspectMode)
        isPlayerLoading = false
        isPlayerPlaying = true
        isPlayerEnded = false
        isAtEndOfFile = false
        currentErrorMessage = ""
        sourceProbe = probe

        #if os(tvOS) || os(iOS)
        engine.ownsVideoNowPlayingSession = true
        var nowPlaying: [String: Any] = [:]
        if let title = request.nowPlayingTitle ?? request.streamName, !title.isEmpty {
            nowPlaying[MPMediaItemPropertyTitle] = title
        }
        if let subtitle = request.nowPlayingTitle != nil ? request.nowPlayingSubtitle : request.streamDescription, !subtitle.isEmpty {
            nowPlaying[MPMediaItemPropertyArtist] = subtitle
        }
        nowPlaying[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
        nowPlayingInfo = nowPlaying
        if !nowPlaying.isEmpty {
            engine.setVideoNowPlayingInfo(nowPlaying)
        }
        #endif

        rebindSurface()
        mapAudioTracks(engine.audioTracks)
        mapExternalAudioTracks(engine.externalAudioTracks)
        mapSubtitleTracks(engine.subtitleTracks)
        if engine.sourceVideoWidth > 0, engine.sourceVideoHeight > 0 {
            videoFrameSize = CGSize(width: Int(engine.sourceVideoWidth), height: Int(engine.sourceVideoHeight))
        }
        if request.autoplay, engine.state != .playing {
            engine.play()
        }
        setSpeed(request.playbackRate)
        refreshClock()
        publishDiagnosticsSnapshot()
    }

    private func startAdaptiveVODBufferMonitor() {
        adaptiveTimer?.cancel()
        adaptiveTimer = Timer.publish(every: 3, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.refreshAdaptiveVODBuffer()
            }
        refreshAdaptiveVODBuffer()
    }

    private func stopAdaptiveVODBufferMonitor() {
        adaptiveTimer?.cancel()
        adaptiveTimer = nil
        adaptiveVODBufferPolicy.target = 12
    }

    private func refreshAdaptiveVODBuffer(memoryWarning: Bool = false) {
        let target = adaptiveVODBufferPolicy.sample(
            availableBytes: Int(os_proc_available_memory()),
            now: ProcessInfo.processInfo.systemUptime,
            memoryWarning: memoryWarning
        )
        guard adaptiveTimer != nil else { return }
        engine.setVODSteadyStateForwardBufferDuration(target)
    }

    func load(_ request: PlaybackLoadRequest, generation: UInt64, forceSequentialOrigin: Bool = false) {
        stopAdaptiveVODBufferMonitor()
        adoptedLiveGeneration = nil
        activePlaybackRequest = request
        if !forceSequentialOrigin {
            didRecoverWithSequentialOrigin = false
        }
        cancelScrubThumbnailWork()
        thumbnailSourceContext = nil
        seekPreviewLaneHost.reset()
        previewPausedSince = nil
        externalProviderGeneration &+= 1
        externalTrickplayProvider = nil
        teardownRemoteCommands()
        remoteCommandsAllowed = true
        #if os(tvOS) || os(iOS)
        configureRemoteCommandsIfNeeded()
        #endif
        diagnosticPlayIntent = request.autoplay ? "play" : "pause"
        lastDiagnosticSnapshotUptime = 0
        let currentEngineGeneration = max(
            engine.startupProgress?.generation ?? 0,
            startupProgressGenerationObserver.generation ?? 0
        )
        startupBenchmarkLoadOwner = StartupBenchmarkLoadOwner(
            loadGeneration: generation,
            engineGenerationFloor: currentEngineGeneration &+ 1,
            token: request.startupBenchmarkToken,
            engineGeneration: nil
        )
        lifecycleReloadToken &+= 1
        needsForegroundReload = false
        foregroundReloadActiveCancellationRetryCount = 0
        playbackWasPlayingBeforeBackground = false
        foregroundReloadTask?.cancel()
        foregroundReloadTask = nil
        pendingSeekTask?.cancel()
        pendingSeekTask = nil
        shouldResumeAfterSeek = false
        resetLifecycleWakeState()
        resetAISubtitleStartupHold()
        loadGeneration = generation
        let isRemote = PlaybackBackendPolicy.isRemoteHTTP(request.videoURL.absoluteString)
        let isTrailer = request.streamDescription == PlaybackMarkers.trailerSubtitle
            || request.videoURL.host?.contains("googlevideo.com") == true
        let isRemoteHLS = PlaybackBackendPolicy.isHLS(request.videoURL.absoluteString)
            || request.videoURL.pathExtension.lowercased() == "m3u8"
            || request.videoURL.absoluteString.contains(".m3u8")
            || isTrailer
        // The hybrid cache is a local HTTP range server on 127.0.0.1 whose
        // PlaybackStreamCacheServer already coalesces and batches upstream CDN ranges
        // independently. Loopback 127.0.0.1 intentionally uses bounded range requests
        // rather than holding a backpressured NWConnection with a closed TCP receive
        // window (avoiding tvOS Network.framework stalls and NWConnection.send buffer retention).
        let isLocalPlaybackCache = request.videoURL.host == "127.0.0.1"
            && request.videoURL.path.hasPrefix("/stream/")
        // The local Usenet and torrent streams are loopback too, but reads fetch
        // pieces/articles from the swarm/servers: play them like a remote source
        // (one held connection, serial origin budget).
        let isUsenetStream = UsenetStreamServer.isStreamURL(request.videoURL)
        let isTorrentStream = TorrentStreamServer.isStreamURL(request.videoURL)
        self.isLocalPlaybackCache = isLocalPlaybackCache
        self.isRemoteStream = isRemote || isLocalPlaybackCache || isUsenetStream || isTorrentStream
            || PluginLoopbackServer.isResolveURL(request.videoURL)
        let streamKey = request.canonicalMediaKey
            ?? TrickplayDiskCache.streamKey(for: request.videoURL.absoluteString)
        self.currentStreamKey = streamKey
        self.contentCanonicalKey = request.canonicalMediaKey ?? streamKey
        thumbnailSourceContext = PlaybackThumbnailSourceContext(
            generation: generation,
            playbackURL: request.videoURL,
            headerSourceURL: request.httpHeaderSourceURL,
            requestHeaders: request.httpHeaders,
            isLive: request.isLiveStream,
            isKnownHLS: isRemoteHLS
                || PlaybackThumbnailSourceFallback.isKnownHLSURL(request.httpHeaderSourceURL),
            streamKey: streamKey
        )
        resetHybridThumbnailState(generation: generation, streamKey: streamKey)
        resetSoftwareFrameExtractor()
        if let trickplayURL = request.trickplayURL {
            Task { [weak self, generation] in
                if let provider = await TrickplayResolver.shared.fetchStoryboard(from: trickplayURL) {
                    guard let self, self.loadGeneration == generation else { return }
                    self.setExternalTrickplayProvider(provider)
                }
            }
        }
        subtitleDelaySeconds = request.subtitleDelaySeconds
        assCoordinator.setSubtitleDelay(subtitleDelaySeconds)
        secondaryASSCoordinator.setSubtitleDelay(subtitleDelaySeconds)
        subtitleOverlayState.updateSubtitleDelay(subtitleDelaySeconds)
        resetPictureAreaScanner(clearFill: true, animated: false)
        isSubtitleLoading = false
        lastRefusedNativeSubtitleOrdinal = nil
        updateRebufferProgress(nil)
        setAspectMode(request.aspectMode)
        didReportTerminalError = false
        isAwaitingEngineLoad = true
        engineLoadInitialPhase = engine.playbackPhase
        isPlayerLoading = true
        isPlayerEnded = false
        isAtEndOfFile = false
        hasCoherentTimeSample = false
        positionMs = 0
        durationMs = 0
        bufferedMs = 0
        sourceTimeSeconds = 0
        lastKnownPositionMs = 0
        lastKnownDurationMs = 0
        lastKnownSourceTimeSeconds = 0
        currentErrorMessage = ""
        sourceProbe = nil
        let externalRegistration = AetherExternalSubtitleRegistration.make(
            subtitles: request.externalSubtitles,
            sourceURL: request.httpHeaderSourceURL ?? request.videoURL,
            httpHeaders: request.httpHeaders
        )
        #if os(tvOS) || os(iOS)
        // The software route has no AVPlayer to publish a Now Playing card from, so the engine writes the
        // shared one. Not for live: a session handed back to the inline preview would keep the card.
        engine.ownsSoftwareNowPlaying = !request.isLiveStream
        var nowPlaying: [String: Any] = [:]
        if let title = request.nowPlayingTitle ?? request.streamName, !title.isEmpty {
            nowPlaying[MPMediaItemPropertyTitle] = title
        }
        if let subtitle = request.nowPlayingTitle != nil ? request.nowPlayingSubtitle : request.streamDescription, !subtitle.isEmpty {
            nowPlaying[MPMediaItemPropertyArtist] = subtitle
        }
        nowPlaying[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
        nowPlayingInfo = nowPlaying
        if !nowPlaying.isEmpty {
            engine.setVideoNowPlayingInfo(nowPlaying)
        }
        artworkLoadTask?.cancel()
        if let artworkURL = request.artworkURL {
            artworkLoadTask = Task { [weak self, generation] in
                guard let image = await BackdropImageCache.shared.image(for: artworkURL) else { return }
                guard let self, self.loadGeneration == generation else { return }
                #if os(tvOS) || os(iOS)
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                var updated = self.nowPlayingInfo
                updated[MPMediaItemPropertyArtwork] = artwork
                self.nowPlayingInfo = updated
                self.engine.setVideoNowPlayingInfo(updated)
                #endif
            }
        }
        #endif
        externalSubtitleURLsByTrackID = externalRegistration.urlsByTrackID
        currentHTTPHeaders = request.httpHeaders
        currentHTTPHeaderSourceURL = request.httpHeaderSourceURL ?? request.videoURL
        lastKnownPositionMs = 0
        lastKnownDurationMs = 0
        lastKnownSourceTimeSeconds = 0
        positionMs = 0
        durationMs = 0
        bufferedMs = 0
        sourceTimeSeconds = 0
        currentSpeed = 1
        audioTracks = []
        externalAudioTracks = []
        subtitleTracks = []
        subtitleCues = []
        secondarySubtitleCues = []
        generatedSubtitleChannel = .none
        generatedSubtitleCues = []
        activeASSTrackID = nil
        activeASSHeader = nil
        activeSecondaryASSTrackID = nil
        activeSecondaryASSHeader = nil
        assCoordinator.deactivate()
        secondaryASSCoordinator.deactivate()
        subtitleOverlayState.reset()
        subtitleTranslationState.reset()
        videoFrameSize = .zero

        let matchContent = Self.resolvedMatchContentEnabled(
            systemMatchContent: systemMatchContentEnabled(),
            fallback: true
        )

        // Supported HDR formats do not establish the display's current output mode.
        // Use current EDR headroom as the positive HDR signal for this load.
        let panelInHDR = (view.window?.screen ?? UIScreen.main).currentEDRHeadroom > 1.001
        var panelPresentsDV = false
        if #available(tvOS 11.0, *) {
            panelPresentsDV = AVPlayer.availableHDRModes.contains(.dolbyVision)
        }

        let isLive = request.isLiveStream
        let preferDualLayerDolbyVision = ProfileSettings.current.bool(forKey: SettingsKey.preferDualLayerDolbyVision)
        if preferDualLayerDolbyVision {
            Task(priority: .utility) {
                await AetherEngine.prewarmDualLayerDolbyVision()
            }
        }
        let dualLayerRouteRaw = ProfileSettings.current.string(forKey: SettingsKey.dualLayerRoute) ?? "softwareHost"
        let dualLayerRoute: DualLayerRoute = dualLayerRouteRaw == "avPlayerOutput" ? .avPlayerOutput : .softwareHost
        let foldsDolbyVisionFEL = Self.resolvedFoldsDolbyVisionFEL(
            ProfileSettings.current.object(forKey: SettingsKey.foldsDolbyVisionFEL) as? Bool
        )
        let sourceSupportsHDR10PlusPreflight = ["file", "http", "https"].contains(
            request.videoURL.scheme?.lowercased() ?? "")
        let dvOnHDR10Mode = ProfileSettings.current.string(forKey: SettingsKey.dolbyVisionOnHDR10Mode)
        let profile7HDR10BaseLayer = ProfileSettings.current.bool(forKey: SettingsKey.profile7HDR10BaseLayer)
        let dvOnHDR10Config = Self.resolvedDolbyVisionOnHDR10Configuration(
            mode: dvOnHDR10Mode,
            panelPresentsDolbyVision: panelPresentsDV,
            isLive: isLive,
            isRemoteHLS: isRemoteHLS,
            sourceSupportsHDR10PlusPreflight: sourceSupportsHDR10PlusPreflight,
            profile7HDR10BaseLayer: profile7HDR10BaseLayer
        )
        let softwarePathHardwareDecode = ProfileSettings.current.bool(forKey: SettingsKey.softwarePathHardwareDecode)
        let upscaleScalerChoice = ProfileSettings.current.string(forKey: SettingsKey.upscaleScaler)
        let lowResUpscalingSetting = ProfileSettings.current.object(forKey: SettingsKey.lowResUpscaling) as? Bool
            ?? Self.defaultUpscalingEnabled
        let upscaleConfig = Self.resolvedUpscaleConfiguration(
            choice: upscaleScalerChoice,
            lowResEnabled: lowResUpscalingSetting,
            isAnime: request.isAnime
        )
        let upscalesLowResolutionVideo = upscaleConfig.upscalesLowResolutionVideo
        let upscaleScaler = upscaleConfig.scaler
        let upscalesFullHDVideo = upscaleConfig.upscalesFullHDVideo
        let ewaLanczosChoice = ProfileSettings.current.string(forKey: SettingsKey.upscaleLanczosMode)
        let ewaLanczos: EWALanczosSettings? = (upscalesLowResolutionVideo && upscaleScaler != .lineArt)
            ? Self.resolvedEWALanczosSettings(choice: ewaLanczosChoice)
            : nil
        let lineArtSettings = Self.resolvedLineArtSettings(
            modeChoice: ProfileSettings.current.string(forKey: SettingsKey.upscaleLineArtMode),
            sizeChoice: ProfileSettings.current.string(forKey: SettingsKey.upscaleLineArtSize)
        )
        let hdr10ToneMapChoice = ProfileSettings.current.string(forKey: SettingsKey.hdr10ToneMapTargetPeakNits)
        let videoProcessing = Self.resolvedVideoProcessingOptions(choice: hdr10ToneMapChoice)
        let losslessAudioBridge = ProfileSettings.current.bool(forKey: SettingsKey.losslessAudioBridge)
        let bitstreamChoice = ProfileSettings.current.string(forKey: SettingsKey.hdmiBitstreamPassthrough)
        let bitstreamCodecs = Self.resolvedBitstreamPassthroughCodecs(choice: bitstreamChoice)
        let bitstreamDTSHDHighBitRate = Self.resolvedBitstreamDTSHDHighBitRate(
            codecs: bitstreamCodecs,
            storedValue: ProfileSettings.current.object(forKey: SettingsKey.hdmiBitstreamDTSHDHighBitRate) as? Bool
        )
        let bitstreamDecodeDTSX = Self.resolvedBitstreamDecodeDTSX(
            codecs: bitstreamCodecs,
            storedValue: ProfileSettings.current.object(forKey: SettingsKey.hdmiBitstreamDecodeDTSX) as? Bool
        )
        let bitstreamMediaClock = !bitstreamCodecs.isEmpty && !BitstreamDiagnosticOverrides.mediaClockDisabled()
        let progressiveDeinterlacing = Self.isProgressiveDeinterlacingEnabled(
            storedValue: ProfileSettings.current.object(forKey: SettingsKey.progressiveDeinterlacing) as? Bool
        )
        let fastVODStartEnabled = Self.isFastVODStartEnabled(
            storedValue: ProfileSettings.current.object(forKey: SettingsKey.fastVODStart) as? Bool
        )
        let effectiveSequentialOrigin = forceSequentialOrigin || request.forceSequentialOrigin
        let fastVODOptions = Self.resolvedFastVODStartOptions(
            enabled: fastVODStartEnabled,
            isLive: isLive,
            sequentialOrigin: effectiveSequentialOrigin
        )
        let initialAudioShaping = currentAudioShaping()
        // Bound find_stream_info probe budget for remote VOD streams (#68, #461).
        // The 50 MiB default reads over the network to completion for sparse attachments (fonts, cover art),
        // adding ~6-8s of startup latency. Bounding to 8 MiB / 5s safely resolves all video/audio tracks
        // while avoiding multi-chunk remote stall on slower CDNs / Apple TV 4K 1st Gen.
        // Local SMB and Live IPTV retain the full engine defaults.
        let isRemoteVOD = (isRemote || isLocalPlaybackCache || isUsenetStream || isTorrentStream) && !isLive
        let probeBudgetBytes: Int64? = isRemoteVOD ? 8 * 1024 * 1024 : nil
        let maxAnalyzeDurationMicroseconds: Int64? = isRemoteVOD ? 5 * 1_000_000 : nil
        // Skip embedded container font attachments on non-anime streams (and on anime when ASS styling is stripped),
        // preventing multi-megabyte font downloads during container open over remote connections.
        let skipsContainerAttachments = !request.isAnime || request.assMode == .strip
        let readsContainerAttachmentsAtFirstFrame = Self.readsContainerAttachmentsAtFirstFrame(
            skipsContainerAttachments: skipsContainerAttachments
        )
        let seekPreviewEnabled = ProfileSettings.current.object(forKey: SettingsKey.seekPreviewEnabled) as? Bool ?? true
        let generatesBackgroundScrubPreviews = seekPreviewEnabled && request.trickplayURL == nil

        let useNativeRemoteHLS = Self.shouldUseNativeRemoteHLS(
            isRemoteHLS: isRemoteHLS,
            isLive: isLive,
            isTrailer: isTrailer
        )
        playsRemoteHLS = useNativeRemoteHLS
        let referenceForwardBufferSegments = request.cacheProfile.aetherForwardBufferSegments(
            isBackedByHybridDiskCache: isLocalPlaybackCache)
        let forwardBufferSegments = PlaybackCacheProfile.resolvedAetherForwardBufferSegments(
            referenceSegments: referenceForwardBufferSegments,
            vodSegmentDuration: fastVODOptions.vodSegmentDuration
        )
        var builtOptions = LoadOptions(
            httpHeaders: request.httpHeaders,
            discImageHint: PlaybackBackendPolicy.isDiscImage(
                request.videoURL.absoluteString, filename: request.filename),
            forceDolbyVisionOnNonDVDisplay: dvOnHDR10Config.forceDolbyVisionOnNonDVDisplay,
            preferHDR10PlusOverForcedDolbyVision: dvOnHDR10Config.preferHDR10PlusOverForcedDolbyVision,
            dolbyVisionHandling: dvOnHDR10Config.dolbyVisionHandling,
            preferDualLayerDolbyVision: preferDualLayerDolbyVision,
            dualLayerRoute: dualLayerRoute,
            foldsDolbyVisionFEL: foldsDolbyVisionFEL,
            upscalesLowResolutionVideo: upscalesLowResolutionVideo,
            upscaleScaler: upscaleScaler,
            upscalesFullHDVideo: upscalesFullHDVideo,
            ewaLanczos: ewaLanczos,
            videoProcessing: videoProcessing,
            matchContentEnabled: matchContent,
            panelIsInHDRMode: panelInHDR,
            panelPresentsDolbyVision: panelPresentsDV,
            audioBridgeMode: losslessAudioBridge ? .lossless : .surroundCompat,
            // Read the active profile for each load; unsupported sources keep the normal bridge.
            objectAudioRendering: SpatialAudioSettings.rendering(),
            isLive: isLive,
            liveJoinProfile: isLive ? .fastZap : .standard,
            liveStartupGraceSeconds: isLive ? 0.5 : nil,
            liveStartupSingleSegmentMinimumSeconds: isLive ? 1.5 : nil,
            liveEdgeCushionSeconds: isLive ? 3.0 : nil,
            liveJoinStartsImmediately: true,
            liveRebufferResumeSeconds: isLive ? Self.defaultLiveRebufferResumeSeconds : nil,
            nativeRemoteHLS: useNativeRemoteHLS,
            // AetherEngine honors this for ASS/SSA codec tracks only; other text
            // subtitle decoders keep their normal styled/plain cue path.
            preserveASSMarkup: true,
            prepareNativeSubtitles: !isLive,
            nativeAudioTrackMenu: true,
            generatesBackgroundScrubPreviews: generatesBackgroundScrubPreviews,
            confirmAtmos: !isLive,
            sequentialOrigin: forceSequentialOrigin || request.forceSequentialOrigin,
            maxConcurrentSourceRequests: isRemote || isUsenetStream || isTorrentStream ? 1 : nil,
            heldSourceConnection: Self.usesHeldSourceConnection(
                isLocalPlaybackCache: isLocalPlaybackCache,
                isRemote: isRemote,
                isUsenetStream: isUsenetStream,
                isTorrentStream: isTorrentStream
            ),
            declaredDurationSeconds: (forceSequentialOrigin || request.forceSequentialOrigin)
                ? (durationMs > 0 ? Double(durationMs) / 1000.0 : (lastKnownDurationMs > 0 ? Double(lastKnownDurationMs) / 1000.0 : nil))
                : nil,
            probesize: probeBudgetBytes,
            maxAnalyzeDuration: maxAnalyzeDurationMicroseconds,
            skipsContainerAttachments: skipsContainerAttachments,
            readsContainerAttachmentsAtFirstFrame: readsContainerAttachmentsAtFirstFrame,
            preferredAudioLanguages: SubtitleLanguagePreferences.aetherLanguageTags(for: request.preferredAudioLanguages),
            preferredSubtitleLanguages: SubtitleLanguagePreferences.aetherLanguageTags(for: request.preferredSubtitleLanguages),
            externalSubtitles: externalRegistration.tracks,
            initialSubtitleTrackID: externalRegistration.preferredInitialTrackID(
                for: request.preferredSubtitleLanguages,
                preferExternalSubtitles: request.preferExternalSubtitles,
                preferredSubtitleFormat: request.preferredSubtitleFormat,
                preferredAudioLanguages: request.preferredAudioLanguages
            ),
            forwardBufferSegments: forwardBufferSegments,
            sessionCacheByteBudget: isLive ? nil : Self.resolvedSessionCacheByteBudget(
                forwardBufferSegments: referenceForwardBufferSegments,
                isBackedByHybridDiskCache: isLocalPlaybackCache),
            sessionCacheFreeReserveBytes: Self.sessionCacheFreeReserveBytes,
            retainsSessionCacheAfterStop: !isLive && !isRemoteHLS && !forceSequentialOrigin && !request.forceSequentialOrigin,
            progressiveSegmentDelivery: !isLive && !isRemoteHLS,
            autoplay: request.autoplay,
            audioDelaySeconds: request.audioDelaySeconds,
            audioShaping: initialAudioShaping,
            // Live only. The repair exists for the damaged picture a live source leaves at a
            // reconnect seam. On SDR it works by attaching a second decoded-frame output and
            // polling it 20 times a second on the main actor, then seeking and swapping the item
            // when that output looks stalled: on VOD that is steady per-frame overhead plus a
            // nudge/reload hitch whenever the sampler misreads a healthy picture.
            nativeVideoFrameRecovery: isLive
        )
        builtOptions.lineArt = lineArtSettings
        builtOptions.sharesSourceBytes = Self.shouldShareSourceBytes(
            isLive: isLive,
            isRemoteHLS: isRemoteHLS,
            isLocalPlaybackCache: isLocalPlaybackCache
        )
        // Preserve native DD+ Atmos instead of silently dropping it for SDR upscaling when
        // Spatial Audio isn't decoding E-AC-3 JOC to a bed (UpscaleRouteDecision.costsAtmos).
        builtOptions.upscaleYieldsToAtmos = true
        builtOptions.audioBitstreamPassthroughCodecs = bitstreamCodecs
        builtOptions.audioBitstreamDTSHDHighBitRate = bitstreamDTSHDHighBitRate
        builtOptions.audioBitstreamDecodesDTSX = bitstreamDecodeDTSX
        builtOptions.audioBitstreamMediaClock = bitstreamMediaClock
        if !bitstreamCodecs.isEmpty {
            let codecNames = bitstreamCodecs.map(\.rawValue).sorted().joined(separator: ",")
            let overrides = BitstreamDiagnosticOverrides.activeEnvOverrides()
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: ",")
            PlaybackDiagnosticLogStore.shared.append(
                source: "NuvioTV",
                message: "[Passthrough] nuvio load config: preset=\(bitstreamChoice ?? "off") codecs=[\(codecNames)] "
                    + "dtshdHBR=\(bitstreamDTSHDHighBitRate) decodeDTSX=\(bitstreamDecodeDTSX) "
                    + "mediaClock=\(bitstreamMediaClock) losslessBridge=\(losslessAudioBridge) "
                    + "shapingActive=\(initialAudioShaping.isActive) overrides=[\(overrides)]"
            )
        }
        builtOptions.deinterlaceDecomb = progressiveDeinterlacing
        builtOptions.sourceTailPrefetchBytes = fastVODOptions.sourceTailPrefetchBytes
        builtOptions.boundsResumedHeadFetch = fastVODOptions.boundsResumedHeadFetch
        builtOptions.vodSegmentDuration = fastVODOptions.vodSegmentDuration
        builtOptions.vodStartsPromptly = fastVODOptions.vodStartsPromptly
        builtOptions.softwarePathHardwareDecode = softwarePathHardwareDecode
        let options = builtOptions

        let start = request.resumePositionSeconds
        let gen = generation
        Task { @MainActor [weak self] in
            guard let self,
                  !Task.isCancelled,
                  self.loadGeneration == gen else { return }
            do {
                let probe: SourceProbe?
                if request.videoURL.scheme == "smb" {
                    let reader = try await Self.makeSMBReader(for: request.videoURL)
                    guard !Task.isCancelled, self.loadGeneration == gen else {
                        reader.close()
                        return
                    }
                    probe = try await self.engine.load(
                        source: .custom(reader, formatHint: nil),
                        startPosition: (start ?? 0) > 0 ? start : nil,
                        options: options
                    )
                } else if let disc = UsenetEngineManager.shared.discFiles(for: request.videoURL) {
                    // A Blu-ray folder from Usenet: one address per file, opened as a disc.
                    let reader = HTTPDiscDirectoryReader(
                        files: disc.map { HTTPDiscDirectoryReader.File(path: $0.path, size: $0.size, url: $0.url) }
                    )
                    probe = try await self.engine.load(
                        source: .custom(reader, formatHint: nil),
                        startPosition: (start ?? 0) > 0 ? start : nil,
                        options: options
                    )
                } else if let start, start > 0 {
                    guard !Task.isCancelled, self.loadGeneration == gen else { return }
                    probe = try await self.engine.load(
                        url: request.videoURL,
                        startPosition: start,
                        options: options
                    )
                } else {
                    guard !Task.isCancelled, self.loadGeneration == gen else { return }
                    probe = try await self.engine.load(url: request.videoURL, options: options)
                }
                guard !Task.isCancelled, self.loadGeneration == gen else { return }
                self.isAwaitingEngineLoad = false
                self.engineLoadInitialPhase = nil
                self.sourceProbe = probe
                if AdaptiveVODBufferPolicy.isEnabled(
                    isLocalPlaybackCache: isLocalPlaybackCache,
                    isLive: request.isLiveStream,
                    isRemoteHLS: isRemoteHLS
                ) {
                    self.startAdaptiveVODBufferMonitor()
                }
                self.publishDiagnosticsSnapshot()
                self.isPlayerLoading = false
                // The route was read before the engine set up the audio session, and route changes
                // during the load were ignored.
                self.reapplyRouteDependentAudioShaping()
                self.setSpeed(request.playbackRate)
                #if os(tvOS) || os(iOS)
                self.configureRemoteCommandsIfNeeded()
                #endif
            } catch {
                guard !Task.isCancelled, self.loadGeneration == gen else { return }
                self.isAwaitingEngineLoad = false
                self.engineLoadInitialPhase = nil
                let message = error.localizedDescription
                self.currentErrorMessage = message
                self.isPlayerLoading = false
                if !self.didReportTerminalError {
                    self.didReportTerminalError = true
                    self.onTerminalError?(message)
                }
            }
        }
    }

    private static func makeSMBReader(for url: URL) async throws -> SMBIOReader {
        let parsed = try SMBURL.parse(url.absoluteString)
        guard let server = SMBServerStore.shared.servers.first(where: {
            $0.host.caseInsensitiveCompare(url.host ?? "") == .orderedSame && $0.port == url.port
        }) else {
            throw SMBConnection.SMBError(message: "No configured SMB server for \(url.host ?? "?")")
        }
        let connection = try await SMBConnection.connect(
            server: parsed.server,
            share: parsed.share,
            path: parsed.path,
            auth: SMBSessionManager.shared.authMode(for: server)
        )
        let ext = (parsed.path as NSString).pathExtension.lowercased()
        return SMBIOReader(
            source: connection,
            discImageProbeEnabled: ["iso", "img", "udf"].contains(ext)
        )
    }

    func loadFile(_ urlString: String) {
        guard let url = URL(string: urlString) else {
            currentErrorMessage = "Invalid URL"
            onTerminalError?("Invalid URL")
            return
        }
        loadGeneration += 1
        let request = PlaybackLoadRequest(
            videoURL: url,
            cacheProfile: PlaybackCacheProfile.fromSettings(
                ProfileSettings.current.string(forKey: SettingsKey.networkCache)
            ),
            assMode: PlaybackASSMode.fromSettings(
                ProfileSettings.current.string(forKey: SettingsKey.assOverrideMode)
            )
        )
        load(request, generation: loadGeneration)
    }

    private var pendingSeekTask: Task<Void, Never>?
    private var shouldResumeAfterSeek: Bool = false

    private func resetLifecycleWakeState() {
        resignedActiveAt = nil
        wasPausedAtResign = false
        sawMediaServicesReset = false
        needsPostWakePlaybackVerification = false
        pendingReloadSeekTarget = nil
        postWakePlayVerifyTask?.cancel()
        postWakePlayVerifyTask = nil
    }

    private func schedulePostWakePlaybackVerification() {
        postWakePlayVerifyTask?.cancel()
        let gen = loadGeneration
        postWakePlayVerifyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled, let self, self.loadGeneration == gen else { return }
            self.postWakePlayVerifyTask = nil
            guard self.needsPostWakePlaybackVerification,
                  self.diagnosticPlayIntent == "play",
                  self.activePlaybackRequest != nil,
                  !self.isPlayerEnded,
                  !self.isAwaitingEngineLoad,
                  self.foregroundReloadTask == nil,
                  self.pendingSeekTask == nil,
                  UIApplication.shared.applicationState == .active else { return }
            let isHealthyPlaying = self.isPlayerPlaying && self.engine.state == .playing
            guard !isHealthyPlaying else { return }
            let waitingForHealthyBuffer = self.isTransportPlaying
                && (self.engine.state == .playing || self.engine.state == .loading || self.engine.isBuffering || self.engine.isSeeking)
            guard self.engine.needsForegroundSessionRecovery || !waitingForHealthyBuffer else { return }
            screensaverDebugLog("[ScreensaverDebug][AetherController] post-wake playback stalled after inactive pause (state=\(self.engine.state), phase=\(self.engine.playbackPhase)); reloading session")
            self.playbackWasPlayingBeforeBackground = true
            self.needsForegroundReload = true
            self.startForegroundReloadIfNeeded()
        }
    }

    func playPlayback() {
        cancelScrubThumbnailWork()
        diagnosticPlayIntent = "play"
        postWakePlayVerifyTask?.cancel()
        postWakePlayVerifyTask = nil
        screensaverDebugLog("[ScreensaverDebug][AetherController] playPlayback() called: state=\(engine.state), clock=\(engine.clock.currentTime), reloadInFlight=\(foregroundReloadTask != nil), recoveryNeeded=\(engine.needsForegroundSessionRecovery)")
        if foregroundReloadTask != nil {
            playbackWasPlayingBeforeBackground = true
            if pendingReloadSeekTarget != nil {
                shouldResumeAfterSeek = true
            }
            return
        }
        let hasReloadableSession = activePlaybackRequest != nil && !isPlayerEnded && !isAwaitingEngineLoad
        if AetherPlaybackLifecyclePolicy.shouldRecoverOnTransportCommand(
            hasReloadableSession: hasReloadableSession,
            needsForegroundReload: needsForegroundReload,
            engineNeedsSessionRecovery: engine.needsForegroundSessionRecovery,
            sawMediaServicesReset: sawMediaServicesReset,
            engineState: engine.state
        ) {
            playbackWasPlayingBeforeBackground = true
            needsForegroundReload = true
            startForegroundReloadIfNeeded()
            return
        }
        if pendingSeekTask != nil {
            shouldResumeAfterSeek = true
            // The queued seek owns the next transport transition. Playing here would
            // restart the pre-seek position before the asynchronous seek reaches its target.
            return
        }
        engine.play()
        if needsPostWakePlaybackVerification && hasReloadableSession {
            schedulePostWakePlaybackVerification()
        }
    }

    func pausePlayback() {
        diagnosticPlayIntent = "pause"
        postWakePlayVerifyTask?.cancel()
        postWakePlayVerifyTask = nil
        needsPostWakePlaybackVerification = false
        screensaverDebugLog("[ScreensaverDebug][AetherController] pausePlayback() called: state=\(engine.state), clock=\(engine.clock.currentTime)")
        if foregroundReloadTask != nil {
            playbackWasPlayingBeforeBackground = false
        }
        shouldResumeAfterSeek = false
        engine.pause()
    }

    func seekToMs(_ ms: Int64) {
        seekToMs(ms, exact: false)
    }

    func seekToMs(_ ms: Int64, exact: Bool) {
        screensaverDebugLog("[ScreensaverDebug][AetherController] seekToMs(\(ms), exact=\(exact)) called: lastKnownPos=\(lastKnownPositionMs)ms, clock=\(engine.clock.currentTime), reloadInFlight=\(foregroundReloadTask != nil)")
        postWakePlayVerifyTask?.cancel()
        postWakePlayVerifyTask = nil
        let targetMs = max(0, ms)
        lastKnownPositionMs = targetMs
        let wasPlaying = isTransportPlaying || isPlayerPlaying || diagnosticPlayIntent == "play"
        shouldResumeAfterSeek = wasPlaying
        let hasReloadableSession = activePlaybackRequest != nil && !isPlayerEnded && !isAwaitingEngineLoad
        if foregroundReloadTask != nil {
            pendingSeekTask?.cancel()
            pendingSeekTask = nil
            pendingReloadSeekTarget = (targetMs, exact)
            if wasPlaying {
                playbackWasPlayingBeforeBackground = true
            }
            return
        }
        if AetherPlaybackLifecyclePolicy.shouldRecoverOnTransportCommand(
            hasReloadableSession: hasReloadableSession,
            needsForegroundReload: needsForegroundReload,
            engineNeedsSessionRecovery: engine.needsForegroundSessionRecovery,
            sawMediaServicesReset: sawMediaServicesReset,
            engineState: engine.state
        ) {
            pendingSeekTask?.cancel()
            pendingSeekTask = nil
            pendingReloadSeekTarget = (targetMs, exact)
            playbackWasPlayingBeforeBackground = wasPlaying
            needsForegroundReload = true
            startForegroundReloadIfNeeded()
            return
        }
        pendingSeekTask?.cancel()
        let verifyAfterWake = needsPostWakePlaybackVerification && hasReloadableSession
        let gen = loadGeneration
        pendingSeekTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard !Task.isCancelled, self.loadGeneration == gen else { return }
            await self.engine.seek(to: Double(targetMs) / 1000.0, exact: exact)
            guard !Task.isCancelled, self.loadGeneration == gen else { return }
            let resume = self.shouldResumeAfterSeek
            self.shouldResumeAfterSeek = false
            self.pendingSeekTask = nil
            if verifyAfterWake,
               self.foregroundReloadTask == nil,
               self.engine.needsForegroundSessionRecovery || self.engine.state == .idle {
                screensaverDebugLog("[ScreensaverDebug][AetherController] post-wake seek detected broken session; reloading at \(targetMs)ms")
                self.pendingReloadSeekTarget = (targetMs, exact)
                self.playbackWasPlayingBeforeBackground = resume || self.diagnosticPlayIntent == "play"
                self.needsForegroundReload = true
                self.startForegroundReloadIfNeeded()
                return
            }
            if resume {
                self.engine.play()
                if verifyAfterWake {
                    self.schedulePostWakePlaybackVerification()
                }
            }
        }
    }

    func setSpeed(_ speed: Float) {
        let applied = min(max(speed, 0.25), engine.maxSupportedRate)
        currentSpeed = applied
        engine.setRate(applied)
    }

    func setAspectMode(_ mode: PlayerAspectMode) {
        currentAspectMode = mode
        if mode != .autoCrop {
            resetPictureAreaScanner(clearFill: true, animated: true)
        }
        switch mode {
        case .fit:
            playerView.transform = .identity
            engine.videoGravity = .resizeAspect
        case .autoCrop:
            playerView.transform = .identity
            engine.videoGravity = .resizeAspect
            if let area = activePictureArea {
                let rect = area.isFullFrame ? nil : area.rect
                engine.setFillPictureArea(rect, animated: true)
                subtitleOverlayState.updateFillPictureArea(rect)
            } else {
                startPictureAreaScanIfNeeded()
            }
        case .fill:
            playerView.transform = .identity
            engine.videoGravity = .resizeAspectFill
        case .zoom:
            engine.videoGravity = .resizeAspect
            playerView.transform = CGAffineTransform(scaleX: 1.15, y: 1.15)
        case .stretch:
            playerView.transform = .identity
            engine.videoGravity = .resize
        }
    }

    func setSubtitleDelay(_ seconds: Double) {
        // Host overlay evaluates cues at sourceTime - delay; use the same clock
        // for prefetching so negative subtitle delays do not miss their cue.
        subtitleDelaySeconds = seconds
        assCoordinator.setSubtitleDelay(seconds)
        secondaryASSCoordinator.setSubtitleDelay(seconds)
        subtitleOverlayState.updateSubtitleDelay(seconds)
        if activeASSTrackID == nil && generatedSubtitleChannel != .primary {
            subtitleTranslationState.update(
                cues: subtitleCues,
                at: engine.clock.sourceTime - subtitleDelaySeconds
            )
        }
    }

    func setAudioDelay(_ seconds: Double) {
        engine.setAudioDelay(seconds)
    }

    func setAudioVolumeGain(dB: Double) {
        // No public Aether amplification API.
        _ = dB
    }

    func currentAudioShaping(dialogue: EnhanceDialogueMode? = nil, reduceLoud: Bool? = nil) -> AudioShaping {
        let activeDialogue = dialogue ?? currentDialogueMode
        let activeReduceLoud = reduceLoud ?? currentReduceLoud
        let loudnessNormalizer = ProfileSettings.current.bool(forKey: SettingsKey.loudnessNormalizer)
        let loudnessPreset = ProfileSettings.current.string(forKey: SettingsKey.loudnessTargetPreset)
        let preserveSubwooferBass = ProfileSettings.current.bool(forKey: SettingsKey.preserveSubwooferBassInStereo)
        let binauralMode = ProfileSettings.current.string(forKey: SettingsKey.binauralAudio)
        let isHeadphoneRoute = PlaybackSystemMonitor.isHeadphoneAudioRouteActive
        let downmixMaxChannels = AudioDownmix.maxChannels(in: ProfileSettings.current)
        return Self.resolvedAudioShaping(
            dialogue: activeDialogue,
            reduceLoud: activeReduceLoud,
            loudnessNormalizer: loudnessNormalizer,
            loudnessPreset: loudnessPreset,
            preserveSubwooferBassInStereo: preserveSubwooferBass,
            binauralMode: binauralMode,
            isHeadphoneRoute: isHeadphoneRoute,
            downmixMaxChannels: downmixMaxChannels,
            isStereoRoute: preserveSubwooferBass && PlaybackSystemMonitor.isStereoAudioRouteActive
        )
    }

    nonisolated static let defaultBinauralMode = "off"

    nonisolated static func resolvedBinauralMode(_ mode: String?) -> String {
        switch mode {
        case "off", "headphones", "always":
            return mode!
        default:
            return defaultBinauralMode
        }
    }

    nonisolated static func isBinauralAudioEnabled(mode: String?, isHeadphoneRoute: Bool) -> Bool {
        switch resolvedBinauralMode(mode) {
        case "always":
            return true
        case "headphones":
            return isHeadphoneRoute
        default:
            return false
        }
    }

    /// The engine ignores a value that is already in force.
    private func reapplyRouteDependentAudioShaping() {
        guard Self.audioShapingDependsOnRoute(
            binauralMode: ProfileSettings.current.string(forKey: SettingsKey.binauralAudio),
            preserveSubwooferBassInStereo: ProfileSettings.current.bool(forKey: SettingsKey.preserveSubwooferBassInStereo)
        ) else { return }
        engine.setAudioShaping(currentAudioShaping())
    }

    nonisolated static func audioShapingDependsOnRoute(
        binauralMode: String?,
        preserveSubwooferBassInStereo: Bool
    ) -> Bool {
        resolvedBinauralMode(binauralMode) == "headphones" || preserveSubwooferBassInStereo
    }

    nonisolated static func resolvedAudioShaping(
        dialogue: EnhanceDialogueMode,
        reduceLoud: Bool,
        loudnessNormalizer: Bool,
        loudnessPreset: String?,
        preserveSubwooferBassInStereo: Bool,
        binauralMode: String?,
        isHeadphoneRoute: Bool,
        downmixMaxChannels: Int? = nil,
        isStereoRoute: Bool
    ) -> AudioShaping {
        let targetLUFS: Double?
        if loudnessNormalizer {
            switch loudnessPreset ?? "standard" {
            case "night": targetLUFS = -20.0
            case "boost": targetLUFS = -16.0
            default: targetLUFS = -24.0
            }
        } else {
            targetLUFS = nil
        }

        let binaural = isBinauralAudioEnabled(mode: binauralMode, isHeadphoneRoute: isHeadphoneRoute)
        // Leave all channels (including rendered Atmos/DTS:X heights) intact so AUSpatialMixer
        // can virtualize them instead of pre-folding to 2.0 via maxChannels = 2.
        // A multichannel route plays the subwoofer channel itself, and a cap there would cost it
        // surround and Atmos.
        let foldsBassIntoStereo = !binaural && preserveSubwooferBassInStereo && isStereoRoute
        let lfeMixDB: Double? = foldsBassIntoStereo ? 0.0 : nil
        // Folding the bass already gives two channels. Otherwise Settings → Audio → Downmix sets
        // the ceiling, when it is on.
        let maxChannels: Int? = binaural ? nil : (foldsBassIntoStereo ? 2 : downmixMaxChannels)

        let dialogueGainDB: Double
        switch dialogue {
        case .off: dialogueGainDB = 0
        case .enhance: dialogueGainDB = 3.0
        case .boost: dialogueGainDB = 6.0
        }
        let compressor: AudioShaping.Compressor? = reduceLoud ? .night : nil

        return AudioShaping(
            maxChannels: maxChannels,
            dialogueGainDB: dialogueGainDB,
            compressor: compressor,
            loudnessTargetLUFS: targetLUFS,
            lfeMixDB: lfeMixDB,
            binaural: binaural
        )
    }

    func setAudioProcessing(dialogue: EnhanceDialogueMode, reduceLoud: Bool) {
        currentDialogueMode = dialogue
        currentReduceLoud = reduceLoud
        let shaping = currentAudioShaping(dialogue: dialogue, reduceLoud: reduceLoud)
        engine.setAudioShaping(shaping)
    }

    func selectAudio(_ trackId: Int) {
        engine.selectAudioTrack(index: trackId)
        mapAudioTracks(engine.audioTracks)
        mapExternalAudioTracks(engine.externalAudioTracks)
    }

    var isSoftwareBackend: Bool {
        engine.playbackBackend == .software
    }

    var currentExternalAudio: ExternalAudioSource? {
        engine.currentExternalAudio
    }

    func attachExternalAudio(_ source: ExternalAudioSource) async throws {
        try await engine.setExternalAudio(source)
        mapAudioTracks(engine.audioTracks)
        mapExternalAudioTracks(engine.externalAudioTracks)
    }

    func detachExternalAudio() async throws {
        try await engine.setExternalAudio(nil)
        mapAudioTracks(engine.audioTracks)
        mapExternalAudioTracks(engine.externalAudioTracks)
    }

    func selectExternalAudioTrack(_ trackId: Int) async throws {
        try await engine.selectExternalAudioTrack(index: trackId)
        mapExternalAudioTracks(engine.externalAudioTracks)
    }

    func setExternalAudioOffset(_ seconds: Double) async throws {
        try await engine.setExternalAudioOffset(seconds)
    }

    func selectSubtitle(_ trackId: Int) {
        if trackId < 0 {
            engine.clearSubtitle()
        } else {
            engine.selectSubtitleTrack(index: trackId)
        }
        mapSubtitleTracks(engine.subtitleTracks)
    }

    func selectSecondarySubtitle(_ trackId: Int) {
        if trackId < 0 {
            engine.clearSecondarySubtitle()
        } else {
            engine.selectSecondarySubtitleTrack(index: trackId)
        }
        mapSubtitleTracks(engine.subtitleTracks)
    }

    func selectDiscTitle(_ id: Int) {
        engine.selectTitle(id: id)
    }

    func addSubtitle(_ subtitle: NuvioSubtitle, select: Bool) {
        guard let url = URL(string: subtitle.url) else {
            onExternalSubtitleLoadFailed?(subtitle.url)
            return
        }
        let lang = subtitle.language
        let track = ExternalSubtitleTrack(
            url: url,
            name: subtitle.label ?? (lang.isEmpty ? nil : lang),
            language: lang.isEmpty ? nil : lang,
            httpHeaders: AetherExternalSubtitleRegistration.headers(
                for: url,
                matching: currentHTTPHeaderSourceURL,
                from: currentHTTPHeaders
            )
        )
        let info = engine.addExternalSubtitleTrack(track)
        externalSubtitleURLsByTrackID[info.id] = subtitle.url
        if select, engine.activeSubtitleTrackIndex != info.id {
            engine.selectSubtitleTrack(index: info.id)
        }
        mapSubtitleTracks(engine.subtitleTracks)
    }

    func addSecondarySubtitle(_ subtitle: NuvioSubtitle, select: Bool) {
        if let existingID = externalSubtitleURLsByTrackID.first(where: { $0.value == subtitle.url })?.key {
            if select, engine.activeSecondarySubtitleTrackIndex != existingID {
                engine.selectSecondarySubtitleTrack(index: existingID)
            }
            mapSubtitleTracks(engine.subtitleTracks)
            return
        }
        guard let url = URL(string: subtitle.url) else {
            onExternalSubtitleLoadFailed?(subtitle.url)
            return
        }
        let lang = subtitle.language
        let track = ExternalSubtitleTrack(
            url: url,
            name: subtitle.label ?? (lang.isEmpty ? nil : lang),
            language: lang.isEmpty ? nil : lang,
            httpHeaders: AetherExternalSubtitleRegistration.headers(
                for: url,
                matching: currentHTTPHeaderSourceURL,
                from: currentHTTPHeaders
            )
        )
        let info = engine.addExternalSubtitleTrack(track)
        externalSubtitleURLsByTrackID[info.id] = subtitle.url
        if select, engine.activeSecondarySubtitleTrackIndex != info.id {
            engine.selectSecondarySubtitleTrack(index: info.id)
        }
        mapSubtitleTracks(engine.subtitleTracks)
    }

    func setGeneratedSubtitleChannel(_ channel: GeneratedSubtitleChannel, cues: [SubtitleCue]) {
        let previous = generatedSubtitleChannel
        generatedSubtitleChannel = channel
        generatedSubtitleCues = cues
        switch channel {
        case .primary:
            subtitleOverlayState.updateCues(cues, appliesDelay: false)
            if previous == .secondary {
                subtitleOverlayState.updateSecondaryCues(secondarySubtitleCues, appliesDelay: true)
            }
        case .secondary:
            subtitleOverlayState.updateSecondaryCues(cues, appliesDelay: false)
            if previous == .primary {
                subtitleOverlayState.updateCues(subtitleCues, appliesDelay: true)
            }
        case .none:
            if previous == .primary {
                subtitleOverlayState.updateCues(subtitleCues, appliesDelay: true)
            } else if previous == .secondary {
                subtitleOverlayState.updateSecondaryCues(secondarySubtitleCues, appliesDelay: true)
            }
        }
        mapSubtitleTracks(engine.subtitleTracks)
    }

    func updateGeneratedSubtitleCues(_ cues: [SubtitleCue]) {
        generatedSubtitleCues = cues
        switch generatedSubtitleChannel {
        case .primary:
            subtitleOverlayState.updateCues(cues, appliesDelay: false)
        case .secondary:
            subtitleOverlayState.updateSecondaryCues(cues, appliesDelay: false)
        case .none:
            break
        }
    }

    func addAudioUrl(_ url: String) {
        // Not supported — dual-URL sessions must use MPV.
        print("[Aether] addAudioUrl ignored (use MPV for separate audio URL): \(URL(string: url).map { AddonTransportUrls.diagnosticDescription(for: $0) } ?? "?")")
    }

    func applySubtitleStyle() {
        guard let dialogueFontScale = activeASSDialogueFontScale else { return }
        assCoordinator.setDialogueFontScale(dialogueFontScale)
        secondaryASSCoordinator.setDialogueFontScale(dialogueFontScale)
    }

    /// Detaches a healthy, running live `AetherEngine` without stopping its transport
    /// so `IPTVLiveView`'s inline preview can adopt it seamlessly when exiting fullscreen.
    func detachForLivePreviewReturn() -> (engine: AetherEngine, url: URL, headers: [String: String], probe: SourceProbe?)? {
        guard let request = activePlaybackRequest,
              request.isLiveStream,
              engine.hasFirstFrameReadyForDisplay,
              engine.errorInfo == nil,
              engine.playbackPhase != .ended else {
            return nil
        }
        let url = request.videoURL
        let headers = currentHTTPHeaders
        let probe = sourceProbe

        onTerminalError = nil
        onFirstFrameReady = nil
        onPlaybackSuspended = nil
        onWillSuspendPlayback = nil
        onDidRestorePlayback = nil
        remoteCommandsAllowed = false
        teardownRemoteCommands()
        NotificationCenter.default.removeObserver(self)
        cancellables.removeAll()
        cancelScrubThumbnailWork()
        thumbnailSourceContext = nil
        seekPreviewLaneHost.reset()
        externalProviderGeneration &+= 1
        externalTrickplayProvider = nil
        contentCanonicalKey = nil
        resetSoftwareFrameExtractor()
        resetPictureAreaScanner(clearFill: true, animated: false)
        isSubtitleLoading = false
        lastRefusedNativeSubtitleOrdinal = nil
        updateRebufferProgress(nil)
        lifecycleReloadToken &+= 1
        needsForegroundReload = false
        playbackWasPlayingBeforeBackground = false
        foregroundReloadTask?.cancel()
        foregroundReloadTask = nil
        pendingSeekTask?.cancel()
        pendingSeekTask = nil
        resetLifecycleWakeState()
        activePlaybackRequest = nil
        artworkLoadTask?.cancel()
        artworkLoadTask = nil
        nowPlayingInfo = [:]
        resetAISubtitleStartupHold()
        isAwaitingEngineLoad = false
        engineLoadInitialPhase = nil
        adoptedLiveGeneration = nil
        loadGeneration += 1
        resetHybridThumbnailState(generation: loadGeneration)
        engine.setNativeSubtitleRendering(false)
        engine.pictureInPictureActive = false
        secondarySubtitleCues = []
        generatedSubtitleChannel = .none
        generatedSubtitleCues = []
        activeASSTrackID = nil
        activeASSHeader = nil
        activeSecondaryASSTrackID = nil
        activeSecondaryASSHeader = nil
        assCoordinator.deactivate()
        secondaryASSCoordinator.deactivate()
        subtitleOverlayState.reset()
        subtitleTranslationState.reset()
        engine.ownsVideoNowPlayingSession = false
        engine.videoGravity = .resizeAspectFill
        engine.unbind(view: playerView)
        if engine.state != .playing {
            engine.play()
        }
        sourceProbe = nil
        currentHTTPHeaders = [:]
        currentHTTPHeaderSourceURL = nil
        return (engine, url, headers, probe)
    }

    func destroyPlayer() {
        stopAdaptiveVODBufferMonitor()
        remoteCommandsAllowed = false
        teardownRemoteCommands()
        cancelScrubThumbnailWork()
        thumbnailSourceContext = nil
        seekPreviewLaneHost.reset()
        externalProviderGeneration &+= 1
        externalTrickplayProvider = nil
        if let key = contentCanonicalKey {
            let durationSec = Double(durationMs) / 1000.0
            Task.detached(priority: .utility) {
                await TrickplayUploader.shared.uploadIfEligible(canonicalKey: key, duration: durationSec)
            }
        }
        contentCanonicalKey = nil
        resetSoftwareFrameExtractor()
        resetPictureAreaScanner(clearFill: true, animated: false)
        isSubtitleLoading = false
        lastRefusedNativeSubtitleOrdinal = nil
        updateRebufferProgress(nil)
        lifecycleReloadToken &+= 1
        needsForegroundReload = false
        playbackWasPlayingBeforeBackground = false
        foregroundReloadTask?.cancel()
        foregroundReloadTask = nil
        resetLifecycleWakeState()
        activePlaybackRequest = nil
        artworkLoadTask?.cancel()
        artworkLoadTask = nil
        nowPlayingInfo = [:]
        resetAISubtitleStartupHold()
        isAwaitingEngineLoad = false
        engineLoadInitialPhase = nil
        adoptedLiveGeneration = nil
        loadGeneration += 1
        resetHybridThumbnailState(generation: loadGeneration)
        engine.setNativeSubtitleRendering(false)
        engine.pictureInPictureActive = false
        // Stop audio/video transport immediately without blocking view dismissal for synchronous display criteria handshake
        engine.stop(resetDisplayCriteria: false)
        let retainedEngine = engine
        DispatchQueue.main.async {
            retainedEngine.stop(resetDisplayCriteria: true)
        }
        subtitleCues = []
        secondarySubtitleCues = []
        generatedSubtitleChannel = .none
        generatedSubtitleCues = []
        activeASSTrackID = nil
        activeASSHeader = nil
        activeSecondaryASSTrackID = nil
        activeSecondaryASSHeader = nil
        assCoordinator.deactivate()
        secondaryASSCoordinator.deactivate()
        subtitleOverlayState.reset()
        subtitleTranslationState.reset()
        audioTracks = []
        externalAudioTracks = []
        subtitleTracks = []
        isPlayerLoading = false
        isPlayerPlaying = false
        isPlayerEnded = false
        hasCoherentTimeSample = false
        lastKnownPositionMs = 0
        lastKnownDurationMs = 0
        lastKnownSourceTimeSeconds = 0
        sourceTimeSeconds = 0
        positionMs = 0
        durationMs = 0
        bufferedMs = 0
        videoFrameSize = .zero
        externalSubtitleURLsByTrackID = [:]
        currentHTTPHeaders = [:]
        currentHTTPHeaderSourceURL = nil
        currentErrorMessage = ""
        didReportTerminalError = false
        sourceProbe = nil
    }

    nonisolated private static func dynamicRangeLabel(_ format: VideoFormat, dolbyVisionProfile: Int?, compatID: Int? = nil) -> String {
        switch format {
        case .sdr: return "SDR"
        case .hdr10: return "HDR10/PQ"
        case .hdr10Plus: return "HDR10+"
        case .hlg: return "HLG"
        case .dolbyVision:
            if let p = dolbyVisionProfile {
                if p == 8, let c = compatID {
                    return "Dolby Vision P8.\(c)"
                }
                return "Dolby Vision P\(p)"
            }
            return "Dolby Vision"
        }
    }

    nonisolated static func formattedDynamicRangeState(
        _ state: VideoDynamicRangeState,
        sourceFormat: VideoFormat,
        dolbyVisionProfile: Int?,
        compatID: Int? = nil
    ) -> (sourceLabel: String, range: String) {
        let sourceLabel = dynamicRangeLabel(
            sourceFormat,
            dolbyVisionProfile: dolbyVisionProfile,
            compatID: compatID
        )
        let routeFormat = state.videoFormat
        let outputLabel = dynamicRangeLabel(routeFormat, dolbyVisionProfile: nil)
        let baseRange = sourceFormat == routeFormat
            ? sourceLabel
            : "\(sourceLabel) → \(outputLabel)"
        switch state {
        case .confirmed:
            return (sourceLabel, baseRange)
        case .unconfirmedSent:
            return (sourceLabel, "\(baseRange) (unconfirmed)")
        }
    }

    nonisolated static func sceneDynamicRangeLabel(
        _ state: VideoDynamicRangeState,
        isDolbyVisionSource: Bool
    ) -> String {
        let base: String
        switch state.videoFormat {
        case .hdr10Plus:
            base = isDolbyVisionSource ? "Dolby Vision → HDR10+" : "HDR10+"
        case .hdr10:
            base = isDolbyVisionSource ? "Dolby Vision → HDR10" : "HDR10"
        case .hlg:
            base = isDolbyVisionSource ? "Dolby Vision → HLG" : "HLG"
        case .sdr:
            base = isDolbyVisionSource ? "Dolby Vision → SDR" : "SDR"
        case .dolbyVision:
            base = "Dolby Vision"
        }
        switch state {
        case .confirmed:
            return base
        case .unconfirmedSent:
            return "\(base) (Unconfirmed)"
        }
    }

    private static func codecLabel(_ codec: String?) -> String {
        switch (codec ?? "").lowercased() {
        case "hevc", "h265": return "HEVC"
        case "h264", "avc": return "H.264"
        case "av1", "av01": return "AV1"
        case "vp9": return "VP9"
        case "mpeg2video": return "MPEG-2"
        case "": return "Unknown"
        case let value: return value.uppercased()
        }
    }

    func refreshPlaybackState() {
        if isAwaitingEngineLoad {
            if engine.playbackPhase != engineLoadInitialPhase {
                isAwaitingEngineLoad = false
                engineLoadInitialPhase = nil
            } else {
                isPlayerLoading = true
                isPlayerPlaying = false
                isPlayerEnded = false
                isAtEndOfFile = false
                hasCoherentTimeSample = false
                positionMs = 0
                durationMs = 0
                bufferedMs = 0
                sourceTimeSeconds = 0
                appendDiagnosticStateSampleIfDue()
                return
            }
        }
        refreshClock()
        mapAudioTracks(engine.audioTracks)
        mapExternalAudioTracks(engine.externalAudioTracks)
        mapSubtitleTracks(engine.subtitleTracks)
        applyPhase(engine.playbackPhase, engineIsBuffering: engine.isBuffering)
        appendDiagnosticStateSampleIfDue()
        #if os(tvOS) || os(iOS)
        configureRemoteCommandsIfNeeded()
        #endif
    }

    private func appendDiagnosticStateSampleIfDue() {
        let uptime = ProcessInfo.processInfo.systemUptime
        guard uptime - lastDiagnosticSnapshotUptime >= 5 else { return }
        lastDiagnosticSnapshotUptime = uptime

        let state: String
        if isPlayerLoading {
            state = "loading"
        } else if isPlayerEnded {
            state = "ended"
        } else if isPlayerPlaying {
            state = "playing"
        } else {
            state = "paused"
        }
        let phaseLabel: String
        switch engine.playbackPhase {
        case .idle: phaseLabel = "idle"
        case .loading: phaseLabel = "loading"
        case .playing: phaseLabel = "playing"
        case .paused: phaseLabel = "paused"
        case .seeking: phaseLabel = "seeking"
        case .rebuffering: phaseLabel = "rebuffering"
        case .stalled(let reconnecting): phaseLabel = "stalled(reconnecting=\(reconnecting))"
        case .ended: phaseLabel = "ended"
        case .error: phaseLabel = "error"
        }
        let telemetry = engine.liveTelemetry
        let consumerBytes = telemetry?.networkTransferredBytes.map(String.init) ?? "unknown"
        let demuxerInput = isLocalPlaybackCache
            ? "hybrid-cache-loopback"
            : (isRemoteStream ? "direct-remote-source" : "local-or-custom-source")
        let message = "state=\(state) phase=\(phaseLabel) intent=\(diagnosticPlayIntent) "
            + "positionMs=\(positionMs) bufferedMs=\(bufferedMs) "
            + "demuxerInput=\(demuxerInput) demuxerReadBytes=\(telemetry?.demuxerBytesFetched ?? 0) "
            + "consumerReadBytes=\(consumerBytes) localHLSServerBytesSent=\(telemetry?.serverBytesSentLifetime ?? 0) "
            + "producerRestarts=\(telemetry?.producerRestartCount ?? 0) cacheBytes=\(telemetry?.cachedBytes ?? 0)"
        PlaybackDiagnosticLogStore.shared.append(source: "AetherState", message: message)
        publishDiagnosticsSnapshot(phaseLabel: phaseLabel)
    }

    private func publishDiagnosticsSnapshot(
        phaseLabel: String? = nil,
        errorSummary: String? = nil
    ) {
        let resolvedPhase: String
        if let phaseLabel {
            resolvedPhase = phaseLabel
        } else {
            switch engine.playbackPhase {
            case .idle: resolvedPhase = "idle"
            case .loading: resolvedPhase = "loading"
            case .playing: resolvedPhase = "playing"
            case .paused: resolvedPhase = "paused"
            case .seeking: resolvedPhase = "seeking"
            case .rebuffering: resolvedPhase = "rebuffering"
            case .stalled(let reconnecting): resolvedPhase = "stalled(reconnecting=\(reconnecting))"
            case .ended: resolvedPhase = "ended"
            case .error: resolvedPhase = "error"
            }
        }
        let telemetry = engine.liveTelemetry
        let width = Int(engine.sourceVideoWidth > 0 ? engine.sourceVideoWidth : sourceProbe?.videoWidth ?? 0)
        let height = Int(engine.sourceVideoHeight > 0 ? engine.sourceVideoHeight : sourceProbe?.videoHeight ?? 0)
        let resolution = (width > 0 && height > 0) ? "\(width)x\(height)" : nil
        let videoCodec = engine.sourceVideoCodecName ?? sourceProbe?.videoCodecName
        let selectedSourceAudio = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex })
            ?? engine.audioTracks.first
        let bufferedAhead: Double?
        if bufferedMs > positionMs {
            bufferedAhead = Double(bufferedMs - positionMs) / 1000.0
        } else if let fwd = telemetry?.forwardBufferSeconds, fwd >= 0 {
            bufferedAhead = fwd
        } else {
            bufferedAhead = nil
        }
        let decoder: String
        if let active = engine.activeVideoDecoder, !active.isEmpty {
            decoder = active
        } else if engine.playbackBackend == .native {
            decoder = "videotoolbox"
        } else {
            decoder = engine.playbackBackend.rawValue
        }
        let hdrFormat = Self.dynamicRangeLabel(
            engine.sourceVideoFormat,
            dolbyVisionProfile: engine.sourceDVProfile ?? sourceProbe?.dvProfile,
            compatID: engine.sourceDVBLCompatID
        )
        let summaryError = errorSummary ?? (currentErrorMessage.isEmpty ? nil : currentErrorMessage)
        PlaybackDiagnosticsSnapshotStore.shared.updateSession(
            PlaybackDiagnosticSessionSnapshot(
                updatedAt: Date(),
                engine: "aether",
                route: engine.videoRoute.rawValue,
                isLive: !engine.isConfirmedVODPlaylist && (engine.isLive || activePlaybackRequest?.isLiveStream == true),
                transportPreference: nil,
                playbackPhase: resolvedPhase,
                videoCodec: videoCodec,
                audioCodec: selectedSourceAudio?.codec,
                resolution: resolution,
                frameRate: engine.sourceVideoFrameRate ?? sourceProbe?.videoFrameRate,
                hdrFormat: hdrFormat,
                decoder: decoder,
                positionSeconds: Double(positionMs) / 1000.0,
                durationSeconds: durationMs > 0 ? Double(durationMs) / 1000.0 : nil,
                bufferedAheadSeconds: bufferedAhead,
                isBuffering: engine.isBuffering,
                stallCount: telemetry?.producerRestartCount,
                droppedFrames: telemetry?.droppedFrameCount,
                lastErrorSummary: summaryError
            )
        )
    }

    #if os(tvOS) || os(iOS)
    private var didConfigureRemoteCommands = false
    private var remoteCommandsAllowed = true
    private var remoteCommandCenter: MPRemoteCommandCenter?
    private let remoteCommandTargets = PlayerRemoteCommandTargets()
    private var watchPartyRemoteIntent: (@MainActor (PlayerRemoteIntent) -> Bool)?
    private var watchPartyPiPIntent: (@MainActor (PlayerRemoteIntent, @escaping @MainActor () -> Void, @escaping @MainActor () -> Void) -> Void)?
    var isWatchPartyControlled: Bool { watchPartyRemoteIntent != nil }
    var canUseWatchPartySoftwarePiP: Bool {
        isWatchPartyControlled && watchPartyPiPIntent != nil && remoteCommandsAllowed
            && engine.nativePlayerLayer == nil && engine.softwarePiPSource != nil
    }

    func setWatchPartyPiPIntent(_ handler: (@MainActor (PlayerRemoteIntent, @escaping @MainActor () -> Void, @escaping @MainActor () -> Void) -> Void)?) {
        watchPartyPiPIntent = handler
    }

    func performWatchPartyPiPIntent(_ intent: PlayerRemoteIntent, onApplied: @escaping @MainActor () -> Void = {},
                                   completion: @escaping @MainActor () -> Void) {
        guard canUseWatchPartySoftwarePiP, let handler = watchPartyPiPIntent else { completion(); return }
        handler(intent, onApplied, completion)
    }

    func setWatchPartyRemoteIntent(_ handler: (@MainActor (PlayerRemoteIntent) -> Bool)?) {
        let rebind = didConfigureRemoteCommands
        if rebind { teardownRemoteCommands() }
        watchPartyRemoteIntent = handler
        if rebind { configureRemoteCommandsIfNeeded() }
    }

    func stopWatchPartyRemoteCommands() {
        watchPartyPiPIntent = nil
        watchPartyRemoteIntent = { _ in false }
        remoteCommandsAllowed = false
        teardownRemoteCommands()
    }

    private func configureRemoteCommandsIfNeeded() {
        guard remoteCommandsAllowed else { return }
        let sessionCenter = engine.videoNowPlayingSession?.remoteCommandCenter
        if didConfigureRemoteCommands, remoteCommandCenter === sessionCenter { return }
        teardownRemoteCommands()
        didConfigureRemoteCommands = true
        remoteCommandCenter = sessionCenter

        let sharedCenter = MPRemoteCommandCenter.shared()
        installRemoteCommands(sharedCenter)
        if let sessionCenter, sessionCenter !== sharedCenter {
            installRemoteCommands(sessionCenter)
        }
    }

    private func installRemoteCommands(_ center: MPRemoteCommandCenter) {
        let isSharedRemoteCommandCenter = center === MPRemoteCommandCenter.shared()
        let action: @MainActor @Sendable (PlayerRemoteIntent) -> Void = { [weak self] intent in
            guard let self else { return }
            let resolvedIntent = intent.resolvingPauseAsPlay(self.engine.pauseCommandMeansPlay)
            let resolutionTrace = intent == resolvedIntent ? "" : " resolvedIntent=\(resolvedIntent)"
            transportTrace("source=MPRemoteCommand action intent=\(intent)\(resolutionTrace) center=\(isSharedRemoteCommandCenter ? "shared" : "session") state=\(self.engine.state) watchParty=\(self.watchPartyRemoteIntent != nil)")
            if let handler = self.watchPartyRemoteIntent { _ = handler(resolvedIntent); return }
            if case .toggle = resolvedIntent {
                switch self.engine.state {
                case .loading, .playing, .paused, .seeking: break
                case .idle, .ended, .error: return
                }
            }
            guard let intent = resolvedIntent.localIntent(positionMs: self.positionMs, isPlaying: self.isTransportPlaying) else { return }
            switch intent {
            case .play: self.playPlayback()
            case .pause: self.pausePlayback()
            case .seek(let position): self.seekToMs(position)
            default: break
            }
        }
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [10]
        remoteCommandTargets.retainRemoval { [weak center] in
            guard let center else { return }
            center.playCommand.isEnabled = false
            center.pauseCommand.isEnabled = false
            center.togglePlayPauseCommand.isEnabled = false
            center.changePlaybackPositionCommand.isEnabled = false
            center.skipForwardCommand.isEnabled = false
            center.skipBackwardCommand.isEnabled = false
        }
        remoteCommandTargets.add(center.playCommand, intent: .play, action: action)
        remoteCommandTargets.add(center.pauseCommand, intent: .pause, action: action)
        remoteCommandTargets.add(center.togglePlayPauseCommand, intent: .toggle, action: action)
        remoteCommandTargets.add(center.changePlaybackPositionCommand, resolve: { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent, event.positionTime.isFinite else { return nil }
            return .position(event.positionTime)
        }, action: action)
        remoteCommandTargets.add(center.skipForwardCommand, resolve: { event in
            guard let event = event as? MPSkipIntervalCommandEvent else { return nil }
            return PlayerRemoteIntent.skipInterval(event.interval, isForward: true)
        }, action: action)
        remoteCommandTargets.add(center.skipBackwardCommand, resolve: { event in
            guard let event = event as? MPSkipIntervalCommandEvent else { return nil }
            return PlayerRemoteIntent.skipInterval(event.interval, isForward: false)
        }, action: action)
    }

    private func teardownRemoteCommands() {
        remoteCommandTargets.stop()
        remoteCommandCenter = nil
        didConfigureRemoteCommands = false
    }
    #endif

    /// Snapshot for coordinator handoff.
    func coherentSourceTimeSeconds() -> Double {
        if hasCoherentTimeSample {
            return sourceTimeSeconds
        }
        return lastKnownSourceTimeSeconds
    }

    /// Resolves the upscaling flags from the user's selected mode and content type.
    /// In Auto (`"smart"`), animation uses Anime4K while non-anime gets MetalFX below 1080p and Lanczos-3 at 1080p.
    /// Free space the engine keeps on its volume before each segment write.
    ///
    /// The engine fails the write, and with it the session, when the volume has less than this
    /// plus the write and nothing behind the playhead is left to evict. On tvOS it measures
    /// `volumeAvailableCapacity`, which leaves out everything the system could still purge, so
    /// an Apple TV that is merely full of other apps' caches reads low. 2 GiB of that was easy
    /// to miss; this is enough to keep a nearly full volume from being filled.
    nonisolated static let sessionCacheFreeReserveBytes = 512 * 1024 * 1024

    /// Size the session cache for the requested forward window. The cache can also retain history,
    /// while Aether counts only forward bytes when throttling production and always allows its scaled minimum lead.
    ///
    /// Hybrid budgets use 4 s reference segments at 20 MiB/s (~168 Mbit/s with headroom), so the
    /// standard 40 s window can ask for 800 MiB even when Fast VOD's finer cuts are auto-scaled by
    /// Aether. The conservative 16 s window stays on the engine's 384 MiB default. Direct streams
    /// retain their existing per-segment budget. Session data is mapped from disk, not retained as
    /// memory; Aether also clamps the requested budget to a quarter of available free space.
    nonisolated static func resolvedSessionCacheByteBudget(
        forwardBufferSegments: Int,
        isBackedByHybridDiskCache: Bool = false
    ) -> Int? {
        let mebibyte = 1024 * 1024
        let ceiling = 1024 * mebibyte
        if isBackedByHybridDiskCache {
            let engineDefaultBudget = 384 * mebibyte
            let bytesPerReferenceSegment = 4 * 20 * mebibyte
            let requestedBudget = forwardBufferSegments * bytesPerReferenceSegment
            guard requestedBudget > engineDefaultBudget else { return nil }
            return min(requestedBudget, ceiling)
        }

        guard forwardBufferSegments > 10 else { return nil }
        let bytesPerSegment = 40 * mebibyte
        return min(forwardBufferSegments * bytesPerSegment, ceiling)
    }

    nonisolated static func usesHeldSourceConnection(
        isLocalPlaybackCache: Bool,
        isRemote: Bool,
        isUsenetStream: Bool,
        isTorrentStream: Bool = false
    ) -> Bool {
        (!isLocalPlaybackCache && isRemote) || isUsenetStream || isTorrentStream
    }

    nonisolated static func shouldShareSourceBytes(
        isLive: Bool,
        isRemoteHLS: Bool,
        isLocalPlaybackCache: Bool
    ) -> Bool {
        !isLive && !isRemoteHLS && !isLocalPlaybackCache
    }

    /// Upscaling stays enabled by default; users can opt out in Settings.
    nonisolated static let defaultUpscalingEnabled = true
    nonisolated static let defaultProgressiveDeinterlacingEnabled = true
    nonisolated static let defaultFastVODStartEnabled = true

    nonisolated static func isProgressiveDeinterlacingEnabled(
        storedValue: Bool? = ProfileSettings.current.object(forKey: SettingsKey.progressiveDeinterlacing) as? Bool
    ) -> Bool {
        storedValue ?? defaultProgressiveDeinterlacingEnabled
    }

    nonisolated static func isFastVODStartEnabled(
        storedValue: Bool? = ProfileSettings.current.object(forKey: SettingsKey.fastVODStart) as? Bool
    ) -> Bool {
        storedValue ?? defaultFastVODStartEnabled
    }

    nonisolated static func resolvedBitstreamPassthroughCodecs(
        choice: String?
    ) -> Set<BitstreamCodec> {
        switch choice?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "compressed":
            return BitstreamCodec.compressed
        case "dtshd":
            return BitstreamCodec.compressed.union([.dtsHD])
        case "truehd":
            return BitstreamCodec.compressed.union([.trueHD])
        case "lossless":
            return BitstreamCodec.compressed.union(BitstreamCodec.lossless)
        default:
            return []
        }
    }

    nonisolated static func resolvedBitstreamDTSHDHighBitRate(
        codecs: Set<BitstreamCodec>,
        storedValue: Bool?
    ) -> Bool {
        // 8-channel HBR only applies when 8-channel passthrough (Lossless) is active;
        // the DTS-HD + Compressed (No TrueHD) preset targets 2-channel-only sinks.
        guard codecs.contains(.dtsHD), codecs.contains(.trueHD) else { return false }
        return storedValue ?? false
    }

    nonisolated static func resolvedBitstreamDecodeDTSX(
        codecs: Set<BitstreamCodec>,
        storedValue: Bool?
    ) -> Bool {
        guard !codecs.isEmpty else { return false }
        return storedValue ?? false
    }

    nonisolated static func resolvedBitstreamPassthrough(
        choice: String?
    ) -> (standard: Bool, lossless: Bool) {
        let codecs = resolvedBitstreamPassthroughCodecs(choice: choice)
        return (
            standard: !codecs.isEmpty,
            lossless: !codecs.isDisjoint(with: BitstreamCodec.lossless)
        )
    }

    nonisolated static func resolvedFastVODStartOptions(
        enabled: Bool,
        isLive: Bool,
        sequentialOrigin: Bool
    ) -> (
        sourceTailPrefetchBytes: Int?,
        boundsResumedHeadFetch: Bool,
        vodSegmentDuration: Double?,
        vodStartsPromptly: Bool
    ) {
        guard enabled, !isLive else {
            return (nil, false, nil, false)
        }
        return (
            sourceTailPrefetchBytes: sequentialOrigin ? nil : 512 * 1024,
            boundsResumedHeadFetch: true,
            vodSegmentDuration: 2.0,
            vodStartsPromptly: true
        )
    }

    nonisolated static func resolvedUpscaleConfiguration(
        choice: String?,
        lowResEnabled: Bool,
        isAnime: Bool
    ) -> (upscalesLowResolutionVideo: Bool, scaler: UpscaleScaler, upscalesFullHDVideo: Bool) {
        let normalized = choice ?? "smart"
        let upscalesLowRes = lowResEnabled && normalized != "off"
        let scaler: UpscaleScaler
        switch normalized {
        case "lineArt":
            scaler = .lineArt
        case "automatic":
            scaler = .automatic
        default:
            scaler = isAnime ? .lineArt : .automatic
        }
        let upscalesFullHD = upscalesLowRes && normalized == "smart"
        return (upscalesLowRes, scaler, upscalesFullHD)
    }

    /// Resolves AetherEngine's optional EWA Lanczos upscaling settings from the stored preference.
    nonisolated static func resolvedEWALanczosSettings(choice: String?) -> EWALanczosSettings? {
        guard let trimmed = choice?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        switch trimmed {
        case "ewaLanczos":
            return EWALanczosSettings(filter: .ewaLanczos)
        case "ewaLanczosSharp":
            return EWALanczosSettings(filter: .ewaLanczosSharp)
        case "ewaLanczos4Sharpest":
            return EWALanczosSettings(filter: .ewaLanczos4Sharpest)
        default:
            return nil
        }
    }

    /// Resolves AetherEngine's Anime4K line-art mode and network size from stored preferences.
    nonisolated static func resolvedLineArtSettings(
        modeChoice: String?,
        sizeChoice: String?
    ) -> LineArtSettings {
        let mode: LineArtSettings.Mode
        switch modeChoice?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "restoreSoft":
            mode = .restoreSoft
        case "denoise":
            mode = .denoise
        case "upscaleOnly":
            mode = .upscaleOnly
        default:
            mode = .restore
        }
        let size: LineArtSettings.Size
        switch sizeChoice?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "medium":
            size = .medium
        case "large":
            size = .large
        default:
            size = .small
        }
        return LineArtSettings(mode: mode, size: size)
    }

    /// Inline live previews and multiview tiles keep upscaling off; skip zero-reconnect
    /// handoff when entering fullscreen on a stream that configured upscaling can process
    /// so `load()` can build the upscale stage.
    static func shouldBypassLivePreviewHandoffForUpscale(
        engine: AetherEngine,
        request: PlaybackLoadRequest,
        choice: String? = ProfileSettings.current.string(forKey: SettingsKey.upscaleScaler),
        lowResEnabled: Bool = (ProfileSettings.current.object(forKey: SettingsKey.lowResUpscaling) as? Bool)
            ?? defaultUpscalingEnabled
    ) -> Bool {
        let config = resolvedUpscaleConfiguration(
            choice: choice,
            lowResEnabled: lowResEnabled,
            isAnime: request.isAnime
        )
        return shouldBypassLivePreviewHandoffForUpscale(
            config: config,
            hasActiveUpscale: engine.activeUpscale != nil,
            sourceVideoFormat: engine.sourceVideoFormat,
            sourceDVProfile: engine.sourceDVProfile,
            sourceWidth: Int(engine.sourceVideoWidth),
            sourceHeight: Int(engine.sourceVideoHeight)
        )
    }

    nonisolated static func shouldBypassLivePreviewHandoffForUpscale(
        config: (upscalesLowResolutionVideo: Bool, scaler: UpscaleScaler, upscalesFullHDVideo: Bool),
        hasActiveUpscale: Bool,
        sourceVideoFormat: VideoFormat,
        sourceDVProfile: Int?,
        sourceWidth: Int,
        sourceHeight: Int
    ) -> Bool {
        guard config.upscalesLowResolutionVideo || config.upscalesFullHDVideo else { return false }
        guard !hasActiveUpscale else { return false }
        guard sourceVideoFormat == .sdr, sourceDVProfile == nil else { return false }
        guard sourceWidth > 0, sourceHeight > 0 else { return false }
        if sourceWidth > 1920 || sourceHeight > 1080 { return false }
        if config.scaler == .automatic && !config.upscalesFullHDVideo
            && (sourceWidth >= 1920 || sourceHeight >= 1080) {
            return false
        }
        return true
    }

    nonisolated static func upscaleSummary(
        _ status: UpscaleStatus?,
        holdsSoftwarePath: Bool = false
    ) -> String? {
        guard let status else { return nil }
        return formatUpscaleSummary(
            scaler: status.scaler,
            ewaLanczos: status.ewaLanczos,
            mlScale: status.mlScale,
            sourceSize: status.sourceSize,
            targetSize: status.targetSize,
            degraded: status.degraded,
            disabledReason: status.disabledReason,
            holdsSoftwarePath: holdsSoftwarePath
        )
    }

    nonisolated static func formatUpscaleSummary(
        scaler: UpscaleScaler,
        ewaLanczos: EWALanczosSettings? = nil,
        mlScale: Float?,
        sourceSize: CGSize,
        targetSize: CGSize,
        degraded: Bool,
        disabledReason: String?,
        holdsSoftwarePath: Bool = false
    ) -> String {
        if let disabledReason, !disabledReason.isEmpty {
            return "Disabled (\(disabledReason))"
        }
        let scalerName: String
        switch scaler {
        case .lineArt:
            scalerName = "Anime4K"
        case .lanczos:
            switch ewaLanczos?.filter {
            case .ewaLanczos:
                scalerName = "EWA Lanczos"
            case .ewaLanczosSharp:
                scalerName = "EWA Lanczos Sharp"
            case .ewaLanczos4Sharpest:
                scalerName = "EWA Lanczos 4 Sharpest"
            case nil:
                scalerName = "Lanczos-3"
            }
        case .automatic:
            scalerName = mlScale != nil ? "VT Super Res + MetalFX" : "MetalFX"
        }
        let fallbackSuffix = degraded ? " (Fallback)" : ""
        let routeSuffix = holdsSoftwarePath ? " · SW Path" : ""
        let srcW = Int(sourceSize.width)
        let srcH = Int(sourceSize.height)
        let dstW = Int(targetSize.width)
        let dstH = Int(targetSize.height)
        if srcW > 0, srcH > 0, dstW > 0, dstH > 0 {
            return "\(scalerName)\(fallbackSuffix) · \(srcW)×\(srcH) → \(dstW)×\(dstH)\(routeSuffix)"
        }
        return "\(scalerName)\(fallbackSuffix)\(routeSuffix)"
    }

    nonisolated static var supportsHDR10ToneMapping: Bool {
        if #available(tvOS 26.0, *) { return true }
        return false
    }

    /// Resolves AetherEngine's opt-in BT.2390 HDR10 tone-mapping target peak from the stored preference.
    nonisolated static func resolvedVideoProcessingOptions(
        choice: String?,
        isSupported: Bool = supportsHDR10ToneMapping
    ) -> VideoProcessingOptions? {
        guard isSupported,
              let raw = choice?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.caseInsensitiveCompare("off") != .orderedSame,
              let targetPeakNits = Double(raw),
              targetPeakNits.isFinite,
              (100.0...4_000.0).contains(targetPeakNits) else {
            return nil
        }
        return VideoProcessingOptions(targetPeakNits: targetPeakNits)
    }

    nonisolated static func videoProcessingSummary(
        _ status: VideoProcessingStatus?,
        skipReason: String? = nil,
        configuredTargetNits: Double? = nil,
        isPlainHDR10Source: Bool = false
    ) -> String? {
        if let status {
            return formatVideoProcessingSummary(
                stages: status.stages,
                sourcePeakNits: status.sourcePeakNits,
                sourcePeak: status.sourcePeak,
                targetPeakNits: status.targetPeakNits,
                disabledReason: status.disabledReason
            )
        }
        if let skipReason, !skipReason.isEmpty {
            if let configuredTargetNits, configuredTargetNits > 0 {
                return "Skipped (\(skipReason)) · target \(Int(configuredTargetNits.rounded())) nits"
            }
            return "Skipped (\(skipReason))"
        }
        if isPlainHDR10Source {
            return configuredTargetNits == nil ? "Off" : nil
        }
        return nil
    }

    nonisolated static func formatVideoProcessingSummary(
        stages: [VideoProcessingStage],
        sourcePeakNits: Double,
        sourcePeak: ToneMapSourcePeak,
        targetPeakNits: Double,
        disabledReason: String?
    ) -> String {
        if let disabledReason, !disabledReason.isEmpty {
            return "Disabled (\(disabledReason))"
        }
        let stageLabel = stages.contains(.toneMap) ? "BT.2390" : "Processed"
        let sourceNits = Int(sourcePeakNits.rounded())
        let targetNits = Int(targetPeakNits.rounded())
        if sourceNits > 0, targetNits > 0 {
            return "\(stageLabel) · \(sourceNits) → \(targetNits) nits (\(sourcePeak.rawValue))"
        }
        return stageLabel
    }

    struct DolbyVisionOnHDR10Configuration: Equatable {
        let dolbyVisionHandling: DolbyVisionHandling
        let forceDolbyVisionOnNonDVDisplay: Bool
        let preferHDR10PlusOverForcedDolbyVision: Bool
    }

    private func systemMatchContentEnabled() -> Bool? {
        let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let candidateWindow = view.window
            ?? windowScenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)
            ?? windowScenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? windowScenes.flatMap(\.windows).first
        guard let window = candidateWindow,
              window.responds(to: NSSelectorFromString("avDisplayManager")) else {
            return nil
        }
        _ = Self.avKitLinkAnchor
        return window.avDisplayManager.isDisplayCriteriaMatchingEnabled
    }

    nonisolated static func resolvedMatchContentEnabled(
        systemMatchContent: Bool?,
        fallback: Bool = true
    ) -> Bool {
        systemMatchContent ?? fallback
    }

    nonisolated static func resolvedFoldsDolbyVisionFEL(_ storedValue: Bool?) -> Bool {
        storedValue ?? true
    }

    /// Resolves Dolby Vision handling and AetherEngine's forced Profile 5 route on HDR10-only panels.
    /// Defaults to "hdr10PlusFirst" (matching Sodalite on tvOS) so non-DV panels receive DV RPU mapping
    /// unless the stream carries native HDR10+ (ST 2094-40) metadata.
    nonisolated static func resolvedDolbyVisionOnHDR10Configuration(
        mode: String?,
        panelPresentsDolbyVision: Bool,
        isLive: Bool,
        isRemoteHLS: Bool,
        sourceSupportsHDR10PlusPreflight: Bool,
        profile7HDR10BaseLayer: Bool = false
    ) -> DolbyVisionOnHDR10Configuration {
        let profile7Handling: DolbyVisionHandling = profile7HDR10BaseLayer ? .baseLayerOnlyForProfile7 : .automatic
        guard !panelPresentsDolbyVision else {
            return DolbyVisionOnHDR10Configuration(
                dolbyVisionHandling: profile7Handling,
                forceDolbyVisionOnNonDVDisplay: false,
                preferHDR10PlusOverForcedDolbyVision: false
            )
        }
        let normalized = mode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "hdr10plusfirst"
        switch normalized {
        case "on":
            return DolbyVisionOnHDR10Configuration(
                dolbyVisionHandling: profile7Handling,
                forceDolbyVisionOnNonDVDisplay: true,
                preferHDR10PlusOverForcedDolbyVision: false
            )
        case "off":
            let prefersHDR10PlusBaseLayer = !isLive && !isRemoteHLS && sourceSupportsHDR10PlusPreflight
            return DolbyVisionOnHDR10Configuration(
                dolbyVisionHandling: prefersHDR10PlusBaseLayer ? .hdr10BaseLayerOnly : profile7Handling,
                forceDolbyVisionOnNonDVDisplay: false,
                preferHDR10PlusOverForcedDolbyVision: false
            )
        default:
            return DolbyVisionOnHDR10Configuration(
                dolbyVisionHandling: profile7Handling,
                forceDolbyVisionOnNonDVDisplay: true,
                preferHDR10PlusOverForcedDolbyVision: true
            )
        }
    }

    /// Routes live HLS streams through AetherEngine's managed HLS ingest (`HLSLiveIngestReader`)
    /// so HD/FHD (H.264) and HEVC channels share identical single-connection budgeting and
    /// automatic redirected-playlist renewal through the original portal entry. Non-TS live HLS
    /// (fMP4 / SAMPLE-AES) falls back to `nativeRemoteHLS` inside AetherEngine.
    nonisolated static func shouldUseNativeRemoteHLS(
        isRemoteHLS: Bool,
        isLive: Bool,
        isTrailer: Bool
    ) -> Bool {
        guard isRemoteHLS else { return false }
        if isTrailer { return true }
        return !isLive
    }

    // MARK: - Auto Crop (PictureAreaScanner)

    private func resetPictureAreaScanner(clearFill: Bool, animated: Bool) {
        pictureAreaTask?.cancel()
        pictureAreaTask = nil
        let extractor = pictureAreaExtractor
        pictureAreaExtractor = nil
        pictureAreaScanner = nil
        pictureAreaAdvanceInFlight = false
        activePictureArea = nil
        pictureAreaScanAttempted = false
        lastPictureAreaAdvanceSourceTime = -.infinity
        if let extractor {
            Task.detached(priority: .utility) {
                await extractor.shutdown()
            }
        }
        if clearFill {
            engine.setFillPictureArea(nil, animated: animated)
            subtitleOverlayState.updateFillPictureArea(nil)
        }
    }

    private var isLivePlayback: Bool {
        !engine.isConfirmedVODPlaylist && (engine.isLive || activePlaybackRequest?.isLiveStream == true)
    }

    private func startPictureAreaScanIfNeeded() {
        guard currentAspectMode == .autoCrop,
              !isAwaitingEngineLoad,
              !isLivePlayback,
              engine.hasFirstFrameReadyForDisplay,
              engine.duration > 0,
              pictureAreaScanner == nil,
              pictureAreaTask == nil,
              !pictureAreaScanAttempted else { return }

        pictureAreaScanAttempted = true
        guard let extractor = engine.makeFrameExtractor() else { return }
        pictureAreaExtractor = extractor

        let duration = engine.duration
        let bounds = playerView.bounds.size
        let displayAspect = (bounds.width > 1 && bounds.height > 1)
            ? Double(bounds.width / bounds.height)
            : (16.0 / 9.0)
        let cacheKey = contentCanonicalKey ?? activePlaybackRequest?.videoURL.absoluteString
        let seed = cacheKey.flatMap { pictureAreaCache[$0] }
        let scanner = PictureAreaScanner(
            source: extractor,
            duration: duration,
            displayAspect: displayAspect,
            seed: seed
        )
        pictureAreaScanner = scanner
        let generation = loadGeneration

        pictureAreaTask = Task { @MainActor [weak self] in
            let area = await scanner.firstPass()
            guard let self,
                  !Task.isCancelled,
                  self.loadGeneration == generation,
                  self.currentAspectMode == .autoCrop else { return }
            self.pictureAreaTask = nil
            guard let area else { return }
            self.applyScannedPictureArea(area, cacheKey: cacheKey)
        }
    }

    private func advancePictureAreaIfNeeded(sourceTime: Double) {
        guard currentAspectMode == .autoCrop,
              !isAwaitingEngineLoad,
              !isLivePlayback,
              isTransportPlaying,
              sourceTime.isFinite,
              sourceTime >= 0,
              activePictureArea?.isFullFrame != true,
              !pictureAreaAdvanceInFlight,
              abs(sourceTime - lastPictureAreaAdvanceSourceTime) >= 10.0,
              let scanner = pictureAreaScanner else { return }

        pictureAreaAdvanceInFlight = true
        lastPictureAreaAdvanceSourceTime = sourceTime
        let generation = loadGeneration
        let cacheKey = contentCanonicalKey ?? activePlaybackRequest?.videoURL.absoluteString

        Task { @MainActor [weak self] in
            let wider = await scanner.advance(playhead: sourceTime)
            guard let self else { return }
            self.pictureAreaAdvanceInFlight = false
            guard self.loadGeneration == generation,
                  self.currentAspectMode == .autoCrop,
                  let wider else { return }
            self.applyScannedPictureArea(wider, cacheKey: cacheKey)
        }
    }

    private func applyScannedPictureArea(_ area: PictureArea, cacheKey: String?) {
        activePictureArea = area
        if let cacheKey {
            pictureAreaCache[cacheKey] = area
        }
        let rect = area.isFullFrame ? nil : area.rect
        engine.setFillPictureArea(rect, animated: true)
        subtitleOverlayState.updateFillPictureArea(rect)
    }

    nonisolated static func formattedReaderRunway(_ aheadBytes: Int?) -> String? {
        guard let aheadBytes, aheadBytes >= 0 else { return nil }
        if aheadBytes == 0 { return "0 KB ahead" }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(aheadBytes), countStyle: .file)
        return "\(formatted) ahead"
    }

    nonisolated static func formattedPictureAreaCrop(
        _ area: PictureArea?,
        isScanning: Bool,
        isSupported: Bool
    ) -> String {
        if let area {
            if area.isFullFrame { return "Full frame" }
            if let ratio = area.snappedRatio {
                return String(format: "%.2f:1", ratio)
            }
            return "Cropped"
        }
        if isScanning { return "Scanning…" }
        return isSupported ? "Pending" : "Unavailable"
    }

    nonisolated static func subtitleLoadingState(
        isLoadingSubtitles: Bool,
        nativeSelectionState: NativeSubtitleSelectionState
    ) -> Bool {
        if isLoadingSubtitles {
            return true
        }
        if case .preparing = nativeSelectionState {
            return true
        }
        return false
    }

    /// AetherEngine publishes no failure for a sidecar: it clears the loading flag and leaves the
    /// track active with nothing to draw. Picture subtitles and tracks AVPlayer draws look the
    /// same after a successful load, so only the text formats on the overlay are judged. A link
    /// without a known extension is listed as "subrip" whatever it holds, and Plex puts none on
    /// its sidecars: those on the media's own origin, where its headers go, are not judged either.
    static func externalSubtitleLoadFailed(
        isLoadingSubtitles: Bool,
        activeTrack: TrackInfo?,
        sidecarURL: URL?,
        mediaURL: URL?,
        hasCues: Bool,
        hasASSHeader: Bool,
        videoRoute: VideoRoute
    ) -> Bool {
        guard let activeTrack, activeTrack.isExternal, !activeTrack.isNativelyRenderedSubtitle,
              ["subrip", "ass", "webvtt"].contains(activeTrack.codec),
              videoRoute != .remoteBypass, let sidecarURL,
              AetherExternalSubtitleRegistration.headers(for: sidecarURL, matching: mediaURL, from: ["Origin": ""]).isEmpty
        else { return false }
        return !isLoadingSubtitles && !hasCues && !hasASSHeader
    }

    nonisolated static func nativeRefusedTrackTitle(
        ordinal: Int,
        nativeTracks: [NativeSubtitleTrack],
        subtitleTracks: [PlaybackTrackInfo]
    ) -> String {
        if let match = nativeTracks.first(where: { $0.ordinal == ordinal }) {
            let trimmed = match.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        let nativeOverlayTracks = subtitleTracks.filter(\.isNativelyRenderedSubtitle)
        if ordinal >= 0, ordinal < nativeOverlayTracks.count {
            return nativeOverlayTracks[ordinal].title
        }
        return L10n.string("player_subtitles_title", fallback: "Subtitles")
    }

    private func updateRebufferProgress(_ next: PlaybackRebufferProgress?) {
        if rebufferProgress != next {
            rebufferProgress = next
            onRebufferProgressChanged?(next)
        }
    }

    nonisolated static func readsContainerAttachmentsAtFirstFrame(skipsContainerAttachments: Bool) -> Bool {
        !skipsContainerAttachments
    }

    nonisolated static func mapRebufferProgress(_ progress: RebufferProgress?) -> PlaybackRebufferProgress? {
        guard let progress else { return nil }
        return PlaybackRebufferProgress(
            bufferedSeconds: progress.bufferedSeconds,
            targetSeconds: progress.targetSeconds
        )
    }

    nonisolated static func resolvedDolbyVisionFELStateLabel(
        isDualLayerActive: Bool,
        felComposedFrameCount: Int?,
        foldState: DolbyVisionFoldState?,
        fallbackLabel: String?
    ) -> String? {
        if isDualLayerActive || felComposedFrameCount != nil {
            return fallbackLabel
        }
        if let foldState {
            switch foldState {
            case .active:
                return "FEL Curve Fold"
            case .paused(.displayWithoutDolbyVision):
                return "Fold Paused · No DV Display"
            case .off(.loadOption):
                return "Fold Off · Mode 2"
            case .off(.liveSource):
                return "Fold Off · Live Stream"
            case .off(.enhancementRouteTap):
                return "Fold Off · EL Tap"
            case .off(.separateAudioSource):
                return "Fold Off · External Audio"
            case .failed:
                return "Fold Failed · Stream Mapping"
            case .notApplicable:
                return "No FEL Layer"
            case .notBuilt:
                return "Fold Not Built"
            }
        }
        return fallbackLabel
    }

    nonisolated static let defaultLiveRebufferResumeSeconds: Double = 2.5

    nonisolated static func formattedStereoLayout(_ layout: VideoStereoLayout?) -> String? {
        switch layout {
        case .none, .mono:
            return nil
        case .multiview:
            return "3D (MV-HEVC)"
        case .sideBySide(let rightViewFirst):
            return rightViewFirst ? "3D (Side-by-Side · R/L)" : "3D (Side-by-Side)"
        case .overUnder(let rightViewFirst):
            return rightViewFirst ? "3D (Over-Under · B/T)" : "3D (Over-Under)"
        case .frameSequence(let rightViewFirst):
            return rightViewFirst ? "3D (MVC · R/L)" : "3D (MVC Frame-Seq)"
        case .other:
            return "3D"
        }
    }

    nonisolated static func matchingSubtitleTrackID(
        for request: SystemCaptionRequest,
        tracks: [PlaybackTrackInfo]
    ) -> Int? {
        if let trackID = request.trackID,
           tracks.contains(where: { $0.id == trackID }) {
            return trackID
        }
        guard let rawLanguage = request.language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawLanguage.isEmpty else {
            return nil
        }
        let requestedPrimary = rawLanguage.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? rawLanguage
        if let exact = tracks.first(where: { $0.lang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == rawLanguage }) {
            return exact.id
        }
        return tracks.first(where: { track in
            let candidate = track.lang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let candidatePrimary = candidate.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? candidate
            return !candidatePrimary.isEmpty && candidatePrimary == requestedPrimary
        })?.id
    }
}

/// What `makeOpeningSampler` hands out.
@MainActor
private final class SoundSampler: OpeningSampler {
    typealias Source = (sampler: AudioSampler, reader: SeekPreviewRangeReader?, cacheReader: PlaybackStreamCacheIOReader?)

    private let transport: SeekPreviewRangeTransport?
    private let cacheRanges: (@MainActor () async -> [Range<Int64>])?
    private let open: @MainActor () -> Source?
    private let mayRead: @MainActor (_ place: Double) async -> Bool
    private var source: Source?
    private var blockedPlaces: [Double: [Range<Int64>]] = [:]
    private var isReading = false
    private var isClosed = false

    init(over transport: SeekPreviewRangeTransport? = nil,
         cacheRanges: (@MainActor () async -> [Range<Int64>])? = nil,
         open: @escaping @MainActor () -> Source?,
         mayRead: @escaping @MainActor (_ place: Double) async -> Bool = { _ in true }) {
        (self.transport, self.cacheRanges, self.open, self.mayRead) = (transport, cacheRanges, open, mayRead)
    }

    func sample(at place: Double) async -> AudioSampler.Outcome {
        guard !isClosed, transport?.trippedReason == nil else { return .unavailable }
        let rangesBefore = await cacheRanges?()
        if let rangesBefore, blockedPlaces[place] == rangesBefore { return .yielded }
        guard await mayRead(place) else { return .yielded }
        guard !isClosed, let current = source ?? open() else { return .unavailable }
        source = current
        current.cacheReader?.resetCachedChunkMiss()
        current.reader?.setNetworkPermitted(true)
        isReading = true
        // The next file doesn't wait for a read of this one.
        let outcome = await withTaskCancellationHandler {
            await current.sampler.sample(at: place, length: OpeningSamples.seconds)
        } onCancel: {
            current.sampler.close()
            current.reader?.close()
            current.cacheReader?.close()
        }
        isReading = false
        if case .unavailable = outcome, let cacheReader = current.cacheReader, cacheReader.didMissCachedChunk {
            if let rangesBefore { blockedPlaces[place] = rangesBefore }
            closeSource()
            return .yielded
        }
        blockedPlaces.removeValue(forKey: place)
        return isClosed || source != nil ? outcome : .yielded
    }

    /// Playback goes on and takes the connection back: a read under way ends now. The next one, once it
    /// is allowed, opens the file again.
    func revokeNetwork() {
        guard isReading, source?.reader != nil else { return }
        closeSource()
    }

    func close() {
        isClosed = true
        closeSource()
        transport?.invalidate()
    }

    private func closeSource() {
        source?.sampler.close()
        source?.reader?.close()
        source?.cacheReader?.close()
        source = nil
    }
}
