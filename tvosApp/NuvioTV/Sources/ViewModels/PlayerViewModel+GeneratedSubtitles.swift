import AetherEngine
import Combine
import Foundation

/// Active on-device transcription run for generated English subtitles.
@MainActor
final class GeneratedSubtitleRun {
    let generation: UInt64
    let modelQuality: SpeechModelQuality
    var windowConfig: SpeechWindowConfig
    let control = SpeechRecognitionControl()
    var heardWords = SpokenWordStore()
    var castNameCorrector: SpeechCastNameCorrector?
    var castCancellable: AnyCancellable?
    var subscription: UUID?
    var task: Task<Void, Never>?

    init(
        generation: UInt64,
        modelQuality: SpeechModelQuality,
        windowConfig: SpeechWindowConfig
    ) {
        self.generation = generation
        self.modelQuality = modelQuality
        self.windowConfig = windowConfig
    }
}

extension PlayerViewModel {
    /// Whether the playing audio can be English, the only language Parakeet hears: a track labelled
    /// as another language can't, one without a label may be.
    var playsPossiblyEnglishAudio: Bool {
        Self.canBeEnglish(audioTracks.first(where: { $0.isSelected }) ?? audioTracks.first)
    }

    nonisolated static func canBeEnglish(_ audio: AudioTrack?) -> Bool {
        guard let audio else { return true }
        let lang = audio.language.trimmingCharacters(in: .whitespacesAndNewlines)
        let langName = audio.languageName.trimmingCharacters(in: .whitespacesAndNewlines)
        if lang.isEmpty || lang.caseInsensitiveCompare("und") == .orderedSame {
            return langName.isEmpty || SubtitleLanguagePreferences.matches(langName, target: "English")
        }
        return SubtitleLanguagePreferences.matches(lang, target: "English")
            || (!langName.isEmpty && SubtitleLanguagePreferences.matches(langName, target: "English"))
    }

    /// Offered on AetherEngine while the audio can be English. Once on it stays listed, so it can
    /// still be turned off after a switch to audio in another language.
    var offersGeneratedSubtitles: Bool {
        activeEngineKind == .aether && aetherController != nil
            && (playsPossiblyEnglishAudio || showsGeneratedSubtitles)
    }

    var showsGeneratedSubtitles: Bool {
        isPrimaryGeneratedSubtitleSelected || isSecondaryGeneratedSubtitleSelected
    }

    var activeGeneratedSubtitleChannel: AetherPlaybackController.GeneratedSubtitleChannel {
        if isPrimaryGeneratedSubtitleSelected { return .primary }
        if isSecondaryGeneratedSubtitleSelected { return .secondary }
        return .none
    }

    var preferredGeneratedSubtitleWindowConfig: SpeechWindowConfig {
        let isNative = aetherController?.engine.playbackBackend == .native
        let isLive = isLiveStream || (aetherController?.engine.isLive == true)
        return SpeechWindowConfig.preferred(isNativeBackend: isNative, isLiveStream: isLive)
    }

    var generatedSubtitleStatusText: String {
        switch speechModelState {
        case .ready:
            return L10n.string("player_generated_subs_ready", fallback: "On-Device")
        case .absent:
            return L10n.format(
                "player_generated_subs_download_sized",
                fallback: "Downloads %@",
                SpeechModelStore.shared.quality.approxDownloadSizeLabel
            )
        case .downloading(let fraction):
            return L10n.format(
                "player_generated_subs_downloading",
                fallback: "Downloading %d%%",
                Int((fraction * 100).rounded())
            )
        case .failed:
            return L10n.string("player_generated_subs_failed", fallback: "Download failed — select to retry")
        }
    }

    var hasActiveSecondarySubtitle: Bool {
        isSecondaryGeneratedSubtitleSelected
            || pendingSelectedSecondaryExternalSubtitleURL != nil
            || subtitles.contains(where: { $0.id != "off" && $0.isSecondarySelected })
    }

    var secondarySubtitleSummaryText: String {
        if isSecondaryGeneratedSubtitleSelected {
            return L10n.string("player_generated_subs_title", fallback: "English (Generated)")
        }
        if let selected = subtitles.first(where: { $0.id != "off" && $0.isSecondarySelected }) {
            let lang = SubtitleLanguageDisplay.name(for: selected.language.isEmpty ? selected.name : selected.language)
            if selected.name.caseInsensitiveCompare(lang) == .orderedSame || selected.name.isEmpty {
                return lang
            }
            return "\(lang) · \(selected.name)"
        }
        if let pendingURL = pendingSelectedSecondaryExternalSubtitleURL,
           let ext = availableExternalSubtitles.first(where: { $0.url == pendingURL }) {
            return SubtitleLanguageDisplay.name(for: ext.language)
        }
        return L10n.string("action_off", fallback: "Off")
    }

    func selectGeneratedSubtitle(slot: SubtitleSelectionSlot, isExplicit: Bool = true) {
        guard activeEngineKind == .aether, aetherController != nil else {
            showPlayerToast(
                L10n.string(
                    "player_generated_subs_requires_aether",
                    fallback: "Generated subtitles require AetherEngine"
                )
            )
            return
        }
        guard offersGeneratedSubtitles else { return }

        SpeechModelStore.shared.setQuality(SpeechModelQuality.current, prepareIfNeeded: true)
        speechModelState = SpeechModelStore.shared.state

        switch slot {
        case .primary:
            pendingSelectedExternalSubtitleURL = nil
            isPrimaryGeneratedSubtitleSelected = true
            if isSecondaryGeneratedSubtitleSelected {
                isSecondaryGeneratedSubtitleSelected = false
            }
            engine.selectSubtitle(-1)
            if isExplicit {
                didApplySavedSubtitleSelection = true
                didApplySubtitlePreference = true
                hasExplicitSubtitleSelection = true
            }
        case .secondary:
            pendingSelectedSecondaryExternalSubtitleURL = nil
            isSecondaryGeneratedSubtitleSelected = true
            if isPrimaryGeneratedSubtitleSelected {
                isPrimaryGeneratedSubtitleSelected = false
            }
            engine.selectSecondarySubtitle(-1)
        }

        refreshSubtitleSelectionFlags()
        aetherController?.setGeneratedSubtitleChannel(
            activeGeneratedSubtitleChannel,
            cues: currentGeneratedSubtitleCues()
        )
        syncGeneratedSubtitleRecognition()

        if isExplicit {
            switch SpeechModelStore.shared.state {
            case .ready:
                showPlayerToast(
                    slot == .primary
                        ? L10n.string("player_generated_subs_active", fallback: "Generated English subtitles on")
                        : L10n.string("player_generated_subs_secondary_active", fallback: "Secondary: English (Generated)")
                )
            case .downloading, .absent:
                showPlayerToast(
                    L10n.format(
                        "player_generated_subs_downloading_toast_sized",
                        fallback: "Downloading English speech model (%@)…",
                        SpeechModelStore.shared.quality.approxDownloadSizeLabel
                    )
                )
            case .failed:
                showPlayerToast(
                    L10n.string(
                        "player_generated_subs_failed_toast",
                        fallback: "Speech model download failed"
                    )
                )
            }
        }
    }

    func selectSecondarySubtitle(_ track: SubtitleTrack) {
        if track.isGenerated {
            selectGeneratedSubtitle(slot: .secondary)
            return
        }
        pendingSelectedSecondaryExternalSubtitleURL = nil
        isSecondaryGeneratedSubtitleSelected = false

        if track.id == "off" {
            engine.selectSecondarySubtitle(-1)
        } else if let id = Int(track.id) {
            // Do not keep the exact same track active on both Primary and Secondary.
            if track.isSelected {
                engine.selectSubtitle(-1)
                pendingSelectedExternalSubtitleURL = nil
                isPrimaryGeneratedSubtitleSelected = false
            }
            engine.selectSecondarySubtitle(id)
        }

        refreshSubtitleSelectionFlags()
        aetherController?.setGeneratedSubtitleChannel(
            activeGeneratedSubtitleChannel,
            cues: currentGeneratedSubtitleCues()
        )
        syncGeneratedSubtitleRecognition()
    }

    func selectSecondaryExternalSubtitle(_ subtitle: NuvioSubtitle) {
        isSecondaryGeneratedSubtitleSelected = false
        if let track = subtitles.first(where: { $0.externalFilename == subtitle.url }) {
            selectSecondarySubtitle(track)
            return
        }
        pendingSelectedSecondaryExternalSubtitleURL = subtitle.url
        engine.addSecondarySubtitle(subtitle, select: true)
        refreshSubtitleSelectionFlags()
        aetherController?.setGeneratedSubtitleChannel(
            activeGeneratedSubtitleChannel,
            cues: currentGeneratedSubtitleCues()
        )
        syncGeneratedSubtitleRecognition()
    }

    func isSecondaryExternalSubtitleSelected(_ subtitle: NuvioSubtitle) -> Bool {
        if let track = subtitles.first(where: { $0.externalFilename == subtitle.url }) {
            return track.isSecondarySelected
        }
        return pendingSelectedSecondaryExternalSubtitleURL == subtitle.url
    }

    func setSecondarySubtitlePosition(_ position: DualSubtitlePosition) {
        guard secondarySubtitlePosition != position else { return }
        secondarySubtitlePosition = position
        ProfileSettings.current.set(position.rawValue, forKey: SettingsKey.secondarySubtitlePosition)
    }

    func syncGeneratedSubtitleRecognition() {
        SpeechModelStore.shared.setQuality(SpeechModelQuality.current, prepareIfNeeded: false)
        guard showsGeneratedSubtitles, offersGeneratedSubtitles, playsPossiblyEnglishAudio else {
            stopGeneratedSubtitleTask()
            return
        }
        guard SpeechModelStore.shared.state == .ready else {
            stopGeneratedSubtitleTask()
            return
        }

        let generation = sessionCoordinator.loadGeneration
        let targetQuality = SpeechModelStore.shared.quality
        let windowConfig = preferredGeneratedSubtitleWindowConfig
        if let existing = generatedSubtitleRun,
           existing.generation == generation,
           existing.modelQuality == targetQuality,
           existing.windowConfig == windowConfig,
           existing.task != nil {
            bindGeneratedSubtitleCastCandidates(for: existing)
            aetherController?.updateGeneratedSubtitleCues(currentGeneratedSubtitleCues())
            return
        }

        let run: GeneratedSubtitleRun
        if let existing = generatedSubtitleRun,
           existing.generation == generation,
           existing.modelQuality == targetQuality {
            run = existing
            stopGeneratedSubtitleTask()
            run.windowConfig = windowConfig
        } else {
            stopGeneratedSubtitleTask()
            run = GeneratedSubtitleRun(
                generation: generation,
                modelQuality: targetQuality,
                windowConfig: windowConfig
            )
            generatedSubtitleRun = run
        }

        bindGeneratedSubtitleCastCandidates(for: run)
        aetherController?.setGeneratedSubtitleChannel(
            activeGeneratedSubtitleChannel,
            cues: currentGeneratedSubtitleCues()
        )

        sceneAudioTapBroker.updateEngine(aetherController?.engine)
        let (subID, tapStream) = sceneAudioTapBroker.subscribe(
            preferredChannels: .dialogue,
            bufferingCapacity: 256
        )
        run.subscription = subID
        let control = run.control

        let handleWords: @Sendable ([SpokenWord], ClosedRange<Double>, [SpokenWord]?, UInt64) async -> Void = { [weak self, weak run] words, range, leftContext, invalidationEpoch in
            guard let owner = self, let activeRun = run else { return }
            await owner.generatedSubtitleWordsHeard(
                words,
                covering: range,
                leftContext: leftContext,
                run: activeRun,
                generation: generation,
                invalidationEpoch: invalidationEpoch
            )
        }
        run.task = Task.detached(priority: .utility) {
            guard let models = await SpeechModelStore.load(quality: targetQuality) else { return }
            await SpeechWordRecognizer.run(
                models: models,
                audio: tapStream,
                windowConfig: windowConfig,
                control: control,
                onWords: handleWords
            )
        }
    }

    func updateGeneratedSubtitleCastCandidates(
        _ candidates: [SceneCastCandidate],
        for run: GeneratedSubtitleRun
    ) {
        let vocabulary = SpeechCastVocabulary.extract(from: candidates)
        guard !vocabulary.isEmpty else {
            run.castNameCorrector = nil
            return
        }
        if run.castNameCorrector?.vocabulary == vocabulary { return }
        let corrector = SpeechCastNameCorrector(vocabulary: vocabulary)
        run.castNameCorrector = corrector
        if run.heardWords.applyNameCorrection(using: corrector), showsGeneratedSubtitles {
            aetherController?.updateGeneratedSubtitleCues(currentGeneratedSubtitleCues())
        }
    }

    private func bindGeneratedSubtitleCastCandidates(for run: GeneratedSubtitleRun) {
        if run.castCancellable == nil {
            run.castCancellable = sceneCoordinator.$castCandidates
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak run] candidates in
                    guard let self, let run, self.generatedSubtitleRun === run else { return }
                    self.updateGeneratedSubtitleCastCandidates(candidates, for: run)
                }
        }
        if !sceneCoordinator.castCandidates.isEmpty {
            updateGeneratedSubtitleCastCandidates(sceneCoordinator.castCandidates, for: run)
        } else if !isLiveStream {
            sceneCoordinator.prewarmCastOnly(context: buildSceneContext())
        }
    }

    func generatedSubtitleWordsHeard(
        _ words: [SpokenWord],
        covering range: ClosedRange<Double>,
        leftContext: [SpokenWord]?,
        run: GeneratedSubtitleRun?,
        generation: UInt64,
        invalidationEpoch: UInt64
    ) {
        guard !didShutdown,
              sessionCoordinator.loadGeneration == generation,
              let run,
              generatedSubtitleRun === run,
              invalidationEpoch == run.control.invalidationEpoch else { return }
        let correctedWords: [SpokenWord]
        let correctedLeftContext: [SpokenWord]?
        if let corrector = run.castNameCorrector {
            let preceding = run.heardWords.words.last { ($0.start + $0.end) / 2 <= range.lowerBound }
            correctedWords = corrector.correct(words, precedingWord: preceding)
            correctedLeftContext = leftContext.map { corrector.correct($0) }
        } else {
            correctedWords = words
            correctedLeftContext = leftContext
        }
        run.heardWords.add(correctedWords, covering: range, leftContext: correctedLeftContext)
        if showsGeneratedSubtitles {
            aetherController?.updateGeneratedSubtitleCues(currentGeneratedSubtitleCues())
        }
    }

    func currentGeneratedSubtitleCues() -> [SubtitleCue] {
        guard let run = generatedSubtitleRun else { return [] }
        return Self.makeGeneratedSubtitleCues(from: run.heardWords.words)
    }

    nonisolated static func makeGeneratedSubtitleCues(from words: [SpokenWord]) -> [SubtitleCue] {
        var usedIDs = Set<Int>()
        return SpeechCaptions.lines(from: words).map { line in
            var id = Int((line.start * 1000).rounded())
            while !usedIDs.insert(id).inserted {
                id &+= 1
            }
            return SubtitleCue(
                id: id,
                startTime: line.start,
                endTime: line.end,
                body: .text(line.text)
            )
        }
    }

    func handleSeekForGeneratedSubtitles(to target: Double, previous: Double) {
        guard let run = generatedSubtitleRun, target.isFinite else { return }
        let shift: Double
        if let engine = aetherController?.engine,
           engine.sourceTime.isFinite,
           engine.clock.currentTime.isFinite {
            shift = engine.sourceTime - engine.clock.currentTime
        } else {
            shift = 0
        }
        let targetSourceTime = target + shift
        let previousSourceTime = previous.isFinite ? previous + shift : nil
        run.control.notifySeek(
            targetSourceTime: targetSourceTime,
            previousSourceTime: previousSourceTime
        )
    }

    func handleAudioTrackChangedForGeneratedSubtitles() {
        generatedSubtitleRun?.control.invalidate()
        generatedSubtitleRun?.heardWords.reset()
        if showsGeneratedSubtitles {
            aetherController?.updateGeneratedSubtitleCues([])
        }
        // Stops for audio in another language, starts again when it is back to English.
        syncGeneratedSubtitleRecognition()
    }

    func resetGeneratedSubtitles() {
        stopGeneratedSubtitleTask()
        generatedSubtitleRun = nil
        isPrimaryGeneratedSubtitleSelected = false
        isSecondaryGeneratedSubtitleSelected = false
        pendingSelectedSecondaryExternalSubtitleURL = nil
        aetherController?.setGeneratedSubtitleChannel(.none, cues: [])
    }

    func fallBackToGeneratedSubtitlesIfNeeded() {
        guard ProfileSettings.current.bool(forKey: SettingsKey.generatedSubtitlesFallback),
              offersGeneratedSubtitles,
              !hasExplicitSubtitleSelection,
              !showsGeneratedSubtitles else { return }

        guard playsPossiblyEnglishAudio else { return }

        let activePrimary = subtitles.first(where: { $0.id != "off" && $0.isSelected })
        if activePrimary == nil {
            selectGeneratedSubtitle(slot: .primary, isExplicit: false)
        } else if let activePrimary,
                  Self.isForcedSubtitle(activePrimary),
                  !hasActiveSecondarySubtitle {
            // Anime English-dub case: keep Forced Signs & Songs on Primary and add
            // Generated English dialogue as Secondary.
            selectGeneratedSubtitle(slot: .secondary, isExplicit: false)
        }
    }

    private func stopGeneratedSubtitleTask() {
        guard let run = generatedSubtitleRun else { return }
        run.task?.cancel()
        run.task = nil
        run.castCancellable?.cancel()
        run.castCancellable = nil
        if let id = run.subscription {
            sceneAudioTapBroker.unsubscribe(id: id)
            run.subscription = nil
        }
    }

    private func refreshSubtitleSelectionFlags() {
        let primaryID = engine.subtitleTracks.first(where: { $0.selected }).map { "\($0.id)" }
        let secondaryID = engine.subtitleTracks.first(where: { $0.secondarySelected }).map { "\($0.id)" }
        let anyPrimary = isPrimaryGeneratedSubtitleSelected
            || primaryID != nil
            || pendingSelectedExternalSubtitleURL != nil
        let anySecondary = isSecondaryGeneratedSubtitleSelected
            || secondaryID != nil
            || pendingSelectedSecondaryExternalSubtitleURL != nil

        subtitles = subtitles.map { track in
            var copy = track
            if track.id == "off" {
                copy.isSelected = !anyPrimary
                copy.isSecondarySelected = !anySecondary
            } else {
                copy.isSelected = !isPrimaryGeneratedSubtitleSelected && (track.id == primaryID)
                copy.isSecondarySelected = !isSecondaryGeneratedSubtitleSelected && (track.id == secondaryID)
            }
            return copy
        }
    }
}
