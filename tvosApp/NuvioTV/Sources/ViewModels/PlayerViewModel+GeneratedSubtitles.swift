import AetherEngine
import Combine
import Foundation

/// Active on-device transcription run for generated English subtitles.
@MainActor
final class GeneratedSubtitleRun {
    let generation: UInt64
    var heardWords = SpokenWordStore()
    var subscription: UUID?
    var task: Task<Void, Never>?

    init(generation: UInt64) {
        self.generation = generation
    }
}

extension PlayerViewModel {
    var offersGeneratedSubtitles: Bool {
        activeEngineKind == .aether && aetherController != nil
    }

    var showsGeneratedSubtitles: Bool {
        isPrimaryGeneratedSubtitleSelected || isSecondaryGeneratedSubtitleSelected
    }

    var activeGeneratedSubtitleChannel: AetherPlaybackController.GeneratedSubtitleChannel {
        if isPrimaryGeneratedSubtitleSelected { return .primary }
        if isSecondaryGeneratedSubtitleSelected { return .secondary }
        return .none
    }

    var generatedSubtitleStatusText: String {
        switch speechModelState {
        case .ready:
            return L10n.string("player_generated_subs_ready", fallback: "On-Device")
        case .absent:
            return L10n.string("player_generated_subs_download", fallback: "Downloads ~230 MB")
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
        guard offersGeneratedSubtitles else {
            showPlayerToast(
                L10n.string(
                    "player_generated_subs_requires_aether",
                    fallback: "Generated subtitles require AetherEngine"
                )
            )
            return
        }

        SpeechModelStore.shared.prepare()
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
                    L10n.string(
                        "player_generated_subs_downloading_toast",
                        fallback: "Downloading English speech model (~230 MB)…"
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
        guard showsGeneratedSubtitles, offersGeneratedSubtitles else {
            stopGeneratedSubtitleTask()
            return
        }
        guard SpeechModelStore.shared.state == .ready else {
            stopGeneratedSubtitleTask()
            return
        }

        let generation = sessionCoordinator.loadGeneration
        if let existing = generatedSubtitleRun,
           existing.generation == generation,
           existing.task != nil {
            aetherController?.updateGeneratedSubtitleCues(currentGeneratedSubtitleCues())
            return
        }

        let run: GeneratedSubtitleRun
        if let existing = generatedSubtitleRun, existing.generation == generation {
            run = existing
        } else {
            run = GeneratedSubtitleRun(generation: generation)
            generatedSubtitleRun = run
        }

        stopGeneratedSubtitleTask()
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

        let (chunkStream, chunkContinuation) = AsyncStream.makeStream(
            of: PlaybackAudioChunk.self,
            bufferingPolicy: .bufferingNewest(256)
        )
        let bridgeTask = Task.detached(priority: .utility) {
            for await tap in tapStream {
                if Task.isCancelled { break }
                chunkContinuation.yield(
                    PlaybackAudioChunk(
                        buffer: tap.buffer,
                        sourceTime: tap.sourceTime,
                        discontinuity: tap.discontinuity
                    )
                )
            }
            chunkContinuation.finish()
        }

        run.task = Task.detached(priority: .utility) { [weak self, weak run] in
            defer {
                bridgeTask.cancel()
                chunkContinuation.finish()
            }
            guard let models = await SpeechModelStore.load() else { return }
            await SpeechWordRecognizer.run(models: models, audio: chunkStream) { words, range in
                await self?.generatedSubtitleWordsHeard(words, covering: range, run: run, generation: generation)
            }
        }
    }

    func generatedSubtitleWordsHeard(
        _ words: [SpokenWord],
        covering range: ClosedRange<Double>,
        run: GeneratedSubtitleRun?,
        generation: UInt64
    ) {
        guard !didShutdown,
              sessionCoordinator.loadGeneration == generation,
              let run,
              generatedSubtitleRun === run else { return }
        run.heardWords.add(words, covering: range)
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

    func handleAudioTrackChangedForGeneratedSubtitles() {
        generatedSubtitleRun?.heardWords.reset()
        if showsGeneratedSubtitles {
            aetherController?.updateGeneratedSubtitleCues([])
        }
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

        let effectiveAudio = audioTracks.first(where: { $0.isSelected }) ?? audioTracks.first
        let isEnglishOrUnlabeledAudio: Bool = {
            guard let audio = effectiveAudio else { return true }
            let lang = audio.language.trimmingCharacters(in: .whitespacesAndNewlines)
            let langName = audio.languageName.trimmingCharacters(in: .whitespacesAndNewlines)
            if lang.isEmpty || lang.caseInsensitiveCompare("und") == .orderedSame {
                return langName.isEmpty || SubtitleLanguagePreferences.matches(langName, target: "English")
            }
            return SubtitleLanguagePreferences.matches(lang, target: "English")
                || (!langName.isEmpty && SubtitleLanguagePreferences.matches(langName, target: "English"))
        }()
        guard isEnglishOrUnlabeledAudio else { return }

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
