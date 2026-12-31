import SwiftUI

extension PlayerView {
    var layersWithRemoteCommands: some View {
        layersObservingFocus
            .onPlayPauseCommand {
                let elapsedWake = Date().timeIntervalSince(lastBecameActiveAt)
                screensaverDebugLog("[ScreensaverDebug][Input] onPlayPauseCommand: isWakingFromBg=\(isWakingFromBackground) (elapsedWake=\(String(format: "%.3f", elapsedWake))s), status=\(viewModel.status), pos=\(viewModel.time.current)")
                transportTrace("source=remoteCommand outcome=received status=\(viewModel.status)")
                guard !isWakingFromBackground else {
                    screensaverDebugLog("[ScreensaverDebug][Input] onPlayPauseCommand suppressed by isWakingFromBackground")
                    transportTrace("source=remoteCommand outcome=suppressed-wake")
                    return
                }
                guard viewModel.currentErrorDiagnostic == nil else {
                    transportTrace("source=remoteCommand outcome=suppressed-error")
                    return
                }
                guard viewModel.marking?.isOnTV != true else { return }
                guard didReportPlaybackStarted else {
                    transportTrace("source=remoteCommand outcome=reveal-controls")
                    revealControlsAndFocusSettings()
                    return
                }
                transportTrace("source=remoteCommand outcome=forwarded-to-toggle")
                viewModel.togglePlayPause()
            }
            .onExitCommand(perform: handleRemoteBack)
            .onReceive(NotificationCenter.default.publisher(for: VoiceInbox.playerNotification)) { note in
                guard let request = note.object as? VoiceInbox.PlayerRequest else { return }
                if request.action == .stop {
                    pauseForExit()
                    return
                }
                if request.action == .close {
                    let hasPanel = viewModel.isSceneDetailVisible || viewModel.showScenePanel || viewModel.showSettingsPanel || viewModel.sidePanel != nil
                    if hasPanel {
                        handleRemoteBack()
                    } else if let leave = request.leave {
                        pauseForExit()
                        leave()
                    }
                    return
                }
                Task { @MainActor in
                    // Said while the video was still opening: once it plays.
                    for _ in 0..<150 where !didReportPlaybackStarted && !viewModel.didShutdown {
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                    if didReportPlaybackStarted, !viewModel.didShutdown { viewModel.performVoice(request.action) }
                }
            }
    }

    /// Back / Menu during playback (also from the remote-gesture layer, which takes the remote).
    func handleRemoteBack() {
        let now = CACurrentMediaTime()
        guard now - viewModel.lastRemoteBackHandledAt > 0.35 else { return }
        viewModel.lastRemoteBackHandledAt = now

        PlaybackTimelineRecorder.record(.backPressed, engine: viewModel.activeEngineKind)
        if viewModel.marking?.isOnTV == true {
            viewModel.markingBack()
            return
        }
        if viewModel.isSceneDetailVisible {
            withAnimation(.easeInOut(duration: 0.2)) {
                viewModel.closeSceneDetail()
            }
            return
        }
        if viewModel.showScenePanel {
            viewModel.closeScene()
            focusRemoteInput()
            return
        }
        // The panel handles its own exit; this fallback covers the frame
        // where focus hasn't landed inside it yet.
        if viewModel.showSettingsPanel {
            viewModel.showSettingsPanel = false
            return
        }
        if viewModel.sidePanel != nil {
            viewModel.closeSidePanel()
            return
        }
        if viewModel.currentErrorDiagnostic != nil {
            onRemoteBack()
            return
        }
        if viewModel.isScrubbing {
            viewModel.cancelScrub()
            return
        }
        if viewModel.isHoldingSeek {
            viewModel.stopRepeatingSkip()
            return
        }
        if viewModel.pendingSeekDelta != 0 {
            viewModel.pendingSeekDelta = 0
            return
        }
        if viewModel.showPauseOverlay {
            viewModel.dismissPauseOverlay()
            viewModel.revealControls()
            return
        }
        if viewModel.postPlayState.isVisible {
            if viewModel.postPlayState.isTrailerPlaying {
                viewModel.stopPostPlayTrailer()
                return
            }
            let endGuard: Double = max(0, viewModel.time.duration - 3)
            if viewModel.postPlayState.canReturnToPlayer,
               viewModel.time.current < endGuard,
               viewModel.status != .ended {
                viewModel.returnToPlayerFromPostPlay()
            } else {
                onRemoteBack()
            }
            return
        }
        if viewModel.showNextEpisodeCard && !viewModel.showControls {
            viewModel.dismissNextEpisodeCard()
            nextEpisodeFocused = false
            cancelAutoPlayFocused = false
            focusRemoteInput()
            return
        }
        if viewModel.showSkipSegmentCard && !viewModel.showControls {
            viewModel.dismissActiveInterval()
            skipSegmentFocused = false
            focusRemoteInput()
            return
        }
        if viewModel.showControls,
           viewModel.controlsAutoHideSuspended,
           !skipSegmentFocused,
           !nextEpisodeFocused,
           !cancelAutoPlayFocused {
            return
        }
        if viewModel.showControls {
            viewModel.hideControls()
            return
        }
        pauseForExit()
        onRemoteBack()
    }

    /// A channel handed back to its Live TV preview plays on.
    private func pauseForExit() {
        if !viewModel.handBackLivePreviewIfEligible() {
            viewModel.pauseForExit()
        }
    }
}
