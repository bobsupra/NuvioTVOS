import SwiftUI
import UIKit
import AVKit
import CoreGraphics

enum PlayerControlFocus: Hashable {
    case liveMultiview
    case livePrevChannel
    case liveNextChannel
    case liveChannels
    case pip
    case episodes
    case sources
    case subtitles
    case audio
    case speed
    case engine
    case settings
    case timeline
    case firstTransportButton
}

private extension TVPlayerButton {
    var focusKey: PlayerControlFocus {
        switch self {
        case .pip: return .pip
        case .episodes: return .episodes
        case .sources: return .sources
        case .subtitles: return .subtitles
        case .audio: return .audio
        case .speed: return .speed
        case .engine: return .engine
        }
    }
}

enum PlayerQuickMenu: Hashable {
    case subtitles
    case audio
    case speed
    case engine

    var focusKey: PlayerControlFocus {
        switch self {
        case .subtitles: return .subtitles
        case .audio: return .audio
        case .speed: return .speed
        case .engine: return .engine
        }
    }
}

/// Where the phone's page is in a quick menu.
final class PlayerQuickMenuPhonePage {
    fileprivate var page: PlayerQuickMenuPage = .root

    var isRoot: Bool { page == .root }

    func back() { page = page.above }
}

private enum PlayerQuickMenuPage: Equatable {
    case root
    case subtitleLanguage(String)
    case subtitleStyle
    case secondarySubtitles
    case secondarySubtitleLanguage(String)
    case audioDialogue
    case audioLoudness

    var above: PlayerQuickMenuPage {
        if case .secondarySubtitleLanguage = self { return .secondarySubtitles }
        return .root
    }
}

private struct PlayerQuickMenuAnchorPreferenceKey: PreferenceKey {
    static var defaultValue: [PlayerQuickMenu: Anchor<CGRect>] = [:]

    static func reduce(value: inout [PlayerQuickMenu: Anchor<CGRect>], nextValue: () -> [PlayerQuickMenu: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct PlayerControls: View {
    @ObservedObject var viewModel: PlayerViewModel
    var didReportPlaybackStarted: Bool = false
    var isSkipSegmentFocused: Bool = false
    var isNextEpisodeFocused: Bool = false
    @Binding var isQuickMenuPresented: Bool
    var isControlsLayerVisible: Bool = true
    @Binding var requestedFocus: PlayerControlFocus?
    var onFocusSkipSegment: () -> Void = {}
    var onFocusNextEpisode: () -> Void = {}
    var onRemoteBackAction: () -> Void = {}
    var onOpenLiveMultiview: () -> Void = {}

    @FocusState private var focusedControl: PlayerControlFocus?
    @State private var isAuxiliaryCardFocusActive = false
    @State private var playerButtonOrder = TVPlayerButtonOrder.currentOrder()
    @State private var isNamingSubtitlePreset = false
    @State private var presetNameToSave = ""
    @State private var renamingPresetID: String?
    @State private var activeQuickMenu: PlayerQuickMenu?
    @State private var shownQuickMenuPage: PlayerQuickMenuPage = .root
    @State private var quickMenuReturnFocusID: String?
    @State private var quickMenuPresentationID = UUID()

    @AppStorage(SettingsKey.playerShowPiP) private var playerShowPiP = true
    @AppStorage(SettingsKey.playerShowEpisodes) private var playerShowEpisodes = true
    @AppStorage(SettingsKey.playerShowSources) private var playerShowSources = true
    @AppStorage(SettingsKey.playerShowSubtitles) private var playerShowSubtitles = true
    @AppStorage(SettingsKey.playerShowAudio) private var playerShowAudio = true
    @AppStorage(SettingsKey.playerShowSpeed) private var playerShowSpeed = true
    @AppStorage(SettingsKey.playerShowEngineSwitch) private var playerShowEngineSwitch = false
    @AppStorage(SettingsKey.playerShowCurrentTime) private var playerShowCurrentTime = true
    @AppStorage(SettingsKey.playerShowFinishTime) private var playerShowFinishTime = true
    @AppStorage(SettingsKey.streamBadgesInPlayer) private var streamBadgesInPlayer = false
    @AppStorage(SettingsKey.loudnessNormalizer) private var shownLoudnessNormalizer = false
    @AppStorage(SettingsKey.loudnessTargetPreset) private var shownLoudnessTargetPreset = "standard"

    /// Set when the phone's page asks for the menus (`PhonePlayerMenu`). Nothing of this view is on screen then, so
    /// neither its state nor its settings may be read.
    var phonePage: PlayerQuickMenuPhonePage?

    private var quickMenuPage: PlayerQuickMenuPage {
        get { phonePage?.page ?? shownQuickMenuPage }
        nonmutating set { if let phonePage { phonePage.page = newValue } else { shownQuickMenuPage = newValue } }
    }

    private var loudnessNormalizer: Bool {
        phonePage == nil ? shownLoudnessNormalizer : ProfileSettings.current.bool(forKey: SettingsKey.loudnessNormalizer)
    }

    private var loudnessTargetPreset: String {
        get { phonePage == nil ? shownLoudnessTargetPreset : ProfileSettings.current.string(forKey: SettingsKey.loudnessTargetPreset) ?? "standard" }
        nonmutating set {
            if phonePage == nil { shownLoudnessTargetPreset = newValue } else { ProfileSettings.current.set(newValue, forKey: SettingsKey.loudnessTargetPreset) }
        }
    }

    var body: some View {
        ZStack {
            // Below the transport row's 18 pt gap, so its resting buttons don't blend.
            GlassControlsContainer(spacing: 12) {
                VStack {
                    Spacer(minLength: 0)
                    bottomControls
                        .environment(\.playerControlsVisible, isControlsLayerVisible)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .disabled(isNamingSubtitlePreset)

            if isNamingSubtitlePreset {
                PlayerPresetNameDialog(
                    title: renamingPresetID != nil
                        ? L10n.string("subtitle_style_rename_title", fallback: "Rename Subtitle Preset")
                        : L10n.string("subtitle_style_save_title", fallback: "Save Subtitle Preset"),
                    text: $presetNameToSave,
                    onSave: { customName in
                        isNamingSubtitlePreset = false
                        if let renamingPresetID {
                            SubtitleStylePresetStore.shared.renameCustomPreset(id: renamingPresetID, newName: customName)
                            self.renamingPresetID = nil
                            viewModel.applySubtitleStyle()
                            viewModel.showPlayerToast(L10n.format("subtitle_style_renamed_toast", fallback: "Renamed preset: %@", customName))
                        } else {
                            let newPreset = SubtitleStylePresetStore.shared.saveCurrentAsPreset(name: customName)
                            viewModel.applySubtitleStyle()
                            viewModel.showPlayerToast(L10n.format("subtitle_style_saved_toast", fallback: "Saved preset: %@", newPreset.name))
                        }
                        viewModel.setControlsAutoHideSuspended(false)
                        viewModel.scheduleControlsHide(after: 10.0)
                    },
                    onCancel: {
                        isNamingSubtitlePreset = false
                        renamingPresetID = nil
                        viewModel.setControlsAutoHideSuspended(false)
                        viewModel.scheduleControlsHide(after: 10.0)
                    }
                )
                .transition(.opacity)
            }
        }
        .overlayPreferenceValue(PlayerQuickMenuAnchorPreferenceKey.self) { anchors in
            GeometryReader { geometry in
                let resolvedMenu: PlayerQuickMenu? = isNamingSubtitlePreset ? nil : activeQuickMenu
                let triggerFrame = resolvedMenu.flatMap { anchors[$0] }.map { geometry[$0] }
                let snapshot = resolvedMenu.map { buildQuickMenuSnapshot(for: $0) }
                PlayerQuickMenuOverlayHost(
                    presentationID: quickMenuPresentationID,
                    snapshot: snapshot,
                    triggerFrame: triggerFrame,
                    onMenuBack: { handleQuickMenuBack() },
                    onDismiss: { closeQuickMenu(restoreFocus: true) }
                )
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .allowsHitTesting(activeQuickMenu != nil && !isNamingSubtitlePreset)
        }
        .overlay(alignment: .topTrailing) {
            if !viewModel.isLiveStream && !isNamingSubtitlePreset &&
                (PlayerFinishTimeVisibility.shouldShow(status: viewModel.status, enabled: playerShowFinishTime)
                    || PlayerCurrentTimeVisibility.shouldShow(status: viewModel.status, enabled: playerShowCurrentTime)) {
                PlayerEstimatedFinishTime(
                    clock: viewModel.clock,
                    ticks: viewModel.clock.ticks(controlsVisible: isControlsLayerVisible),
                    playbackSpeed: Double(viewModel.playbackSpeed.rawValue),
                    status: viewModel.status,
                    showsCurrentTime: playerShowCurrentTime,
                    showsFinishTime: playerShowFinishTime,
                    isScrubbing: viewModel.isScrubbing
                )
                .padding(.top, 50)
                .padding(.horizontal, 60)
                .allowsHitTesting(false)
            }
        }
        .onExitCommand(perform: handleExit)
        .onChange(of: requestedFocus) { _, target in
            guard let target,
                  viewModel.showControls,
                  activeQuickMenu == nil,
                  !viewModel.controlsAutoHideSuspended || isAuxiliaryCardFocusActive else { return }
            DispatchQueue.main.async {
                let resolvedTarget: PlayerControlFocus
                if target == .firstTransportButton {
                    resolvedTarget = transportFocusOrder.first ?? .settings
                } else if target == .timeline && (!didReportPlaybackStarted || viewModel.isLiveStream) {
                    resolvedTarget = viewModel.isLiveStream ? (transportFocusOrder.first ?? .settings) : .settings
                } else {
                    resolvedTarget = target
                }
                if resolvedTarget == .timeline {
                    viewModel.suppressTimelineDownBriefly()
                    focusedControl = .timeline
                } else {
                    if focusedControl == .timeline || viewModel.isTimelineFocused {
                        viewModel.suppressTransportUpBriefly()
                    }
                    focusedControl = isTransportButtonFocusable(resolvedTarget) ? resolvedTarget : (transportFocusOrder.first ?? .settings)
                }
                requestedFocus = nil
            }
        }
        .onChange(of: isSkipSegmentFocused || isNextEpisodeFocused, initial: true) { _, isCardFocused in
            if isCardFocused {
                isAuxiliaryCardFocusActive = true
                viewModel.setControlsAutoHideSuspended(false)
            } else if focusedControl != nil {
                isAuxiliaryCardFocusActive = false
            }
        }
        .onChange(of: viewModel.showSettingsPanel) { _, isPresented in
            if !isPresented, viewModel.showControls, activeQuickMenu == nil {
                DispatchQueue.main.async { focusedControl = .settings }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: TVPlayerButtonOrder.changedNotification).receive(on: RunLoop.main)) { _ in
            reloadPlayerButtonOrder()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProfileSettings.settingsChangedNotification).receive(on: RunLoop.main)) { _ in
            reloadPlayerButtonOrder()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            reloadPlayerButtonOrder()
        }
        .onAppear {
            reloadPlayerButtonOrder()
            if (viewModel.showControls || viewModel.isScrubbing),
               !viewModel.showPauseOverlay,
               !viewModel.postPlayState.isVisible,
               !isSkipSegmentFocused,
               !isNextEpisodeFocused {
                DispatchQueue.main.async {
                    focusedControl = initialFocusControl
                }
            }
        }
        .onChange(of: viewModel.status) { _, status in
            guard !viewModel.controlsAutoHideSuspended else { return }
            if status == .paused,
               viewModel.showControls,
               !viewModel.showPauseOverlay,
               !viewModel.postPlayState.isVisible,
               !isSkipSegmentFocused,
               !isNextEpisodeFocused {
                DispatchQueue.main.async {
                    focusedControl = initialFocusControl
                }
            } else if status == .playing,
               viewModel.showControls,
               !viewModel.showPauseOverlay,
               !viewModel.postPlayState.isVisible,
               !isSkipSegmentFocused,
               !isNextEpisodeFocused,
               focusedControl == nil {
                DispatchQueue.main.async {
                    focusedControl = initialFocusControl
                }
            }
        }
        // Controls that appeared while the stream was starting got "…" (the timeline can't take
        // focus yet). Once playback starts, that focus moves on to the timeline instead of
        // staying on "…"; the handlers above set it before this flag flips.
        .onChange(of: didReportPlaybackStarted) { _, started in
            guard started else { return }
            DispatchQueue.main.async {
                guard let target = PlayerControlsStartupFocusPolicy.focusAfterPlaybackStarts(
                    currentFocus: focusedControl,
                    isLiveStream: viewModel.isLiveStream,
                    transportFocusOrder: transportFocusOrder,
                    canMoveFocus: canMoveFocusAfterPlaybackStarts
                ) else { return }
                focusedControl = target
            }
        }
        .onChange(of: viewModel.showControls) { _, isVisible in
            if !isVisible {
                closeQuickMenu(restoreFocus: false)
            }
            guard !viewModel.controlsAutoHideSuspended else { return }
            // Don't steal focus while the pause metadata sheet, loading, or post play owns the remote.
            if isVisible,
               !viewModel.isSwitchingSource,
               !viewModel.isAwaitingStreamStart,
               !viewModel.isReloadingStream,
               !viewModel.isAdvancingEpisode,
               !viewModel.showPauseOverlay,
               !viewModel.postPlayState.isVisible,
               !isSkipSegmentFocused,
               !isNextEpisodeFocused {
                DispatchQueue.main.async {
                    focusedControl = initialFocusControl
                }
            } else if !isVisible {
                focusedControl = nil
            }
        }
        .onChange(of: viewModel.isSwitchingSource) { _, isSwitching in
            guard !isSwitching,
                  viewModel.showControls,
                  !viewModel.isAwaitingStreamStart,
                  !viewModel.isReloadingStream,
                  !viewModel.isAdvancingEpisode,
                  !viewModel.controlsAutoHideSuspended,
                  !viewModel.showSettingsPanel,
                  !viewModel.showScenePanel,
                  !viewModel.isSceneDetailVisible,
                  viewModel.sidePanel == nil,
                  !viewModel.postPlayState.isVisible,
                  !viewModel.showPauseOverlay,
                  !isSkipSegmentFocused,
                  !isNextEpisodeFocused else { return }
            DispatchQueue.main.async {
                focusedControl = initialFocusControl
            }
        }
        .onChange(of: viewModel.isAwaitingStreamStart) { _, isAwaiting in
            guard !isAwaiting,
                  viewModel.showControls,
                  !viewModel.isSwitchingSource,
                  !viewModel.isReloadingStream,
                  !viewModel.isAdvancingEpisode,
                  !viewModel.controlsAutoHideSuspended,
                  !viewModel.showSettingsPanel,
                  !viewModel.showScenePanel,
                  !viewModel.isSceneDetailVisible,
                  viewModel.sidePanel == nil,
                  !viewModel.postPlayState.isVisible,
                  !viewModel.showPauseOverlay,
                  !isSkipSegmentFocused,
                  !isNextEpisodeFocused else { return }
            DispatchQueue.main.async {
                focusedControl = initialFocusControl
            }
        }
        .onChange(of: viewModel.isTimelineFocused) { _, isTimelineFocused in
            guard !viewModel.controlsAutoHideSuspended else { return }
            if isTimelineFocused,
               viewModel.showControls,
               !viewModel.showPauseOverlay,
               !viewModel.postPlayState.isVisible,
               !isSkipSegmentFocused,
               !isNextEpisodeFocused,
               focusedControl != .timeline {
                DispatchQueue.main.async {
                    focusedControl = initialFocusControl
                }
            }
        }
        .onChange(of: viewModel.isLiveStream) { _, isLive in
            if isLive, focusedControl == .timeline, activeQuickMenu == nil {
                DispatchQueue.main.async { focusedControl = initialFocusControl }
            }
        }
        .onChange(of: viewModel.showPauseOverlay) { _, visible in
            if visible { focusedControl = nil }
        }
        .onChange(of: viewModel.postPlayState.isVisible) { _, visible in
            if visible { focusedControl = nil }
        }
        .onChange(of: isSkipSegmentFocused) { _, isFocused in
            if isFocused { focusedControl = nil }
        }
        .onChange(of: isNextEpisodeFocused) { _, isFocused in
            if isFocused {
                focusedControl = nil
            } else if canRestoreFocusAfterNextEpisode {
                DispatchQueue.main.async {
                    guard canRestoreFocusAfterNextEpisode else { return }
                    focusedControl = initialFocusControl
                }
            }
        }
        .onChange(of: viewModel.isHoldingSeek) { _, isHolding in
            guard didReportPlaybackStarted, !viewModel.controlsAutoHideSuspended else { return }
            if isHolding, viewModel.showControls {
                DispatchQueue.main.async {
                    focusedControl = .timeline
                }
            }
        }
        .onChange(of: focusedControl) { oldControl, newControl in
            if oldControl != .timeline && newControl == .timeline {
                viewModel.suppressTimelineDownBriefly()
            } else if oldControl == .timeline, let newControl, newControl != .timeline {
                viewModel.suppressTransportUpBriefly()
            }
            if newControl != nil {
                isAuxiliaryCardFocusActive = false
            }
            // Keep this in lockstep with focus so hold-to-seek gating is correct
            // even before the next render cycle.
            let onTimeline = (newControl == .timeline)
            viewModel.setTimelineFocused(onTimeline)
            // Opt-in breadcrumbs only: native Menu has no explicit presentation binding.
            // These record focus transitions, not confirmed menu-open/menu-close events.
            if newControl == nil {
                if oldControl == .audio {
                    PlaybackTimelineRecorder.record(.audioMenuFocusLeft, engine: viewModel.activeEngineKind)
                } else if oldControl == .subtitles {
                    PlaybackTimelineRecorder.record(.subtitleMenuFocusLeft, engine: viewModel.activeEngineKind)
                }
            } else if oldControl == nil {
                if newControl == .audio {
                    PlaybackTimelineRecorder.record(.audioMenuFocusReturned, engine: viewModel.activeEngineKind)
                } else if newControl == .subtitles {
                    PlaybackTimelineRecorder.record(.subtitleMenuFocusReturned, engine: viewModel.activeEngineKind)
                }
            }
            if activeQuickMenu != nil { return }
            if onTimeline {
                viewModel.setControlsAutoHideSuspended(false)
                viewModel.scheduleControlsHide(after: 5.0)
            } else if newControl != nil {
                // Closing a quick menu clears suspension before focus returns.
                if viewModel.controlsAutoHideSuspended {
                    viewModel.setControlsAutoHideSuspended(false)
                }
                viewModel.scheduleControlsHide(after: 10.0)
            }
        }
        .onChange(of: controlsInteractable) { _, isInteractable in
            if !isInteractable {
                closeQuickMenu(restoreFocus: false)
            }
        }
        .onChange(of: isControlsLayerVisible) { _, isVisible in
            if !isVisible {
                closeQuickMenu(restoreFocus: false)
            }
        }
        .onChange(of: viewModel.isScrubbing) { _, isScrubbing in
            if isScrubbing {
                closeQuickMenu(restoreFocus: false)
            }
        }
        .onChange(of: transportFocusOrder) { _, order in
            if let activeQuickMenu, !order.contains(activeQuickMenu.focusKey) {
                closeQuickMenu(restoreFocus: false)
            }
        }
        .onDisappear {
            closeQuickMenu(restoreFocus: false)
            viewModel.setTimelineFocused(false)
            viewModel.setControlsAutoHideSuspended(false)
            isAuxiliaryCardFocusActive = false
        }
    }

    private func handleExit() {
        if isNamingSubtitlePreset {
            isNamingSubtitlePreset = false
            renamingPresetID = nil
            return
        }
        if activeQuickMenu != nil {
            handleQuickMenuBack()
            return
        }
        PlaybackTimelineRecorder.record(.controlsExitReceived, engine: viewModel.activeEngineKind)
        onRemoteBackAction()
    }

    private func presentQuickMenu(_ menu: PlayerQuickMenu) {
        guard activeQuickMenu == nil else { return }
        quickMenuPage = .root
        quickMenuReturnFocusID = nil
        quickMenuPresentationID = UUID()
        activeQuickMenu = menu
        focusedControl = nil
        isQuickMenuPresented = true
        viewModel.setControlsAutoHideSuspended(true)
    }

    private func closeQuickMenu(restoreFocus: Bool = true) {
        guard activeQuickMenu != nil else { return }
        let origin = activeQuickMenu?.focusKey
        activeQuickMenu = nil
        quickMenuPage = .root
        quickMenuReturnFocusID = nil
        isQuickMenuPresented = false
        viewModel.setControlsAutoHideSuspended(false)

        guard restoreFocus,
              let origin,
              controlsInteractable,
              viewModel.showControls else { return }

        focusedControl = origin
        viewModel.scheduleControlsHide(after: 10.0)
        DispatchQueue.main.async {
            guard activeQuickMenu == nil,
                  !isQuickMenuPresented,
                  controlsInteractable,
                  viewModel.showControls else { return }
            focusedControl = origin
        }
    }

    private func handleQuickMenuBack() {
        guard activeQuickMenu != nil else { return }
        if quickMenuPage == .root { closeQuickMenu() } else { quickMenuPage = quickMenuPage.above }
    }

    private func showQuickMenuPage(
        _ page: PlayerQuickMenuPage,
        returningTo focusID: String
    ) {
        if phonePage == nil { quickMenuReturnFocusID = focusID }
        quickMenuPage = page
    }

    private func initialQuickMenuFocusID(for menu: PlayerQuickMenu) -> String? {
        switch quickMenuPage {
        case .root:
            if let returnID = quickMenuReturnFocusID {
                return returnID
            }
            switch menu {
            case .subtitles:
                if viewModel.isPrimaryGeneratedSubtitleSelected { return "subtitle.generated.primary" }
                if subtitleNoneOption?.isSelected == true && !viewModel.isPrimaryGeneratedSubtitleSelected { return "subtitle.none" }
                if let selectedGroup = subtitleLanguageGroups.first(where: \.hasSelected) {
                    return subtitleLanguageRowID(selectedGroup.language)
                }
                if subtitleNoneOption != nil { return "subtitle.none" }
                if let group = subtitleLanguageGroups.first {
                    return subtitleLanguageRowID(group.language)
                }
                return "subtitle.style"
            case .audio:
                if let track = orderedAudioTracks.first(where: \.isSelected) ?? orderedAudioTracks.first {
                    return audioTrackRowID(track)
                }
                if viewModel.supportsAudioProcessing { return "audio.enhance" }
                return "quick-menu.close"
            case .speed:
                return speedRowID(viewModel.playbackSpeed)
            case .engine:
                return viewModel.activeEngineKind == .aether ? "engine.aether" : "engine.mpv"
            }
        case .subtitleLanguage(let language):
            guard let group = subtitleLanguageGroups.first(where: { $0.language == language }) else { return nil }
            return group.selectedOption.map(subtitleOptionRowID) ?? group.options.first.map(subtitleOptionRowID)
        case .subtitleStyle:
            if let active = SubtitleStylePresetStore.shared.activePreset(for: viewModel.subtitleStyle) {
                return "subtitle.style.\(active.id)"
            }
            return SubtitleStylePresetStore.shared.allPresets().first.map { "subtitle.style.\($0.id)" }
        case .secondarySubtitles:
            if viewModel.isSecondaryGeneratedSubtitleSelected { return "subtitle.generated.secondary" }
            if !viewModel.hasActiveSecondarySubtitle { return "subtitle.secondary.none" }
            if let selectedGroup = secondarySubtitleLanguageGroups.first(where: \.hasSelected) {
                return secondarySubtitleLanguageRowID(selectedGroup.language)
            }
            return "subtitle.secondary.none"
        case .secondarySubtitleLanguage(let language):
            guard let group = secondarySubtitleLanguageGroups.first(where: { $0.language == language }) else { return nil }
            return group.selectedOption.map(secondarySubtitleOptionRowID) ?? group.options.first.map(secondarySubtitleOptionRowID)
        case .audioDialogue:
            return "audio.dialogue.\(viewModel.enhanceDialogueMode.rawValue)"
        case .audioLoudness:
            return "audio.loudness.\(loudnessTargetPreset)"
        }
    }

    private func quickMenuPageID(for menu: PlayerQuickMenu) -> String {
        switch quickMenuPage {
        case .root:
            switch menu {
            case .subtitles: return "subtitles.root"
            case .audio: return "audio.root"
            case .speed: return "speed.root"
            case .engine: return "engine.root"
            }
        case .subtitleLanguage(let language):
            return "subtitles.language.\(language)"
        case .subtitleStyle:
            return "subtitles.style"
        case .secondarySubtitles:
            return "subtitles.secondary"
        case .secondarySubtitleLanguage(let language):
            return "subtitles.secondary.language.\(language)"
        case .audioDialogue:
            return "audio.dialogue"
        case .audioLoudness:
            return "audio.loudness"
        }
    }

    private func quickMenuTitle(for menu: PlayerQuickMenu) -> String {
        switch quickMenuPage {
        case .root:
            switch menu {
            case .subtitles:
                return L10n.string("playback_section_subtitles", fallback: "Subtitles")
            case .audio:
                return viewModel.supportsAudioProcessing
                    ? "Audio"
                    : L10n.string("player_audio_tracks", fallback: "Audio Tracks")
            case .speed:
                return L10n.string("player_speed_title", fallback: "Playback Speed")
            case .engine:
                return L10n.string("player_engine_title", fallback: "Playback Engine")
            }
        case .subtitleLanguage(let language):
            return language
        case .subtitleStyle:
            return L10n.string("subtitle_style_title", fallback: "Subtitle Style")
        case .secondarySubtitles:
            return L10n.string("player_secondary_subtitle_title", fallback: "Secondary Subtitle")
        case .secondarySubtitleLanguage(let language):
            return language
        case .audioDialogue:
            return L10n.string("player_enhance_dialogue", fallback: "Enhance Dialogue")
        case .audioLoudness:
            return L10n.string("tvos_settings_loudness_target", fallback: "Loudness Target")
        }
    }

    private struct QuickMenuBuilder {
        var items: [PlayerQuickMenuItem] = []
        var actions: [String: () -> Void] = [:]

        mutating func addRow(
            id: String,
            title: String,
            subtitle: String? = nil,
            systemImage: String? = nil,
            isSelected: Bool = false,
            isDisabled: Bool = false,
            showsChevron: Bool = false,
            closesMenu: Bool = false,
            action: @escaping () -> Void = {}
        ) {
            items.append(.row(PlayerQuickMenuRow(
                id: id,
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                isSelected: isSelected,
                isDisabled: isDisabled,
                showsChevron: showsChevron,
                closesMenu: closesMenu
            )))
            actions[id] = action
        }

        mutating func addSeparator(id: String) {
            items.append(.separator(id: id))
        }

        mutating func addSectionHeader(id: String, title: String, isCompactTop: Bool = false) {
            items.append(.sectionHeader(id: id, title: title, isCompactTop: isCompactTop))
        }
    }

    func buildQuickMenuSnapshot(for menu: PlayerQuickMenu) -> PlayerQuickMenuSnapshot {
        var builder = QuickMenuBuilder()

        switch quickMenuPage {
        case .root:
            switch menu {
            case .subtitles:
                appendSubtitleRootItems(into: &builder)
            case .audio:
                appendAudioRootItems(into: &builder)
            case .speed:
                for speed in PlaybackSpeed.allCases {
                    builder.addRow(
                        id: speedRowID(speed),
                        title: Self.speedTitle(for: speed),
                        isSelected: viewModel.playbackSpeed == speed,
                        closesMenu: true
                    ) {
                        viewModel.setSpeed(speed)
                        viewModel.showPlayerToast("Speed \(speed.label)")
                    }
                }
            case .engine:
                let aetherUnavailable = viewModel.activeEngineKind != .aether
                    ? viewModel.engineSwitchUnavailabilityReason(for: .aether)
                    : nil
                builder.addRow(
                    id: "engine.aether",
                    title: "AetherEngine",
                    subtitle: aetherUnavailable ?? L10n.string("player_engine_aether_subtitle", fallback: "Native & hardware decode"),
                    isSelected: viewModel.activeEngineKind == .aether,
                    isDisabled: aetherUnavailable != nil,
                    closesMenu: true
                ) {
                    viewModel.switchPlaybackEngine(to: .aether)
                }

                let mpvUnavailable = viewModel.activeEngineKind != .mpv
                    ? viewModel.engineSwitchUnavailabilityReason(for: .mpv)
                    : nil
                builder.addRow(
                    id: "engine.mpv",
                    title: "MPVKit",
                    subtitle: mpvUnavailable ?? L10n.string("player_engine_mpv_subtitle", fallback: "Compatibility player"),
                    isSelected: viewModel.activeEngineKind == .mpv,
                    isDisabled: mpvUnavailable != nil,
                    closesMenu: true
                ) {
                    viewModel.switchPlaybackEngine(to: .mpv)
                }
            }

        case .subtitleLanguage(let language):
            if let group = subtitleLanguageGroups.first(where: { $0.language == language }) {
                let hasBothSections = !group.builtInOptions.isEmpty && !group.externalOptions.isEmpty
                if !group.builtInOptions.isEmpty {
                    if hasBothSections {
                        builder.addSectionHeader(
                            id: "subtitle.section.built-in",
                            title: L10n.string("tvos_settings_option_built_in", fallback: "Built-In"),
                            isCompactTop: true
                        )
                    }
                    for option in group.builtInOptions {
                        let labels = SubtitleMenuFormatter.builtInMenuLabels(option: option)
                        builder.addRow(
                            id: subtitleOptionRowID(option),
                            title: labels.title,
                            subtitle: labels.subtitle,
                            isSelected: option.isSelected,
                            closesMenu: true
                        ) {
                            viewModel.selectSubtitle(option)
                        }
                    }
                }
                if !group.externalOptions.isEmpty {
                    if hasBothSections {
                        builder.addSeparator(id: "subtitle.section.sep")
                        builder.addSectionHeader(
                            id: "subtitle.section.external",
                            title: L10n.string("player_external_subtitles", fallback: "External Subtitles"),
                            isCompactTop: false
                        )
                    }
                    for option in group.externalOptions {
                        let labels = SubtitleMenuFormatter.groupedExternalMenuLabels(option: option)
                        builder.addRow(
                            id: subtitleOptionRowID(option),
                            title: labels.title,
                            subtitle: labels.subtitle,
                            isSelected: option.isSelected,
                            closesMenu: true
                        ) {
                            viewModel.selectSubtitle(option)
                        }
                    }
                }
            }

        case .subtitleStyle:
            let activeID = SubtitleStylePresetStore.shared.activePreset(for: viewModel.subtitleStyle)?.id
            for preset in SubtitleStylePresetStore.shared.allPresets() {
                builder.addRow(
                    id: "subtitle.style.\(preset.id)",
                    title: preset.name,
                    isSelected: activeID == preset.id,
                    closesMenu: true
                ) {
                    SubtitleStylePresetStore.shared.applyPreset(preset)
                    viewModel.applySubtitleStyle()
                    viewModel.showPlayerToast(L10n.format("subtitle_style_applied_toast", fallback: "Style: %@", preset.name))
                }
            }

        case .secondarySubtitles:
            builder.addRow(
                id: "subtitle.secondary.position",
                title: L10n.string("player_secondary_subtitle_position", fallback: "Position"),
                subtitle: viewModel.secondarySubtitlePosition.displayTitle,
                systemImage: "arrow.up.and.down"
            ) {
                let all = DualSubtitlePosition.allCases
                let nextIndex = ((all.firstIndex(of: viewModel.secondarySubtitlePosition) ?? 0) + 1) % all.count
                viewModel.setSecondarySubtitlePosition(all[nextIndex])
            }
            builder.addSeparator(id: "subtitle.secondary.sep")
            let offTrack = viewModel.subtitles.first(where: { $0.id == "off" })
                ?? SubtitleTrack(id: "off", name: "Off", language: "", isSelected: false, isSecondarySelected: true)
            builder.addRow(
                id: "subtitle.secondary.none",
                title: L10n.string("action_none", fallback: "None"),
                isSelected: !viewModel.hasActiveSecondarySubtitle,
                closesMenu: true
            ) {
                viewModel.selectSecondarySubtitle(offTrack)
            }
            if viewModel.offersGeneratedSubtitles {
                builder.addRow(
                    id: "subtitle.generated.secondary",
                    title: L10n.string("player_generated_subs_title", fallback: "English (Generated)"),
                    subtitle: viewModel.generatedSubtitleStatusText,
                    systemImage: "waveform",
                    isSelected: viewModel.isSecondaryGeneratedSubtitleSelected,
                    closesMenu: viewModel.speechModelState == .ready
                ) {
                    viewModel.selectGeneratedSubtitle(slot: .secondary)
                }
            }
            for group in secondarySubtitleLanguageGroups {
                let selectedTitle = group.selectedOption.map { SubtitleMenuFormatter.optionDisplayTitle(for: $0) } ?? ""
                let subtitle = !selectedTitle.isEmpty
                    && selectedTitle.caseInsensitiveCompare(group.language) != .orderedSame
                    ? selectedTitle
                    : nil
                let rowID = secondarySubtitleLanguageRowID(group.language)
                builder.addRow(
                    id: rowID,
                    title: group.language,
                    subtitle: subtitle,
                    isSelected: group.hasSelected,
                    showsChevron: true
                ) {
                    showQuickMenuPage(.secondarySubtitleLanguage(group.language), returningTo: rowID)
                }
            }

        case .secondarySubtitleLanguage(let language):
            if let group = secondarySubtitleLanguageGroups.first(where: { $0.language == language }) {
                let hasBothSections = !group.builtInOptions.isEmpty && !group.externalOptions.isEmpty
                if !group.builtInOptions.isEmpty {
                    if hasBothSections {
                        builder.addSectionHeader(
                            id: "subtitle.secondary.section.built-in",
                            title: L10n.string("tvos_settings_option_built_in", fallback: "Built-In"),
                            isCompactTop: true
                        )
                    }
                    for option in group.builtInOptions {
                        let labels = SubtitleMenuFormatter.builtInMenuLabels(option: option)
                        builder.addRow(
                            id: secondarySubtitleOptionRowID(option),
                            title: labels.title,
                            subtitle: labels.subtitle,
                            isSelected: option.isSelected,
                            closesMenu: true
                        ) {
                            selectSecondarySubtitlePickerOption(option)
                        }
                    }
                }
                if !group.externalOptions.isEmpty {
                    if hasBothSections {
                        builder.addSeparator(id: "subtitle.secondary.section.sep")
                        builder.addSectionHeader(
                            id: "subtitle.secondary.section.external",
                            title: L10n.string("player_external_subtitles", fallback: "External Subtitles"),
                            isCompactTop: false
                        )
                    }
                    for option in group.externalOptions {
                        let labels = SubtitleMenuFormatter.groupedExternalMenuLabels(option: option)
                        builder.addRow(
                            id: secondarySubtitleOptionRowID(option),
                            title: labels.title,
                            subtitle: labels.subtitle,
                            isSelected: option.isSelected,
                            closesMenu: true
                        ) {
                            selectSecondarySubtitlePickerOption(option)
                        }
                    }
                }
            }

        case .audioDialogue:
            let dialogue = Self.dialogueMenuItems(selectedMode: viewModel.enhanceDialogueMode) { [weak viewModel] in
                viewModel?.setEnhanceDialogueMode($0)
            }
            builder.items = dialogue.items
            builder.actions = dialogue.actions

        case .audioLoudness:
            for preset in ["standard", "night", "boost"] {
                builder.addRow(
                    id: "audio.loudness.\(preset)",
                    title: loudnessTargetPresetTitle(preset),
                    isSelected: loudnessTargetPreset == preset,
                    closesMenu: true
                ) {
                    loudnessTargetPreset = preset
                    viewModel.updateLoudnessTarget()
                }
            }
        }

        return PlayerQuickMenuSnapshot(
            content: PlayerQuickMenuContent(
                pageID: quickMenuPageID(for: menu),
                header: quickMenuTitle(for: menu),
                items: builder.items,
                canPopBack: quickMenuPage != .root,
                initialFocusID: phonePage == nil ? initialQuickMenuFocusID(for: menu) : nil
            ),
            actions: builder.actions
        )
    }

    static func dialogueMenuItems(
        selectedMode: EnhanceDialogueMode,
        onSelect: @escaping (EnhanceDialogueMode) -> Void
    ) -> (items: [PlayerQuickMenuItem], actions: [String: () -> Void]) {
        var builder = QuickMenuBuilder()
        for mode in EnhanceDialogueMode.allCases {
            builder.addRow(
                id: "audio.dialogue.\(mode.rawValue)",
                title: mode.title,
                isSelected: selectedMode == mode,
                closesMenu: false
            ) {
                onSelect(mode)
            }
        }
        return (builder.items, builder.actions)
    }

    private func appendSubtitleRootItems(into builder: inout QuickMenuBuilder) {
        let activeAddonSubtitle = viewModel.activeAddonSubtitle
        let autoSyncState = activeAddonSubtitle.flatMap { viewModel.subtitleAutoSyncStates[$0.url] }
        let isSubtitleAutoSyncUsingOriginal = activeAddonSubtitle.map {
            viewModel.isSubtitleAutoSyncUsingOriginal($0.url)
        } ?? false
        let syncActionTitle: String = {
            switch autoSyncState {
            case .checking?:
                return L10n.string("player_autosync_running", fallback: "Checking…")
            case .synced?:
                return L10n.string(
                    isSubtitleAutoSyncUsingOriginal
                        ? "player_subtitle_autosync_original"
                        : "player_autosync_subtitle_synced",
                    fallback: isSubtitleAutoSyncUsingOriginal ? "Original Timing" : "Subtitle Synced"
                )
            case .kept(.inSync)?:
                return L10n.string("player_subtitle_autosync_in_sync_short", fallback: "In Sync")
            default:
                return L10n.string("player_autosync_sync_subtitle", fallback: "Sync Subtitle")
            }
        }()
        let audioSyncStatus = viewModel.audioSyncStatus.flatMap {
            $0.subtitleURL == activeAddonSubtitle?.url ? $0 : nil
        }
        let audioSyncTimingStatus = viewModel.audioSyncTimingStatusForCurrentSubtitle
        let isAudioSyncRunningForSelectedSubtitle = viewModel.isAudioSyncRunning
            && audioSyncStatus?.isRunning == true
        let isAudioSyncAppliedForSelectedSubtitle = audioSyncTimingStatus != nil
        let isAudioSyncUsingOriginalTiming = audioSyncTimingStatus?.isOriginalTimingSelected ?? false
        let canToggleAudioSyncTiming = audioSyncTimingStatus.map {
            $0.originalDelayMs != $0.syncedDelayMs
        } ?? false
        let canToggleAudioSync = activeAddonSubtitle != nil
            && (isAudioSyncRunningForSelectedSubtitle || viewModel.activeEngineKind == .aether)

        switch autoSyncState {
        case .synced?:
            builder.addRow(
                id: "subtitle.sync.status",
                title: syncActionTitle,
                systemImage: isSubtitleAutoSyncUsingOriginal ? "clock" : "checkmark.circle",
                isDisabled: true
            )
            builder.addRow(
                id: "subtitle.sync.timing",
                title: L10n.string(
                    isSubtitleAutoSyncUsingOriginal
                        ? "player_autosync_use_synced"
                        : "player_subtitle_autosync_original",
                    fallback: isSubtitleAutoSyncUsingOriginal ? "Synced Timing" : "Original Timing"
                ),
                systemImage: isSubtitleAutoSyncUsingOriginal ? "checkmark.circle" : "arrow.uturn.backward"
            ) {
                viewModel.toggleSubtitleAutoSyncTiming()
            }
        case .kept(.inSync)?:
            builder.addRow(
                id: "subtitle.sync.status",
                title: syncActionTitle,
                systemImage: "checkmark.circle",
                isDisabled: true
            )
        case .checking?:
            builder.addRow(
                id: "subtitle.sync.status",
                title: syncActionTitle,
                systemImage: "arrow.triangle.2.circlepath",
                isDisabled: true
            )
        default:
            builder.addRow(
                id: "subtitle.sync.run",
                title: syncActionTitle,
                systemImage: "arrow.triangle.2.circlepath",
                isDisabled: activeAddonSubtitle == nil
            ) {
                runSubtitleAutoSync()
            }
        }

        if isAudioSyncAppliedForSelectedSubtitle {
            builder.addRow(
                id: "subtitle.audio-sync.status",
                title: L10n.string(
                    isAudioSyncUsingOriginalTiming
                        ? "player_subtitle_autosync_original"
                        : "player_autosync_audio_synced",
                    fallback: isAudioSyncUsingOriginalTiming ? "Original Timing" : "Synced by Audio"
                ),
                systemImage: isAudioSyncUsingOriginalTiming ? "clock" : "checkmark.circle",
                isDisabled: true
            )
            if canToggleAudioSyncTiming {
                builder.addRow(
                    id: "subtitle.audio-sync.timing",
                    title: L10n.string(
                        isAudioSyncUsingOriginalTiming
                            ? "player_autosync_use_synced"
                            : "player_subtitle_autosync_original",
                        fallback: isAudioSyncUsingOriginalTiming ? "Synced Timing" : "Original Timing"
                    ),
                    systemImage: isAudioSyncUsingOriginalTiming ? "checkmark.circle" : "arrow.uturn.backward"
                ) {
                    viewModel.toggleAudioSyncTiming()
                }
            }
        } else {
            builder.addRow(
                id: "subtitle.audio-sync.toggle",
                title: L10n.string(
                    isAudioSyncRunningForSelectedSubtitle ? "player_autosync_audio_stop" : "player_autosync_audio",
                    fallback: isAudioSyncRunningForSelectedSubtitle ? "Stop Listening" : "Sync by Audio"
                ),
                systemImage: isAudioSyncRunningForSelectedSubtitle ? "stop.circle" : "waveform",
                isDisabled: !canToggleAudioSync,
                closesMenu: true
            ) {
                if viewModel.isAudioSyncRunning,
                   let activeAddonSubtitle,
                   viewModel.audioSyncStatus?.subtitleURL != activeAddonSubtitle.url {
                    viewModel.startAudioSync()
                } else {
                    viewModel.toggleAudioSync()
                }
            }
        }

        builder.addRow(
            id: "subtitle.style",
            title: L10n.string("subtitle_style_title", fallback: "Subtitle Style"),
            subtitle: SubtitleStylePresetStore.shared.activePresetTitle(for: viewModel.subtitleStyle),
            systemImage: "textformat",
            showsChevron: true
        ) {
            showQuickMenuPage(.subtitleStyle, returningTo: "subtitle.style")
        }

        builder.addRow(
            id: "subtitle.secondary",
            title: L10n.string("player_secondary_subtitle_title", fallback: "Secondary Subtitle"),
            subtitle: viewModel.secondarySubtitleSummaryText,
            systemImage: "captions.bubble",
            showsChevron: true
        ) {
            showQuickMenuPage(.secondarySubtitles, returningTo: "subtitle.secondary")
        }

        builder.addSeparator(id: "subtitle.tracks.sep")

        if let none = subtitleNoneOption {
            builder.addRow(
                id: "subtitle.none",
                title: L10n.string("action_none", fallback: "None"),
                isSelected: none.isSelected && !viewModel.isPrimaryGeneratedSubtitleSelected,
                closesMenu: true
            ) {
                viewModel.selectSubtitle(none)
            }
        }

        if viewModel.offersGeneratedSubtitles {
            builder.addRow(
                id: "subtitle.generated.primary",
                title: L10n.string("player_generated_subs_title", fallback: "English (Generated)"),
                subtitle: viewModel.generatedSubtitleStatusText,
                systemImage: "waveform",
                isSelected: viewModel.isPrimaryGeneratedSubtitleSelected,
                closesMenu: viewModel.speechModelState == .ready
            ) {
                viewModel.selectGeneratedSubtitle(slot: .primary)
            }
        }

        for group in subtitleLanguageGroups {
            let selectedTitle = group.selectedOption.map { SubtitleMenuFormatter.optionDisplayTitle(for: $0) } ?? ""
            let baseSubtitle = !selectedTitle.isEmpty
                && selectedTitle.caseInsensitiveCompare(group.language) != .orderedSame
                ? selectedTitle
                : nil
            let subtitle: String?
            if group.hasSelected && viewModel.isSubtitleLoading {
                let loadingText = L10n.string("player_subtitles_loading", fallback: "Loading…")
                subtitle = baseSubtitle.map { "\($0) · \(loadingText)" } ?? loadingText
            } else {
                subtitle = baseSubtitle
            }
            let rowID = subtitleLanguageRowID(group.language)
            builder.addRow(
                id: rowID,
                title: group.language,
                subtitle: subtitle,
                isSelected: group.hasSelected,
                showsChevron: true
            ) {
                showQuickMenuPage(.subtitleLanguage(group.language), returningTo: rowID)
            }
        }
    }

    private func appendAudioRootItems(into builder: inout QuickMenuBuilder) {
        if viewModel.supportsAudioProcessing {
            builder.addRow(
                id: "audio.enhance",
                title: L10n.string("player_enhance_dialogue", fallback: "Enhance Dialogue"),
                subtitle: viewModel.enhanceDialogueMode.title,
                systemImage: "waveform",
                showsChevron: true
            ) {
                showQuickMenuPage(.audioDialogue, returningTo: "audio.enhance")
            }
            builder.addRow(
                id: "audio.reduce-loud-sounds",
                title: L10n.string("player_reduce_loud_sounds", fallback: "Reduce Loud Sounds"),
                isSelected: viewModel.isReduceLoudSoundsActive,
                closesMenu: true
            ) {
                viewModel.toggleReduceLoudSounds()
            }
            if loudnessNormalizer {
                builder.addRow(
                    id: "audio.loudness",
                    title: L10n.string("tvos_settings_loudness_target", fallback: "Loudness Target"),
                    subtitle: loudnessTargetPresetTitle(loudnessTargetPreset),
                    showsChevron: true
                ) {
                    showQuickMenuPage(.audioLoudness, returningTo: "audio.loudness")
                }
            }
        }

        if viewModel.supportsExternalAudioSource {
            if viewModel.supportsAudioProcessing {
                builder.addSeparator(id: "audio.secondary.sep")
            }
            let secondarySubtitle: String? = {
                switch viewModel.externalAudioState {
                case .idle:
                    return nil
                case .resolving(let name):
                    return "Resolving \(name)…"
                case .syncing(let name):
                    return "Syncing \(name)…"
                case .active(let info):
                    let offsetText = ExternalAudioFormatting.offsetLabel(seconds: info.offsetSeconds)
                    return info.isResyncing ? "Re-syncing…" : "\(info.sourceName) (\(offsetText))"
                }
            }()
            builder.addRow(
                id: "audio.secondary.pick",
                title: viewModel.externalAudioState.isActive
                    ? "Change Secondary Audio Source…"
                    : "Audio from Another Source…",
                subtitle: secondarySubtitle,
                systemImage: "waveform.badge.plus",
                isDisabled: viewModel.externalAudioState.isBusy,
                closesMenu: true
            ) {
                viewModel.openSidePanel(.secondaryAudioSources)
            }
            if let activeInfo = viewModel.externalAudioState.activeInfo {
                builder.addRow(
                    id: "audio.secondary.resync",
                    title: "Re-sync Secondary Audio Here",
                    subtitle: "Offset: \(ExternalAudioFormatting.offsetLabel(seconds: activeInfo.offsetSeconds))",
                    systemImage: "arrow.triangle.2.circlepath",
                    isDisabled: activeInfo.isResyncing,
                    closesMenu: true
                ) {
                    viewModel.resyncExternalAudioAtCurrentPosition()
                }
                builder.addRow(
                    id: "audio.secondary.remove",
                    title: "Remove Secondary Audio",
                    systemImage: "xmark.circle",
                    closesMenu: true
                ) {
                    viewModel.detachExternalAudio()
                }
                if !viewModel.externalAudioTracks.isEmpty {
                    builder.addSectionHeader(
                        id: "audio.secondary.tracks.header",
                        title: "Secondary Source Tracks",
                        isCompactTop: false
                    )
                    for track in viewModel.externalAudioTracks {
                        builder.addRow(
                            id: "audio.secondary.track.\(track.id)",
                            title: Self.audioMenuTrackTitle(for: track),
                            isSelected: track.isSelected,
                            closesMenu: true
                        ) {
                            viewModel.selectExternalAudioTrack(track)
                        }
                    }
                }
            }
        }

        if !orderedAudioTracks.isEmpty {
            if viewModel.supportsAudioProcessing || viewModel.supportsExternalAudioSource {
                builder.addSeparator(id: "audio.tracks.sep")
                builder.addSectionHeader(
                    id: "audio.tracks.header",
                    title: L10n.string("player_audio_tracks", fallback: "Audio Tracks"),
                    isCompactTop: false
                )
            }
            for track in orderedAudioTracks {
                builder.addRow(
                    id: audioTrackRowID(track),
                    title: Self.audioMenuTrackTitle(for: track),
                    isSelected: track.isSelected,
                    closesMenu: true
                ) {
                    viewModel.selectAudio(track)
                }
            }
        }

        if !viewModel.supportsAudioProcessing && orderedAudioTracks.isEmpty && !viewModel.supportsExternalAudioSource {
            builder.addRow(
                id: "quick-menu.close",
                title: L10n.string("action_close", fallback: "Close"),
                closesMenu: true
            )
        }
    }

    private func subtitleLanguageRowID(_ language: String) -> String {
        "subtitle.language.\(language)"
    }

    private func subtitleOptionRowID(_ option: SubtitlePanelOption) -> String {
        "subtitle.option.\(option.id)"
    }

    private func secondarySubtitleLanguageRowID(_ language: String) -> String {
        "subtitle.secondary.language.\(language)"
    }

    private func secondarySubtitleOptionRowID(_ option: SubtitlePanelOption) -> String {
        "subtitle.secondary.option.\(option.id)"
    }

    private func audioTrackRowID(_ track: AudioTrack) -> String {
        "audio.track.\(track.id)"
    }

    private func speedRowID(_ speed: PlaybackSpeed) -> String {
        "speed.\(speed.rawValue)"
    }

    private func loudnessTargetPresetTitle(_ preset: String) -> String {
        switch preset {
        case "night":
            return L10n.string("tvos_settings_loudness_night", fallback: "Night Listening (-20 LUFS)")
        case "boost":
            return L10n.string("tvos_settings_loudness_boost", fallback: "Quiet Source Boost (-16 LUFS)")
        default:
            return L10n.string("tvos_settings_loudness_standard", fallback: "Cinema / Standard (-24 LUFS)")
        }
    }

    static func speedTitle(for speed: PlaybackSpeed) -> String {
        if speed == .normal {
            return "\(speed.label) (\(L10n.string("player_speed_normal", fallback: "Normal")))"
        }
        return speed.label
    }

    static func audioMenuTrackTitle(for track: AudioTrack) -> String {
        let rawName = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawLang = track.language.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawLangName = track.languageName.trimmingCharacters(in: .whitespacesAndNewlines)
        let langIdentifier = !rawLang.isEmpty ? rawLang : rawLangName
        let humanLanguage = SubtitleLanguagePreferences.humanLanguageName(from: langIdentifier)

        let isGenericTrack = rawName.isEmpty || rawName.range(of: #"^Track\s*\d+$"#, options: [.regularExpression, .caseInsensitive]) != nil
        if isGenericTrack {
            if !humanLanguage.isEmpty { return humanLanguage }
            return rawName.isEmpty ? L10n.format("player_track_format", fallback: "Track %d", track.id) : rawName
        }
        if (!rawLang.isEmpty && rawName.caseInsensitiveCompare(rawLang) == .orderedSame)
            || (!rawLangName.isEmpty && rawName.caseInsensitiveCompare(rawLangName) == .orderedSame) {
            return !humanLanguage.isEmpty ? humanLanguage : rawName.capitalized
        }
        if !humanLanguage.isEmpty {
            let codeToCheck = !rawLang.isEmpty ? rawLang : rawLangName
            if !codeToCheck.isEmpty {
                let pattern = #"^"# + NSRegularExpression.escapedPattern(for: codeToCheck) + #"\b[\s:_\-]*"#
                if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                    let range = NSRange(rawName.startIndex..<rawName.endIndex, in: rawName)
                    if let match = regex.firstMatch(in: rawName, options: [], range: range) {
                        let startIndex = rawName.index(rawName.startIndex, offsetBy: match.range.length)
                        let suffix = String(rawName[startIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if suffix.isEmpty { return humanLanguage }
                        if suffix.hasPrefix("(") || suffix.hasPrefix("[") { return "\(humanLanguage) \(suffix)" }
                        return "\(humanLanguage) (\(suffix))"
                    }
                }
            }
            if rawName.localizedCaseInsensitiveContains(humanLanguage) { return rawName }
            return "\(humanLanguage) (\(rawName))"
        }
        return rawName
    }

    private func selectSecondarySubtitlePickerOption(_ option: SubtitlePanelOption) {
        switch option.kind {
        case .track(let track):
            viewModel.selectSecondarySubtitle(track)
        case .external(let subtitle):
            viewModel.selectSecondaryExternalSubtitle(subtitle)
        case .generatedEnglish:
            viewModel.selectGeneratedSubtitle(slot: .secondary)
        }
    }

    private func runSubtitleAutoSync() {
        guard let activeAddonSubtitle = viewModel.activeAddonSubtitle else { return }
        switch viewModel.subtitleAutoSyncStates[activeAddonSubtitle.url] {
        case .checking?, .synced?, .kept(.inSync)?:
            return
        default:
            viewModel.runSubtitleAutoSyncNow()
        }
    }

    private var isPlaybackStarted: Bool {
        viewModel.status == .playing || viewModel.status == .paused || viewModel.time.duration > 0 || viewModel.isLiveStream || viewModel.hasRenderedFirstFrame
    }

    private var initialFocusControl: PlayerControlFocus {
        guard didReportPlaybackStarted else { return .settings }
        return PlayerControlsStartupFocusPolicy.initialFocus(
            isLiveStream: viewModel.isLiveStream,
            transportFocusOrder: transportFocusOrder
        )
    }

    /// Transport + timeline are focusable whenever chrome is up. Do not gate on
    /// `focusedControl != .timeline` — toggling `.focusable` when moving between
    /// buttons left Select dead after visiting settings/episodes/sources.
    private var controlsInteractable: Bool {
        (viewModel.showControls || viewModel.isScrubbing)
            && !viewModel.isSwitchingSource
            && !viewModel.isAwaitingStreamStart
            && !viewModel.isReloadingStream
            && !viewModel.isAdvancingEpisode
            && !viewModel.showPauseOverlay
            && !viewModel.showSettingsPanel
            && !viewModel.showScenePanel
            && !viewModel.isSceneDetailVisible
            && !viewModel.postPlayState.isVisible
            && viewModel.sidePanel == nil
    }

    private var canMoveFocusAfterPlaybackStarts: Bool {
        controlsInteractable
            && activeQuickMenu == nil
            && requestedFocus == nil
            && !viewModel.controlsAutoHideSuspended
            && !isSkipSegmentFocused
            && !isNextEpisodeFocused
    }

    private var canRestoreFocusAfterNextEpisode: Bool {
        controlsInteractable
            && focusedControl == nil
            && requestedFocus == nil
            && !viewModel.controlsAutoHideSuspended
            && !isSkipSegmentFocused
            && !isNextEpisodeFocused
    }

    /// Left-to-right order of currently visible transport buttons.
    private var transportFocusOrder: [PlayerControlFocus] {
        let liveButtons: [PlayerControlFocus] = viewModel.canShowLiveChannelsPanel
            ? [.liveMultiview, .livePrevChannel, .liveNextChannel, .liveChannels]
            : []
        return liveButtons + availableTransportButtons.map(\.focusKey) + [.settings]
    }

    private var availableTransportButtons: [TVPlayerButton] {
        Self.buttons(playerButtonOrder, of: viewModel, hasStarted: didReportPlaybackStarted) { button in
            switch button {
            case .pip: return playerShowPiP
            case .episodes: return playerShowEpisodes
            case .sources: return playerShowSources
            case .subtitles: return playerShowSubtitles
            case .audio: return playerShowAudio
            case .speed: return playerShowSpeed
            case .engine: return playerShowEngineSwitch
            }
        }
    }

    /// The buttons that make sense for what plays, without those hidden in Settings. The phone's page has the same ones.
    static func buttons(
        _ order: [TVPlayerButton], of viewModel: PlayerViewModel, hasStarted: Bool, isShown: (TVPlayerButton) -> Bool
    ) -> [TVPlayerButton] {
        order.filter { button in
            guard isShown(button) else { return false }
            switch button {
            case .pip: return hasStarted && viewModel.isPictureInPictureSupported
            case .episodes: return viewModel.canShowEpisodesPanel
            case .sources: return viewModel.canShowSourcesPanel
            case .subtitles: return hasStarted && viewModel.canPickSubtitles
            case .audio, .speed, .engine: return hasStarted
            }
        }
    }

    private func reloadPlayerButtonOrder() {
        let order = TVPlayerButtonOrder.currentOrder()
        guard playerButtonOrder != order else { return }
        playerButtonOrder = order
    }

    private var subtitleNoneOption: SubtitlePanelOption? {
        guard let off = viewModel.subtitles.first(where: { $0.id == "off" }) else { return nil }
        return SubtitlePanelOption(
            id: "off",
            kind: .track(off),
            badge: "",
            title: "None",
            detail: nil,
            language: "",
            isSelected: off.isSelected
        )
    }

    private var subtitlePickerOptions: [SubtitlePanelOption] {
        subtitlePanelOptions(for: viewModel)
    }

    private func isTransportButtonFocusable(_ key: PlayerControlFocus) -> Bool {
        guard activeQuickMenu == nil else { return false }
        guard controlsInteractable else { return false }
        guard key != .pip || didReportPlaybackStarted else { return false }
        return true
    }

    private func moveFocus(to control: PlayerControlFocus) {
        guard activeQuickMenu == nil else { return }
        focusedControl = control
    }

    /// Navigate from the control that *received* the move — not `focusedControl`,
    /// which may already have been updated by the spatial focus engine.
    private func handleMove(_ direction: MoveCommandDirection, from origin: PlayerControlFocus) {
        guard activeQuickMenu == nil else { return }
        guard !isSkipSegmentFocused, !isNextEpisodeFocused else { return }
        guard controlsInteractable else { return }
        guard origin != .timeline || didReportPlaybackStarted else { return }
        guard focusedControl != nil, !viewModel.controlsAutoHideSuspended else { return }

        // If we are currently holding to seek, stay on timeline and extend hold
        if viewModel.isHoldingSeek {
            if direction == .left || direction == .right {
                viewModel.handleMoveSeek(direction: direction)
            }
            return
        }

        if viewModel.moveSuppressed { return }
        if viewModel.isScrubbing && (direction == .up || direction == .down) { return }

        switch direction {
        case .up:
            viewModel.cancelMoveSeekTracking()
            if origin == .timeline {
                viewModel.suppressTransportUpBriefly()
                moveFocus(to: PlayerControlsVerticalNavigationPolicy.timelineUpTarget(transportFocusOrder: transportFocusOrder))
            } else if !PlayerControlsVerticalNavigationPolicy.canPromoteFromTransportUp(
                isTimelineFocused: viewModel.isTimelineFocused,
                isTransportUpSuppressed: viewModel.isTransportUpSuppressed
            ) {
                viewModel.suppressTransportUpBriefly()
                moveFocus(to: origin)
            } else if viewModel.showNextEpisodeCard {
                onFocusNextEpisode()
            } else if viewModel.showSkipSegmentCard || viewModel.showMarkCard {
                onFocusSkipSegment()
            } else {
                moveFocus(to: origin)
            }
        case .down:
            viewModel.cancelMoveSeekTracking()
            if origin != .timeline, !viewModel.isLiveStream {
                if didReportPlaybackStarted {
                    viewModel.suppressTimelineDownBriefly()
                    moveFocus(to: .timeline)
                }
            } else if origin != .timeline, viewModel.isLiveStream {
                if viewModel.isSceneEnabled {
                    viewModel.openScene()
                }
            } else if origin == .timeline {
                if PlayerControlsVerticalNavigationPolicy.canOpenSceneOnTimelineDown(
                    isSceneEnabled: viewModel.isSceneEnabled,
                    isTimelineFocused: viewModel.isTimelineFocused,
                    isTimelineDownSuppressed: viewModel.isTimelineDownSuppressed,
                    isAuxiliaryCardFocused: isAuxiliaryCardFocusActive || isSkipSegmentFocused || isNextEpisodeFocused,
                    isMoveSuppressed: viewModel.moveSuppressed
                ) {
                    viewModel.openScene()
                } else {
                    viewModel.suppressTimelineDownBriefly()
                    moveFocus(to: .timeline)
                }
            }
        case .left:
            if origin == .timeline, !viewModel.isLiveStream {
                if viewModel.isScrubbing {
                    viewModel.scrubJump(-Double(max(viewModel.seekStepSeconds * 4, 60)))
                }
                moveFocus(to: .timeline)
            } else if let index = transportFocusOrder.firstIndex(of: origin),
                      index > 0 {
                moveFocus(to: transportFocusOrder[index - 1])
            } else if origin == transportFocusOrder.first, viewModel.showSkipSegmentCard || viewModel.showMarkCard {
                onFocusSkipSegment()
            }
        case .right:
            if origin == .timeline, !viewModel.isLiveStream {
                if viewModel.isScrubbing {
                    viewModel.scrubJump(Double(max(viewModel.seekStepSeconds * 4, 60)))
                }
                moveFocus(to: .timeline)
            } else if let index = transportFocusOrder.firstIndex(of: origin),
                      index < transportFocusOrder.count - 1 {
                moveFocus(to: transportFocusOrder[index + 1])
            }
        default:
            break
        }
    }

    // MARK: - Playback title

    private var playbackTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let subtitle = playbackSubtitle {
                Text(subtitle)
                    .font(.system(size: 21, weight: .medium))
                    .foregroundColor(.white.opacity(0.76))
                    .lineLimit(1)
            }

            Text(viewModel.title)
                .font(.system(size: 38, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)

            // Settings → Streams → Show in player.
            if streamBadgesInPlayer, let filename = viewModel.playerBadgeFilename {
                PlayerStreamBadgeStrip(filename: filename)
                    .padding(.top, 6)
            }
        }
    }

    private var playbackSubtitle: String? { Self.playbackSubtitle(of: viewModel) }

    static func playbackSubtitle(of viewModel: PlayerViewModel) -> String? {
        let subtitle = viewModel.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !subtitle.isEmpty && subtitle != PlaybackMarkers.trailerSubtitle {
            let line = subtitle
                .replacingOccurrences(of: " · E", with: ", E")
                .replacingOccurrences(of: " · ", with: " • ")
            return AniListMetaBuilder.playerEpisodeLine(line, titleID: viewModel.activeMeta?.id)
        }
        if viewModel.isLiveStream,
           let current = IPTVChannelGuideLookup.currentProgramme(in: viewModel.liveProgrammes, at: Date()),
           current.title.localizedCaseInsensitiveCompare(viewModel.title) != .orderedSame {
            return current.title
        }
        return nil
    }

    // MARK: - Bottom controls

    private var bottomControls: some View {
        VStack(alignment: .leading, spacing: 24) {
            if !viewModel.isScrubbing {
                HStack(alignment: .bottom, spacing: 24) {
                    playbackTitle
                    Spacer(minLength: 24)
                    transportRow
                }
                    .transition(.opacity)
            }
            timelineBar
        }
        .padding(.horizontal, 60)
        .padding(.bottom, 54)
        .animation(.playerControls, value: viewModel.isScrubbing)
    }

    private var transportRow: some View {
        HStack(spacing: 18) {
            if viewModel.canShowLiveChannelsPanel {
                glassIconButton(
                    size: 70,
                    iconSize: 26,
                    focusKey: .liveMultiview,
                    isFocused: focusedControl == .liveMultiview
                ) {
                    onOpenLiveMultiview()
                } icon: {
                    Image(systemName: "rectangle.split.2x1")
                }
                .accessibilityLabel(L10n.string("iptv_multiview_title", fallback: "Multiview"))
                .id("live_multiview_button")

                glassIconButton(
                    size: 70,
                    iconSize: 26,
                    focusKey: .livePrevChannel,
                    isFocused: focusedControl == .livePrevChannel
                ) {
                    viewModel.zapLiveChannel(delta: -1)
                } icon: {
                    Image(systemName: "chevron.up")
                }
                .accessibilityLabel(L10n.string("iptv_player_prev_channel", fallback: "Previous Channel"))
                .id("live_prev_channel_button")

                glassIconButton(
                    size: 70,
                    iconSize: 26,
                    focusKey: .liveNextChannel,
                    isFocused: focusedControl == .liveNextChannel
                ) {
                    viewModel.zapLiveChannel(delta: 1)
                } icon: {
                    Image(systemName: "chevron.down")
                }
                .accessibilityLabel(L10n.string("iptv_player_next_channel", fallback: "Next Channel"))
                .id("live_next_channel_button")

                glassIconButton(
                    size: 70,
                    iconSize: 26,
                    focusKey: .liveChannels,
                    isFocused: focusedControl == .liveChannels
                ) {
                    viewModel.openSidePanel(.liveChannels)
                } icon: {
                    Image(systemName: "list.bullet.rectangle")
                }
                .accessibilityLabel(L10n.string("iptv_player_channels_title", fallback: "Live Channels"))
                .id("live_channels_button")
            }

            ForEach(availableTransportButtons) { button in
                transportButton(button)
            }

            glassIconButton(
                size: 70,
                iconSize: 30,
                focusKey: .settings,
                isFocused: focusedControl == .settings
            ) {
                viewModel.showSettingsPanel = true
            } icon: {
                Image(systemName: "ellipsis")
            }
            .id("settings_button")
        }
        .focusSection()
    }

    @ViewBuilder
    private func transportButton(_ button: TVPlayerButton) -> some View {
        switch button {
        case .pip:
            glassIconButton(
                size: 70,
                iconSize: 28,
                focusKey: .pip,
                isFocused: focusedControl == .pip
            ) {
                viewModel.togglePictureInPicture()
            } icon: {
                Image(systemName: "pip.enter")
            }
            .id("pip_button")

        case .episodes:
            glassIconButton(
                size: 70,
                iconSize: 28,
                focusKey: .episodes,
                isFocused: focusedControl == .episodes
            ) {
                viewModel.openSidePanel(.episodes)
            } icon: {
                // Shows that the series is playing in shuffle.
                Image(systemName: viewModel.isShufflingEpisodes ? "shuffle" : "list.bullet")
            }
            .id("episodes_button")

        case .sources:
            glassIconButton(
                size: 70,
                iconSize: 28,
                focusKey: .sources,
                isFocused: focusedControl == .sources
            ) {
                viewModel.openSidePanel(.sources)
            } icon: {
                Image(systemName: "square.stack.3d.up")
            }
            .id("sources_button")

        case .subtitles:
            glassIconButton(
                size: 70,
                iconSize: 28,
                focusKey: .subtitles,
                isFocused: focusedControl == .subtitles,
                isMenuPresented: activeQuickMenu == .subtitles,
                action: { presentQuickMenu(.subtitles) }
            ) {
                Image(systemName: "captions.bubble")
            }
            .anchorPreference(key: PlayerQuickMenuAnchorPreferenceKey.self, value: .bounds) {
                [.subtitles: $0]
            }
            .accessibilityLabel(L10n.string("playback_section_subtitles", fallback: "Subtitles"))
            .id("subtitles_button")

        case .audio:
            glassIconButton(
                size: 70,
                iconSize: 28,
                focusKey: .audio,
                isFocused: focusedControl == .audio,
                isMenuPresented: activeQuickMenu == .audio,
                action: { presentQuickMenu(.audio) }
            ) {
                Image(systemName: "waveform")
            }
            .anchorPreference(key: PlayerQuickMenuAnchorPreferenceKey.self, value: .bounds) {
                [.audio: $0]
            }
            .accessibilityLabel(L10n.string("player_audio_tracks", fallback: "Audio"))
            .id("audio_button")

        case .speed:
            glassIconButton(
                size: 70,
                iconSize: 28,
                focusKey: .speed,
                isFocused: focusedControl == .speed,
                isMenuPresented: activeQuickMenu == .speed,
                action: { presentQuickMenu(.speed) }
            ) {
                Image(systemName: "gauge.with.dots.needle.bottom.50percent")
            }
            .anchorPreference(key: PlayerQuickMenuAnchorPreferenceKey.self, value: .bounds) {
                [.speed: $0]
            }
            .accessibilityLabel(L10n.string("player_speed_title", fallback: "Playback Speed"))
            .id("speed_button")

        case .engine:
            glassIconButton(
                size: 70,
                iconSize: 28,
                focusKey: .engine,
                isFocused: focusedControl == .engine,
                isMenuPresented: activeQuickMenu == .engine,
                action: { presentQuickMenu(.engine) }
            ) {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .anchorPreference(key: PlayerQuickMenuAnchorPreferenceKey.self, value: .bounds) {
                [.engine: $0]
            }
            .accessibilityLabel(L10n.string("player_engine_title", fallback: "Playback Engine"))
            .id("engine_button")
        }
    }

    private func glassIconButton<Icon: View>(
        size: CGFloat,
        iconSize: CGFloat,
        focusKey: PlayerControlFocus,
        isFocused: Bool,
        isMenuPresented: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        // Use a real Button action for Siri Remote Select. Do not stack an extra
        // `.focusable(...)` on the Button — toggling that when focus leaves the
        // timeline (or moves settings → play) can leave the control visually
        // focused while Select no longer activates the action.
        //
        // Mirror Settings category pills: `.disabled` removes a button from the
        // spatial focus graph without changing appearance (PosterCardButtonStyle
        // ignores isEnabled). That prevents the Episodes flash on up-from-timeline.
        Button {
            focusedControl = focusKey
            action()
        } label: {
            icon()
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundColor(isFocused ? .black : .white)
                .frame(width: size, height: size)
                .modifier(PlayerGlassCircleButtonBackground(filled: isFocused))
                .background(Color.white.opacity(isMenuPresented && !isFocused ? 0.32 : 0), in: Circle())
                .frame(width: size, height: size)
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focusedControl, equals: focusKey)
        .disabled(!isTransportButtonFocusable(focusKey))
        .focusEffectDisabledIfAvailable()
        .onExitCommand(perform: handleExit)
        .onMoveCommand { direction in
            // Route from this button's key so a native spatial jump across the
            // row Spacer cannot make us advance from the wrong origin (which
            // skipped sources / never returned up-to-play).
            handleMove(direction, from: focusKey)
        }
        .scaleEffect(isFocused ? 1.06 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    }

    private var subtitleLanguageGroups: [SubtitleLanguageGroup] {
        Self.groupedSubtitleLanguages(from: subtitlePickerOptions)
    }

    private var secondarySubtitleLanguageGroups: [SubtitleLanguageGroup] {
        Self.groupedSubtitleLanguages(from: subtitlePanelOptions(for: viewModel, slot: .secondary, includeGenerated: false))
    }

    static func groupedSubtitleLanguages(
        from options: [SubtitlePanelOption],
        preferredLanguages: [String] = SubtitleLanguagePreferences.orderedFromDefaults(),
        matchRank: (String, String) -> Int? = { SubtitleLanguagePreferences.matchRank($0, target: $1) }
    ) -> [SubtitleLanguageGroup] {
        var groups: [String: [SubtitlePanelOption]] = [:]
        var order: [String] = []
        for option in options {
            if case .generatedEnglish = option.kind { continue }
            if groups[option.language] == nil {
                order.append(option.language)
            }
            groups[option.language, default: []].append(option)
        }
        return SubtitleLanguagePreferences.menuOrder(order, preferredLanguages: preferredLanguages, matchRank: matchRank).map { lang in
            SubtitleLanguageGroup(language: lang, options: groups[lang] ?? [])
        }
    }

    private var orderedAudioTracks: [AudioTrack] {
        Self.orderedAudioTracks(
            viewModel.audioTracks,
            preferredLanguage: SubtitleLanguagePreferences.preferredAudioLanguage(meta: viewModel.activeMeta),
            matchRank: audioTrackMatchRank
        )
    }

    static func orderedAudioTracks(
        _ tracks: [AudioTrack], preferredLanguage: String?, matchRank: (AudioTrack, String) -> Int?
    ) -> [AudioTrack] {
        SubtitleLanguagePreferences.audioMenuOrder(tracks, preferredLanguage: preferredLanguage, matchRank: matchRank)
    }

    private func audioTrack(_ track: AudioTrack, matches language: String) -> Bool {
        audioTrackMatchRank(track, matches: language) != nil
    }

    private func audioTrackMatchRank(_ track: AudioTrack, matches language: String) -> Int? {
        SubtitleLanguagePreferences.trackMatchRank([track.language, track.languageName, track.name], target: language)
    }

    // MARK: - Timeline

    private var isTimelineFocused: Bool {
        activeQuickMenu == nil
            && didReportPlaybackStarted
            && (focusedControl == .timeline || viewModel.isHoldingSeek)
    }

    @ViewBuilder
    private var timelineBar: some View {
        if viewModel.isLiveStream {
            liveStatusBar
        } else {
            finiteTimelineBar
        }
    }

    private var liveStatusBar: some View {
        PlayerLiveTimelineBar(
            clock: viewModel.clock,
            programmes: viewModel.liveProgrammes,
            startedAt: viewModel.liveStreamStartedAt,
            isActive: viewModel.showControls
        )
    }

    private var finiteTimelineBar: some View {
        PlayerTimelineBar(
            clock: viewModel.clock,
            ticks: viewModel.clock.ticks(controlsVisible: isControlsLayerVisible),
            isTimelineFocused: isTimelineFocused,
            isScrubbing: viewModel.isScrubbing,
            isHoldingSeek: viewModel.isHoldingSeek,
            speedMultiplier: viewModel.seekSpeedMultiplier,
            seekStepSeconds: viewModel.seekStepSeconds,
            chapters: viewModel.chapters,
            skipSegments: viewModel.skipSegments
        )
        .overlay(alignment: .top) {
            // Keep the geometry mounted even while a still is unavailable so
            // its first frame is positioned directly over the target. The
            // overlay never participates in controls layout or hit testing.
            SeekPreviewTimelineCard(
                clock: viewModel.clock,
                ticks: viewModel.clock.ticks(controlsVisible: isControlsLayerVisible),
                isScrubbing: viewModel.isScrubbing,
                isHoldingSeek: viewModel.isHoldingSeek,
                image: ((viewModel.isHoldingSeek || viewModel.isScrubbing) && viewModel.isSeekPreviewEnabled) ? viewModel.scrubThumbnail : nil,
                isStale: viewModel.scrubThumbnailIsStale,
                naturalSize: viewModel.videoNaturalSize,
                speedMultiplier: viewModel.seekSpeedMultiplier,
                wheelEngaged: viewModel.wheelEngaged,
                showsCard: viewModel.shouldShowSeekPreviewCard
            )
            .offset(y: -(270 + 16))
            .allowsHitTesting(false)
            .transaction { transaction in transaction.animation = nil }
        }
        .focusable(
            didReportPlaybackStarted
                && activeQuickMenu == nil
                && (viewModel.showControls || viewModel.isScrubbing)
                && !viewModel.showSettingsPanel
                && !viewModel.showPauseOverlay
                && !viewModel.showScenePanel
                && !viewModel.isSceneDetailVisible
        )
        .focused($focusedControl, equals: .timeline)
        .allowsHitTesting(didReportPlaybackStarted && activeQuickMenu == nil)
        .focusEffectDisabledIfAvailable()
        .onExitCommand(perform: handleExit)
        .onTapGesture {
            if didReportPlaybackStarted {
                viewModel.handleSelectTap()
            }
        }
        .onMoveCommand { direction in
            // Timeline owns move while focused so hold-to-seek cannot promote
            // focus onto the transport buttons. Always route from `.timeline`
            // even if spatial focus already hopped to a transport button.
            handleMove(direction, from: .timeline)
        }
        .animation(.easeOut(duration: 0.14), value: focusedControl)
        .animation(.easeOut(duration: 0.16), value: viewModel.isScrubbing)
    }
}

// MARK: - Rivulet-style Liquid Glass Quick Menu (UIKit)
//
// Modeled directly on Rivulet's `PlayerRailPanelView` + `CardTrackListView` +
// `TransportControlButton.glassEffect()` + `FocusAppearanceCoordinator`, matching
// AVKit's tvOS 26 tool menus: 450pt fixed width, 54pt continuous corners,
// tinted `.regular` Liquid Glass platter that hugs its rows up to 560pt,
// 66pt/86pt rows with a left checkmark column and a 4pt-growing white pill
// with black text on focus, and Menu-button submenu navigation.

struct PlayerQuickMenuRow: Equatable {
    let id: String
    let title: String
    let subtitle: String?
    let systemImage: String?
    let isSelected: Bool
    let isDisabled: Bool
    let showsChevron: Bool
    let closesMenu: Bool

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        isSelected: Bool = false,
        isDisabled: Bool = false,
        showsChevron: Bool = false,
        closesMenu: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.isDisabled = isDisabled
        self.showsChevron = showsChevron
        self.closesMenu = closesMenu
    }
}

enum PlayerQuickMenuItem: Equatable {
    case row(PlayerQuickMenuRow)
    case separator(id: String)
    case sectionHeader(id: String, title: String, isCompactTop: Bool)

    /// Whether the view built for `other` can show this item. Only a row has an in-place update.
    func canReuseView(of other: PlayerQuickMenuItem) -> Bool {
        if case .row(let row) = self, case .row(let otherRow) = other { return row.id == otherRow.id }
        return self == other
    }
}

struct PlayerQuickMenuContent: Equatable {
    let pageID: String
    let header: String
    let items: [PlayerQuickMenuItem]
    let canPopBack: Bool
    let initialFocusID: String?
}

struct PlayerQuickMenuSnapshot {
    let content: PlayerQuickMenuContent
    let actions: [String: () -> Void]
}

private enum PlayerQuickMenuGlassEffect {
    /// Pure Liquid Glass surface on tvOS 26+ capable Apple TVs; falls back to dark blur on older systems.
    static func make() -> UIVisualEffect {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            return UIGlassEffect(style: .regular)
        }
        return UIBlurEffect(style: .dark)
    }
}

private extension UIFocusAnimationCoordinator {
    /// Rivulet's `FocusAppearanceCoordinator`: gaining focus rides the coordinator
    /// so the white pill grows smoothly; losing focus applies immediately to avoid ghosting.
    func animateQuickMenuFocusChange(gained: Bool, _ apply: @escaping () -> Void) {
        if gained {
            addCoordinatedAnimations(apply, completion: nil)
        } else {
            apply()
        }
    }
}

private struct PlayerQuickMenuOverlayHost: UIViewControllerRepresentable {
    let presentationID: UUID
    let snapshot: PlayerQuickMenuSnapshot?
    let triggerFrame: CGRect?
    let onMenuBack: () -> Void
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> PlayerQuickMenuHostController {
        let controller = PlayerQuickMenuHostController()
        controller.onMenuBack = onMenuBack
        controller.onDismiss = onDismiss
        return controller
    }

    func updateUIViewController(_ uiViewController: PlayerQuickMenuHostController, context: Context) {
        uiViewController.onMenuBack = onMenuBack
        uiViewController.onDismiss = onDismiss
        uiViewController.sync(
            presentationID: presentationID,
            snapshot: snapshot,
            triggerFrame: triggerFrame
        )
    }
}

final class PlayerQuickMenuHostController: UIViewController {
    var onMenuBack: () -> Void = {}
    var onDismiss: () -> Void = {}

    private var presentedID: UUID?
    private var activePanel: PlayerQuickMenuPanelView?
    private var activeList: PlayerQuickMenuListView?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        activePanel.map { [$0] } ?? []
    }

    func sync(
        presentationID: UUID,
        snapshot: PlayerQuickMenuSnapshot?,
        triggerFrame: CGRect?
    ) {
        guard let snapshot, let triggerFrame, triggerFrame.width > 0, triggerFrame.height > 0 else {
            if let panel = activePanel {
                activePanel = nil
                activeList = nil
                presentedID = nil
                view.isUserInteractionEnabled = false
                panel.dismissPanel(notify: false)
            }
            return
        }

        if presentedID != presentationID || activePanel == nil || activeList == nil {
            activePanel?.dismissPanel(notify: false)
            presentedID = presentationID
            let list = PlayerQuickMenuListView(snapshot: snapshot)
            list.onMenuBack = { [weak self] in self?.onMenuBack() }
            list.onRequestDismiss = { [weak self] in self?.activePanel?.dismissPanel(notify: true) }

            view.isUserInteractionEnabled = true
            let panel = PlayerQuickMenuPanelView.present(
                listView: list,
                in: view,
                triggerFrame: triggerFrame
            )
            panel.onDismiss = { [weak self, weak panel] in
                guard let self else { return }
                if self.activePanel === panel {
                    self.activePanel = nil
                    self.activeList = nil
                    self.presentedID = nil
                    self.view.isUserInteractionEnabled = false
                }
                self.onDismiss()
            }
            activePanel = panel
            activeList = list
            focusActivePanel(panel)
            DispatchQueue.main.async { [weak self, weak panel] in
                guard let self, let panel, self.activePanel === panel, !panel.isDismissed else { return }
                self.focusActivePanel(panel)
            }
        } else if let panel = activePanel, let list = activeList {
            view.isUserInteractionEnabled = true
            panel.updateAnchor(triggerFrame: triggerFrame)
            list.update(with: snapshot)
        }
    }

    private func focusActivePanel(_ panel: PlayerQuickMenuPanelView) {
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        if let focusSystem = UIFocusSystem.focusSystem(for: panel) {
            let target: UIFocusEnvironment = panel.listView.preferredInitialFocusTarget ?? panel
            focusSystem.requestFocusUpdate(to: target)
            focusSystem.updateFocusIfNeeded()
        }
    }
}

/// Floating Liquid Glass popup cloned from Rivulet's `PlayerRailPanelView`.
final class PlayerQuickMenuPanelView: UIView {
    enum Metrics {
        static let cornerRadius: CGFloat = 44
        static let buttonGap: CGFloat = 20.5
        static let maxHeight: CGFloat = 560
        static let screenMargin: CGFloat = 80
        static let topSafetyInset: CGFloat = 40
        static let collapsedScale: CGFloat = 0.1
        static let spring = UISpringTimingParameters(mass: 1, stiffness: 200, damping: 23, initialVelocity: .zero)
        static let springDuration: TimeInterval = 0.677
        static let contentFade: TimeInterval = 0.17
        static let contentFadeCurve = UICubicTimingParameters(
            controlPoint1: CGPoint(x: 0.33, y: 0),
            controlPoint2: CGPoint(x: 0.67, y: 1)
        )
    }

    var onDismiss: (() -> Void)?
    private(set) var isDismissed = false

    let backgroundEffectView: UIVisualEffectView
    let listView: PlayerQuickMenuListView
    private var springAnimator: UIViewPropertyAnimator?
    private var bottomConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?
    private var maxHeightConstraint: NSLayoutConstraint?

    var containsCurrentFocus: Bool {
        guard let focused = UIFocusSystem.focusSystem(for: self)?.focusedItem as? UIView else { return false }
        return focused.isDescendant(of: self)
    }

    init(listView: PlayerQuickMenuListView) {
        self.listView = listView
        self.backgroundEffectView = UIVisualEffectView(effect: PlayerQuickMenuGlassEffect.make())
        super.init(frame: .zero)

        backgroundEffectView.clipsToBounds = true
        backgroundEffectView.layer.cornerRadius = Metrics.cornerRadius
        backgroundEffectView.layer.cornerCurve = .continuous

        [backgroundEffectView, listView].forEach {
            addSubview($0)
            $0.translatesAutoresizingMaskIntoConstraints = false
        }

        let maxHeight = heightAnchor.constraint(lessThanOrEqualToConstant: Metrics.maxHeight)
        maxHeightConstraint = maxHeight

        NSLayoutConstraint.activate([
            maxHeight,
            backgroundEffectView.topAnchor.constraint(equalTo: topAnchor),
            backgroundEffectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundEffectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundEffectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            listView.topAnchor.constraint(equalTo: topAnchor),
            listView.leadingAnchor.constraint(equalTo: leadingAnchor),
            listView.trailingAnchor.constraint(equalTo: trailingAnchor),
            listView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @discardableResult
    static func present(
        listView: PlayerQuickMenuListView,
        in container: UIView,
        triggerFrame: CGRect,
        animated: Bool = true
    ) -> PlayerQuickMenuPanelView {
        let panel = PlayerQuickMenuPanelView(listView: listView)
        container.addSubview(panel)
        panel.translatesAutoresizingMaskIntoConstraints = false

        let width = panel.widthAnchor.constraint(equalToConstant: PlayerQuickMenuListView.menuWidth)
        width.priority = .defaultHigh + 1

        let trailing = panel.trailingAnchor.constraint(equalTo: container.leadingAnchor, constant: triggerFrame.maxX)
        trailing.priority = .defaultLow + 250

        let bottom = panel.bottomAnchor.constraint(equalTo: container.topAnchor, constant: triggerFrame.minY - Metrics.buttonGap)

        panel.trailingConstraint = trailing
        panel.bottomConstraint = bottom
        panel.maxHeightConstraint?.constant = Self.resolvedMaxHeight(for: triggerFrame)

        NSLayoutConstraint.activate([
            width,
            bottom,
            trailing,
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: Metrics.screenMargin),
            panel.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -Metrics.screenMargin),
        ])
        container.layoutIfNeeded()
        listView.scrollInitialFocusIntoViewIfNeeded()

        if animated {
            panel.transform = panel.collapsedTransform
            listView.alpha = 0
            panel.animate(toTransform: .identity, contentAlpha: 1, completion: nil)
        }

        container.setNeedsFocusUpdate()
        container.updateFocusIfNeeded()
        return panel
    }

    func updateAnchor(triggerFrame: CGRect) {
        let newBottom = triggerFrame.minY - Metrics.buttonGap
        let newTrailing = triggerFrame.maxX
        let newMaxHeight = Self.resolvedMaxHeight(for: triggerFrame)
        if bottomConstraint?.constant != newBottom {
            bottomConstraint?.constant = newBottom
        }
        if trailingConstraint?.constant != newTrailing {
            trailingConstraint?.constant = newTrailing
        }
        if maxHeightConstraint?.constant != newMaxHeight {
            maxHeightConstraint?.constant = newMaxHeight
        }
    }

    private static func resolvedMaxHeight(for triggerFrame: CGRect) -> CGFloat {
        let availableAboveTrigger = triggerFrame.minY - Metrics.buttonGap - Metrics.topSafetyInset
        return min(Metrics.maxHeight, max(140, availableAboveTrigger))
    }

    private var collapsedTransform: CGAffineTransform {
        let corner = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        return CGAffineTransform(translationX: corner.x, y: corner.y)
            .scaledBy(x: Metrics.collapsedScale, y: Metrics.collapsedScale)
            .translatedBy(x: -corner.x, y: -corner.y)
    }

    private func animate(
        toTransform transform: CGAffineTransform,
        contentAlpha: CGFloat,
        clearsGlass: Bool = false,
        completion: (() -> Void)?
    ) {
        springAnimator?.stopAnimation(true)
        let spring = UIViewPropertyAnimator(duration: Metrics.springDuration, timingParameters: Metrics.spring)
        spring.addAnimations { self.transform = transform }
        springAnimator = spring
        spring.startAnimation()

        let fade = UIViewPropertyAnimator(duration: Metrics.contentFade, timingParameters: Metrics.contentFadeCurve)
        fade.addAnimations {
            self.listView.alpha = contentAlpha
            if clearsGlass { self.backgroundEffectView.effect = nil }
        }
        fade.addCompletion { _ in completion?() }
        fade.startAnimation()
    }

    func dismissPanel(notify: Bool = true, animated: Bool = true) {
        guard !isDismissed else { return }
        isDismissed = true
        isUserInteractionEnabled = false
        if animated {
            animate(toTransform: collapsedTransform, contentAlpha: 0, clearsGlass: true) { [weak self] in
                self?.removeFromSuperview()
            }
        } else {
            removeFromSuperview()
        }
        if notify {
            onDismiss?()
        }
    }

    // MARK: - Focus & Menu

    override var canBecomeFocused: Bool { !isDismissed }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        isDismissed ? [] : [listView]
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        if isDismissed {
            return !(context.nextFocusedView?.isDescendant(of: self) ?? false)
        }
        guard window != nil else { return true }
        if let next = context.nextFocusedView, next.isDescendant(of: self) {
            return true
        }
        return false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .menu {
            if !listView.handleMenuPress() {
                dismissPanel(notify: true)
            }
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .menu {
            return
        }
        super.pressesEnded(presses, with: event)
    }
}

/// Choice menu list cloned from Rivulet's `CardTrackListView`.
final class PlayerQuickMenuListView: UIView, UIScrollViewDelegate {
    /// AVKit / Rivulet menus are a fixed 450pt wide.
    static let menuWidth: CGFloat = 450

    enum Metrics {
        static let headerHeight: CGFloat = 68
        static let headerLabelCenterY: CGFloat = 38.5
        static let headerLabelLeading: CGFloat = 35
        static let rowInset: CGFloat = 21
        static let bottomInset: CGFloat = 18
        static let separatorInset: CGFloat = 14
        static let separatorGap: CGFloat = 18
        static let rowHeight: CGFloat = 64
        static let twoLineRowHeight: CGFloat = 84
        static let leadingContentX: CGFloat = 14
        static let leadingGlyphWidth: CGFloat = 28
        static let leadingGlyphSpacing: CGFloat = 14
        static let trailingChevronInset: CGFloat = 18
        static let rowRadius: CGFloat = 32
        static let focusGrowth: CGFloat = 4
        static let focusScale: CGFloat = 416 / 408
        static let topFadeHeight: CGFloat = 22
        static let bottomFadeHeight: CGFloat = 36
        static let titleFont = UIFont.systemFont(ofSize: 25, weight: .medium)
        static let secondaryFont = UIFont.systemFont(ofSize: 23, weight: .medium)
        static let secondaryColor = UIColor.white.withAlphaComponent(0.8)
        static let separatorColor = UIColor.white.withAlphaComponent(0.26)
    }

    var onMenuBack: (() -> Void)?
    var onRequestDismiss: (() -> Void)?

    private(set) var content: PlayerQuickMenuContent
    private var actions: [String: () -> Void]
    let headerLabel = UILabel()
    private let scrollContainer = UIView()
    private let scrollFadeMask = CAGradientLayer()
    let scrollView = UIScrollView()
    private let stack = UIStackView()
    private(set) var rowButtons: [PlayerQuickMenuRowButton] = []

    private weak var pendingFocus: UIView?
    private var hasPinnedInitialFocus = false
    private weak var lastFocusedControl: UIView?
    private var lastFocusedRowID: String?

    var preferredInitialFocusTarget: UIView? {
        if let pendingFocus { return pendingFocus }
        if hasPinnedInitialFocus { return lastFocusedControl }
        return resolveFocusRow(preferredID: content.initialFocusID)
    }

    init(snapshot: PlayerQuickMenuSnapshot) {
        self.content = snapshot.content
        self.actions = snapshot.actions
        super.init(frame: .zero)
        setupViews()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupViews() {
        headerLabel.font = Metrics.secondaryFont
        headerLabel.textColor = Metrics.secondaryColor
        addSubview(headerLabel)

        scrollContainer.clipsToBounds = true
        scrollFadeMask.startPoint = CGPoint(x: 0.5, y: 0)
        scrollFadeMask.endPoint = CGPoint(x: 0.5, y: 1)
        scrollContainer.layer.mask = scrollFadeMask
        addSubview(scrollContainer)

        stack.axis = .vertical
        scrollView.delegate = self
        scrollView.clipsToBounds = true
        scrollView.addSubview(stack)
        scrollContainer.addSubview(scrollView)

        [headerLabel, scrollContainer, scrollView, stack].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
        }

        // Grows with content up to the popup's cap so short menus hug their rows and long ones scroll.
        let scrollHeight = scrollView.heightAnchor.constraint(
            equalTo: stack.heightAnchor,
            constant: Metrics.focusGrowth + Metrics.bottomInset
        )
        scrollHeight.priority = .defaultHigh - 1

        NSLayoutConstraint.activate([
            headerLabel.centerYAnchor.constraint(equalTo: topAnchor, constant: Metrics.headerLabelCenterY),
            headerLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.headerLabelLeading),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Metrics.headerLabelLeading),

            // Starts focusGrowth early so the top row's focused pill is never clipped.
            scrollContainer.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.headerHeight - Metrics.focusGrowth),
            scrollContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            scrollView.topAnchor.constraint(equalTo: scrollContainer.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: scrollContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: scrollContainer.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: scrollContainer.bottomAnchor),
            scrollHeight,

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: Metrics.focusGrowth),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: Metrics.rowInset),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -Metrics.rowInset),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -Metrics.bottomInset),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -2 * Metrics.rowInset),
        ])

        buildRows(resetScroll: true, preferredID: content.initialFocusID)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateScrollFadeMask()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateScrollFadeMask()
    }

    private func updateScrollFadeMask() {
        let bounds = scrollContainer.bounds
        guard bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrollFadeMask.frame = bounds

        let contentHeight = scrollView.contentSize.height
        let visibleHeight = scrollView.bounds.height
        let hasTopOverflow = scrollView.contentOffset.y > 2
        let hasBottomOverflow = contentHeight > visibleHeight + 2
            && (scrollView.contentOffset.y + visibleHeight) < (contentHeight - 2)

        if !hasTopOverflow && !hasBottomOverflow {
            scrollFadeMask.colors = [UIColor.white.cgColor, UIColor.white.cgColor]
            scrollFadeMask.locations = [0, 1]
        } else {
            let topStop = hasTopOverflow ? min(0.18, Metrics.topFadeHeight / bounds.height) : 0
            let bottomStop = hasBottomOverflow ? max(0.75, 1 - Metrics.bottomFadeHeight / bounds.height) : 1
            scrollFadeMask.colors = [
                (hasTopOverflow ? UIColor.clear : UIColor.white).cgColor,
                UIColor.white.cgColor,
                UIColor.white.cgColor,
                (hasBottomOverflow ? UIColor.clear : UIColor.white).cgColor,
            ]
            scrollFadeMask.locations = [
                NSNumber(value: 0.0),
                NSNumber(value: Double(topStop)),
                NSNumber(value: Double(bottomStop)),
                NSNumber(value: 1.0),
            ]
        }
        CATransaction.commit()
    }

    func update(with snapshot: PlayerQuickMenuSnapshot) {
        actions = snapshot.actions
        guard snapshot.content != content else { return }

        let isPageChange = snapshot.content.pageID != content.pageID
        let previousOffset = scrollView.contentOffset
        let preservedFocusID = lastFocusedRowID
        let keepsRows = !isPageChange
            && snapshot.content.items.elementsEqual(content.items) { $0.canReuseView(of: $1) }
        let replacedViews = keepsRows ? [] : stack.arrangedSubviews
        content = snapshot.content

        let targetFocusID = isPageChange ? content.initialFocusID : (preservedFocusID ?? content.initialFocusID)
        if keepsRows {
            updateRows(preferredID: targetFocusID)
        } else {
            buildRows(resetScroll: isPageChange, preferredID: targetFocusID)
        }

        superview?.layoutIfNeeded()
        layoutIfNeeded()

        if !isPageChange {
            let maxOffsetY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
            scrollView.contentOffset = CGPoint(x: 0, y: min(max(0, previousOffset.y), maxOffsetY))
        } else {
            // An update that comes before the focus has moved must not look for a row of the old page.
            lastFocusedRowID = nil
            scrollInitialFocusIntoViewIfNeeded()
        }
        updateScrollFadeMask()

        // SwiftUI calls this inside its own update. Moving the focus there, or removing the row whose press opened the
        // page (UIKit then cancels that press), has SwiftUI read the graph it is updating: both wait for the update's end.
        DispatchQueue.main.async { [weak self] in
            self?.focusPendingRow()
            replacedViews.forEach { $0.removeFromSuperview() }
        }
    }

    private func focusPendingRow() {
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        if let target = pendingFocus, let focusSystem = UIFocusSystem.focusSystem(for: self) {
            focusSystem.requestFocusUpdate(to: target)
            focusSystem.updateFocusIfNeeded()
        }
    }

    private func updateRows(preferredID: String?) {
        headerLabel.text = content.header
        let rows = content.items.compactMap { item -> PlayerQuickMenuRow? in
            if case .row(let row) = item { return row }
            return nil
        }
        for (button, row) in zip(rowButtons, rows) where button.row != row {
            button.configure(with: row)
        }
        pendingFocus = resolveFocusRow(preferredID: preferredID)
    }

    /// The views it replaces are only hidden: `update` removes them.
    private func buildRows(resetScroll: Bool, preferredID: String?) {
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.isHidden = true
        }
        rowButtons = []
        hasPinnedInitialFocus = false
        lastFocusedControl = nil
        if resetScroll {
            scrollView.contentOffset = .zero
        }
        headerLabel.text = content.header

        for item in content.items {
            switch item {
            case .row(let row):
                let button = PlayerQuickMenuRowButton(row: row)
                button.onTap = { [weak self, weak button] in
                    guard let self, let row = button?.row, !row.isDisabled else { return }
                    self.actions[row.id]?()
                    if row.closesMenu {
                        self.onRequestDismiss?()
                    }
                }
                stack.addArrangedSubview(button)
                rowButtons.append(button)
            case .separator:
                stack.addArrangedSubview(PlayerQuickMenuSeparatorView())
            case .sectionHeader(_, let title, let isCompactTop):
                stack.addArrangedSubview(PlayerQuickMenuSectionHeaderView(title: title, isCompactTop: isCompactTop))
            }
        }

        pendingFocus = resolveFocusRow(preferredID: preferredID)
    }

    private func resolveFocusRow(preferredID: String?) -> PlayerQuickMenuRowButton? {
        if let preferredID,
           let match = rowButtons.first(where: { $0.row.id == preferredID && $0.canBecomeFocused }) {
            return match
        }
        if let selected = rowButtons.first(where: { $0.row.isSelected && $0.canBecomeFocused }) {
            return selected
        }
        return rowButtons.first(where: \.canBecomeFocused)
    }

    func scrollInitialFocusIntoViewIfNeeded() {
        layoutIfNeeded()
        guard scrollView.contentSize.height > scrollView.bounds.height,
              let target = (pendingFocus as? PlayerQuickMenuRowButton) ?? resolveFocusRow(preferredID: content.initialFocusID) else {
            updateScrollFadeMask()
            return
        }
        let targetFrame = target.convert(target.bounds, to: scrollView)
        let padded = targetFrame.insetBy(dx: 0, dy: -Metrics.focusGrowth)
        scrollView.scrollRectToVisible(padded, animated: false)
        updateScrollFadeMask()
    }

    func handleMenuPress() -> Bool {
        guard content.canPopBack else { return false }
        onMenuBack?()
        return true
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let pendingFocus {
            return [pendingFocus]
        }
        if hasPinnedInitialFocus {
            return lastFocusedControl.map { [$0] } ?? []
        }
        if let target = resolveFocusRow(preferredID: content.initialFocusID) {
            return [target]
        }
        return [self]
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard let next = context.nextFocusedView, next.isDescendant(of: self) else { return }
        if let row = rowButtons.first(where: { next.isDescendant(of: $0) || next === $0 }) {
            pendingFocus = nil
            hasPinnedInitialFocus = true
            lastFocusedControl = row
            lastFocusedRowID = row.row.id
        }
    }
}

private final class PlayerQuickMenuSeparatorView: UIView {
    init() {
        super.init(frame: .zero)
        let line = UIView()
        line.backgroundColor = PlayerQuickMenuListView.Metrics.separatorColor
        addSubview(line)
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: PlayerQuickMenuListView.Metrics.separatorGap + 1),
            line.heightAnchor.constraint(equalToConstant: 1),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PlayerQuickMenuListView.Metrics.separatorInset),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PlayerQuickMenuListView.Metrics.separatorInset),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class PlayerQuickMenuSectionHeaderView: UIView {
    init(title: String, isCompactTop: Bool) {
        super.init(frame: .zero)
        let label = UILabel()
        label.text = title
        label.font = PlayerQuickMenuListView.Metrics.secondaryFont
        label.textColor = PlayerQuickMenuListView.Metrics.secondaryColor
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        let height: CGFloat = isCompactTop ? 44 : PlayerQuickMenuListView.Metrics.headerHeight
        let centerY: CGFloat = isCompactTop ? 20 : PlayerQuickMenuListView.Metrics.headerLabelCenterY
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            label.centerYAnchor.constraint(equalTo: topAnchor, constant: centerY),
            label.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: PlayerQuickMenuListView.Metrics.headerLabelLeading - PlayerQuickMenuListView.Metrics.rowInset
            ),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// The white pill a focused menu row rises on: Rivulet/AVKit's 4pt growth and shadow.
final class PlayerQuickMenuPill: UIView {
    init() {
        super.init(frame: .zero)
        layer.cornerRadius = PlayerQuickMenuListView.Metrics.rowRadius
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 20)
        layer.shadowRadius = 15
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func layout(in rowBounds: CGRect, focused: Bool) {
        let growth = focused ? PlayerQuickMenuListView.Metrics.focusGrowth : 0
        frame = rowBounds.insetBy(dx: -growth, dy: -growth)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    func apply(focused: Bool, in rowBounds: CGRect) {
        let growth = focused ? PlayerQuickMenuListView.Metrics.focusGrowth : 0
        layer.cornerRadius = PlayerQuickMenuListView.Metrics.rowRadius + growth
        layout(in: rowBounds, focused: focused)
        backgroundColor = focused ? .white : .clear
        layer.shadowOpacity = focused ? 0.3 : 0
    }
}

/// One menu row cloned from Rivulet's `CardTrackRowButton`, with flush left-margin
/// alignment for icons, checkmarks, and titles.
final class PlayerQuickMenuRowButton: UIControl {
    private(set) var row: PlayerQuickMenuRow
    var onTap: (() -> Void)?

    let pill = PlayerQuickMenuPill()
    private let contentContainer = UIView()
    let titleLabel = UILabel()
    let subtitleLabel = UILabel()
    let leadingIconView = UIImageView()
    let chevronView = UIImageView(image: UIImage(
        systemName: "chevron.forward",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
    ))

    var checkmarkView: UIImageView { leadingIconView }
    private var rowConstraints: [NSLayoutConstraint] = []

    init(row: PlayerQuickMenuRow) {
        self.row = row
        super.init(frame: .zero)
        isAccessibilityElement = true
        addSubview(pill)
        addSubview(contentContainer)
        [leadingIconView, titleLabel, subtitleLabel, chevronView].forEach {
            contentContainer.addSubview($0)
            $0.translatesAutoresizingMaskIntoConstraints = false
        }
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        configure(with: row)
    }

    func configure(with row: PlayerQuickMenuRow) {
        self.row = row
        typealias M = PlayerQuickMenuListView.Metrics

        let hasSubtitle = !(row.subtitle?.isEmpty ?? true)
        let leadingSymbolName: String? = row.isSelected ? "checkmark" : row.systemImage
        let hasLeadingGlyph = leadingSymbolName != nil

        contentContainer.isUserInteractionEnabled = false

        titleLabel.text = row.title
        titleLabel.font = M.titleFont
        titleLabel.textColor = .white

        subtitleLabel.text = row.subtitle
        subtitleLabel.font = M.secondaryFont
        subtitleLabel.textColor = M.secondaryColor
        subtitleLabel.isHidden = !hasSubtitle

        if let leadingSymbolName {
            let symbolConfig = UIImage.SymbolConfiguration(
                pointSize: row.isSelected ? 22 : 24,
                weight: row.isSelected ? .bold : .medium
            )
            leadingIconView.image = UIImage(systemName: leadingSymbolName, withConfiguration: symbolConfig)
        }
        leadingIconView.tintColor = .white
        leadingIconView.isHidden = !hasLeadingGlyph
        leadingIconView.contentMode = .center

        chevronView.isHidden = !row.showsChevron
        chevronView.tintColor = M.secondaryColor
        chevronView.contentMode = .center
        chevronView.setContentHuggingPriority(.required, for: .horizontal)
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

        alpha = row.isDisabled ? 0.48 : 1.0
        accessibilityLabel = hasSubtitle ? "\(row.title), \(row.subtitle ?? "")" : row.title
        accessibilityTraits = row.isDisabled ? [.notEnabled] : (row.isSelected ? [.button, .selected] : [.button])

        let titleLeadingX: CGFloat = hasLeadingGlyph
            ? M.leadingContentX + M.leadingGlyphWidth + M.leadingGlyphSpacing
            : M.leadingContentX
        let trailingAnchorTarget = row.showsChevron ? chevronView.leadingAnchor : contentContainer.trailingAnchor
        let trailingOffset: CGFloat = row.showsChevron ? -10 : -M.trailingChevronInset

        var constraints = [
            heightAnchor.constraint(equalToConstant: hasSubtitle ? M.twoLineRowHeight : M.rowHeight),
            contentContainer.topAnchor.constraint(equalTo: topAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor),

            leadingIconView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: M.leadingContentX),
            leadingIconView.widthAnchor.constraint(equalToConstant: M.leadingGlyphWidth),
            leadingIconView.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: titleLeadingX),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchorTarget, constant: trailingOffset),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchorTarget, constant: trailingOffset),

            chevronView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -M.trailingChevronInset),
            chevronView.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor),
        ]

        if hasSubtitle {
            constraints += [
                titleLabel.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: 12),
                subtitleLabel.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: 44),
            ]
        } else {
            constraints.append(titleLabel.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor))
        }

        NSLayoutConstraint.deactivate(rowConstraints)
        NSLayoutConstraint.activate(constraints)
        rowConstraints = constraints
        applyFocus(isFocused)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.layout(in: bounds, focused: isFocused)
    }

    override var canBecomeFocused: Bool { !row.isDisabled }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses where press.type == .select {
            onTap?()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedView === self
        coordinator.animateQuickMenuFocusChange(gained: focused) {
            self.applyFocus(focused)
        }
    }

    func applyFocus(_ focused: Bool) {
        typealias M = PlayerQuickMenuListView.Metrics
        pill.apply(focused: focused, in: bounds)
        contentContainer.transform = focused ? CGAffineTransform(scaleX: M.focusScale, y: M.focusScale) : .identity
        titleLabel.textColor = focused ? .black : .white
        subtitleLabel.textColor = focused ? UIColor.black.withAlphaComponent(0.6) : M.secondaryColor
        titleLabel.enablesMarqueeWhenAncestorFocused = focused
        if !focused { titleLabel.lineBreakMode = .byTruncatingTail }
        subtitleLabel.enablesMarqueeWhenAncestorFocused = focused
        if !focused { subtitleLabel.lineBreakMode = .byTruncatingTail }
        leadingIconView.tintColor = focused ? .black : .white
        chevronView.tintColor = focused ? .black : M.secondaryColor
    }
}

private struct SeekPreviewTimelineCard: View {
    let clock: PlaybackClock
    @ObservedObject var ticks: PlaybackClock
    let isScrubbing: Bool
    var isHoldingSeek: Bool = false
    let image: CGImage?
    var isStale: Bool = false
    var naturalSize: CGSize = CGSize(width: 16, height: 9)
    var speedMultiplier: Int? = nil
    var wheelEngaged: Bool = false
    var showsCard: Bool = true

    private var target: Double {
        if isScrubbing {
            return clock.scrubTarget ?? clock.position
        }
        return clock.targetPosition
    }

    var body: some View {
        GeometryReader { geo in
            let fraction = clock.fraction(at: target)
            let width = min(CGFloat(480), max(CGFloat(1), geo.size.width - 32))
            let cardSize = AppCardStyle.seekCardSize(
                for: naturalSize,
                maxWidth: width,
                maxHeight: width * 9 / 16
            )
            let cardHalfW = cardSize.width / 2
            let targetX = geo.size.width * fraction
            let cardX = min(max(targetX, cardHalfW + 16), geo.size.width - cardHalfW - 16)

            if showsCard && (isScrubbing || isHoldingSeek) {
                SeekPreviewCard(image: image, width: width, naturalSize: naturalSize, isStale: isStale)
                    .position(x: cardX, y: 270 - cardSize.height / 2)
            }
        }
        .frame(height: 270)
    }
}

// MARK: - Isolated Timeline Bar

extension PlaybackClock {
    /// Never written.
    private static let stopped = PlaybackClock()

    /// The clock whose ticks evaluate a view of the controls again: this one while they show, one
    /// that never ticks while they stay mounted at zero opacity.
    func ticks(controlsVisible: Bool) -> PlaybackClock {
        controlsVisible ? self : .stopped
    }

    /// Where the seek under way would land. Without a known length, no end stops it.
    var targetPosition: Double {
        min(max(position + pendingSeekDelta, 0), duration > 0 ? duration : .infinity)
    }

    /// The share of the film before `seconds`, 0 while its length is not known.
    func fraction(at seconds: Double) -> CGFloat {
        duration > 0 ? CGFloat(min(max(seconds / duration, 0), 1)) : 0
    }

    /// The time left after `seconds`, nil while the length is not known.
    func remaining(at seconds: Double) -> Double? {
        duration > 0 ? max(0, duration - seconds) : nil
    }
}

enum PlayerFinishEstimate {
    static func date(now: Date, position: Double, duration: Double, speed: Double) -> Date? {
        guard position.isFinite, duration.isFinite, speed.isFinite,
              duration > 0, speed > 0 else { return nil }
        let remaining = max(0, duration - max(0, position)) / speed
        guard remaining.isFinite, remaining <= 7 * 24 * 60 * 60 else { return nil }
        return now.addingTimeInterval(remaining)
    }
}

enum PlayerCurrentTimeVisibility {
    /// The wall clock belongs to the pause screen, so playback and the setting both have to allow it.
    static func shouldShow(status: PlayerStatus, enabled: Bool) -> Bool {
        enabled && status == .paused
    }
}

enum PlayerFinishTimeVisibility {
    static func shouldShow(status: PlayerStatus, enabled: Bool) -> Bool {
        enabled && (status == .playing || status == .paused)
    }
}

private struct PlayerEstimatedFinishTime: View {
    let clock: PlaybackClock
    /// `clock` while the controls show (`PlaybackClock.ticks(controlsVisible:)`).
    @ObservedObject var ticks: PlaybackClock
    let playbackSpeed: Double
    let status: PlayerStatus
    let showsCurrentTime: Bool
    let showsFinishTime: Bool
    let isScrubbing: Bool
    private var pendingSeekDelta: Double { clock.pendingSeekDelta }

    var body: some View {
        let showCurrent = PlayerCurrentTimeVisibility.shouldShow(status: status, enabled: showsCurrentTime)
        let showFinish = PlayerFinishTimeVisibility.shouldShow(status: status, enabled: showsFinishTime)
        if showCurrent || showFinish {
            // Hidden, its own ticker stops too: once a day stands for never.
            TimelineView(.periodic(from: .now, by: ticks === clock ? 1 : 86_400)) { context in
                let position = isScrubbing ? (clock.scrubTarget ?? clock.position) : clock.position + pendingSeekDelta
                VStack(alignment: .trailing, spacing: 4) {
                    // The Apple TV's own wall clock, above the estimate, on the pause screen.
                    // Sized to about the width of the "Ends at" label.
                    if showCurrent {
                        let now = context.date.formatted(date: .omitted, time: .shortened)
                        Text(now)
                            .font(.system(size: 34, weight: .semibold))
                            .monospacedDigit()
                            .foregroundColor(.white.opacity(0.9))
                            .shadow(color: .black.opacity(0.9), radius: 4)
                            .accessibilityLabel(now)
                    }
                    if showFinish,
                       let end = PlayerFinishEstimate.date(now: context.date, position: position, duration: clock.duration, speed: playbackSpeed) {
                        let time = end.formatted(date: .omitted, time: .shortened)
                        // One short label for movies and episodes, playing or paused (the time keeps
                        // moving while paused), like the system player's "Ends at".
                        let label = L10n.format("player_ends_at", fallback: "Ends at %@", time)
                        Text(label)
                            .font(.system(size: 19, weight: .medium))
                            .foregroundColor(.white.opacity(0.76))
                            .shadow(color: .black.opacity(0.9), radius: 4)
                            .accessibilityLabel(label)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            // Right at once when the controls show, not faded in from what it showed last.
            .animation(nil, value: ticks === clock)
        }
    }
}

enum LiveTimelineState: Equatable {
    case programme(
        title: String,
        start: Date,
        end: Date,
        progress: Double,
        nextTitle: String?,
        nextStart: Date?
    )
    case liveWindow(
        played: Double,
        buffered: Double,
        behindLiveSeconds: Double,
        windowDuration: Double,
        positionSeconds: Double
    )
    case liveEdge(
        elapsedSeconds: Double,
        bufferedAheadSeconds: Double
    )
}

enum LiveTimelineProgressResolver {
    static func resolve(
        programmes: [IPTVProgramme],
        livePosition: Double,
        liveDuration: Double,
        liveBuffered: Double,
        startedAt: Date?,
        now: Date
    ) -> LiveTimelineState {
        if let current = IPTVChannelGuideLookup.currentProgramme(in: programmes, at: now) {
            let total = current.end.timeIntervalSince(current.start)
            let progress = total > 0
                ? min(max(now.timeIntervalSince(current.start) / total, 0), 1)
                : 0
            let next = IPTVChannelGuideLookup.upcomingProgrammes(in: programmes, at: current.end, limit: 1).first
            return .programme(
                title: current.title,
                start: current.start,
                end: current.end,
                progress: progress,
                nextTitle: next?.title,
                nextStart: next?.start
            )
        }

        let safeDuration = liveDuration.isFinite ? max(0, liveDuration) : 0
        let safePosition = livePosition.isFinite ? max(0, livePosition) : 0
        let safeBuffered = liveBuffered.isFinite ? max(0, liveBuffered) : 0

        if safeDuration > 0 {
            let clampedPos = min(safePosition, safeDuration)
            let clampedBuf = min(max(safeBuffered, clampedPos), safeDuration)
            let played = min(max(clampedPos / safeDuration, 0), 1)
            let buffered = min(max(clampedBuf / safeDuration, played), 1)
            let behindLive = max(0, safeDuration - clampedPos)
            return .liveWindow(
                played: played,
                buffered: buffered,
                behindLiveSeconds: behindLive,
                windowDuration: safeDuration,
                positionSeconds: clampedPos
            )
        }

        let elapsed = startedAt.map { max(0, now.timeIntervalSince($0)) } ?? safePosition
        let bufferedAhead = max(0, safeBuffered - safePosition)
        return .liveEdge(elapsedSeconds: elapsed, bufferedAheadSeconds: bufferedAhead)
    }
}

struct PlayerLiveTimelineBar: View {
    @ObservedObject var clock: PlaybackClock
    let programmes: [IPTVProgramme]
    let startedAt: Date?
    let isActive: Bool

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.locale = AppLocaleManager.shared.locale
        return formatter
    }()

    var body: some View {
        if isActive {
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                content(at: context.date)
            }
        } else {
            content(at: Date())
        }
    }

    @ViewBuilder
    private func content(at now: Date) -> some View {
        let state = LiveTimelineProgressResolver.resolve(
            programmes: programmes,
            livePosition: clock.livePosition,
            liveDuration: clock.liveDuration,
            liveBuffered: clock.liveBuffered,
            startedAt: startedAt,
            now: now
        )

        VStack(spacing: 10) {
            PlayerProgressTrack(
                played: playedFraction(for: state),
                buffered: bufferedFraction(for: state),
                height: 10,
                showThumb: false,
                emphasized: false,
                glassTrack: true
            )
            .frame(height: 16)

            statusRow(for: state)
                .frame(height: 28)
        }
    }

    private func playedFraction(for state: LiveTimelineState) -> Double {
        switch state {
        case .programme(_, _, _, let progress, _, _):
            return progress
        case .liveWindow(let played, _, _, _, _):
            return played
        case .liveEdge:
            return 1.0
        }
    }

    private func bufferedFraction(for state: LiveTimelineState) -> Double {
        switch state {
        case .programme(_, _, _, let progress, _, _):
            return progress
        case .liveWindow(_, let buffered, _, _, _):
            return buffered
        case .liveEdge:
            return 1.0
        }
    }

    @ViewBuilder
    private func statusRow(for state: LiveTimelineState) -> some View {
        switch state {
        case let .programme(_, start, end, _, nextTitle, _):
            HStack(spacing: 12) {
                liveBadge
                Text(Self.clockFormatter.string(from: start))
                    .font(.system(size: 22, weight: .bold).monospacedDigit())
                    .foregroundColor(.white.opacity(0.76))

                if let nextTitle, !nextTitle.isEmpty {
                    Spacer(minLength: 16)
                    Text("\(L10n.string("iptv_next_program", fallback: "Next")): \(nextTitle)")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                    Spacer(minLength: 16)
                } else {
                    Spacer(minLength: 16)
                }

                Text(Self.clockFormatter.string(from: end))
                    .font(.system(size: 22, weight: .bold).monospacedDigit())
                    .foregroundColor(.white.opacity(0.76))
            }

        case let .liveWindow(_, _, behindLiveSeconds, _, positionSeconds):
            HStack(spacing: 12) {
                liveBadge
                if behindLiveSeconds >= 5 {
                    Text("-\(PlayerTime.formatted(time: behindLiveSeconds))")
                        .font(.system(size: 22, weight: .bold).monospacedDigit())
                        .foregroundColor(.white.opacity(0.72))
                }
                Spacer(minLength: 16)
                if positionSeconds >= 1 {
                    Text(PlayerTime.formatted(time: positionSeconds))
                        .font(.system(size: 22, weight: .bold).monospacedDigit())
                        .foregroundColor(.white.opacity(0.62))
                }
            }

        case let .liveEdge(elapsedSeconds, _):
            HStack(spacing: 12) {
                liveBadge
                Spacer(minLength: 16)
                if elapsedSeconds >= 1 {
                    Text(PlayerTime.formatted(time: elapsedSeconds))
                        .font(.system(size: 22, weight: .bold).monospacedDigit())
                        .foregroundColor(.white.opacity(0.62))
                }
            }
        }
    }

    private var liveBadge: some View {
        HStack(spacing: 9) {
            Circle()
                .fill(Color.red)
                .frame(width: 11, height: 11)
            Text(L10n.string("player_live", fallback: "LIVE"))
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white.opacity(0.92))
        }
    }
}

private struct PlayerTimelineBar: View {
    let clock: PlaybackClock
    /// `clock` while the controls show (`PlaybackClock.ticks(controlsVisible:)`).
    @ObservedObject var ticks: PlaybackClock
    let isTimelineFocused: Bool
    let isScrubbing: Bool
    var isHoldingSeek: Bool = false
    private var pendingSeekDelta: Double { clock.pendingSeekDelta }
    var speedMultiplier: Int? = nil
    var seekStepSeconds: Int = PlayerSeekSettings.defaultStep
    /// Chapters of the file: marks on the track and the chapter's name by the time.
    var chapters: [PlaybackChapter] = []
    /// Opening and ending (IntroDB or chapters), colored on the track.
    var skipSegments: [SkipInterval] = []

    private var duration: Double {
        max(clock.duration, 0.001)
    }

    /// The name of the chapter at `seconds`, if the file has chapters.
    private func chapterName(at seconds: Double) -> String? {
        guard PlaybackChapters.showsChapterTitle(in: ProfileSettings.current),
              let index = PlaybackChapters.index(at: seconds, in: chapters) else { return nil }
        return PlaybackChapters.displayName(chapters[index], index: index)
    }

    private var skipIconName: String {
        let prefix = pendingSeekDelta < 0 ? "gobackward" : "goforward"
        let validSteps = [5, 10, 15, 30, 45, 60, 75, 90]
        if validSteps.contains(seekStepSeconds) {
            return "\(prefix).\(seekStepSeconds)"
        }
        return prefix
    }

    private var isSeekingOrScrubbing: Bool {
        isScrubbing || isHoldingSeek || pendingSeekDelta != 0
    }

    private var targetPosition: Double {
        if isScrubbing {
            return clock.scrubTarget ?? clock.position
        }
        return clock.targetPosition
    }

    private var progress: CGFloat {
        clock.fraction(at: targetPosition)
    }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geo in
                let w = geo.size.width
                let targetX = min(max(w * progress, 0), w)
                let trackHeight: CGFloat = 10
                let h: CGFloat = (isTimelineFocused || isSeekingOrScrubbing) ? trackHeight + 2 : trackHeight
                let needleHeight: CGFloat = 22
                let originalProgress = clock.fraction(at: clock.position)
                let originalX = min(max(w * originalProgress, 0), w)
                let bottomOfTrack = geo.size.height / 2 + h / 2
                // No chapter marks when that is off in Settings → Player Interface.
                let markers = PlaybackChapters.showsChapters(in: ProfileSettings.current)
                    ? PlaybackChapters.markers(chapters, duration: clock.duration)
                    : []
                // The opening and the ending, colored unless that is off in Settings → Player.
                let segments = PlaybackChapters.showsSegmentsOnTimeline(in: ProfileSettings.current)
                    ? PlaybackChapters.timelineSegments(skipSegments, duration: clock.duration).map {
                        PlayerTrackSegment(start: $0.start, end: $0.end, color: $0.kind.color)
                    }
                    : []

                ZStack(alignment: .leading) {
                    PlayerProgressTrack(
                        played: Double(progress),
                        buffered: clock.buffered / duration,
                        height: trackHeight,
                        showThumb: false,
                        emphasized: isTimelineFocused || isSeekingOrScrubbing,
                        glassTrack: true,
                        markers: markers,
                        segments: segments
                    )

                    if isScrubbing || isHoldingSeek {
                        // Ghost tick: original paused playback position flush within track
                        if abs(targetX - originalX) > 3 {
                            Rectangle()
                                .fill(Color.white)
                                .frame(width: 2, height: h)
                                .position(x: originalX, y: geo.size.height / 2)
                        }

                        // Active scrub/seek needle: extends upwards toward preview card and is flush at bottom of track
                        Rectangle()
                            .fill(Color.white)
                            .frame(width: 2, height: needleHeight)
                            .position(x: targetX, y: bottomOfTrack - needleHeight / 2)
                    }
                }
            }
            .frame(height: 16)

            // Timestamps: when seeking or scrubbing, center the time and direction/speed directly beneath the needle
            if isSeekingOrScrubbing {
                GeometryReader { geo in
                    let w = geo.size.width
                    let targetChapter = chapterName(at: targetPosition)
                    let timeText = PlayerTime.formatted(time: targetPosition)
                    let chapterText = targetChapter.map { "· " + $0 }
                    let timeWidth = CGFloat(timeText.count) * 13
                    let chapterWidth = chapterText.map { min(CGFloat($0.count) * 12, 320) } ?? 0
                    let seekAccessoryWidth: CGFloat = (isHoldingSeek || speedMultiplier != nil)
                        ? 34 + (speedMultiplier.map { CGFloat(String($0).count) * 14 + 8 } ?? 0)
                        : (pendingSeekDelta != 0 ? 28 : 0)
                    let labelWidth = timeWidth
                        + (chapterWidth > 0 ? chapterWidth + 8 : 0)
                        + seekAccessoryWidth
                    let edgeInset = labelWidth / 2 + 8
                    let targetX = min(max(w * progress, edgeInset), max(edgeInset, w - edgeInset))
                    HStack(spacing: 8) {
                        Text(timeText)
                            .font(.system(size: 22, weight: .bold).monospacedDigit())
                            .foregroundColor(.white)
                        if let chapterText {
                            Text(chapterText)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundColor(.white.opacity(0.85))
                                .lineLimit(1)
                                .frame(maxWidth: 320)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        if isHoldingSeek || speedMultiplier != nil {
                            let isForward = pendingSeekDelta >= 0
                            Image(systemName: isForward ? "forward.fill" : "backward.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 26, height: 26)
                                .background(Color.white.opacity(0.22), in: Circle())

                            if let speedMultiplier {
                                Text("\(speedMultiplier)")
                                    .font(.system(size: 26, weight: .bold).monospacedDigit())
                                    .foregroundColor(.white)
                            }
                        } else if pendingSeekDelta != 0 {
                            Image(systemName: skipIconName)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundColor(.white)
                        }
                    }
                    .position(x: targetX, y: 14)
                }
                .frame(height: 28)
            } else {
                GeometryReader { geo in
                    // The chapter's name rides with the elapsed time (shortened to stay on the bar).
                    let chapter = chapterName(at: targetPosition).map { name in
                        name.count > 32 ? String(name.prefix(31)) + "…" : name
                    }
                    let elapsed = PlayerTime.formatted(time: targetPosition) + (chapter.map { " · " + $0 } ?? "")
                    let remaining = clock.remaining(at: targetPosition).map { "-" + PlayerTime.formatted(time: $0) } ?? ""
                    let elapsedHalfWidth = CGFloat(elapsed.count) * 6.5
                    let remainingWidth = CGFloat(remaining.count) * 13
                    let elapsedX = min(
                        max(geo.size.width * progress, elapsedHalfWidth),
                        max(elapsedHalfWidth, geo.size.width - elapsedHalfWidth - remainingWidth - 12)
                    )

                    ZStack {
                        HStack {
                            Spacer(minLength: 0)
                            Text(remaining)
                                .fixedSize()
                        }
                        Text(elapsed)
                            .fixedSize()
                            .position(x: elapsedX, y: 14)
                    }
                    .frame(width: geo.size.width, height: 28)
                }
                .frame(height: 28)
                .font(.system(size: 22, weight: .bold).monospacedDigit())
                .foregroundColor(.white.opacity(isTimelineFocused ? 0.82 : 0.54))
            }
        }
        // At the position at once when the controls show, not moved there from where it stopped.
        .animation(nil, value: ticks === clock)
        .animation(.easeOut(duration: 0.12), value: pendingSeekDelta)
    }
}

// MARK: - Liquid glass appearance

extension Animation {
    /// Fluid spring that drives the player controls materialize / dematerialize.
    static var playerControls: Animation {
        .spring(response: 0.42, dampingFraction: 0.86)
    }
}

// MARK: - Liquid Glass helpers
//
// Liquid Glass (`glassEffect`, `GlassEffectContainer`) ships in tvOS 26+. The app
// deploys back to tvOS 15.1, so every use is availability-gated with an
// `.ultraThinMaterial` fallback that keeps the same shapes on older systems.

/// Wraps content in a `GlassEffectContainer` on tvOS 26+ so adjacent glass
/// surfaces blend/morph together; a plain passthrough otherwise.
struct GlassControlsContainer<Content: View>: View {
    /// How near two glass shapes come before they blend. Keep it below the gap between the
    /// controls, or their glass blends at rest.
    var spacing: CGFloat = 28
    @ViewBuilder var content: Content

    var body: some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Liquid Glass behind content that isn't a panel of controls, such as a toast, a status panel
/// or a lone button. Where the Apple TV has no Liquid Glass, or on a glass panel, it draws the
/// given material and an optional hairline border instead.
struct GlassOrMaterialBackground<S: InsettableShape>: ViewModifier {
    let shape: S
    var material: Material = .ultraThinMaterial
    /// The fallback's border opacity; the glass draws its own edge.
    var borderOpacity: Double? = nil

    @Environment(\.onGlassPanel) private var onGlassPanel

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass, !onGlassPanel {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(material, in: shape)
                .overlay {
                    if let borderOpacity {
                        shape.strokeBorder(Color.white.opacity(borderOpacity), lineWidth: 1)
                    }
                }
        }
    }
}

extension View {
    @ViewBuilder
    func glassCircle() -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            glassEffect(.regular.interactive(), in: .circle)
        } else {
            background(.ultraThinMaterial, in: Circle())
        }
    }

    @ViewBuilder
    func glassCircleSurface() -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            glassEffect(.regular, in: .circle)
        } else {
            background(.ultraThinMaterial, in: Circle())
        }
    }

    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            glassEffect(.regular.interactive(), in: .capsule)
        } else {
            background(.ultraThinMaterial, in: Capsule())
        }
    }

    @ViewBuilder
    func glassRoundedRect(cornerRadius: CGFloat, tint: Color? = nil) -> some View {
        let shape = AppPanelStyle.shape(cornerRadius)
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            if let tint {
                glassEffect(.regular.tint(tint), in: shape)
            } else {
                glassEffect(.regular, in: shape)
            }
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}

/// Translucent "liquid glass" fill used by interactive cards (matching DetailsScreen).
struct TvCardGlassBackground<S: InsettableShape>: ViewModifier {
    let isFocused: Bool
    let shape: S

    @ViewBuilder
    func body(content: Content) -> some View {
        if isFocused {
            content
                .background(Color.white.opacity(0.28), in: shape)
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.white, lineWidth: 2.5))
        } else {
            if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
                content
                    // Controls on this card skip their own glass.
                    .environment(\.onGlassPanel, true)
                    .glassEffect(.regular, in: shape)
                    .overlay(shape.stroke(Color.white.opacity(0.18), lineWidth: 1))
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .background(Color.black.opacity(0.30), in: shape)
                    .overlay(shape.stroke(Color.white.opacity(0.18), lineWidth: 1))
            }
        }
    }
}

// MARK: - Next episode card
//
// Next-episode prompt shown near the end of an episode. Liquid Glass card with
// the upcoming episode's thumbnail, and manual Play/Cancel Auto-Play actions.
struct NextEpisodeOverlay: View {
    let episode: NuvioVideo
    let isEpisodeWatched: Bool
    let isRevealableNextEpisode: Bool
    let isAdvancing: Bool
    var isFocused: Bool
    let isAutoPlayCancelled: Bool
    /// The series plays in shuffle: this is a random episode, not the following one.
    var isShuffled: Bool = false
    var isPlayableOverride: Bool? = nil
    var seriesEpisodes: [NuvioVideo]? = nil

    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadiusSetting = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.blurUnwatchedEpisodes) private var blurUnwatchedEpisodes = false
    @AppStorage(SettingsKey.hideUnwatchedEpisodeTitles) private var hideUnwatchedEpisodeTitles = false
    @AppStorage(SettingsKey.revealNextEpisodeSpoilers) private var revealNextEpisodeSpoilers = false

    private var overlayCornerRadius: CGFloat {
        max(14, AppCardStyle.episodeCornerRadius(for: cardCornerRadiusSetting))
    }

    private var thumbCornerRadius: CGFloat {
        max(6, AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16) * 0.75)
    }

    private var episodeLine: String {
        if hideUnwatchedEpisodeTitles
            && !isEpisodeWatched
            && !(revealNextEpisodeSpoilers && isRevealableNextEpisode) {
            return "S\(episode.season) E\(episode.episode)"
        }
        return "S\(episode.season) E\(episode.episode) • \(episode.title)"
    }

    private var isPlayable: Bool {
        isPlayableOverride ?? EpisodeReleasePolicy.hasAired(episode.released, in: seriesEpisodes)
    }

    private var airDateText: String {
        EpisodeReleasePolicy.airDateText(for: episode.released).map {
            L10n.format("details_airs_date", fallback: "Airs %@", $0)
        } ?? L10n.string("details_upcoming", fallback: "Upcoming")
    }

    var body: some View {
        HStack(spacing: 22) {
            thumbnail

            VStack(alignment: .leading, spacing: 4) {
                Text(isShuffled
                    ? L10n.string("player_next_episode_shuffled", fallback: "🔀 Shuffle")
                    : L10n.string("player_next_episode", fallback: "Next Episode"))
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundColor(.white.opacity(0.62))
                Text(episodeLine)
                    .font(.system(size: 29, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if !isPlayable {
                    Text(airDateText)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.7))
                } else if isAutoPlayCancelled {
                    Text(L10n.string("player_autoplay_cancelled", fallback: "Auto-Play cancelled"))
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(.white.opacity(0.7))
                }
            }

            Spacer(minLength: 20)

            playButton
        }
        .padding(18)
        .frame(width: 780)
        .glassRoundedRect(cornerRadius: overlayCornerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: overlayCornerRadius, style: .continuous)
                .strokeBorder(isFocused ? AppFocusOutline.color : Color.white.opacity(0.14), lineWidth: isFocused ? AppFocusOutline.width : 1)
        )
        .shadow(color: .black.opacity(0.55), radius: 22, x: 0, y: 10)
        .animation(.easeInOut(duration: 0.18), value: isFocused)
    }

    private var thumbnail: some View {
        ZStack {
            Color.white.opacity(0.06)
            if let thumb = episode.thumbnail, let url = URL(string: thumb) {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Image(systemName: "play.rectangle")
                        .font(.system(size: 30))
                        .foregroundColor(.white.opacity(0.4))
                }
            } else {
                Image(systemName: "play.rectangle")
                    .font(.system(size: 30))
                    .foregroundColor(.white.opacity(0.4))
            }
        }
        .frame(width: 158, height: 90)
        .scaleEffect(shouldBlurThumbnail ? 1.08 : 1.0)
        .blur(radius: shouldBlurThumbnail ? 14 : 0)
        .clipShape(RoundedRectangle(cornerRadius: thumbCornerRadius, style: .continuous))
    }

    private var shouldBlurThumbnail: Bool {
        blurUnwatchedEpisodes
            && !isEpisodeWatched
            && !(revealNextEpisodeSpoilers && isRevealableNextEpisode)
    }

    private var playButton: some View {
        HStack(spacing: 12) {
            if isAdvancing {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: isFocused ? .black : .white))
                    .scaleEffect(0.9)
                Text(L10n.string("player_starting", fallback: "Starting…"))
            } else {
                Image(systemName: isPlayable ? "play.fill" : "calendar")
                    .font(.system(size: 22, weight: .bold))
                Text(isPlayable ? L10n.string("action_play", fallback: "Play") : L10n.string("player_not_yet", fallback: "Not Yet"))
            }
        }
        .font(.system(size: 24, weight: .semibold))
        .foregroundColor(isFocused && isPlayable ? .black : .white)
        .padding(.horizontal, 30)
        .padding(.vertical, 16)
        .background {
            if isFocused && isPlayable {
                Capsule().fill(Color.white)
            } else {
                Capsule().fill(Color.white.opacity(0.14))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 1))
            }
        }
    }
}

/// In the place and the look of the Skip button, when there is nothing to skip because nobody knows it.
struct MarkOverlay: View {
    let label: String
    let isFocused: Bool

    var body: some View {
        HStack(spacing: 14) {
            ThemeprintMark(bars: isFocused ? .black : .white)
                .frame(width: 38, height: 38)
                .frame(width: 46, height: 46)
                .background { Circle().fill(isFocused ? Color.black.opacity(0.10) : Color.white.opacity(0.14)) }
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(isFocused ? .black : .white)
                Text(L10n.string("player_mark_not_found", fallback: "Not found"))
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(isFocused ? .black.opacity(0.62) : .white.opacity(0.62))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 30)
        .padding(.vertical, 12)
        .fixedSize()
        .modifier(PlayerGlassCapsuleBackground(filled: isFocused))
        .animation(.easeInOut(duration: 0.18), value: isFocused)
    }
}

struct SkipSegmentOverlay: View {
    let interval: SkipInterval
    let countdown: Int?
    var isFocused: Bool
    var targetsPostCredits: Bool = false
    var showsHint: Bool = false
    @AppStorage(SettingsKey.showSkipSource) private var showSkipSource = false

    var body: some View {
        // A capsule as wide as its text, like the transport buttons: glass at rest, plain white
        // when focused. The glass draws its own edge, so there is no border or shadow.
        HStack(spacing: 14) {
            Image(systemName: "forward.end.fill")
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(isFocused ? .black : .white)
                .frame(width: 46, height: 46)
                .background {
                    Circle().fill(isFocused ? Color.black.opacity(0.10) : Color.white.opacity(0.14))
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(interval.label(targetsPostCredits: targetsPostCredits))
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(isFocused ? .black : .white)
                // Where another season's opening ends in this one isn't known until it was heard.
                if let detail = Self.detailText(for: interval, showSource: showSkipSource) {
                    Text(detail)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(isFocused ? .black.opacity(0.62) : .white.opacity(0.62))
                        .contentTransition(.numericText())
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 30)
        .padding(.vertical, 12)
        .fixedSize()
        .modifier(PlayerGlassCapsuleBackground(filled: isFocused))
        .overlay(alignment: .bottomLeading) {
            // The menu under a held Select can't be seen, so a word about it. Under the capsule, which stays short.
            Text(L10n.string("player_skip_hold", fallback: "Hold if it doesn't fit"))
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.7), radius: 4)
                .fixedSize()
                .padding(.leading, 28)
                .offset(y: 32)
                .opacity(showsHint && isFocused ? 1 : 0)
        }
        .animation(.easeInOut(duration: 0.18), value: isFocused)
        .animation(.easeInOut(duration: 0.18), value: countdown)
    }

    static func detailText(for interval: SkipInterval, showSource: Bool) -> String? {
        let source = showSource ? interval.sourceLabel : nil
        if interval.provider == OpeningSound.unsureProvider {
            return source
        }
        let ends = "Ends at \(PlayerTime.formatted(time: interval.endTime))"
        if let source {
            return "\(ends) · \(source)"
        }
        return ends
    }

    static func optionSubtitle(for interval: SkipInterval?, showSource: Bool) -> String? {
        guard showSource, let interval else { return nil }
        let range = "\(PlayerTime.formatted(time: interval.startTime))–\(PlayerTime.formatted(time: interval.endTime))"
        if let source = interval.sourceLabel {
            return "\(range) · \(source)"
        }
        return range
    }
}

extension SkipInterval {
    var refusalLabel: String {
        switch kindName {
        case "opening": L10n.string("player_opening_does_not_fit", fallback: "Opening Doesn't Fit")
        case "ending": L10n.string("player_ending_does_not_fit", fallback: "Ending Doesn't Fit")
        case "credits": L10n.string("player_credits_do_not_fit", fallback: "Credits Don't Fit")
        default: L10n.string("player_time_does_not_fit", fallback: "Doesn't Fit")
        }
    }
}

/// The capsule under a player card: plain white when `filled`, glass otherwise.
struct PlayerGlassCapsuleBackground: ViewModifier {
    let filled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if filled {
            content
                .background(Color.white, in: Capsule())
        } else if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            content
                .glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
        }
    }
}

struct PlayerGlassCircleButtonBackground: ViewModifier {
    let filled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if filled {
            content
                .background(Color.white, in: Circle())
        } else if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            content
                .glassEffect(.regular, in: Circle())
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
        }
    }
}

struct PlayerBottomFade: View {
    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.48), location: 0),
                .init(color: .black.opacity(0.36), location: 0.36),
                .init(color: .clear, location: 0.5),
                .init(color: .clear, location: 1)
            ],
            startPoint: .bottom,
            endPoint: .top
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Player settings panel
//
// Full-screen overlay opened from the controls' ellipsis button. Three pages:
// Subtitles (default — languages / tracks / style, mirroring the iOS app's
// player subtitle screen), Audio, and Speed. Renders over the dimmed video so
// style changes are visible live on the captions behind it.

/// One row of the panel's Subtitles column — an mpv track (embedded or
/// already-loaded external) or an add-on subtitle that loads on demand.
struct SubtitlePanelOption: Identifiable, Equatable {
    enum Kind: Equatable {
        case track(SubtitleTrack)
        case external(NuvioSubtitle)
        case generatedEnglish
    }

    let id: String
    let kind: Kind
    let badge: String
    let title: String
    let detail: String?
    let language: String
    let isSelected: Bool
}

struct SubtitleLanguageGroup: Identifiable, Equatable {
    var id: String { language }
    let language: String
    let options: [SubtitlePanelOption]
    var builtInOptions: [SubtitlePanelOption] {
        options.filter { option in
            switch option.kind {
            case .track(let track):
                return track.externalFilename.isEmpty
            case .generatedEnglish:
                return true
            case .external:
                return false
            }
        }
    }
    var externalOptions: [SubtitlePanelOption] {
        options.filter { option in
            switch option.kind {
            case .track(let track):
                return !track.externalFilename.isEmpty
            case .external:
                return true
            case .generatedEnglish:
                return false
            }
        }
    }
    var hasSelected: Bool {
        options.contains(where: \.isSelected)
    }
    var selectedOption: SubtitlePanelOption? {
        options.first(where: \.isSelected)
    }
}

/// Maps raw track/addon language values ("en", "eng", "English") onto one
/// display name so both kinds group into a single Languages entry.
enum SubtitleLanguageDisplay {
    static func name(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Unknown" }
        let code = trimmed.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: "-_")).first ?? ""
        if code.count <= 3, code.allSatisfy(\.isLetter),
           let name = Locale.current.localizedString(forLanguageCode: code) {
            return name.prefix(1).uppercased() + name.dropFirst()
        }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }
}

extension SubtitleLanguagePreferences {
    /// The order both subtitle menus and the phone list languages in: the preferred ones first, in priority
    /// order, then the others by name. Ranks are computed before the sort, once per language:
    /// a rank reads the name against every preferred language.
    static func menuOrder(
        _ languages: [String],
        preferredLanguages: [String],
        matchRank: (String, String) -> Int?
    ) -> [String] {
        let ranked = languages.map { language in
            (name: language, rank: preferredLanguages.enumerated().compactMap { idx, target in
                matchRank(language, target).map { (idx, $0) }
            }.min(by: <))
        }
        return ranked.sorted { lhs, rhs in
            switch (lhs.rank, rhs.rank) {
            case let (left?, right?) where left != right:
                return left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
        .map(\.name)
    }

    /// The order both audio menus list tracks in: the preferred language first, then the others
    /// by name, in the stream's own order within a language. Each track is ranked once, before the sort.
    static func audioMenuOrder(
        _ tracks: [AudioTrack],
        preferredLanguage: String?,
        matchRank: (AudioTrack, String) -> Int?
    ) -> [AudioTrack] {
        let ranked = tracks.enumerated().map { offset, track in
            (track: track, offset: offset, rank: preferredLanguage.flatMap { matchRank(track, $0) })
        }
        return ranked.sorted { lhs, rhs in
            switch (lhs.rank, rhs.rank) {
            case let (left?, right?) where left != right:
                return left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                break
            }

            let lhsLanguage = lhs.track.languageName.isEmpty ? lhs.track.name : lhs.track.languageName
            let rhsLanguage = rhs.track.languageName.isEmpty ? rhs.track.name : rhs.track.languageName
            let comparison = lhsLanguage.localizedCaseInsensitiveCompare(rhsLanguage)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return lhs.offset < rhs.offset
        }
        .map(\.track)
    }
}

enum SubtitleMenuFormatter {
    static func sanitizeSubtitleLabel(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("v3_") || raw.hasPrefix("sub_") || raw.hasPrefix("sub-") || raw.contains("AfAB") {
            return nil
        }
        if UUID(uuidString: raw) != nil {
            return nil
        }
        if raw.range(of: #"^[0-9a-fA-F]{24,}$"#, options: .regularExpression) != nil {
            return nil
        }
        if raw.range(of: #"^\d{5,}$"#, options: .regularExpression) != nil {
            return nil
        }
        let stripped = trimmingEdges(raw.replacingOccurrences(
            of: #"\b\d{5,}\b|[_\-]\d{5,}"#,
            with: "",
            options: .regularExpression
        ))
        return stripped.isEmpty ? nil : stripped
    }

    /// Trims separators and brackets from both ends, but keeps a bracket whose
    /// partner is inside the label: "English [CC]" stays whole.
    private static func trimmingEdges(_ text: String) -> String {
        let isEdge: (Character) -> Bool = { " -_()[]".contains($0) }
        guard let first = text.firstIndex(where: { !isEdge($0) }),
              let last = text.lastIndex(where: { !isEdge($0) }) else { return "" }
        var label = String(text[first...last])
        let openers: [Character: Character] = [")": "(", "]": "["]
        for closer in text[text.index(after: last)...] {
            if let opener = openers[closer], leavesUnpaired(opener, by: closer, in: label) {
                label.append(closer)
            }
        }
        let closers: [Character: Character] = ["(": ")", "[": "]"]
        for opener in text[..<first].reversed() {
            if let closer = closers[opener], leavesUnpaired(closer, by: opener, in: label.reversed()) {
                label.insert(opener, at: label.startIndex)
            }
        }
        return label
    }

    private static func leavesUnpaired(
        _ bracket: Character, by partner: Character, in characters: some Sequence<Character>
    ) -> Bool {
        characters.reduce(0) { count, character in
            if character == bracket { return count + 1 }
            return character == partner ? max(count - 1, 0) : count
        } > 0
    }

    static func builtInMenuLabels(option: SubtitlePanelOption) -> (title: String, subtitle: String?) {
        let title = option.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLabel = sanitizeSubtitleLabel(option.detail)
        let displayTitle = title.isEmpty ? option.language : title
        if let cleanLabel,
           cleanLabel.caseInsensitiveCompare(displayTitle) != .orderedSame,
           cleanLabel.caseInsensitiveCompare(option.language) != .orderedSame {
            return (title: displayTitle, subtitle: cleanLabel)
        }
        return (title: displayTitle, subtitle: nil)
    }

    static func groupedExternalMenuLabels(option: SubtitlePanelOption) -> (title: String, subtitle: String?) {
        let addon = option.badge.isEmpty ? "External" : option.badge
        let cleanLabel = sanitizeSubtitleLabel(option.detail)

        if let cleanLabel, cleanLabel.caseInsensitiveCompare(option.language) != .orderedSame {
            if cleanLabel.caseInsensitiveCompare(addon) == .orderedSame
                || addon.localizedCaseInsensitiveContains(cleanLabel)
                || cleanLabel.localizedCaseInsensitiveContains(addon) {
                return (title: addon, subtitle: nil)
            }
            return (title: cleanLabel, subtitle: addon)
        }

        let title = option.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty,
           title.caseInsensitiveCompare(option.language) != .orderedSame {
            if title.caseInsensitiveCompare(addon) == .orderedSame
                || addon.localizedCaseInsensitiveContains(title)
                || title.localizedCaseInsensitiveContains(addon) {
                return (title: addon, subtitle: nil)
            }
            return (title: title, subtitle: addon)
        }

        return (title: addon, subtitle: nil)
    }

    static func optionDisplayTitle(for option: SubtitlePanelOption) -> String {
        switch option.kind {
        case .track(let track):
            if track.externalFilename.isEmpty {
                let labels = builtInMenuLabels(option: option)
                if let subtitle = labels.subtitle {
                    return "\(labels.title) (\(subtitle))"
                }
                return labels.title
            } else {
                let labels = groupedExternalMenuLabels(option: option)
                return labels.title
            }
        case .external:
            let labels = groupedExternalMenuLabels(option: option)
            return labels.title
        case .generatedEnglish:
            return option.title
        }
    }
}

/// Every pickable subtitle: mpv tracks first (embedded and orphaned
/// externals), then the stream's add-on subtitles. Add-on entries that mpv
/// has already loaded read their selection state off the matching track.
@MainActor
func subtitlePanelOptions(
    for viewModel: PlayerViewModel,
    slot: SubtitleSelectionSlot = .primary,
    includeGenerated: Bool = true
) -> [SubtitlePanelOption] {
    let externalUrls = Set(viewModel.availableExternalSubtitles.map(\.url))
    var options: [SubtitlePanelOption] = []

    if includeGenerated, viewModel.offersGeneratedSubtitles {
        let isSelected = slot == .primary
            ? viewModel.isPrimaryGeneratedSubtitleSelected
            : viewModel.isSecondaryGeneratedSubtitleSelected
        options.append(SubtitlePanelOption(
            id: SubtitleTrack.generatedEnglishID,
            kind: .generatedEnglish,
            badge: L10n.string("player_generated_subs_badge", fallback: "On-Device"),
            title: L10n.string("player_generated_subs_title", fallback: "English (Generated)"),
            detail: viewModel.generatedSubtitleStatusText,
            language: "English",
            isSelected: isSelected
        ))
    }

    for track in viewModel.subtitles where track.id != "off" {
        // Loaded add-on subtitles are rendered from the add-on list below;
        // listing their mpv track too would duplicate the row.
        if !track.externalFilename.isEmpty, externalUrls.contains(track.externalFilename) { continue }
        let isExternal = !track.externalFilename.isEmpty
        let rawLanguage = track.language.isEmpty ? track.name : track.language
        let isSelected = slot == .primary ? track.isSelected : track.isSecondarySelected
        options.append(SubtitlePanelOption(
            id: "track-\(track.id)",
            kind: .track(track),
            badge: isExternal ? "External" : "Built in",
            title: track.name,
            detail: nil,
            language: SubtitleLanguageDisplay.name(for: rawLanguage),
            isSelected: isSelected
        ))
    }

    for subtitle in viewModel.availableExternalSubtitles {
        let language = SubtitleLanguageDisplay.name(for: subtitle.language)
        let loadedTrack = viewModel.subtitles.first { $0.externalFilename == subtitle.url }
        let label = subtitle.label.flatMap { label in
            label.caseInsensitiveCompare(language) == .orderedSame ? nil : label
        }
        let notes = [label, viewModel.subtitleAutoSyncNote(for: subtitle.url)].compactMap { $0 }
        let detail = notes.isEmpty ? nil : notes.joined(separator: " · ")
        let isSelected = slot == .primary
            ? (loadedTrack?.isSelected ?? false)
            : (loadedTrack?.isSecondarySelected ?? false)
        options.append(SubtitlePanelOption(
            id: "ext-\(subtitle.url)",
            kind: .external(subtitle),
            badge: subtitle.source ?? "External",
            title: language,
            detail: detail,
            language: language,
            isSelected: isSelected
        ))
    }

    return onlyPreferredSubtitles(options)
}

func onlyPreferredSubtitles(_ options: [SubtitlePanelOption]) -> [SubtitlePanelOption] {
    // Settings → Subtitles → Show Only Preferred Languages. The subtitle in
    // use always stays listed. With no preferred language set (System), or
    // none of them among the tracks, the whole list stays so a subtitle can
    // still be picked.
    guard ProfileSettings.current.object(forKey: SettingsKey.subtitleOnlyPreferredLanguages) as? Bool ?? false else {
        return options
    }
    let preferredLanguages = SubtitleLanguagePreferences.orderedFromDefaults()
    func isPreferred(_ option: SubtitlePanelOption) -> Bool {
        preferredLanguages.contains { SubtitleLanguagePreferences.matches(option.language, target: $0) }
    }
    guard options.contains(where: isPreferred) else { return options }
    return options.filter { $0.isSelected || isPreferred($0) }
}

extension PlayerViewModel {
    /// Whether `subtitlePanelOptions` would list anything, without building the list. The body
    /// asks on every pass; the list costs a locale lookup and a track search per add-on subtitle.
    /// Every add-on subtitle is an option, and with none of them no track is filtered out.
    var canPickSubtitles: Bool {
        offersGeneratedSubtitles || !availableExternalSubtitles.isEmpty || subtitles.contains { $0.id != "off" }
    }

    func selectSubtitle(_ option: SubtitlePanelOption) {
        switch option.kind {
        case .track(let track): selectSubtitle(track)
        case .external(let subtitle): selectExternalSubtitle(subtitle)
        case .generatedEnglish: selectGeneratedSubtitle(slot: .primary)
        }
    }
}

struct PlayerSettingsPanel: View {
    @ObservedObject var viewModel: PlayerViewModel
    let didReportPlaybackStarted: Bool
    var onClose: () -> Void
    @AppStorage(SettingsKey.showSkipSource) private var showSkipSource = false
    /// The subtitle page's two readings, replaceable so that a test can count them.
    var subtitleOptions: @MainActor (PlayerViewModel, SubtitleSelectionSlot) -> [SubtitlePanelOption] = {
        subtitlePanelOptions(for: $0, slot: $1)
    }
    var orderedLanguages: @MainActor ([SubtitlePanelOption]) -> [(name: String, count: Int)] = {
        PlayerSettingsPanel.languageGroups(in: $0)
    }

    private enum Tab: String, CaseIterable, Hashable {
        case titles = "Titles"
        case subtitles = "Subtitles"
        case audio = "Audio"
        case speed = "Speed"
        case picture = "Picture"
        case gestures = "Gestures"
    }

    private enum StyleControl: Hashable {
        case preset
        case savePreset
        case renamePreset
        case deletePreset
        case delayMinus, delayPlus
        case autoSync
        case aiTranslation
        case font
        case sizeMinus, sizePlus
        case heightMinus, heightPlus
        case bold
        case position
        case secondaryPosition
        case color(String)
        case opacityMinus, opacityPlus
        case outline
        case outlineWidthMinus, outlineWidthPlus
        case background
        case backgroundColor(String)
        case backgroundOpacityMinus, backgroundOpacityPlus
        case shadow
        case shadowOpacityMinus, shadowOpacityPlus
        case shadowSizeMinus, shadowSizePlus
    }

    private enum AudioControl: Hashable {
        case delayMinus, delayPlus
        case extOffsetMinus, extOffsetPlus
        case ampMinus, ampPlus
        case persist
        case persistPerDevice
        case secondaryPick
        case secondaryResync
        case secondaryRemove
        case secondaryTrack(String)
    }

    private enum Focus: Hashable {
        case tab(Tab)
        case discTitle(Int)
        case subtitleSlot(SubtitleSelectionSlot)
        case noneRow
        case language(String)
        case option(String)
        case audio(String)
        case audioControl(AudioControl)
        case speed(Float)
        case seekStep(Int)
        case seekPreview
        case loadingStatus
        case debugOverlay
        case refused(PlaybackChapters.Kind)
        case refusedCredits
        case marked
        case aspect(String)
        case style(StyleControl)
        /// A font in the Font list: a built-in option's name, or "custom:" and an added family.
        case fontChoice(String)
        case gesturesSwitch
        case gestureReset
        case gestureAction(String)
        case gestureClear(String)
        case gestureGallery
        case gestureSensitivity(String)
        case gestureNewCustom
        case gestureCustomDelete(String)
        case gestureExpert
    }

    /// Swatches shown in the Text Color row (white, gray, yellow, blue, red, green).
    static let palette = ["#FFFFFF", "#C7C7C7", "#F2C94C", "#56CCF2", "#EB5757", "#6FCF97"]
    static let backgroundPalette = ["#000000", "#303030", "#FFFFFF", "#1F3A5F", "#5A1F2B", "#214D35"]

    @State private var tab: Tab = .subtitles
    /// Gestures tab: the bindings, the action being recorded, and what the last change did.
    @State private var gestureBindings = PlayerGestureSettings.bindings()
    @State private var recordingGestureAction: PlayerGestureAction?
    @State private var gestureNote: String?
    @State private var isShowingGestureGallery = false
    @State private var isMakingCustomGesture = false
    @State private var gestureSensitivity = PlayerGestureSettings.sensitivity()
    @State private var selectedLanguage: String?
    @State private var subtitleSlot: SubtitleSelectionSlot = .primary
    @State private var style = SubtitleStyle.current
    @State private var isNamingPreset = false
    @State private var presetNameToSave = ""
    @State private var renamingPresetID: String?
    /// The style column shows the list of fonts instead (Font pressed); Back returns.
    @State private var isPickingFont = false
    @ObservedObject private var fontLibrary = SubtitleFontLibrary.shared
    @FocusState private var focus: Focus?

    private var visibleTabs: [Tab] {
        var tabs: [Tab] = []
        if !viewModel.discTitles.isEmpty {
            tabs.append(.titles)
        }
        tabs.append(contentsOf: [.subtitles, .audio, .speed, .picture, .gestures])
        return tabs
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: [.black.opacity(0.92), .black.opacity(0.55)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 38) {
                tabBar

                switch tab {
                case .titles: titlesPage
                case .subtitles: subtitlesPage
                case .audio: audioPage
                case .speed: speedPage
                case .picture: picturePage
                case .gestures: gesturesPage
                }
            }
            .padding(.horizontal, 90)
            .padding(.top, 64)
            .padding(.bottom, 44)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // Recording or the overview: nothing behind can take the focus (a swipe moved it there).
            .disabled(recordingGestureAction != nil || isShowingGestureGallery || isMakingCustomGesture || isNamingPreset)

            if isNamingPreset {
                PlayerPresetNameDialog(
                    title: renamingPresetID != nil
                        ? L10n.string("subtitle_style_rename_title", fallback: "Rename Subtitle Preset")
                        : L10n.string("subtitle_style_save_title", fallback: "Save Subtitle Preset"),
                    text: $presetNameToSave,
                    onSave: { customName in
                        isNamingPreset = false
                        if let renamingPresetID {
                            SubtitleStylePresetStore.shared.renameCustomPreset(id: renamingPresetID, newName: customName)
                            self.renamingPresetID = nil
                            viewModel.applySubtitleStyle()
                            viewModel.showPlayerToast(L10n.format("subtitle_style_renamed_toast", fallback: "Renamed preset: %@", customName))
                        } else {
                            let newPreset = SubtitleStylePresetStore.shared.saveCurrentAsPreset(name: customName)
                            viewModel.applySubtitleStyle()
                            viewModel.showPlayerToast(L10n.format("subtitle_style_saved_toast", fallback: "Saved preset: %@", newPreset.name))
                        }
                    },
                    onCancel: {
                        isNamingPreset = false
                        renamingPresetID = nil
                    }
                )
                .transition(.opacity)
            }

            if let action = recordingGestureAction {
                PlayerGestureRecorderView(
                    action: action,
                    bindings: gestureBindings,
                    tuning: gestureSensitivity.tuning,
                    setPadObserver: { observer in
                        viewModel.gesturePadObservers["recorder"] = observer
                    },
                    onSave: { gesture in finishRecording(gesture, for: action) },
                    onCancel: { endRecording(action) },
                    customShapes: viewModel.customGestureShapes
                )
            }

            if isMakingCustomGesture {
                PlayerCustomGestureMakerView(
                    existing: viewModel.customGestureShapes,
                    tuning: gestureSensitivity.tuning,
                    setPadObserver: { observer in
                        viewModel.gesturePadObservers["recorder"] = observer
                    },
                    onSave: { shape in
                        viewModel.setCustomGestureShapes(viewModel.customGestureShapes + [shape])
                        isMakingCustomGesture = false
                        gestureNote = "\(shape.name) saved: pick an action on the right and draw it"
                        DispatchQueue.main.async {
                            focus = .gestureAction(PlayerGestureAction.allCases[0].rawValue)
                        }
                    },
                    onCancel: {
                        isMakingCustomGesture = false
                        DispatchQueue.main.async { focus = .gestureNewCustom }
                    }
                )
            }

            if isShowingGestureGallery {
                PlayerGestureGalleryView(bindings: viewModel.isGestureExpert ? gestureBindings : .defaults) {
                    isShowingGestureGallery = false
                    DispatchQueue.main.async { focus = .gestureGallery }
                }
            }
        }
        .onChange(of: viewModel.spokenPanel, initial: true) { _, panel in
            guard let panel else { return }
            viewModel.spokenPanel = nil
            tab = panel == .audio ? .audio : panel == .speed ? .speed : .subtitles
            focus = .tab(tab)
        }
        .onAppear {
            style = SubtitleStyle.current
            viewModel.setControlsAutoHideSuspended(true)
            DispatchQueue.main.async {
                // Open on the tab row, at the top of the panel, instead of jumping down to the
                // current subtitle language; that language stays selected in the list.
                if let language = effectiveLanguage {
                    selectedLanguage = language
                }
                focus = .tab(tab)
            }
        }
        .onDisappear {
            viewModel.setControlsAutoHideSuspended(false)
        }
        .onChange(of: focus) { _, newValue in
            // Focusing a language filters the middle column live.
            if case .language(let language) = newValue {
                selectedLanguage = language
            }
        }
        .onChange(of: tab) { _, newTab in
            if newTab == .audio && orderedAudioTracks.isEmpty {
                focus = .audioControl(.delayMinus)
            } else if newTab == .titles, let first = viewModel.discTitles.first {
                focus = .discTitle(viewModel.selectedDiscTitleId ?? first.id)
            } else if newTab == .gestures {
                gestureBindings = PlayerGestureSettings.bindings()
                gestureSensitivity = PlayerGestureSettings.sensitivity()
            }
        }
        .focusSection()
        .onExitCommand {
            if isNamingPreset {
                isNamingPreset = false
                renamingPresetID = nil
            } else if isPickingFont {
                closeFontPicker()
            } else {
                onClose()
            }
        }
    }

    // MARK: Tabs

    private var tabBar: some View {
        HStack(spacing: 22) {
            ForEach(visibleTabs, id: \.self) { item in
                let isFocused = focus == .tab(item)
                let isSelected = tab == item
                Button {
                    tab = item
                    if item == .audio && orderedAudioTracks.isEmpty {
                        focus = .audioControl(.delayMinus)
                    } else if item == .titles, let first = viewModel.discTitles.first {
                        focus = .discTitle(viewModel.selectedDiscTitleId ?? first.id)
                    }
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundColor(isSelected || isFocused ? .black : .white.opacity(0.66))
                        .padding(.horizontal, 30)
                        .frame(height: 70)
                        .modifier(
                            TvDetailsGlassBackground(
                                filled: isSelected || isFocused,
                                shape: Capsule()
                            )
                        )
                }
                .buttonStyle(PosterCardButtonStyle())
                .focused($focus, equals: .tab(item))
                .focusEffectDisabledIfAvailable()
                .scaleEffect(isFocused ? 1.06 : 1)
                .animation(.easeOut(duration: 0.14), value: isFocused)
                .animation(.easeOut(duration: 0.14), value: isSelected)
            }
            Spacer()
        }
        .focusSection()
    }

    // MARK: Disc Titles page

    private var titlesPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            columnHeader(L10n.string("player_disc_titles", fallback: "Disc Titles"))
            if viewModel.discTitles.isEmpty {
                Text(L10n.string("player_no_disc_titles", fallback: "No disc titles available"))
                    .font(.system(size: 23, weight: .medium))
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.top, 10)
                Spacer(minLength: 0)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        ForEach(viewModel.discTitles) { title in
                            discTitleCard(title)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .focusSection()
            }
        }
        .frame(width: 840, alignment: .leading)
    }

    private func discTitleCard(_ title: PlaybackDiscTitleInfo) -> some View {
        let isFocused = focus == .discTitle(title.id)
        let isSelected = viewModel.selectedDiscTitleId == title.id
        let durationFormatted = Self.formatTitleDuration(title.durationSeconds)
        let chapterText = title.chapterCount > 0 ? "\(title.chapterCount) chapters" : ""
        let detail = [durationFormatted, chapterText].filter { !$0.isEmpty }.joined(separator: " • ")

        return Button {
            viewModel.selectDiscTitle(title.id)
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title.name)
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundColor(isFocused ? .black : .white)
                        .lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(isFocused ? .black.opacity(0.58) : .white.opacity(0.6))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 25, weight: .bold))
                        .foregroundColor(isFocused ? .black : .white)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.07))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: .discTitle(title.id))
        .focusEffectDisabledIfAvailable()
    }

    static func formatTitleDuration(_ seconds: Double) -> String {
        guard seconds > 0, seconds.isFinite else { return "" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%d:%02d", minutes, secs)
        }
    }

    // MARK: Subtitles page

    private var subtitlesPage: some View {
        // Runs on every focus move and every player tick: both columns read one snapshot
        // instead of each building the options and ordering their languages again.
        let options = visibleOptions
        let languages = orderedLanguages(options)
        return HStack(alignment: .top, spacing: 56) {
            languagesColumn(languages)
            subtitlesColumn(options, language: resolvedLanguage(in: options, firstLanguage: languages.first?.name))
            if isPickingFont {
                fontPickerColumn
            } else {
                styleColumn
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var allOptions: [SubtitlePanelOption] {
        subtitleOptions(viewModel, subtitleSlot)
    }

    private var visibleOptions: [SubtitlePanelOption] {
        // Smart matching chooses/preloads preferred tracks; it must not hide
        // other languages from the manual player Settings browser.
        allOptions
    }

    /// Language groups for the left column: the user's preferred subtitle
    /// languages in saved priority order, then every other language alphabetically.
    static func languageGroups(
        in options: [SubtitlePanelOption],
        preferredLanguages: [String] = SubtitleLanguagePreferences.orderedFromDefaults(),
        matchRank: (String, String) -> Int? = { SubtitleLanguagePreferences.matchRank($0, target: $1) }
    ) -> [(name: String, count: Int)] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for option in options {
            if counts[option.language] == nil { order.append(option.language) }
            counts[option.language, default: 0] += 1
        }
        return SubtitleLanguagePreferences.menuOrder(order, preferredLanguages: preferredLanguages, matchRank: matchRank)
            .map { (name: $0, count: counts[$0] ?? 0) }
    }

    private var effectiveLanguage: String? {
        let options = visibleOptions
        return resolvedLanguage(in: options, firstLanguage: orderedLanguages(options).first?.name)
    }

    private func resolvedLanguage(
        in options: [SubtitlePanelOption],
        firstLanguage: @autoclosure () -> String?
    ) -> String? {
        if let selectedLanguage, options.contains(where: { $0.language == selectedLanguage }) {
            return selectedLanguage
        }
        if let selected = options.first(where: { $0.isSelected }) {
            return selected.language
        }
        // This fallback is used only before the panel establishes its selected
        // language on appear. Preserve the built-in-first ordering.
        return firstLanguage()
    }

    private var subtitlesAreOff: Bool {
        switch subtitleSlot {
        case .primary:
            return !viewModel.isPrimaryGeneratedSubtitleSelected
                && (viewModel.subtitles.first { $0.id == "off" }?.isSelected ?? true)
        case .secondary:
            return !viewModel.hasActiveSecondarySubtitle
        }
    }

    private func languagesColumn(_ languages: [(name: String, count: Int)]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            columnHeader("Languages")
            subtitleSlotPicker
            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    languageRow(title: "None", count: nil, showsCheck: subtitlesAreOff, focusKey: .noneRow) {
                        let off = viewModel.subtitles.first(where: { $0.id == "off" })
                            ?? SubtitleTrack(id: "off", name: "Off", language: "", isSelected: true)
                        switch subtitleSlot {
                        case .primary:
                            viewModel.selectSubtitle(off)
                        case .secondary:
                            viewModel.selectSecondarySubtitle(off)
                        }
                    }
                    ForEach(languages, id: \.name) { entry in
                        languageRow(title: entry.name, count: entry.count, showsCheck: false, focusKey: .language(entry.name)) {
                            selectedLanguage = entry.name
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .focusSection()
        }
        .frame(width: 360, alignment: .leading)
    }

    private var subtitleSlotPicker: some View {
        HStack(spacing: 10) {
            subtitleSlotButton(
                title: L10n.string("player_subtitle_slot_primary", fallback: "Primary"),
                slot: .primary,
                showsActiveDot: false
            )
            subtitleSlotButton(
                title: L10n.string("player_subtitle_slot_secondary", fallback: "Secondary"),
                slot: .secondary,
                showsActiveDot: viewModel.hasActiveSecondarySubtitle
            )
        }
        .focusSection()
    }

    private func subtitleSlotButton(title: String, slot: SubtitleSelectionSlot, showsActiveDot: Bool) -> some View {
        let isFocused = focus == .subtitleSlot(slot)
        let isActiveSlot = subtitleSlot == slot
        return Button {
            subtitleSlot = slot
            selectedLanguage = nil
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(isFocused ? .black : .white)
                if showsActiveDot {
                    Circle()
                        .fill(isFocused ? Color.black.opacity(0.65) : Color.white.opacity(0.85))
                        .frame(width: 7, height: 7)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                Capsule().fill(
                    isFocused
                        ? Color.white
                        : (isActiveSlot ? Color.white.opacity(0.20) : Color.white.opacity(0.08))
                )
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: .subtitleSlot(slot))
        .focusEffectDisabledIfAvailable()
    }

    private func languageRow(
        title: String,
        count: Int?,
        showsCheck: Bool,
        focusKey: Focus,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focus == focusKey
        return Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundColor(isFocused ? .black : .white)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if showsCheck {
                    Image(systemName: "checkmark")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(isFocused ? .black : .white)
                } else if let count {
                    Text("\(count)")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundColor(isFocused ? .black.opacity(0.72) : .white.opacity(0.8))
                        .frame(minWidth: 38, minHeight: 38)
                        .background(
                            Circle().fill(isFocused ? Color.black.opacity(0.10) : Color.white.opacity(0.16))
                        )
                }
            }
            .padding(.horizontal, 24)
            .frame(height: 66)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isFocused ? Color.white : Color.clear)
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: focusKey)
        .focusEffectDisabledIfAvailable()
    }

    private func subtitlesColumn(_ allOptions: [SubtitlePanelOption], language: String?) -> some View {
        let options = allOptions.filter { $0.language == language }
        return VStack(alignment: .leading, spacing: 18) {
            columnHeader("Subtitles")
            if viewModel.isLoadingExternalSubtitles {
                HStack(spacing: 12) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                    Text(L10n.string("player_fetching_addon_subtitles", fallback: "Fetching add-on subtitles…"))
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.62))
                }
            }
            if options.isEmpty {
                Text(L10n.string("player_no_subtitles_available", fallback: "No subtitles available"))
                    .font(.system(size: 23, weight: .medium))
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.top, 10)
                Spacer(minLength: 0)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        ForEach(options) { option in
                            optionCard(option)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .focusSection()
                .scrollClipDisabledIfAvailable()
            }
        }
        .frame(width: 580, alignment: .leading)
    }

    private func optionCard(_ option: SubtitlePanelOption) -> some View {
        let isFocused = focus == .option(option.id)
        return Button {
            switch (subtitleSlot, option.kind) {
            case (.primary, .track(let track)):
                viewModel.selectSubtitle(track)
            case (.primary, .external(let subtitle)):
                viewModel.selectExternalSubtitle(subtitle)
            case (.primary, .generatedEnglish):
                viewModel.selectGeneratedSubtitle(slot: .primary)
            case (.secondary, .track(let track)):
                viewModel.selectSecondarySubtitle(track)
            case (.secondary, .external(let subtitle)):
                viewModel.selectSecondaryExternalSubtitle(subtitle)
            case (.secondary, .generatedEnglish):
                viewModel.selectGeneratedSubtitle(slot: .secondary)
            }
        } label: {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(option.badge)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(isFocused ? .black.opacity(0.66) : .white.opacity(0.72))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(isFocused ? Color.black.opacity(0.10) : Color.white.opacity(0.14))
                        )
                    Text(option.title)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(isFocused ? .black : .white)
                        .multilineTextAlignment(.leading)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = option.detail {
                        Text(detail)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(isFocused ? .black.opacity(0.52) : .white.opacity(0.5))
                            .multilineTextAlignment(.leading)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if option.isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 27, weight: .bold))
                        .foregroundColor(isFocused ? .black : .white)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.07))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: .option(option.id))
        .focusEffectDisabledIfAvailable()
    }

    // MARK: Subtitle style column

    /// The Auto Sync row's value: the correction (press for the original timing and back), or
    /// what kept the subtitle as it is (press to try again).
    static func autoSyncValue(_ state: SubtitleAutoSyncState, usingOriginal: Bool) -> String {
        switch state {
        case .checking:
            return L10n.string("player_subtitle_autosync_checking", fallback: "Checking…")
        case .synced(let result):
            return usingOriginal
                ? L10n.string("player_subtitle_autosync_original", fallback: "Original timing")
                : result.shortLabel
        case .kept(.inSync):
            return L10n.string("player_subtitle_autosync_in_sync_short", fallback: "In sync")
        case .kept:
            return L10n.string("player_subtitle_autosync_not_synced", fallback: "Not synced")
        }
    }

    private var styleColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            columnHeader(L10n.string("subtitle_style_title", fallback: "Subtitle Style"))
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 30) {
                    cycleRow(
                        title: L10n.string("subtitle_style_preset", fallback: "Preset Style"),
                        value: SubtitleStylePresetStore.shared.activePresetTitle(for: style),
                        focusKey: .preset
                    ) {
                        let presets = SubtitleStylePresetStore.shared.allPresets()
                        let currentID = SubtitleStylePresetStore.shared.activePreset(for: style)?.id
                        let currentIndex = presets.firstIndex(where: { $0.id == currentID }) ?? -1
                        let nextIndex = (currentIndex + 1) % presets.count
                        let nextPreset = presets[nextIndex]
                        SubtitleStylePresetStore.shared.applyPreset(nextPreset)
                        style = SubtitleStyle.current
                        viewModel.applySubtitleStyle()
                    }

                    if let activePreset = SubtitleStylePresetStore.shared.activePreset(for: style) {
                        cycleRow(
                            title: L10n.string("subtitle_style_rename_preset", fallback: "Rename Style"),
                            value: activePreset.name,
                            focusKey: .renamePreset
                        ) {
                            presetNameToSave = activePreset.name
                            renamingPresetID = activePreset.id
                            isNamingPreset = true
                        }

                        if SubtitleStylePresetStore.shared.allPresets().count > 1 {
                            cycleRow(
                                title: L10n.string("subtitle_style_delete_preset", fallback: "Delete Style"),
                                value: L10n.string("common_delete", fallback: "Delete"),
                                focusKey: .deletePreset
                            ) {
                                SubtitleStylePresetStore.shared.deleteCustomPreset(id: activePreset.id)
                                viewModel.applySubtitleStyle()
                                viewModel.showPlayerToast(L10n.format("subtitle_style_deleted_toast", fallback: "Deleted preset: %@", activePreset.name))
                            }
                        }

                        cycleRow(
                            title: L10n.string("subtitle_style_save_preset", fallback: "Save New"),
                            value: L10n.string("common_create", fallback: "Save as New"),
                            focusKey: .savePreset
                        ) {
                            presetNameToSave = SubtitleStylePresetStore.shared.suggestedCustomPresetName()
                            renamingPresetID = nil
                            isNamingPreset = true
                        }
                    } else {
                        cycleRow(
                            title: L10n.string("subtitle_style_save_preset", fallback: "Save Style"),
                            value: L10n.string("common_save", fallback: "Save as Preset"),
                            focusKey: .savePreset
                        ) {
                            presetNameToSave = SubtitleStylePresetStore.shared.suggestedCustomPresetName()
                            renamingPresetID = nil
                            isNamingPreset = true
                        }
                    }

                    stepperRow(
                        title: L10n.string("subtitle_tab_delay", fallback: "Delay"),
                        value: "\(viewModel.subtitleDelayMs)ms",
                        minusKey: .delayMinus,
                        plusKey: .delayPlus,
                        onMinus: { viewModel.setSubtitleDelayMs(viewModel.subtitleDelayMs - 50) },
                        onPlus: { viewModel.setSubtitleDelayMs(viewModel.subtitleDelayMs + 50) }
                    )

                    if let subtitle = viewModel.activeAddonSubtitle,
                       let state = viewModel.subtitleAutoSyncStates[subtitle.url] {
                        cycleRow(
                            title: L10n.string("player_subtitle_autosync", fallback: "AutoSubSync"),
                            value: Self.autoSyncValue(state, usingOriginal: viewModel.isSubtitleAutoSyncUsingOriginal(subtitle.url)),
                            focusKey: .autoSync
                        ) {
                            if case .synced = state {
                                viewModel.toggleSubtitleAutoSyncTiming()
                            } else {
                                viewModel.runSubtitleAutoSyncNow()
                            }
                        }
                    }

                    if viewModel.canManuallyToggleAISubtitleTranslation {
                        toggleRow(
                            title: L10n.string("settings_ai_subtitles_action_title", fallback: "AI Subtitle Translation"),
                            isOn: viewModel.isAISubtitleTranslationManuallyEnabled,
                            focusKey: .aiTranslation
                        ) {
                            viewModel.setAISubtitleTranslationManuallyEnabled(
                                !viewModel.isAISubtitleTranslationManuallyEnabled
                            )
                        }
                    }

                    stepperRow(
                        title: L10n.string("subtitle_style_font_size", fallback: "Font Size"),
                        value: "\(style.textSize)%",
                        minusKey: .sizeMinus,
                        plusKey: .sizePlus,
                        onMinus: { updateStyle { $0.textSize = max($0.textSize - 5, 5) } },
                        onPlus: { updateStyle { $0.textSize = min($0.textSize + 5, 220) } }
                    )

                    stepperRow(
                        title: L10n.string("tvos_settings_vertical_position", fallback: "Vertical Position"),
                        value: "\(style.bottomOffset)",
                        minusKey: .heightMinus,
                        plusKey: .heightPlus,
                        onMinus: {
                            updateStyle {
                                $0.bottomOffset = max($0.bottomOffset - 4, SubtitleStyleDefaults.bottomOffsetRange.lowerBound)
                            }
                        },
                        onPlus: {
                            updateStyle {
                                $0.bottomOffset = min($0.bottomOffset + 4, SubtitleStyleDefaults.bottomOffsetRange.upperBound)
                            }
                        }
                    )

                    cycleRow(
                        title: L10n.string("subtitle_font", fallback: "Font"),
                        value: style.fontName,
                        focusKey: .font
                    ) {
                        isPickingFont = true
                    }

                    toggleRow(title: L10n.string("subtitle_style_bold", fallback: "Bold"), isOn: style.bold, focusKey: .bold) {
                        updateStyle { $0.bold.toggle() }
                    }

                    toggleRow(
                        title: L10n.string("subtitle_position", fallback: "Position"),
                        isOn: style.verticalAlignment.caseInsensitiveCompare("Top") == .orderedSame,
                        onLabel: L10n.string("subtitle_position_top", fallback: "Top"),
                        offLabel: L10n.string("subtitle_position_bottom", fallback: "Bottom"),
                        focusKey: .position
                    ) {
                        updateStyle {
                            $0.verticalAlignment = ($0.verticalAlignment.caseInsensitiveCompare("Top") == .orderedSame) ? "Bottom" : "Top"
                        }
                    }

                    cycleRow(
                        title: L10n.string("player_secondary_subtitle_position", fallback: "Secondary Position"),
                        value: viewModel.secondarySubtitlePosition.displayTitle,
                        focusKey: .secondaryPosition
                    ) {
                        let all = DualSubtitlePosition.allCases
                        let nextIndex = ((all.firstIndex(of: viewModel.secondarySubtitlePosition) ?? 0) + 1) % all.count
                        viewModel.setSecondarySubtitlePosition(all[nextIndex])
                    }

                    colorRow

                    stepperRow(
                        title: L10n.string("subtitle_style_text_opacity", fallback: "Text Opacity"),
                        value: "\(style.textOpacity)%",
                        minusKey: .opacityMinus,
                        plusKey: .opacityPlus,
                        onMinus: { updateStyle { $0.textOpacity = max($0.textOpacity - 5, 20) } },
                        onPlus: { updateStyle { $0.textOpacity = min($0.textOpacity + 5, 100) } }
                    )

                    toggleRow(title: L10n.string("subtitle_style_outline", fallback: "Outline"), isOn: style.outlineEnabled, focusKey: .outline) {
                        updateStyle { $0.outlineEnabled.toggle() }
                    }

                    stepperRow(
                        title: L10n.string("subtitle_outline_width", fallback: "Outline Thickness"),
                        value: "\(style.outlineWidth)pt",
                        minusKey: .outlineWidthMinus,
                        plusKey: .outlineWidthPlus,
                        onMinus: { updateStyle { $0.outlineWidth = max($0.outlineWidth - 1, 1) } },
                        onPlus: { updateStyle { $0.outlineWidth = min($0.outlineWidth + 1, 6) } }
                    )
                    .opacity(style.outlineEnabled ? 1 : 0.46)
                    .disabled(!style.outlineEnabled)

                    toggleRow(title: L10n.string("subtitle_background", fallback: "Background"), isOn: style.backgroundEnabled, focusKey: .background) {
                        updateStyle { $0.backgroundEnabled.toggle() }
                    }

                    backgroundColorRow
                        .opacity(style.backgroundEnabled ? 1 : 0.46)
                        .disabled(!style.backgroundEnabled)

                    stepperRow(
                        title: L10n.string("subtitle_background_opacity", fallback: "Background Opacity"),
                        value: "\(style.backgroundOpacity)%",
                        minusKey: .backgroundOpacityMinus,
                        plusKey: .backgroundOpacityPlus,
                        onMinus: { updateStyle { $0.backgroundOpacity = max($0.backgroundOpacity - 5, 10) } },
                        onPlus: { updateStyle { $0.backgroundOpacity = min($0.backgroundOpacity + 5, 100) } }
                    )
                    .opacity(style.backgroundEnabled ? 1 : 0.46)
                    .disabled(!style.backgroundEnabled)

                    toggleRow(
                        title: L10n.string("subtitle_shadow", fallback: "Drop shadow"),
                        isOn: style.hasShadow,
                        focusKey: .shadow
                    ) {
                        updateStyle { $0.shadowEnabled = !$0.hasShadow }
                    }

                    stepperRow(
                        title: L10n.string("subtitle_shadow_opacity", fallback: "Shadow opacity"),
                        value: "\(Int((style.resolvedShadowOpacity * 100).rounded()))%",
                        minusKey: .shadowOpacityMinus,
                        plusKey: .shadowOpacityPlus,
                        onMinus: {
                            updateStyle {
                                let current = Int(($0.resolvedShadowOpacity * 100).rounded())
                                $0.shadowOpacity = max(current - 5, 0)
                            }
                        },
                        onPlus: {
                            updateStyle {
                                let current = Int(($0.resolvedShadowOpacity * 100).rounded())
                                $0.shadowOpacity = min(current + 5, 100)
                            }
                        }
                    )
                    .opacity(style.hasShadow ? 1 : 0.46)
                    .disabled(!style.hasShadow)

                    stepperRow(
                        title: L10n.string("subtitle_shadow_size", fallback: "Shadow size"),
                        value: "\(style.resolvedShadowSize)",
                        minusKey: .shadowSizeMinus,
                        plusKey: .shadowSizePlus,
                        onMinus: {
                            updateStyle {
                                let range = SubtitleStyleDefaults.shadowSizeRange
                                $0.shadowSize = max($0.resolvedShadowSize - 1, range.lowerBound)
                            }
                        },
                        onPlus: {
                            updateStyle {
                                let range = SubtitleStyleDefaults.shadowSizeRange
                                $0.shadowSize = min($0.resolvedShadowSize + 1, range.upperBound)
                            }
                        }
                    )
                    .opacity(style.hasShadow ? 1 : 0.46)
                    .disabled(!style.hasShadow)
                }
                .padding(.vertical, 6)
                .padding(.bottom, 26)
            }
            .focusSection()
            .scrollClipDisabledIfAvailable()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Mutates the local style, persists it to the profile's settings (the same
    /// keys Settings → Subtitle Style edits), and re-applies it to mpv live.
    private func updateStyle(_ mutate: (inout SubtitleStyle) -> Void) {
        mutate(&style)
        Self.keep(style, for: viewModel)
    }

    static func keep(_ style: SubtitleStyle, for viewModel: PlayerViewModel) {
        keep(style)
        viewModel.applySubtitleStyle()
    }

    static func keep(_ style: SubtitleStyle) {
        let defaults = ProfileSettings.current
        style.applyToDefaults(defaults)
        let targetID = SubtitleStylePresetStore.shared.savedPresetID(defaults: defaults)
            ?? SubtitleStylePresetStore.shared.activePreset(for: style, defaults: defaults)?.id
            ?? SubtitleStylePresetStore.shared.allPresets(defaults: defaults).first?.id
        if let targetID {
            SubtitleStylePresetStore.shared.updateCustomPresetStyle(id: targetID, style: style, defaults: defaults)
        }
    }

    // MARK: Font list

    /// Every font for subtitles: the built-in ones, then the ones added in Settings → Subtitles →
    /// Custom Fonts, marked as uploaded. Each name is written in its own font.
    private var fontPickerColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            columnHeader(L10n.string("subtitle_font", fallback: "Font"))
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(SubtitleFontOption.allCases) { option in
                        fontChoiceRow(name: option.rawValue, title: option.displayName, isUploaded: false)
                    }

                    if !fontLibrary.familyNames.isEmpty {
                        styleLabel(L10n.string("subtitle_custom_fonts_yours", fallback: "Your Fonts"))
                            .padding(.top, 16)
                        ForEach(fontLibrary.familyNames, id: \.self) { family in
                            fontChoiceRow(name: family, title: family, isUploaded: true)
                        }
                    }
                }
                .padding(.vertical, 6)
                .padding(.bottom, 26)
            }
            .focusSection()
            .scrollClipDisabledIfAvailable()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            DispatchQueue.main.async { focus = .fontChoice(currentFontChoiceKey) }
        }
    }

    /// The list key of the chosen font: an added family when it isn't a built-in name.
    private var currentFontChoiceKey: String {
        let builtIn = SubtitleFontOption.allCases.map(\.rawValue)
        if builtIn.contains(style.fontName) { return style.fontName }
        if fontLibrary.familyNames.contains(style.fontName) { return "custom:" + style.fontName }
        return SubtitleFontOption.system.rawValue
    }

    private func fontChoiceRow(name: String, title: String, isUploaded: Bool) -> some View {
        let key = isUploaded ? "custom:" + name : name
        let isFocused = focus == .fontChoice(key)
        let isSelected = currentFontChoiceKey == key
        return Button {
            updateStyle { $0.fontName = name }
            closeFontPicker()
        } label: {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(SubtitleStyle(fontName: name).font(size: 28, weight: .semibold))
                        .foregroundColor(isFocused ? .black : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if isUploaded {
                        Text(L10n.string("player_subtitle_font_uploaded", fallback: "Uploaded"))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(isFocused ? .black.opacity(0.66) : .white.opacity(0.72))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(isFocused ? Color.black.opacity(0.10) : Color.white.opacity(0.14))
                            )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 27, weight: .bold))
                        .foregroundColor(isFocused ? .black : .white)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.07))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: .fontChoice(key))
        .focusEffectDisabledIfAvailable()
    }

    private func closeFontPicker() {
        isPickingFont = false
        DispatchQueue.main.async { focus = .style(.font) }
    }

    private func cycleRow(title: String, value: String, focusKey: StyleControl, action: @escaping () -> Void) -> some View {
        let isFocused = focus == .style(focusKey)
        return VStack(alignment: .leading, spacing: 14) {
            styleLabel(title)
            Button(action: action) {
                HStack(spacing: 8) {
                    Text(value)
                        .font(.system(size: 20, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .bold))
                }
                .foregroundColor(isFocused ? .black : .white)
                .padding(.horizontal, 20)
                .frame(minWidth: 140)
                .frame(height: 52)
                .background(
                    Capsule().fill(isFocused ? Color.white : Color.white.opacity(0.10))
                )
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($focus, equals: .style(focusKey))
            .focusEffectDisabledIfAvailable()
        }
    }

    private func stepperRow(
        title: String,
        value: String,
        minusKey: StyleControl,
        plusKey: StyleControl,
        onMinus: @escaping () -> Void,
        onPlus: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            styleLabel(title)
            HStack(spacing: 16) {
                stepButton("minus", focusKey: minusKey, action: onMinus)
                Text(value)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 132, height: 56)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white.opacity(0.10))
                    )
                stepButton("plus", focusKey: plusKey, action: onPlus)
            }
        }
    }

    private func stepButton(_ systemName: String, focusKey: StyleControl, action: @escaping () -> Void) -> some View {
        let isFocused = focus == .style(focusKey)
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 23, weight: .bold))
                .foregroundColor(isFocused ? .black : .white)
                .frame(width: 76, height: 56)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(isFocused ? Color.white : Color.white.opacity(0.10))
                )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: .style(focusKey))
        .focusEffectDisabledIfAvailable()
    }

    private func toggleRow(
        title: String,
        isOn: Bool,
        onLabel: String = L10n.string("subtitle_style_on", fallback: "On"),
        offLabel: String = L10n.string("subtitle_style_off", fallback: "Off"),
        focusKey: StyleControl,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focus == .style(focusKey)
        return VStack(alignment: .leading, spacing: 14) {
            styleLabel(title)
            Button(action: action) {
                Text(isOn ? onLabel : offLabel)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(isFocused ? .black : .white)
                    .frame(minWidth: 112)
                    .frame(height: 52)
                    .padding(.horizontal, 16)
                    .background(
                        Capsule().fill(isFocused ? Color.white : Color.white.opacity(0.10))
                    )
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($focus, equals: .style(focusKey))
            .focusEffectDisabledIfAvailable()
        }
    }

    private var colorRow: some View {
        VStack(alignment: .leading, spacing: 16) {
            styleLabel(L10n.string("subtitle_style_text_color", fallback: "Text Color"))
            HStack(spacing: 20) {
                ForEach(Self.palette, id: \.self) { hex in
                    colorSwatch(hex)
                }
            }
        }
    }

    private func colorSwatch(_ hex: String) -> some View {
        let isFocused = focus == .style(.color(hex))
        let isSelected = style.textColorHex.caseInsensitiveCompare(hex) == .orderedSame
        return Button {
            updateStyle { $0.textColorHex = hex }
        } label: {
            Circle()
                .fill(Color(hex: hex))
                .frame(width: 52, height: 52)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                .overlay(
                    Circle()
                        .strokeBorder(
                            isFocused ? Color.white : (isSelected ? Color.white.opacity(0.75) : .clear),
                            lineWidth: isFocused ? AppFocusOutline.width : 3
                        )
                        .padding(-6)
                )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: .style(.color(hex)))
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.14 : 1)
        .zIndex(isFocused ? 1 : 0)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    }

    private var backgroundColorRow: some View {
        VStack(alignment: .leading, spacing: 16) {
            styleLabel(L10n.string("subtitle_background_color", fallback: "Background Color"))
            HStack(spacing: 20) {
                ForEach(Self.backgroundPalette, id: \.self) { hex in
                    backgroundColorSwatch(hex)
                }
            }
        }
    }

    private func backgroundColorSwatch(_ hex: String) -> some View {
        let isFocused = focus == .style(.backgroundColor(hex))
        let isSelected = style.backgroundColorHex.caseInsensitiveCompare(hex) == .orderedSame
        return Button {
            updateStyle { $0.backgroundColorHex = hex }
        } label: {
            Circle()
                .fill(Color(hex: hex))
                .frame(width: 52, height: 52)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                .overlay(
                    Circle()
                        .strokeBorder(
                            isFocused ? Color.white : (isSelected ? Color.white.opacity(0.75) : .clear),
                            lineWidth: isFocused ? AppFocusOutline.width : 3
                        )
                        .padding(-6)
                )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: .style(.backgroundColor(hex)))
        .focusEffectDisabledIfAvailable()
        .scaleEffect(isFocused ? 1.14 : 1)
        .zIndex(isFocused ? 1 : 0)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    }

    // MARK: Audio & Speed pages

    private var audioPage: some View {
        HStack(alignment: .top, spacing: 70) {
            audioTracksColumn
            audioAdjustmentsColumn
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var audioTracksColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            columnHeader(L10n.string("player_audio_tracks", fallback: "Audio Tracks"))
            if viewModel.audioTracks.isEmpty && !viewModel.supportsExternalAudioSource {
                Text(L10n.string("player_no_audio_tracks_available", fallback: "No audio tracks available"))
                    .font(.system(size: 23, weight: .medium))
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.top, 10)
                Spacer(minLength: 0)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        if viewModel.supportsExternalAudioSource {
                            secondaryAudioSettingsSection
                        }
                        ForEach(orderedAudioTracks) { track in
                            audioTrackCard(track)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .focusSection()
            }
        }
        .frame(width: 840, alignment: .leading)
    }

    @ViewBuilder
    private var secondaryAudioSettingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            let pickFocused = focus == .audioControl(.secondaryPick)
            let subtitle: String = {
                switch viewModel.externalAudioState {
                case .idle:
                    return "Play a dubbed or alternate language track from another source"
                case .resolving(let name):
                    return "Resolving \(name)…"
                case .syncing(let name):
                    return "Synchronizing \(name)…"
                case .active(let info):
                    let offsetText = ExternalAudioFormatting.offsetLabel(seconds: info.offsetSeconds)
                    return info.isResyncing ? "Re-syncing \(info.sourceName)…" : "\(info.sourceName) • \(offsetText)"
                }
            }()
            Button {
                onClose()
                viewModel.openSidePanel(.secondaryAudioSources)
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "waveform.badge.plus")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(pickFocused ? .black : .white)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(viewModel.externalAudioState.isActive
                             ? "Change Secondary Audio Source…"
                             : "Audio from Another Source…")
                            .font(.system(size: 25, weight: .semibold))
                            .foregroundColor(pickFocused ? .black : .white)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(pickFocused ? .black.opacity(0.6) : .white.opacity(0.6))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(pickFocused ? .black.opacity(0.6) : .white.opacity(0.5))
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(pickFocused ? Color.white : Color.white.opacity(0.09))
                )
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($focus, equals: .audioControl(.secondaryPick))
            .focusEffectDisabledIfAvailable()
            .disabled(viewModel.externalAudioState.isBusy)

            if let activeInfo = viewModel.externalAudioState.activeInfo {
                HStack(spacing: 12) {
                    let resyncFocused = focus == .audioControl(.secondaryResync)
                    Button {
                        viewModel.resyncExternalAudioAtCurrentPosition()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(activeInfo.isResyncing ? "Syncing…" : "Re-sync Here")
                        }
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(resyncFocused ? .black : .white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(resyncFocused ? Color.white : Color.white.opacity(0.08))
                        )
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($focus, equals: .audioControl(.secondaryResync))
                    .focusEffectDisabledIfAvailable()
                    .disabled(activeInfo.isResyncing)

                    let removeFocused = focus == .audioControl(.secondaryRemove)
                    Button {
                        viewModel.detachExternalAudio()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "xmark.circle")
                            Text("Remove")
                        }
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(removeFocused ? .black : .white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(removeFocused ? Color.white : Color.white.opacity(0.08))
                        )
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($focus, equals: .audioControl(.secondaryRemove))
                    .focusEffectDisabledIfAvailable()
                }

                ForEach(viewModel.externalAudioTracks) { extTrack in
                    let isFocused = focus == .audioControl(.secondaryTrack(extTrack.id))
                    Button {
                        viewModel.selectExternalAudioTrack(extTrack)
                    } label: {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(extTrack.name)
                                    .font(.system(size: 24, weight: .semibold))
                                    .foregroundColor(isFocused ? .black : .white)
                                    .lineLimit(1)
                                let secondaryDetail = [extTrack.languageName, extTrack.detail]
                                    .filter { !$0.isEmpty }
                                    .joined(separator: " • ")
                                if !secondaryDetail.isEmpty {
                                    Text(secondaryDetail)
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundColor(isFocused ? .black.opacity(0.55) : .white.opacity(0.55))
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            if extTrack.isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 23, weight: .bold))
                                    .foregroundColor(isFocused ? .black : .white)
                            }
                        }
                        .padding(.horizontal, 26)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(isFocused ? Color.white : Color.white.opacity(0.06))
                        )
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($focus, equals: .audioControl(.secondaryTrack(extTrack.id)))
                    .focusEffectDisabledIfAvailable()
                }
            }
        }
        .padding(.bottom, 8)
    }

    /// Preferred audio first, followed by the remaining languages
    /// alphabetically. Preserve the stream's original order within a language
    /// so commentary/Atmos/stereo variants do not jump around unexpectedly.
    private var orderedAudioTracks: [AudioTrack] {
        Self.orderedAudioTracks(
            viewModel.audioTracks,
            preferredLanguage: SubtitleLanguagePreferences.preferredAudioLanguage(meta: viewModel.activeMeta),
            matchRank: audioTrackMatchRank
        )
    }

    static func orderedAudioTracks(
        _ tracks: [AudioTrack], preferredLanguage: String?, matchRank: (AudioTrack, String) -> Int?
    ) -> [AudioTrack] {
        SubtitleLanguagePreferences.audioMenuOrder(tracks, preferredLanguage: preferredLanguage, matchRank: matchRank)
    }

    private func audioTrack(_ track: AudioTrack, matches language: String) -> Bool {
        audioTrackMatchRank(track, matches: language) != nil
    }

    private func audioTrackMatchRank(_ track: AudioTrack, matches language: String) -> Int? {
        SubtitleLanguagePreferences.trackMatchRank([track.language, track.languageName, track.name], target: language)
    }

    private func audioTrackCard(_ track: AudioTrack) -> some View {
        let isFocused = focus == .audio(track.id)
        return Button {
            viewModel.selectAudio(track)
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(track.name)
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundColor(isFocused ? .black : .white)
                        .lineLimit(1)
                    if !track.languageName.isEmpty {
                        Text(track.languageName)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(isFocused ? .black.opacity(0.58) : .white.opacity(0.6))
                            .lineLimit(1)
                    }
                    if !track.detail.isEmpty {
                        Text(track.detail)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(isFocused ? .black.opacity(0.44) : .white.opacity(0.4))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if track.isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 25, weight: .bold))
                        .foregroundColor(isFocused ? .black : .white)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.07))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: .audio(track.id))
        .focusEffectDisabledIfAvailable()
    }

    private var audioAdjustmentsColumn: some View {
        let aetherAmplificationUnavailable = viewModel.activeEngineKind == .aether
        return VStack(alignment: .leading, spacing: 18) {
            columnHeader(L10n.string("player_audio_adjustments", fallback: "Audio Adjustments"))
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    if let activeExt = viewModel.externalAudioState.activeInfo {
                        let extMs = Int((activeExt.offsetSeconds * 1000.0).rounded())
                        let extCaption: String = {
                            if let est = activeExt.lastEstimate {
                                return est.isReliable
                                    ? String(format: "Auto-synced (confidence %.1f) • Range: ±120.00s", est.standout)
                                    : "Low-confidence sync • Fine-tune manually (±120.00s)"
                            }
                            return "Range: -120.00s to +120.00s"
                        }()
                        audioStepper(
                            title: "Secondary Audio Offset",
                            value: ExternalAudioFormatting.offsetLabel(seconds: activeExt.offsetSeconds),
                            caption: extCaption,
                            minusKey: .extOffsetMinus,
                            plusKey: .extOffsetPlus,
                            minusDisabled: extMs <= -ExternalAudioFormatting.maxOffsetMs,
                            plusDisabled: extMs >= ExternalAudioFormatting.maxOffsetMs,
                            onMinus: { viewModel.adjustExternalAudioOffsetMs(-50) },
                            onPlus: { viewModel.adjustExternalAudioOffsetMs(50) }
                        )
                    }

                    audioStepper(
                        title: L10n.string("player_audio_delay", fallback: "Audio Delay"),
                        value: String(format: "%.3fs", Double(viewModel.audioDelayMs) / 1000.0),
                        caption: L10n.string("player_audio_delay_range", fallback: "Range: -3.00s to 3.00s"),
                        minusKey: .delayMinus,
                        plusKey: .delayPlus,
                        minusDisabled: viewModel.audioDelayMs <= -3000,
                        plusDisabled: viewModel.audioDelayMs >= 3000,
                        onMinus: { viewModel.setAudioDelayMs(viewModel.audioDelayMs - 50) },
                        onPlus: { viewModel.setAudioDelayMs(viewModel.audioDelayMs + 50) }
                    )

                    audioStepper(
                        title: L10n.string("player_audio_amplification", fallback: "Amplification (PCM)"),
                        value: "\(viewModel.audioAmplificationDb) dB",
                        caption: aetherAmplificationUnavailable
                            ? L10n.string("player_unavailable_with_aether", fallback: "Unavailable with Aether")
                            : L10n.string("player_amplification_range", fallback: "Range: 0 dB to 10 dB"),
                        minusKey: .ampMinus,
                        plusKey: .ampPlus,
                        minusDisabled: aetherAmplificationUnavailable || viewModel.audioAmplificationDb <= 0,
                        plusDisabled: aetherAmplificationUnavailable || viewModel.audioAmplificationDb >= 10,
                        onMinus: { viewModel.setAudioAmplificationDb(viewModel.audioAmplificationDb - 1) },
                        onPlus: { viewModel.setAudioAmplificationDb(viewModel.audioAmplificationDb + 1) }
                    )

                    toggleRow(
                        title: L10n.string("player_persist_between_sessions", fallback: "Persist between sessions"),
                        isOn: viewModel.isAudioDelayPersistEnabled,
                        focusKey: .audioControl(.persist)
                    ) {
                        viewModel.setAudioDelayPersistEnabled(!viewModel.isAudioDelayPersistEnabled)
                    }

                    toggleRow(
                        title: L10n.string("player_remember_audio_delay_per_device", fallback: "Remember per audio device"),
                        isOn: viewModel.isAudioDelayPerDeviceEnabled,
                        focusKey: .audioControl(.persistPerDevice)
                    ) {
                        viewModel.setAudioDelayPerDeviceEnabled(!viewModel.isAudioDelayPerDeviceEnabled)
                    }

                    audioOutputSection
                }
                .padding(.vertical, 6)
                .padding(.bottom, 26)
            }
            .focusSection()
            .scrollClipDisabledIfAvailable()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var audioOutputSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.string("player_audio_output", fallback: "Audio Output"))
                .font(.system(size: 27, weight: .semibold))
                .foregroundColor(.white)

            HStack(spacing: 16) {
                Image(systemName: "airplayaudio")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(.white)

                VStack(alignment: .leading, spacing: 4) {
                    Text(viewModel.currentAudioRouteDescription)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    Text(L10n.string(
                        "player_audio_output_hint",
                        fallback: "Control volume with Siri Remote ± or hold TV button"
                    ))
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                SystemAudioRoutePicker()
                    .frame(width: 80, height: 50)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )
        }
    }

    private func audioStepper(
        title: String,
        value: String,
        caption: String,
        minusKey: AudioControl,
        plusKey: AudioControl,
        minusDisabled: Bool,
        plusDisabled: Bool,
        onMinus: @escaping () -> Void,
        onPlus: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            styleLabel(title)
            Text(value)
                .font(.system(size: 34, weight: .semibold))
                .foregroundColor(.white)
            HStack(spacing: 16) {
                audioStepButton("minus", focusKey: minusKey, disabled: minusDisabled, action: onMinus)
                audioStepButton("plus", focusKey: plusKey, disabled: plusDisabled, action: onPlus)
            }
            Text(caption)
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(.white.opacity(0.4))
        }
    }

    private func audioStepButton(
        _ systemName: String,
        focusKey: AudioControl,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focus == .audioControl(focusKey)
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 23, weight: .bold))
                .foregroundColor(disabled ? .white.opacity(0.22) : (isFocused ? .black : .white))
                .frame(width: 96, height: 60)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(isFocused && !disabled ? Color.white : Color.white.opacity(0.10))
                )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: .audioControl(focusKey))
        .focusEffectDisabledIfAvailable()
        .disabled(disabled)
    }

    private var speedPage: some View {
        HStack(alignment: .top, spacing: 56) {
            VStack(alignment: .leading, spacing: 18) {
                columnHeader("Playback Speed")
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        ForEach(PlaybackSpeed.allCases) { speed in
                            simpleRow(
                                title: speed.label,
                                isSelected: viewModel.playbackSpeed == speed,
                                focusKey: .speed(speed.rawValue)
                            ) {
                                viewModel.setSpeed(speed)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .focusSection()
            }
            .frame(width: 700, alignment: .leading)

            VStack(alignment: .leading, spacing: 18) {
                columnHeader("Seek Step")
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        ForEach(PlayerSeekSettings.validSteps, id: \.self) { seconds in
                            simpleRow(
                                title: "\(seconds)s",
                                isSelected: viewModel.seekStepSeconds == seconds,
                                focusKey: .seekStep(seconds)
                            ) {
                                viewModel.setSeekStepSeconds(seconds)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .focusSection()
            }
            .frame(width: 320, alignment: .leading)

            VStack(alignment: .leading, spacing: 18) {
                columnHeader(L10n.string("player_options", fallback: "Options"))
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        refuseRow(.opening, title: L10n.string("player_opening_does_not_fit", fallback: "Opening Doesn't Fit"))
                        refuseRow(.ending, title: L10n.string("player_ending_does_not_fit", fallback: "Ending Doesn't Fit"))
                        if let areRefused = viewModel.areCreditsRefused {
                            simpleRow(
                                title: L10n.string("player_credits_do_not_fit", fallback: "Credits Don't Fit"),
                                subtitle: SkipSegmentOverlay.optionSubtitle(for: viewModel.pictureSkipIntervals.first, showSource: showSkipSource),
                                isSelected: areRefused, focusKey: .refusedCredits, isRefusal: true
                            ) {
                                viewModel.refuseCredits()
                            }
                        }

                        if viewModel.canMark { markRow }

                        toggleRow(
                            title: L10n.string("playback_show_loading_status", fallback: "Show loading status"),
                            isOn: viewModel.isShowLoadingStatusEnabled,
                            focusKey: .loadingStatus
                        ) {
                            viewModel.setShowLoadingStatusEnabled(!viewModel.isShowLoadingStatusEnabled)
                        }

                        toggleRow(
                            title: L10n.string("tvos_settings_seeking_preview", fallback: "Seeking Preview"),
                            isOn: viewModel.isSeekPreviewEnabled,
                            focusKey: .seekPreview
                        ) {
                            viewModel.setSeekPreviewEnabled(!viewModel.isSeekPreviewEnabled)
                        }

                        simpleRow(
                            title: L10n.string("tvos_settings_playback_debug_overlay", fallback: "Playback Debug Overlay"),
                            isSelected: viewModel.isPlaybackDebugEnabled,
                            focusKey: .debugOverlay
                        ) {
                            viewModel.togglePlaybackDebugHUD()
                        }
                    }
                    .padding(.vertical, 6)
                }
                .focusSection()
            }
            .frame(width: 420, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Only while the episode has such a time, or it was refused.
    @ViewBuilder
    private func refuseRow(_ kind: PlaybackChapters.Kind, title: String) -> some View {
        if let isRefused = viewModel.isRefused(kind) {
            simpleRow(
                title: title,
                subtitle: SkipSegmentOverlay.optionSubtitle(for: viewModel.segment(kind), showSource: showSkipSource),
                isSelected: isRefused,
                focusKey: .refused(kind),
                isRefusal: true
            ) { viewModel.refuse(kind) }
        }
    }

    /// Sets the times by hand.
    private var markRow: some View {
        simpleRow(
            title: L10n.string("player_mark_by_hand", fallback: "Mark by Hand"),
            subtitle: viewModel.isMarkingFilm ? L10n.string("player_mark_row_movie", fallback: "Credits or a scene in them") : L10n.string("player_mark_row_episode", fallback: "Opening, ending or a scene"),
            isSelected: !viewModel.markedSkipIntervals.isEmpty, focusKey: .marked
        ) {
            viewModel.startMarking()
        }
    }

    // MARK: Gestures

    private var gesturesPage: some View {
        HStack(alignment: .top, spacing: 56) {
            VStack(alignment: .leading, spacing: 18) {
                columnHeader("Remote gestures")
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        toggleRow(
                            title: "Gestures during playback",
                            isOn: viewModel.areGesturesEnabled,
                            focusKey: .gesturesSwitch
                        ) {
                            viewModel.setGesturesEnabled(!viewModel.areGesturesEnabled)
                        }

                        toggleRow(
                            title: "Expert mode",
                            isOn: viewModel.isGestureExpert,
                            focusKey: .gestureExpert
                        ) {
                            gestureNote = nil
                            viewModel.setGestureExpert(!viewModel.isGestureExpert)
                        }

                        simpleRow(title: "Gesture overview", isSelected: false, focusKey: .gestureGallery) {
                            isShowingGestureGallery = true
                        }

                        if viewModel.isGestureExpert {
                            simpleRow(title: "New custom gesture", isSelected: false, focusKey: .gestureNewCustom) {
                                gestureNote = nil
                                isMakingCustomGesture = true
                            }

                            ForEach(viewModel.customGestureShapes) { shape in
                                customShapeRow(shape)
                            }

                            simpleRow(title: L10n.string("player_gesture_reset_defaults", fallback: "Reset to defaults"), isSelected: false, focusKey: .gestureReset) {
                                gestureBindings = .defaults
                                PlayerGestureSettings.save(.defaults)
                                gestureSensitivity = PlayerGestureSensitivity()
                                viewModel.setGestureSensitivity(gestureSensitivity)
                                gestureNote = L10n.string("player_gesture_reset_defaults_note", fallback: "The ready-made gestures and the default sensitivity")
                            }
                        }

                        Text(viewModel.isGestureExpert
                             ? L10n.string("player_gesture_expert_description", fallback: "With the controls hidden, a gesture with an action replaces what the player does with it (like click right = seek). With the controls shown or paused, a gesture with an action does it on top of what the controls do. With a double click or tap set, a single one waits to see whether a second one follows.")
                             : L10n.string("player_gesture_standard_description", fallback: "Ready-made gestures that keep clear of what the player does itself. Turn on Expert mode to change them, draw your own and tune the sensitivity."))
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(.white.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)

                        if let gestureNote {
                            Text(gestureNote)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundColor(Color(red: 1.0, green: 0.82, blue: 0.55))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if viewModel.isGestureExpert {
                            Text(L10n.string("player_gesture_sensitivity_header", fallback: "Sensitivity"))
                                .font(.system(size: 22, weight: .bold))
                                .foregroundColor(.white.opacity(0.55))
                                .padding(.top, 14)

                            ForEach(PlayerGestureSensitivityKnob.allCases) { knob in
                                gestureSensitivityRow(knob)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .focusSection()
            }
            .frame(width: 520, alignment: .leading)

            VStack(alignment: .leading, spacing: 18) {
                if viewModel.isGestureExpert {
                    columnHeader("Actions · press to record a gesture")
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 12) {
                            ForEach(PlayerGestureAction.allCases) { action in
                                gestureActionRow(action)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .focusSection()
                } else {
                    columnHeader("Ready-made gestures")
                    VStack(spacing: 12) {
                        ForEach(PlayerGestureBindings.defaults.bindings, id: \.action) { binding in
                            readyMadeGestureRow(binding)
                        }
                    }
                    .padding(.vertical, 6)
                    Text("The player's own clicks, taps and swipes stay as they are: click or tap a side = ±10 s, hold a side = rewind / fast forward, swipe up = controls, swipe down = InSight.")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 900, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    /// A ready-made gesture (Expert mode off): what it does and how it goes; not to be changed.
    private func readyMadeGestureRow(_ binding: PlayerGestureBinding) -> some View {
        HStack(spacing: 16) {
            AnimatedGesturePad(gesture: binding.gesture)
                .frame(width: 44, height: 44 * RemotePadCanvas.aspect)
            Text(binding.action.title)
                .font(.system(size: 25, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(binding.gesture.title)
                .font(.system(size: 21, weight: .bold))
                .foregroundColor(.white.opacity(0.75))
                .lineLimit(1)
        }
        .padding(.leading, 18)
        .padding(.trailing, 26)
        .frame(height: 62)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.07))
        )
    }

    /// A shape of one's own: what it does, and a button that deletes it (and what it did).
    private func customShapeRow(_ shape: CustomGestureShape) -> some View {
        let key = Focus.gestureCustomDelete(shape.id)
        let isFocused = focus == key
        let meaning = PlayerGestureMeaning(of: .custom(shape.id), in: gestureBindings)
        return Button {
            var shapes = viewModel.customGestureShapes
            shapes.removeAll { $0.id == shape.id }
            viewModel.setCustomGestureShapes(shapes)
            gestureBindings.unbind(gesture: .custom(shape.id))
            PlayerGestureSettings.save(gestureBindings)
            gestureNote = "\(shape.name) deleted"
            DispatchQueue.main.async { focus = .gestureNewCustom }
        } label: {
            HStack(spacing: 12) {
                if let drawing = shape.drawings.first {
                    RemotePadCanvas(frame: GestureAnimation.still(drawing))
                        .frame(width: 40, height: 40 * RemotePadCanvas.aspect)
                }
                Text(shape.name)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(isFocused ? .black : .white)
                    .lineLimit(1)
                Text(meaning.title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(isFocused ? .black.opacity(0.6) : .white.opacity(0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                Image(systemName: "trash")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(isFocused ? .black : .white.opacity(0.6))
            }
            .padding(.horizontal, 22)
            .frame(height: 64)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.07))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: key)
        .focusEffectDisabledIfAvailable()
    }

    /// A press moves to the next step; it applies at once (and the recorder shows the zones).
    private func gestureSensitivityRow(_ knob: PlayerGestureSensitivityKnob) -> some View {
        let key = Focus.gestureSensitivity(knob.rawValue)
        let isFocused = focus == key
        return Button {
            gestureSensitivity.cycle(knob)
            viewModel.setGestureSensitivity(gestureSensitivity)
        } label: {
            HStack(spacing: 12) {
                Text(knob.title)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(isFocused ? .black : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 8)
                Text(knob.steps[gestureSensitivity.step(knob)])
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(isFocused ? .black.opacity(0.75) : .white.opacity(0.7))
                    .lineLimit(1)
            }
            .padding(.horizontal, 22)
            .frame(height: 58)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.07))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: key)
        .focusEffectDisabledIfAvailable()
    }

    private func gestureActionRow(_ action: PlayerGestureAction) -> some View {
        let isFocused = focus == .gestureAction(action.rawValue)
        let gesture = gestureBindings.gesture(for: action)
        let isClearFocused = focus == .gestureClear(action.rawValue)
        return HStack(spacing: 12) {
            Button {
                gestureNote = nil
                recordingGestureAction = action
            } label: {
                HStack(spacing: 14) {
                    Text(action.title)
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundColor(isFocused ? .black : .white)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(gesture?.title ?? "—")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundColor(isFocused ? .black.opacity(0.8) : .white.opacity(gesture == nil ? 0.35 : 0.75))
                        .lineLimit(1)
                }
                .padding(.horizontal, 26)
                .frame(height: 62)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(isFocused ? Color.white : Color.white.opacity(0.07))
                )
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($focus, equals: .gestureAction(action.rawValue))
            .focusEffectDisabledIfAvailable()

            Button {
                gestureBindings.unbind(action)
                PlayerGestureSettings.save(gestureBindings)
                gestureNote = "\(action.title): no gesture"
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(isClearFocused ? .black : .white.opacity(gesture == nil ? 0.25 : 0.8))
                    .frame(width: 62, height: 62)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(isClearFocused ? Color.white : Color.white.opacity(0.07))
                    )
            }
            .buttonStyle(PosterCardButtonStyle())
            .focused($focus, equals: .gestureClear(action.rawValue))
            .focusEffectDisabledIfAvailable()
            .disabled(gesture == nil)
        }
    }

    private func finishRecording(_ gesture: RemoteGesture, for action: PlayerGestureAction) {
        let builtIn = PlayerBuiltInGesture.action(for: gesture)
        let previous = gestureBindings.bind(gesture, to: action)
        PlayerGestureSettings.save(gestureBindings)
        var parts = ["\(gesture.title) → \(action.title)"]
        if let previous { parts.append("\(previous.title) no longer has a gesture") }
        if let builtIn { parts.append("replaces: \(builtIn.title)") }
        gestureNote = parts.joined(separator: " · ")
        endRecording(action)
    }

    private func endRecording(_ action: PlayerGestureAction) {
        recordingGestureAction = nil
        DispatchQueue.main.async {
            focus = .gestureAction(action.rawValue)
        }
    }

    private var picturePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            columnHeader("Aspect Ratio")
            Text(L10n.string("player_aspect_ratio_hint", fallback: "How the video fills the screen"))
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(.white.opacity(0.5))
            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    ForEach(PlayerAspectMode.allCases) { mode in
                        aspectRow(mode)
                    }
                }
                .padding(.vertical, 6)
            }
            .focusSection()
        }
        .frame(maxWidth: 720, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func aspectRow(_ mode: PlayerAspectMode) -> some View {
        let isFocused = focus == .aspect(mode.rawValue)
        let isSelected = viewModel.aspectMode == mode
        return Button {
            viewModel.setAspectMode(mode)
        } label: {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(mode.label)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(isFocused ? .black : .white)
                    Text(mode.detail)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(isFocused ? .black.opacity(0.55) : .white.opacity(0.5))
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundColor(isFocused ? .black : .white)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 20)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.08))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: .aspect(mode.rawValue))
        .focusEffectDisabledIfAvailable()
    }

    private func simpleRow(
        title: String,
        subtitle: String? = nil,
        isSelected: Bool,
        focusKey: Focus,
        isRefusal: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focus == focusKey
        // A darker red on the focused row's white.
        let color: Color = isRefusal ? (isFocused ? Color(red: 0.78, green: 0.08, blue: 0.10) : Color(red: 1, green: 0.42, blue: 0.40)) : isFocused ? .black : .white
        return Button(action: action) {
            HStack(spacing: 14) {
                if let subtitle {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 27, weight: .semibold))
                            .foregroundColor(color)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 19, weight: .medium))
                            .foregroundColor(isFocused ? .black.opacity(0.65) : .white.opacity(0.62))
                            .lineLimit(1)
                    }
                } else {
                    Text(title)
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundColor(color)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 25, weight: .bold))
                        .foregroundColor(color)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, subtitle == nil ? 0 : 10)
            .frame(minHeight: 68)
            .frame(height: subtitle == nil ? 68 : nil)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isFocused ? Color.white : isRefusal ? Color.red.opacity(0.18) : Color.white.opacity(0.07))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: focusKey)
        .focusEffectDisabledIfAvailable()
    }

    private func toggleRow(
        title: String,
        isOn: Bool,
        focusKey: Focus,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focus == focusKey
        return Button(action: action) {
            HStack(spacing: 14) {
                Text(title)
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundColor(isFocused ? .black : .white)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(isOn
                     ? L10n.string("subtitle_style_on", fallback: "On")
                     : L10n.string("subtitle_style_off", fallback: "Off"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(isFocused ? .black.opacity(0.85) : .white.opacity(0.75))
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 23, weight: .bold))
                        .foregroundColor(isFocused ? .black : .white)
                }
            }
            .padding(.horizontal, 26)
            .frame(height: 68)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isFocused ? Color.white : Color.white.opacity(0.07))
            )
        }
        .buttonStyle(PosterCardButtonStyle())
        .focused($focus, equals: focusKey)
        .focusEffectDisabledIfAvailable()
    }

    private func columnHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 26, weight: .semibold))
            .foregroundColor(.white.opacity(0.45))
    }

    private func styleLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 26, weight: .semibold))
            .foregroundColor(.white)
    }
}

struct SystemAudioRoutePicker: UIViewRepresentable {
    var tintColor: UIColor = .white
    var activeTintColor: UIColor = .white

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.backgroundColor = .clear
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
    }
}

private struct PlaybackLogsPage: View {
    @State private var entries: [PlaybackDiagnosticLogEntry] = []
    @State private var isRefreshPaused = false
    @State private var didScrollToLatest = false
    @State private var exportServer = PlaybackDiagnosticExportServer()
    @State private var exportURL: URL?
    @State private var exportQRImage: UIImage?
    @State private var exportMessage = ""
    @State private var exportRequestID = UUID()

    private func startDiagnosticsExport() {
        exportServer.stop()
        let requestID = UUID()
        exportRequestID = requestID
        exportURL = nil
        exportQRImage = nil
        exportMessage = L10n.string("diagnostic_export_preparing", fallback: "Preparing local download…")
        DispatchQueue.global(qos: .utility).async {
            let report = PlaybackDiagnosticsSnapshotStore.shared.makeExportReport(timeline: nil)
            let data = report.encoded()
            Task { @MainActor in
                guard exportRequestID == requestID else { return }
                guard let data else {
                    exportMessage = L10n.string("diagnostic_export_prepare_failed", fallback: "The diagnostic report could not be prepared.")
                    return
                }
                exportServer.start(report: data) { state in
                    Task { @MainActor in
                        guard exportRequestID == requestID else { return }
                        switch state {
                        case .starting:
                            exportMessage = L10n.string("diagnostic_export_preparing", fallback: "Preparing local download…")
                        case .ready(let url):
                            exportURL = url
                            exportQRImage = QRCode.image(from: url.absoluteString)
                            exportMessage = L10n.string("diagnostic_export_ready", fallback: "Scan on the same local network to download redacted JSON (credentials and tokens removed).")
                        case .failed:
                            exportURL = nil
                            exportQRImage = nil
                            exportMessage = L10n.string("diagnostic_export_failed", fallback: "Local download could not start. Check the Apple TV network connection.")
                        case .stopped:
                            exportURL = nil
                            exportQRImage = nil
                            exportMessage = ""
                        }
                    }
                }
            }
        }
    }

    private func stopDiagnosticsExport() {
        exportRequestID = UUID()
        exportServer.stop()
        exportURL = nil
        exportQRImage = nil
        exportMessage = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 20) {
                Text(L10n.format("player_logs_recent_events", fallback: "Recent playback events · %d", entries.count))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white.opacity(0.78))

                Button(isRefreshPaused ? L10n.string("player_logs_resume_refresh", fallback: "Resume refresh") : L10n.string("player_logs_pause_refresh", fallback: "Pause refresh")) {
                    isRefreshPaused.toggle()
                }
                .buttonStyle(PosterCardButtonStyle())

                Button(exportURL == nil ? L10n.string("player_logs_export", fallback: "Export diagnostics") : L10n.string("diagnostic_history_stop_download", fallback: "Stop Download")) {
                    if exportURL == nil {
                        startDiagnosticsExport()
                    } else {
                        stopDiagnosticsExport()
                    }
                }
                .buttonStyle(PosterCardButtonStyle())

                Button(L10n.string("player_logs_clear", fallback: "Clear logs")) {
                    stopDiagnosticsExport()
                    PlaybackDiagnosticLogStore.shared.clear()
                    PlaybackDiagnosticsSnapshotStore.shared.clear()
                    entries = []
                }
                .buttonStyle(PosterCardButtonStyle())
            }

            if !exportMessage.isEmpty || exportURL != nil {
                HStack(spacing: 20) {
                    if let image = exportQRImage {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 148, height: 148)
                            .padding(8)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel("Playback diagnostics download QR code")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        if let url = exportURL {
                            Text(url.absoluteString)
                                .font(.system(size: 18, design: .monospaced))
                                .foregroundColor(.white.opacity(0.92))
                        }
                        if !exportMessage.isEmpty {
                            Text(exportMessage)
                                .font(.system(size: 19))
                                .foregroundColor(.white.opacity(0.72))
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            }

            Text(L10n.string("player_logs_description", fallback: "Recent playback events are shown here. For crash details, collect the Apple TV unified log in Console (subsystem com.pyksel.nuviotvos, category playback-diagnostics)."))
                .font(.system(size: 20))
                .foregroundColor(.white.opacity(0.55))

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if entries.isEmpty {
                            Text(L10n.string("player_no_playback_events", fallback: "No playback events captured yet."))
                                .font(.system(size: 20, design: .monospaced))
                                .foregroundColor(.white.opacity(0.55))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(entries) { entry in
                            Text("[\(entry.timestamp.formatted(date: .omitted, time: .standard))] [\(entry.source)] \(entry.message)")
                                .font(.system(size: 19, design: .monospaced))
                                .foregroundColor(.white.opacity(0.88))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                                .id(entry.id)
                        }
                    }
                    .padding(18)
                }
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                .focusable()
                .focusSection()
                .accessibilityLabel("Playback event log")
                .onChange(of: entries.count) { _, _ in
                    guard !didScrollToLatest, let latestID = entries.last?.id else { return }
                    didScrollToLatest = true
                    proxy.scrollTo(latestID, anchor: .bottom)
                }
                .task {
                    while !Task.isCancelled {
                        if !isRefreshPaused {
                            entries = PlaybackDiagnosticLogStore.shared.snapshot()
                        }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onDisappear { stopDiagnosticsExport() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            stopDiagnosticsExport()
        }
    }
}

struct PlayerPresetNameDialog: View {
    var title: String = L10n.string("subtitle_style_name_dialog_title", fallback: "Subtitle Style Name")
    @Binding var text: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @FocusState private var focusedField: DialogFocus?
    @State private var isEditing = false

    private enum DialogFocus: Hashable {
        case textField
        case cancel
        case save
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.65)
                .ignoresSafeArea()
                .onTapGesture {
                    onCancel()
                }

            VStack(spacing: 28) {
                VStack(spacing: 10) {
                    Text(title)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(.white)

                    Text(L10n.string("subtitle_style_name_dialog_desc", fallback: "Enter a custom name for this subtitle preset"))
                        .font(.system(size: 20, weight: .regular))
                        .foregroundColor(.white.opacity(0.65))
                }

                Button {
                    isEditing = true
                } label: {
                    SettingsGlassTextField(
                        text: $text,
                        placeholder: SubtitleStylePresetStore.shared.suggestedCustomPresetName(),
                        focused: focusedField == .textField,
                        isEditing: $isEditing,
                        fieldWidth: 500,
                        centerDisplayText: true,
                        onCommit: {
                            isEditing = false
                            save()
                        }
                    )
                }
                .buttonStyle(PosterCardButtonStyle())
                .focused($focusedField, equals: .textField)
                .focusEffectDisabledIfAvailable()

                HStack(spacing: 24) {
                    Button(action: onCancel) {
                        Text(L10n.string("common_cancel", fallback: "Cancel"))
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(focusedField == .cancel ? .black : .white)
                            .frame(width: 238, height: 60)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(focusedField == .cancel ? Color.white : Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($focusedField, equals: .cancel)
                    .focusEffectDisabledIfAvailable()

                    Button(action: save) {
                        Text(L10n.string("common_save", fallback: "Save"))
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(focusedField == .save ? .black : .white)
                            .frame(width: 238, height: 60)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(focusedField == .save ? Color.white : Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focused($focusedField, equals: .save)
                    .focusEffectDisabledIfAvailable()
                }
            }
            .padding(40)
            .background(
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .fill(Color(white: 0.14).opacity(0.95))
                    .overlay(
                        RoundedRectangle(cornerRadius: 32, style: .continuous)
                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    )
            )
            .frame(maxWidth: 620)
        }
        .onExitCommand(perform: onCancel)
        .onAppear {
            focusedField = .textField
        }
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? SubtitleStylePresetStore.shared.suggestedCustomPresetName() : trimmed
        onSave(resolved)
    }
}
