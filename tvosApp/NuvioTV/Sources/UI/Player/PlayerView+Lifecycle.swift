import SwiftUI

enum PlayerStartupPresentationPolicy {
    /// Decides when the fullscreen player's startup loading overlay can dismiss and hand
    /// transport/remote input over to the player. Watch Party mounts intentionally load paused
    /// (`autoplay: false`) so rooms start paused and wait for Play or room sync; once the first
    /// frame has rendered and startup is no longer awaiting a stream, `.paused` is a ready state.
    static func shouldReportPlaybackStarted(
        status: PlayerStatus,
        hasRenderedFirstFrame: Bool,
        isLiveStream: Bool,
        isAwaitingStreamStart: Bool,
        isSwitchingSource: Bool,
        isReloadingStream: Bool,
        didDetectReplacementStream: Bool,
        isAdvancingEpisode: Bool,
        didReportPlaybackStarted: Bool,
        isWatchPartyControlled: Bool
    ) -> Bool {
        guard !didReportPlaybackStarted,
              !isSwitchingSource,
              !isReloadingStream,
              !didDetectReplacementStream,
              !isAdvancingEpisode else {
            return false
        }
        if isLiveStream {
            return status == .playing || hasRenderedFirstFrame
        }
        guard hasRenderedFirstFrame, !isAwaitingStreamStart else { return false }
        // `.ended` too: a next episode that fails to open after the end leaves nothing to wait for.
        if status == .playing || status == .ended { return true }
        return isWatchPartyControlled && status == .paused
    }
}

// The modifier chain from PlayerView.body, in the original order, broken into
// stages. Each stage is a separate expression for the type-checker; chaining
// them reproduces the same modifier sequence.
extension PlayerView {
    private var isWatchPartyControlledSession: Bool {
        partyPlayback != nil || viewModel.watchPartyPlayerBridge != nil
    }

    private func reportPlaybackStartedIfReady(focusOrRevealControls: Bool = true) {
        let isWatchParty = isWatchPartyControlledSession
        guard PlayerStartupPresentationPolicy.shouldReportPlaybackStarted(
            status: viewModel.status,
            hasRenderedFirstFrame: viewModel.hasRenderedFirstFrame,
            isLiveStream: viewModel.isLiveStream,
            isAwaitingStreamStart: viewModel.isAwaitingStreamStart,
            isSwitchingSource: viewModel.isSwitchingSource,
            isReloadingStream: viewModel.isReloadingStream,
            didDetectReplacementStream: viewModel.didDetectReplacementStream,
            isAdvancingEpisode: viewModel.isAdvancingEpisode,
            didReportPlaybackStarted: didReportPlaybackStarted,
            isWatchPartyControlled: isWatchParty
        ) else { return }
        didReportPlaybackStarted = true
        _ = viewModel.completeStartupBenchmark()
        if focusOrRevealControls {
            if isWatchParty, viewModel.status == .paused || viewModel.status == .ended {
                viewModel.revealControls()
            } else if !viewModel.showControls {
                focusRemoteInput()
            }
        }
        onPlaybackStarted?()
    }
    var animatedLayers: some View {
        playerLayers
            .animation(.playerControls, value: viewModel.showSettingsPanel)
            .animation(.playerControls, value: viewModel.showNextEpisodeCard)
            .animation(.playerControls, value: viewModel.showSkipSegmentCard)
            .animation(.playerControls, value: viewModel.showMarkCard)
            .animation(.playerControls, value: viewModel.postPlayState.isVisible)
            .animation(.easeOut(duration: 0.16), value: viewModel.isScrubbing)
            .animation(.easeOut(duration: 0.16), value: viewModel.isHoldingSeek)
            .animation(.easeOut(duration: 0.2), value: viewModel.isSwitchingSource)
            .animation(.easeOut(duration: 0.2), value: viewModel.playerToast)
            .animation(.easeOut(duration: 0.22), value: viewModel.showPauseOverlay)
            .animation(.easeOut(duration: 0.22), value: viewModel.sidePanel)
    }

    var layersWithLifecycle: some View {
        animatedLayers
            .onAppear {
                if let partyPlayback {
                    // A changed root identity must mount a new StateObject for a new runtime.
                    guard partyPlayback.viewModel === viewModel else { return }
                    do {
                        let attachment = try partyPlayback.attach()
                        partySurface = attachment.surface
                        if !attachment.startsLoad {
                            guard viewModel.rebindWatchPartyFullscreen() else {
                                partyPlayback.finish()
                                return
                            }
                            viewModel.reloadCurrentStream = reloadCurrentStream
                            viewModel.fetchPlaybackSources = fetchPlaybackSources
                            viewModel.resolvePlaybackStream = resolvePlaybackStream
                            viewModel.onWatchPartySourceChanged = onWatchPartySourceChanged
                            configureEpisodeControls()
                            PlaybackWakeLock.acquire(
                                ownerID: viewModel.sessionCoordinator.wakeLockOwnerID,
                                activatesAudioSession: viewModel.activeEngineKind != .aether
                            )
                            syncPlaybackWakeLock()
                            focusRemoteInput()
                            reportPlaybackStartedIfReady()
                            // Preserve active episode/source, subtitle task, resolver, benchmark and poller.
                            return
                        }
                    } catch {
                        return // Obsolete membership/context; never fall through to a fresh load.
                    }
                }
                TVHomeDebugTrace.log("player.appear meta=\(meta.id)")
                focusRemoteInput()
                viewModel.adoptStartupBenchmarkToken(initialStartupBenchmarkToken)
                let cachedBinge = BingeGroupStore.load(seriesId: meta.id)
                viewModel.reloadCurrentStream = reloadCurrentStream
                viewModel.fetchPlaybackSources = fetchPlaybackSources
                viewModel.resolvePlaybackStream = resolvePlaybackStream
                viewModel.onWatchPartySourceChanged = onWatchPartySourceChanged
                viewModel.load(
                    url: url,
                    meta: meta,
                    subtitle: subtitle,
                    httpHeaders: httpHeaders,
                    externalSubtitles: externalSubtitles,
                    resumeFrom: resumeFrom,
                    playbackOrigin: playbackOrigin,
                    bingeGroup: bingeGroup ?? cachedBinge?.bingeGroup,
                    addonName: addonName ?? cachedBinge?.addonName,
                    provider: provider,
                    filename: filename,
                    videoSize: videoSize,
                    videoHash: videoHash,
                    cacheFileIdentity: cacheFileIdentity,
                    trickplayURL: trickplayURL,
                    sourceID: sourceID,
                    currentEpisode: currentEpisode,
                    isActionPlaybackSession: isActionPlaybackSession,
                    liveProgrammes: liveProgrammes
                )
                reportPlaybackStartedIfReady(focusOrRevealControls: isWatchPartyControlledSession)
                // load() may adopt the retained PiP coordinator. Acquire for
                // that session so restoring fullscreen cannot add another hold.
                PlaybackWakeLock.acquire(
                    ownerID: viewModel.sessionCoordinator.wakeLockOwnerID,
                    activatesAudioSession: viewModel.activeEngineKind != .aether
                )
                syncPlaybackWakeLock()
                if !isStandalonePlaybackSession {
                    viewModel.fetchExternalSubtitles(
                        contentId: subtitleContentId,
                        type: meta.isSeries ? "series" : meta.type,
                        videoHash: videoHash,
                        videoSize: videoSize,
                        filename: filename
                    )
                }
                configureEpisodeControls()
            }
            .onChange(of: partyPlaybackIdentity) { oldIdentity, newIdentity in
                if oldIdentity != nil, newIdentity == nil {
                    viewModel.onWatchPartySourceChanged = nil
                    configureEpisodeControls()
                    return
                }
                // In-place room adoption keeps this PlayerView and its StateObject alive.
                // Attach the runtime surface without repeating load() for the current source.
                guard oldIdentity == nil, newIdentity != nil,
                      let partyPlayback, partySurface == nil,
                      partyPlayback.viewModel === viewModel else { return }
                do {
                    let attachment = try partyPlayback.attach()
                    partySurface = attachment.surface
                    viewModel.reloadCurrentStream = reloadCurrentStream
                    viewModel.fetchPlaybackSources = fetchPlaybackSources
                    viewModel.resolvePlaybackStream = resolvePlaybackStream
                    viewModel.onWatchPartySourceChanged = onWatchPartySourceChanged
                    guard viewModel.rebindWatchPartyFullscreen() else {
                        partyPlayback.finish()
                        return
                    }
                    configureEpisodeControls()
                    PlaybackWakeLock.acquire(
                        ownerID: viewModel.sessionCoordinator.wakeLockOwnerID,
                        activatesAudioSession: viewModel.activeEngineKind != .aether
                    )
                    syncPlaybackWakeLock()
                } catch {
                    return
                }
            }
            // The room's host can change while an episode plays.
            .onChange(of: allowsManualEpisodeSelection) { _, _ in
                configureEpisodeControls()
            }
            .onDisappear {
                if let partyPlayback {
                    guard let surface = partySurface else { return }
                    partySurface = nil
                    // Only the current surface may close the owner; old callbacks are inert.
                    // The runtime's resource cleanup handles progress, wake lock, PiP and torrent.
                    partyPlayback.detach(surface)
                    return
                }
                TVHomeDebugTrace.log("player.disappear meta=\(meta.id)")
                let sourceURL = viewModel.sessionCoordinator.torrentStreamSourceURL
                viewModel.cancelStartupBenchmark()
                if subtitle == PlaybackMarkers.trailerSubtitle {
                    let pos = viewModel.clock.position
                    if pos > 0.1 && !pos.isNaN && !pos.isInfinite {
                        TrailerPlaybackHandoff.shared.recordHandoff(metaId: meta.id, time: pos)
                    }
                }
                if !PictureInPictureManager.shared.isPictureInPictureActive {
                    PlaybackWakeLock.release(ownerID: viewModel.sessionCoordinator.wakeLockOwnerID)
                    viewModel.shutdown()
                    Task {
                        guard let sourceURL else { return }
                        await TorrentEngineManager.shared.stopActiveStream(for: sourceURL)
                        await UsenetEngineManager.shared.stopActiveStream(for: sourceURL)
                    }
                }
            }
    }

    /// Leaves the player once playback has ended, unless post-play holds it
    /// or a next episode can still be played from here.
    func finishIfPlaybackEnded() {
        guard viewModel.status == .ended,
              !didHandleFinished,
              !viewModel.isAdvancingEpisode,
              !viewModel.hasPlayableNextEpisode,
              !viewModel.postPlayState.blocksNaturalCompletion,
              let onFinished else {
            return
        }
        didHandleFinished = true
        onFinished()
    }

    /// Playback-state observers: picture-in-picture, status, source switching,
    /// stream reloads, and scene phase.
    var layersObservingPlayback: some View {
        layersWithLifecycle
            .onChange(of: viewModel.isPictureInPictureActive) { _, isActive in
                if let partyPlayback {
                    guard partyPlayback.isCurrent,
                          PictureInPictureManager.shared.activeCoordinator === viewModel.sessionCoordinator else { return }
                }
                if isActive {
                    onBack()
                }
            }
            .onChange(of: viewModel.status) { _, _ in
                syncPlaybackWakeLock()
                reportPlaybackStartedIfReady()
                finishIfPlaybackEnded()
            }
            // Post-play can hold the player at the end while its
            // recommendations load. When it lets go with nothing to show
            // (none found, or the lookup failed), the status is already
            // `.ended` and won't change again, so finish from here.
            .onChange(of: viewModel.postPlayState.blocksNaturalCompletion) { _, blocks in
                if !blocks { finishIfPlaybackEnded() }
            }
            .onChange(of: viewModel.hasRenderedFirstFrame) { _, _ in
                reportPlaybackStartedIfReady()
            }
            .onChange(of: viewModel.isAwaitingStreamStart) { _, _ in
                reportPlaybackStartedIfReady()
            }
            .onChange(of: viewModel.isSwitchingSource) { _, isSwitching in
                syncPlaybackWakeLock()
                if isSwitching {
                    didReportPlaybackStarted = false
                } else {
                    reportPlaybackStartedIfReady()
                }
            }
            .onChange(of: viewModel.isAdvancingEpisode) { _, isAdvancing in
                syncPlaybackWakeLock()
                if isAdvancing {
                    didReportPlaybackStarted = false
                } else {
                    reportPlaybackStartedIfReady()
                }
            }
            .onChange(of: viewModel.isReloadingStream) { _, isReloading in
                syncPlaybackWakeLock()
                if !isReloading {
                    reportPlaybackStartedIfReady()
                }
            }
            .onChange(of: viewModel.didDetectReplacementStream) { _, isReplacement in
                if isReplacement {
                    didReportPlaybackStarted = false
                }
            }
            .onChange(of: scenePhase) { oldPhase, phase in
                screensaverDebugLog("[ScreensaverDebug][PlayerView] scenePhase changed from \(oldPhase) to \(phase), status=\(viewModel.status), time=\(viewModel.time.current)/\(viewModel.time.duration), showPauseOverlay=\(viewModel.showPauseOverlay), showControls=\(viewModel.showControls)")
                switch phase {
                case .inactive:
                    break
                case .background:
                    if !PictureInPictureManager.shared.isPictureInPictureActive {
                        viewModel.saveProgress(force: true, eventAction: .pause)
                        viewModel.setTrackingAddonForegroundActive(false)
                    }
                case .active:
                    lastBecameActiveAt = Date()
                    syncPlaybackWakeLock()
                    viewModel.setTrackingAddonForegroundActive(true)
                    if !viewModel.showControls {
                        focusRemoteInput()
                    }
                @unknown default:
                    break
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                screensaverDebugLog("[ScreensaverDebug][PlayerView] willResignActiveNotification received, status=\(viewModel.status), time=\(viewModel.time.current)")
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                screensaverDebugLog("[ScreensaverDebug][PlayerView] didEnterBackgroundNotification received, status=\(viewModel.status), time=\(viewModel.time.current)")
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                screensaverDebugLog("[ScreensaverDebug][PlayerView] willEnterForegroundNotification received, status=\(viewModel.status), time=\(viewModel.time.current)")
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                screensaverDebugLog("[ScreensaverDebug][PlayerView] didBecomeActiveNotification received, status=\(viewModel.status), time=\(viewModel.time.current), setting lastBecameActiveAt")
                lastBecameActiveAt = Date()
                if !viewModel.showControls {
                    focusRemoteInput()
                }
            }
    }

    /// Focus observers. tvOS drops directional input when nothing holds focus,
    /// so each of these hands focus to whichever layer is now on top.
    var layersObservingFocus: some View {
        layersObservingPlayback
            .onAppear {
                guard viewModel.activeEngineKind == .mpv else { return }
                viewModel.playerController.setPlayerControlsVisible(arePlaybackControlsVisible)
            }
            .onChange(of: arePlaybackControlsVisible) { _, isVisible in
                guard viewModel.activeEngineKind == .mpv else { return }
                viewModel.playerController.setPlayerControlsVisible(isVisible)
            }
            .onChange(of: viewModel.activeEngineKind) { _, engineKind in
                guard engineKind == .mpv else { return }
                viewModel.playerController.setPlayerControlsVisible(arePlaybackControlsVisible)
            }
            .onChange(of: remoteInputFocused) { _, isFocused in
                PlaybackTimelineRecorder.record(
                    isFocused ? .focusSinkFocused : .focusSinkUnfocused,
                    engine: viewModel.activeEngineKind
                )
            }
            .onChange(of: viewModel.showControls) { _, isVisible in
                if viewModel.sidePanel != nil || viewModel.postPlayState.isVisible {
                    remoteInputFocused = false
                    nextEpisodeFocused = false
                    cancelAutoPlayFocused = false
                    skipSegmentFocused = false
                    return
                }
                if isVisible, !viewModel.isScrubbing, !viewModel.showPauseOverlay {
                    remoteInputFocused = false
                    nextEpisodeFocused = false
                    cancelAutoPlayFocused = false
                    skipSegmentFocused = false
                } else if viewModel.isScrubbing {
                    remoteInputFocused = false
                    requestedControlFocus = .timeline
                } else if viewModel.showPauseOverlay {
                    focusRemoteInput()
                } else if viewModel.showNextEpisodeCard {
                    focusNextEpisode()
                } else if viewModel.showSkipSegmentCard {
                    focusSkipSegment()
                } else {
                    focusRemoteInput()
                }
            }
            .onChange(of: viewModel.postPlayState.isVisible) { _, isVisible in
                if isVisible {
                    remoteInputFocused = false
                    nextEpisodeFocused = false
                    cancelAutoPlayFocused = false
                    skipSegmentFocused = false
                    DispatchQueue.main.async {
                        postPlayFocus = .primaryAction
                    }
                } else {
                    postPlayFocus = nil
                    focusRemoteInput()
                }
            }
            .onChange(of: viewModel.sidePanel) { _, panel in
                if panel != nil {
                    remoteInputFocused = false
                    nextEpisodeFocused = false
                    cancelAutoPlayFocused = false
                    skipSegmentFocused = false
                } else if !viewModel.showControls {
                    // The panel closed and the controls stay hidden, as when paused.
                    // Nothing on screen takes focus then, so Back and Play/Pause would
                    // go nowhere: hand focus back as the controls do when they hide.
                    if viewModel.showNextEpisodeCard {
                        focusNextEpisode()
                    } else if viewModel.showSkipSegmentCard {
                        focusSkipSegment()
                    } else {
                        focusRemoteInput()
                    }
                }
            }
            .onChange(of: viewModel.showSettingsPanel) { _, isPresented in
                if isPresented {
                    remoteInputFocused = false
                    nextEpisodeFocused = false
                    cancelAutoPlayFocused = false
                    skipSegmentFocused = false
                }
            }
            .onChange(of: viewModel.showPauseOverlay) { _, visible in
                if visible {
                    nextEpisodeFocused = false
                    cancelAutoPlayFocused = false
                    skipSegmentFocused = false
                    focusRemoteInput()
                }
            }
            .onChange(of: viewModel.isScrubbing) { _, scrubbing in
                if scrubbing {
                    nextEpisodeFocused = false
                    cancelAutoPlayFocused = false
                    skipSegmentFocused = false
                    remoteInputFocused = false
                    requestedControlFocus = .timeline
                } else if viewModel.showControls {
                    remoteInputFocused = false
                } else {
                    focusRemoteInput()
                }
            }
            .onChange(of: viewModel.showNextEpisodeCard) { _, visible in
                guard !viewModel.showControls, !viewModel.postPlayState.isVisible, !viewModel.showSettingsPanel, !viewModel.showScenePanel, !viewModel.isSceneDetailVisible, viewModel.sidePanel == nil else { return }
                if visible {
                    focusNextEpisode()
                } else if viewModel.showSkipSegmentCard {
                    nextEpisodeFocused = false
                    cancelAutoPlayFocused = false
                    focusSkipSegment()
                } else {
                    nextEpisodeFocused = false
                    cancelAutoPlayFocused = false
                    focusRemoteInput()
                }
            }
            .onChange(of: viewModel.isAutoPlayCancelled) { _, cancelled in
                if cancelled {
                    cancelAutoPlayFocused = false
                    nextEpisodeFocused = false
                    focusRemoteInput()
                }
            }
            .onChange(of: viewModel.showSkipSegmentCard) { _, visible in
                guard !viewModel.showControls, !viewModel.showNextEpisodeCard, !viewModel.postPlayState.isVisible, !viewModel.showSettingsPanel, !viewModel.showScenePanel, !viewModel.isSceneDetailVisible, viewModel.sidePanel == nil else { return }
                if visible {
                    focusSkipSegment()
                } else {
                    skipSegmentFocused = false
                    focusRemoteInput()
                }
            }
            .onChange(of: viewModel.showScenePanel) { _, isVisible in
                if isVisible {
                    remoteInputFocused = false
                    nextEpisodeFocused = false
                    cancelAutoPlayFocused = false
                    skipSegmentFocused = false
                } else if !viewModel.showControls {
                    focusRemoteInput()
                }
            }
    }

    private func configureEpisodeControls() {
        guard !isStandalonePlaybackSession, let resolveNextStream else { return }
        viewModel.configureNextEpisode(
            episodes: episodes,
            current: currentEpisode,
            autoPlayEnabled: partyPlayback == nil && autoPlayNextEnabled,
            autoPlayCountdownSeconds: autoPlayNextCountdownSeconds,
            resolver: resolveNextStream,
            allowsManualEpisodeSelection: allowsManualEpisodeSelection,
            isCurrentPlayerSurface: isCurrentPlayerSurface,
            onWatchPartyEpisodeResolved: onWatchPartyEpisodeResolved,
            onWatchPartyIncomingMediaResolved: onWatchPartyIncomingMediaResolved
        )
    }
}
