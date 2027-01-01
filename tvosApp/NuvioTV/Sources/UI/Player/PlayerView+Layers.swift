import SwiftUI

enum PlayerWindowInputCapturePolicy {
    static func allowsCapture(
        existingConditions: Bool,
        isNextEpisodeFocused: Bool,
        isCancelAutoPlayFocused: Bool,
        isSkipSegmentFocused: Bool
    ) -> Bool {
        existingConditions
            && !isNextEpisodeFocused
            && !isCancelAutoPlayFocused
            && !isSkipSegmentFocused
    }
}

enum PlayerControlsVerticalNavigationPolicy {
    /// Moving up from the timeline always lands on the transport circle buttons first,
    /// even while a skip-intro/recap prompt is visible above them.
    static func timelineUpTarget(transportFocusOrder: [PlayerControlFocus]) -> PlayerControlFocus {
        transportFocusOrder.first ?? .settings
    }

    /// Down from the timeline only opens InSight once focus was already settled on the
    /// timeline (not on the same Down press that just arrived from Skip Intro or transport).
    static func canOpenSceneOnTimelineDown(
        isSceneEnabled: Bool,
        isTimelineFocused: Bool,
        isTimelineDownSuppressed: Bool,
        isAuxiliaryCardFocused: Bool,
        isMoveSuppressed: Bool
    ) -> Bool {
        isSceneEnabled
            && isTimelineFocused
            && !isTimelineDownSuppressed
            && !isAuxiliaryCardFocused
            && !isMoveSuppressed
    }

    /// Up from a transport circle button only promotes to auxiliary cards (Skip / Next Episode)
    /// once focus was already resting on the transport row rather than hopping straight through
    /// from the timeline on a single Up press.
    static func canPromoteFromTransportUp(
        isTimelineFocused: Bool,
        isTransportUpSuppressed: Bool
    ) -> Bool {
        !isTimelineFocused && !isTransportUpSuppressed
    }

    /// Keep the skip-segment card out of the spatial focus graph while the timeline holds focus
    /// so pressing Up from the progress bar cannot spatially jump past the circle buttons.
    static func shouldDisableSkipSegmentForTimelineFocus(
        isQuickMenuPresented: Bool,
        showControls: Bool,
        isTimelineFocused: Bool,
        isSkipSegmentFocused: Bool
    ) -> Bool {
        isQuickMenuPresented || (showControls && isTimelineFocused && !isSkipSegmentFocused)
    }
}

enum PlayerControlsStartupFocusPolicy {
    /// Where focus starts once playback has started: the timeline, or the first transport
    /// button of a live stream. Before that the timeline can't take focus, so controls shown
    /// while the stream starts get "…" (`.settings`).
    static func initialFocus(isLiveStream: Bool, transportFocusOrder: [PlayerControlFocus]) -> PlayerControlFocus {
        isLiveStream ? (transportFocusOrder.first ?? .settings) : .timeline
    }

    /// When playback starts with focus still resting on that "…", it moves to `initialFocus`.
    /// nil leaves focus where it is.
    static func focusAfterPlaybackStarts(
        currentFocus: PlayerControlFocus?,
        isLiveStream: Bool,
        transportFocusOrder: [PlayerControlFocus],
        canMoveFocus: Bool
    ) -> PlayerControlFocus? {
        guard canMoveFocus, currentFocus == .settings else { return nil }
        let target = initialFocus(isLiveStream: isLiveStream, transportFocusOrder: transportFocusOrder)
        return target == .settings ? nil : target
    }
}

// Keep each PlayerView layer in a named property so the ZStack order stays explicit.
extension PlayerView {
    var arePlaybackControlsVisible: Bool {
        (viewModel.showControls || viewModel.isScrubbing || viewModel.isHoldingSeek || viewModel.pendingSeekDelta != 0)
            && !viewModel.showScenePanel
            && !viewModel.isSceneDetailVisible
            && !viewModel.showSettingsPanel
            && !viewModel.showPauseOverlay
            && !isLoadingOverlayVisible
    }

    private var isPlayerBottomFadeVisible: Bool {
        arePlaybackControlsVisible || viewModel.showScenePanel || viewModel.isSceneDetailVisible
    }

    @ViewBuilder
    var playerLayers: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Lets tvOS widen the app past 16:9 while the player is up.
            FullscreenPlaybackSceneMarker()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            videoSurfaceLayer
            playerBottomFadeLayer
            postPlayRecommendationLayer
            postPlayPreviewLayer
            remoteTouchCatcherLayer
            remoteSeekPressCatcherLayer
            playerStatusOverlay
                .zIndex(10)
            contentWarningsOverlayLayer
                .zIndex(11)
            playerToastLayer
                .zIndex(22)
            if let zapChannel = viewModel.liveZapBannerChannel {
                PlayerLiveZapBanner(
                    channel: zapChannel,
                    badgeText: viewModel.liveZapBannerSubtitle,
                    programmes: viewModel.liveProgrammes
                )
                .zIndex(23)
            }
            focusSinkLayer
            gestureCaptureLayer
            gestureObserverLayer
            pauseOverlayLayer
            pausedDownloadsLayer
            skipSegmentLayer
            markLayer
            nextEpisodeLayer
            stillWatchingLayer
            playerControlsLayer
            scenePanelLayer
            sceneDetailLayer
            settingsPanelLayer
            sidePanelLayer
            debugOverlayLayer
        }
    }

    var playerBottomFadeLayer: some View {
        PlayerBottomFade()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(isPlayerBottomFadeVisible ? 1 : 0)
            .animation(.easeInOut(duration: 0.2), value: isPlayerBottomFadeVisible)
    }

    /// The post-play mini player has played the video to its end.
    var isPostPlayMiniPlayerFinished: Bool {
        viewModel.postPlayState.isVisible
            && !viewModel.postPlayState.isTrailerPlaying
            && viewModel.status == .ended
    }

    @ViewBuilder
    var videoSurfaceLayer: some View {
        // Keep MPV mounted through trailer/EOF states; hiding this layer must not
        // tear down the still-live native surface.
        let shouldShowSurface = !viewModel.postPlayState.isTrailerPlaying &&
            (!viewModel.postPlayState.isVisible || viewModel.postPlayState.canReturnToPlayer)

        if viewModel.activeEngineKind == .mpv {
            GeometryReader { geometry in
                let insets = geometry.safeAreaInsets
                let viewportSize = CGSize(
                    width: geometry.size.width + insets.leading + insets.trailing,
                    height: geometry.size.height + insets.top + insets.bottom
                )
                let miniSize = CGSize(width: 580, height: 326)
                videoSurfaceStack {
                    StablePlayerSurfacePresentation(
                        viewportSize: viewportSize,
                        presentationSize: viewModel.postPlayState.isVisible ? miniSize : viewportSize
                    ) {
                        MPVVideoSurface(controller: viewModel.playerController)
                    }
                }
            }
            // Measure in the parent's safe area for every state, then include
            // the insets in the stable native viewport and scale only its output.
            .zIndex(viewModel.postPlayState.isVisible ? 5 : 0)
            .opacity(shouldShowSurface ? 1 : 0)
            .accessibilityHidden(!shouldShowSurface)
            .allowsHitTesting(shouldShowSurface)
        } else if shouldShowSurface {
            videoSurfaceStack {
                if let controller = viewModel.aetherController {
                    AetherPlayerSurface(controller: controller)
                } else {
                    Color.black
                }
            }
        }
    }

    @ViewBuilder
    private func videoSurfaceStack<Surface: View>(
        @ViewBuilder surface: () -> Surface
    ) -> some View {
        ZStack {
            surface()

            if viewModel.activeEngineKind == .aether,
               let aetherController = viewModel.aetherController {
                PlayerSubtitleOverlay(
                    playback: aetherController.subtitleOverlayState,
                    translation: aetherController.subtitleTranslationState,
                    subtitleDelaySeconds: Double(viewModel.subtitleDelayMs) / 1000.0,
                    videoNaturalSize: viewModel.videoNaturalSize,
                    aspectMode: viewModel.aspectMode,
                    style: viewModel.subtitleStyle,
                    secondaryPosition: viewModel.secondarySubtitlePosition,
                    controlsVisible: arePlaybackControlsVisible
                )
                .offset(y: viewModel.showScenePanel ? -430 : 0)
                .ignoresSafeArea(edges: viewModel.postPlayState.isVisible ? [] : .all)
            } else {
                MPVSubtitleOverlay(
                    translation: viewModel.playerController.subtitleTranslationState,
                    videoNaturalSize: viewModel.videoNaturalSize,
                    aspectMode: viewModel.aspectMode,
                    style: viewModel.subtitleStyle,
                    controlsVisible: arePlaybackControlsVisible
                )
                .offset(y: viewModel.showScenePanel ? -430 : 0)
                .ignoresSafeArea(edges: viewModel.postPlayState.isVisible ? [] : .all)
            }

            if viewModel.postPlayState.isVisible && viewModel.postPlayState.canReturnToPlayer,
               !isPostPlayMiniPlayerFinished {
                miniPlayerReturnButton
            }
        }
        .frame(
            width: viewModel.postPlayState.isVisible ? 580 : nil,
            height: viewModel.postPlayState.isVisible ? 326 : nil
        )
        .clipShape(RoundedRectangle(cornerRadius: viewModel.postPlayState.isVisible ? 16 : 0, style: .continuous))
        .scaleEffect(viewModel.postPlayState.isVisible && postPlayFocus == .miniPlayer ? 1.05 : 1.0)
        .animation(.easeOut(duration: 0.16), value: postPlayFocus)
        .overlay {
            if viewModel.postPlayState.isVisible {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(
                        postPlayFocus == .miniPlayer ? Color.white : Color.white.opacity(0.35),
                        lineWidth: postPlayFocus == .miniPlayer ? 4 : 2
                    )
                    .shadow(
                        color: postPlayFocus == .miniPlayer ? Color.white.opacity(0.6) : Color.clear,
                        radius: 12
                    )
            }
        }
        .shadow(color: Color.black.opacity(viewModel.postPlayState.isVisible ? 0.6 : 0), radius: 16)
        // Once the video has ended there is nothing to return to: the
        // recommendation keeps the screen without a frozen mini player.
        .opacity(isPostPlayMiniPlayerFinished ? 0 : 1)
        .animation(.easeOut(duration: 0.3), value: isPostPlayMiniPlayerFinished)
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: viewModel.postPlayState.isVisible ? .topTrailing : .center
        )
        .padding(.top, viewModel.postPlayState.isVisible ? 50 : 0)
        .padding(.trailing, viewModel.postPlayState.isVisible ? 60 : 0)
        .zIndex(viewModel.postPlayState.isVisible ? 5 : 0)
        .ignoresSafeArea(edges: viewModel.postPlayState.isVisible ? [] : .all)
    }

    /// The small card shown through the credits, top right, while the video keeps the screen.
    /// It hides while the controls are up, which put the "Ends at" pill in that corner.
    @ViewBuilder
    var postPlayPreviewLayer: some View {
        if viewModel.postPlayState.isPreviewVisible,
           !viewModel.postPlayState.isVisible,
           !viewModel.showControls,
           let recommendation = viewModel.postPlayState.recommendation {
            PostPlayPreviewCard(recommendation: recommendation, currentTitle: meta.name)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, 50)
                .padding(.trailing, 60)
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    var postPlayRecommendationLayer: some View {
        // Post-Play Recommendation Overlay
        if viewModel.postPlayState.isVisible {
            PostPlayRecommendationOverlay(
                state: viewModel.postPlayState,
                currentTitle: meta.name,
                showManualPlayOption: autoPlayNextEnabled,
                focus: $postPlayFocus,
                onPlay: { rec, manual in
                    onPlayRecommendation?(rec.asMeta, manual)
                },
                onOpenDetails: { rec in
                    onOpenRecommendationDetails?(rec.asMeta)
                },
                onPlayTrailer: {
                    viewModel.playPostPlayTrailer()
                },
                onStopTrailer: {
                    viewModel.stopPostPlayTrailer()
                },
                onPreviousRecommendation: {
                    viewModel.showPreviousRecommendation()
                },
                onNextRecommendation: {
                    viewModel.showNextRecommendation()
                },
                onBack: {
                    if viewModel.postPlayState.isTrailerPlaying {
                        viewModel.stopPostPlayTrailer()
                    } else {
                        let endGuard: Double = max(0, viewModel.time.duration - 3)
                        if viewModel.postPlayState.canReturnToPlayer,
                           viewModel.time.current < endGuard,
                           viewModel.status != .ended {
                            viewModel.returnToPlayerFromPostPlay()
                        } else {
                            onRemoteBack()
                        }
                    }
                }
            )
            .zIndex(2)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    var remoteTouchCatcherLayer: some View {
        // Window-level trackpad capture for scrubbing. Active only during bare video / scrubbing,
        // never while transport controls or native menus are active so the Focus Engine can navigate.
        RemoteTouchCatcher(
            allowsSimultaneousTap: { viewModel.status == .paused || viewModel.isScrubbing },
            isActive: {
                PlayerWindowInputCapturePolicy.allowsCapture(
                    existingConditions: didReportPlaybackStarted
                    && !isWakingFromBackground
                    && viewModel.currentErrorDiagnostic == nil && !viewModel.showSettingsPanel
                    && !viewModel.showScenePanel
                    && !viewModel.isSceneDetailVisible
                    && viewModel.sidePanel == nil
                    && !viewModel.postPlayState.isVisible
                    && !viewModel.isHoldingSeek
                    && viewModel.pendingSeekDelta == 0
                    && (!viewModel.showControls || viewModel.isScrubbing || viewModel.isTimelineFocused)
                    && !viewModel.controlsAutoHideSuspended
                    && !isGestureCaptureActive,
                    isNextEpisodeFocused: nextEpisodeFocused,
                    isCancelAutoPlayFocused: cancelAutoPlayFocused,
                    isSkipSegmentFocused: skipSegmentFocused
                )
            },
            onBegan: { viewModel.remoteTouchBegan() },
            onMoved: { dx, dy in viewModel.remoteTouchMoved(dx: dx, dy: dy) },
            onEnded: { dx, dy in
                if viewModel.shouldPromoteUpFromTimelineOnTouchEnd(dx: dx, dy: dy) {
                    viewModel.suppressTransportUpBriefly()
                    skipSegmentFocused = false
                    requestedControlFocus = .firstTransportButton
                }
                viewModel.remoteTouchEnded(dx: dx, dy: dy)
            },
            onPressBegan: { pressType in viewModel.remotePressBegan(pressType) },
            onPressEnded: { pressType in viewModel.remotePressEnded(pressType) },
            onResetPresses: { viewModel.resetRemotePressTracking() }
        )
        .allowsHitTesting(false)
        .frame(width: 0, height: 0)
    }

    @ViewBuilder
    var remoteSeekPressCatcherLayer: some View {
        RemoteSeekPressCatcher(
            // Tap or hold left/right seek is active during video playback,
            // when controls are hidden or when the timeline is focused.
            isActive: PlayerWindowInputCapturePolicy.allowsCapture(
                existingConditions: (didReportPlaybackStarted || viewModel.canSurfLiveChannelsFromRemote)
                && !isWakingFromBackground
                && viewModel.currentErrorDiagnostic == nil
                && !viewModel.showSettingsPanel
                && !viewModel.showScenePanel
                && !viewModel.isSceneDetailVisible
                && viewModel.sidePanel == nil
                && !viewModel.isScrubbing
                && !viewModel.postPlayState.isVisible
                && (!viewModel.showControls || viewModel.isTimelineFocused)
                && !isGestureCaptureActive,
                isNextEpisodeFocused: nextEpisodeFocused,
                isCancelAutoPlayFocused: cancelAutoPlayFocused,
                isSkipSegmentFocused: skipSegmentFocused
            ),
            onTapBackward: {
                screensaverDebugLog("[ScreensaverDebug][Input] RemoteSeekPressCatcher onTapBackward: isWaking=\(isWakingFromBackground)")
                viewModel.handleMoveSeek(direction: .left)
            },
            onTapForward: {
                screensaverDebugLog("[ScreensaverDebug][Input] RemoteSeekPressCatcher onTapForward: isWaking=\(isWakingFromBackground)")
                viewModel.handleMoveSeek(direction: .right)
            },
            onBeginBackward: {
                screensaverDebugLog("[ScreensaverDebug][Input] RemoteSeekPressCatcher onBeginBackward: isWaking=\(isWakingFromBackground)")
                viewModel.beginRepeatingSkipBackward()
            },
            onBeginForward: {
                screensaverDebugLog("[ScreensaverDebug][Input] RemoteSeekPressCatcher onBeginForward: isWaking=\(isWakingFromBackground)")
                viewModel.beginRepeatingSkipForward()
            },
            onEnd: {
                screensaverDebugLog("[ScreensaverDebug][Input] RemoteSeekPressCatcher onEnd: isWaking=\(isWakingFromBackground)")
                viewModel.stopRepeatingSkip()
            },
            canRevealControls: { canRevealControlsFromRemotePress },
            onWillReceiveUpPress: { viewModel.remotePressBegan(.upArrow) },
            canHandleUp: {
                canRevealControlsFromRemotePress || canFocusTransportFromTimeline
            },
            onTapUp: {
                if canRevealControlsFromRemotePress {
                    let leadsToMark = viewModel.showMarkCard
                    viewModel.revealControls()
                    if leadsToMark { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { focusSkipSegment() } }
                } else if canFocusTransportFromTimeline {
                    viewModel.suppressTransportUpBriefly()
                    skipSegmentFocused = false
                    requestedControlFocus = .firstTransportButton
                }
            },
            canHandleDown: {
                canOpenSceneFromTimeline || canOpenSceneWhenControlsHidden
            },
            onTapDown: {
                if canOpenSceneFromTimeline {
                    viewModel.openScene()
                } else if canOpenSceneWhenControlsHidden {
                    if viewModel.isSceneEnabled {
                        viewModel.openScene()
                    } else {
                        viewModel.revealControls()
                    }
                }
            }
        )
        .allowsHitTesting(false)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private var canOpenSceneFromTimeline: Bool {
        didReportPlaybackStarted
            && !isWakingFromBackground
            && viewModel.currentErrorDiagnostic == nil
            && !viewModel.showSettingsPanel
            && !viewModel.showScenePanel
            && !viewModel.isSceneDetailVisible
            && viewModel.sidePanel == nil
            && !viewModel.postPlayState.isVisible
            && viewModel.showControls
            && !viewModel.isScrubbing
            && !viewModel.isHoldingSeek
            && viewModel.pendingSeekDelta == 0
            && !viewModel.controlsAutoHideSuspended
            && !isGestureCaptureActive
            && PlayerControlsVerticalNavigationPolicy.canOpenSceneOnTimelineDown(
                isSceneEnabled: viewModel.isSceneEnabled,
                isTimelineFocused: viewModel.isTimelineFocused,
                isTimelineDownSuppressed: viewModel.isTimelineDownSuppressed,
                isAuxiliaryCardFocused: skipSegmentFocused || nextEpisodeFocused || cancelAutoPlayFocused,
                isMoveSuppressed: viewModel.moveSuppressed
            )
    }

    private var canOpenSceneWhenControlsHidden: Bool {
        canRevealControlsFromRemotePress
    }

    private var canFocusTransportFromTimeline: Bool {
        didReportPlaybackStarted
            && !isWakingFromBackground
            && viewModel.currentErrorDiagnostic == nil
            && !viewModel.showSettingsPanel
            && !viewModel.showScenePanel
            && !viewModel.isSceneDetailVisible
            && viewModel.sidePanel == nil
            && !viewModel.postPlayState.isVisible
            && viewModel.showControls
            && viewModel.isTimelineFocused
            && !skipSegmentFocused
            && !nextEpisodeFocused
            && !cancelAutoPlayFocused
            && !viewModel.moveSuppressed
            && !viewModel.isScrubbing
            && !viewModel.isHoldingSeek
            && viewModel.pendingSeekDelta == 0
            && !viewModel.controlsAutoHideSuspended
            && !isGestureCaptureActive
    }

    private var canRevealControlsFromRemotePress: Bool {
        !isGestureCaptureActive
            && !viewModel.showControls
            && !viewModel.showSettingsPanel
            && !viewModel.showScenePanel
            && !viewModel.isSceneDetailVisible
            && !viewModel.postPlayState.isVisible
            && viewModel.sidePanel == nil
            && viewModel.currentErrorDiagnostic == nil
            && !viewModel.isScrubbing
            && !viewModel.isHoldingSeek
            && viewModel.pendingSeekDelta == 0
            && !viewModel.moveSuppressed
            && !viewModel.controlsAutoHideSuspended
            && !isWakingFromBackground
            && !isLoadingOverlayVisible
    }

    @ViewBuilder
    var playerToastLayer: some View {
        if viewModel.currentErrorDiagnostic?.httpStatusCode != 403,
           let toast = viewModel.playerToast {
            let hasAvatar = toast.avatarURL != nil || toast.initials != nil
            VStack {
                HStack(spacing: 12) {
                    if hasAvatar {
                        toastAvatar(toast)
                    }
                    if let sender = toast.senderName, !sender.isEmpty {
                        Text("\(sender):")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.white)
                        Text(toast.message)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(.white.opacity(0.9))
                            .lineLimit(2)
                    } else {
                        Text(toast.message)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(.white)
                    }
                }
                .padding(.leading, hasAvatar ? 12 : 28)
                .padding(.trailing, 28)
                .padding(.vertical, 12)
                .modifier(GlassOrMaterialBackground(shape: Capsule(), borderOpacity: 0.12))
                .padding(.top, 48)
                Spacer()
            }
            .transition(.opacity)
            .allowsHitTesting(false)
            .zIndex(22)
        }
    }

    @ViewBuilder
    private func toastAvatar(_ toast: PlayerToastItem) -> some View {
        let size: CGFloat = 34
        if let rawURL = toast.avatarURL,
           let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
           url.scheme?.lowercased() == "https", url.host != nil {
            AsyncImage(url: url) { phase in
                if case .success(let image) = phase {
                    image
                        .resizable()
                        .scaledToFill()
                } else {
                    toastFallbackAvatar(toast, size: size)
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 1))
        } else {
            toastFallbackAvatar(toast, size: size)
        }
    }

    private func toastFallbackAvatar(_ toast: PlayerToastItem, size: CGFloat) -> some View {
        let bg = toastAvatarColor(toast.avatarColor)
        let initial = toast.initials?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Text(initial?.isEmpty == false ? String(initial!.prefix(1)) : "?")
            .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(bg, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 1))
    }

    private func toastAvatarColor(_ value: String?) -> Color {
        guard let value,
              value.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil,
              let hex = UInt64(String(value.dropFirst()), radix: 16) else {
            return Color(red: 0.18, green: 0.34, blue: 0.54)
        }
        return Color(
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255
        )
    }

    @ViewBuilder
    var focusSinkLayer: some View {
        // Focus sink for when the controls are hidden. tvOS routes the Menu
        // button to the system (which quits the app) and drops directional
        // input whenever no view holds focus, so something must always own it
        // while the controls are down. A bare focusable `Color.clear` is used
        // deliberately, not a Button: a Button draws a white full-screen focus
        // glow on tvOS 26+ (even with `.buttonStyle(.plain)` + focus effect
        // disabled), and dropping its opacity to hide that glow also makes the
        // focus engine skip it entirely — so `up` produced no move command.
        // A focusable Color draws no highlight yet stays reliably focusable at
        // full opacity. Kept mounted full-time; it is disabled during startup so
        // the loading overlay can route input and the controls can take focus.
        // After playback starts, it owns focus while controls are hidden and
        // hands focus to the timeline when they appear. Select toggles playback
        // only after startup is ready.
        Color.clear
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .focusable(isFocusSinkEligible && !isGestureCaptureActive)
            .focused($remoteInputFocused)
            .onTapGesture {
                let elapsedWake = Date().timeIntervalSince(lastBecameActiveAt)
                screensaverDebugLog("[ScreensaverDebug][Input] onTapGesture: isWakingFromBg=\(isWakingFromBackground) (elapsedWake=\(String(format: "%.3f", elapsedWake))s), isScrubbing=\(viewModel.isScrubbing), showPauseOverlay=\(viewModel.showPauseOverlay), status=\(viewModel.status), pos=\(viewModel.time.current)")
                guard !isWakingFromBackground else {
                    screensaverDebugLog("[ScreensaverDebug][Input] onTapGesture suppressed by isWakingFromBackground")
                    return
                }
                guard didReportPlaybackStarted else {
                    revealControlsAndFocusSettings()
                    return
                }
                viewModel.handleSelectTap(
                    isOverlayFocused: nextEpisodeFocused || cancelAutoPlayFocused || skipSegmentFocused
                )
            }
            .onMoveCommand { direction in
                let elapsedWake = Date().timeIntervalSince(lastBecameActiveAt)
                screensaverDebugLog("[ScreensaverDebug][Input] onMoveCommand direction=\(direction): isWakingFromBg=\(isWakingFromBackground) (elapsedWake=\(String(format: "%.3f", elapsedWake))s), showPauseOverlay=\(viewModel.showPauseOverlay), showControls=\(viewModel.showControls), status=\(viewModel.status)")
                guard !isWakingFromBackground else {
                    screensaverDebugLog("[ScreensaverDebug][Input] onMoveCommand suppressed by isWakingFromBackground")
                    return
                }
                if viewModel.moveSuppressed { return }
                if viewModel.showPauseOverlay {
                    viewModel.revealControls()
                    return
                }
                guard !viewModel.showControls else { return }
                switch direction {
                case .left, .right:
                    // Swipes on the remote touchpad trigger onMoveCommand (.left / .right).
                    // We do NOT seek on swipe gestures while playing.
                    // Discrete seeking is exclusively triggered by physical button / D-pad taps via RemoteSeekPressCatcher.
                    break
                case .down:
                    if viewModel.isSceneEnabled {
                        viewModel.openScene()
                    } else {
                        viewModel.revealControls()
                    }
                default:
                    viewModel.revealControls()
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    var scenePanelLayer: some View {
        if viewModel.showScenePanel {
            ScenePanelView(
                viewModel: viewModel.sceneViewModel,
                isAdvancing: viewModel.isAdvancingEpisode,
                onDismiss: {
                    withAnimation(.playerControls) {
                        viewModel.closeScene()
                        focusRemoteInput()
                    }
                },
                onPlayNextEpisode: {
                    guard !isWakingFromBackground else { return }
                    withAnimation(.playerControls) {
                        viewModel.closeScene()
                        viewModel.playNextEpisode()
                    }
                },
                watchPartyContent: WatchPartyConfiguration.isEnabled && watchPartyOwner?.service != nil && !isStandalonePlaybackSession && playbackOrigin != .liveTV && !meta.id.lowercased().hasPrefix("iptv:")
                    ? { focus, focusContext in
                        guard let owner = watchPartyOwner, let service = owner.service else {
                            return AnyView(EmptyView())
                        }
                        return AnyView(PlayerWatchPartyPanel(
                            viewModel: viewModel, owner: owner, service: service,
                            focusedControlID: focus,
                            focusContext: focusContext,
                            isCurrentPlayerSurface: isCurrentPlayerSurface,
                            onOpenLobby: onOpenWatchPartyLobby
                        ))
                    }
                    : nil,
                watchPartyFocusTarget: {
                    if watchPartyOwner?.presentation?.mount.isCurrent == true { return "party.catchUp" }
                    guard let room = watchPartyOwner?.service?.session, let party = room.party else { return "party.create" }
                    return party.hostMemberID == room.memberID ? "party.hostOnly" : "party.lobby"
                },
                chaptersContent: viewModel.chapters.isEmpty ? nil : { focus, focusContext in
                    AnyView(PlayerChaptersRow(
                        viewModel: viewModel,
                        clock: viewModel.clock,
                        thumbnails: viewModel.chapterThumbnails,
                        focusedCardID: focus,
                        focusContext: focusContext,
                        onSelect: {
                            withAnimation(.playerControls) {
                                viewModel.closeScene()
                                focusRemoteInput()
                            }
                        },
                        onDismiss: {
                            withAnimation(.playerControls) {
                                viewModel.closeScene()
                                focusRemoteInput()
                            }
                        }
                    ))
                },
                chaptersFocusTarget: {
                    let chapters = viewModel.chapters
                    guard !chapters.isEmpty else { return "chapter-0" }
                    return PlayerChaptersRow.focusID(of: chapters[viewModel.currentChapterIndex ?? 0])
                },
                autoSyncContent: viewModel.availableExternalSubtitles.isEmpty ? nil : { focus, focusContext in
                    AnyView(PlayerAutoSyncPanel(
                        viewModel: viewModel,
                        focusedControlID: focus,
                        focusContext: focusContext,
                        onDismiss: {
                            withAnimation(.playerControls) {
                                viewModel.closeScene()
                                focusRemoteInput()
                            }
                        }
                    ))
                }
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(21)
        }
    }

    @ViewBuilder
    var sceneDetailLayer: some View {
        if let item = viewModel.sceneViewModel.selectedDetailItem {
            SceneDetailView(
                item: item,
                onDismiss: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        viewModel.closeSceneDetail()
                    }
                }
            )
            .transition(.opacity)
            .zIndex(22)
        }
    }

    @ViewBuilder
    var pauseOverlayLayer: some View {
        // Pause metadata sheet ("You're watching…").
        if viewModel.showPauseOverlay && viewModel.canShowPauseOverlay {
            PauseOverlayView(
                title: viewModel.title,
                episodeLine: viewModel.pauseOverlayEpisodeLine,
                year: viewModel.pauseOverlayYear,
                description: viewModel.pauseOverlayDescription,
                cast: viewModel.pauseOverlayCast,
                logoURL: viewModel.pauseOverlayLogoURL
            )
            .transition(.opacity)
            .zIndex(2)
        }
    }

    var pausedDownloadsLayer: some View {
        PausedDownloads(isPaused: viewModel.status == .paused
            && !viewModel.postPlayState.isVisible
            && !viewModel.showSettingsPanel
            && !viewModel.showScenePanel
            && !viewModel.isSceneDetailVisible
            && viewModel.sidePanel == nil
            && !isLoadingOverlayVisible)
            .zIndex(3)
    }

    private var isFocusAway: Bool {
        !(skipSegmentFocused || nextEpisodeFocused || cancelAutoPlayFocused || remoteInputFocused)
    }

    @ViewBuilder
    var skipSegmentLayer: some View {
        if viewModel.showSkipSegmentCard
            && !viewModel.postPlayState.isVisible
            && !viewModel.showSettingsPanel
            && !viewModel.showScenePanel
            && !viewModel.isSceneDetailVisible
            && viewModel.sidePanel == nil
            && !viewModel.isScrubbing
            && !viewModel.isHoldingSeek,
           let interval = viewModel.activeSkipInterval {
            Button(action: {
                guard !isWakingFromBackground else { return }
                viewModel.skipActiveInterval()
            }) {
                SkipSegmentOverlay(
                    interval: interval,
                    countdown: viewModel.skipSegmentCountdown,
                    isFocused: skipSegmentFocused || viewModel.isSkipMenuOpen,
                    targetsPostCredits: viewModel.activeSkipTargetsPostCredits,
                    showsHint: viewModel.isThemeprintOn(for: interval)
                )
            }
            .buttonStyle(PosterCardButtonStyle())
            .focusEffectDisabledIfAvailable()
            .focused($skipSegmentFocused)
            .contentShape(.contextMenuPreview, Capsule())
            .contextMenu {
                Button(role: .destructive) {
                    viewModel.refuseActiveInterval()
                } label: {
                    Label(interval.refusalLabel, systemImage: "hand.thumbsdown")
                }
                if viewModel.canMark {
                    Button {
                        viewModel.isSkipMenuOpen = false
                        viewModel.startMarking(interval.isIntro ? .opening : interval.isRecap ? .recap : .ending)
                    } label: {
                        Label(L10n.string("player_mark_by_hand", fallback: "Mark by Hand"), systemImage: "slider.horizontal.below.rectangle")
                    }
                }
            }
            // The system says nothing about an open menu, but it is the only thing that takes the focus
            // from the button without anything here getting it.
            .onChange(of: isFocusAway) { _, isAway in
                let isOpen = isAway && !viewModel.showControls
                if viewModel.isSkipMenuOpen != isOpen { viewModel.isSkipMenuOpen = isOpen }
            }
            .onDisappear { if viewModel.isSkipMenuOpen { viewModel.isSkipMenuOpen = false } }
            .onExitCommand(perform: handleRemoteBack)
            .onAppear {
                guard !viewModel.showControls,
                      !viewModel.showNextEpisodeCard,
                      !viewModel.postPlayState.isVisible,
                      !viewModel.showSettingsPanel,
                      !viewModel.showScenePanel,
                      !viewModel.isSceneDetailVisible,
                      viewModel.sidePanel == nil else { return }
                focusSkipSegment()
            }
            .disabled(
                PlayerControlsVerticalNavigationPolicy.shouldDisableSkipSegmentForTimelineFocus(
                    isQuickMenuPresented: isPlayerQuickMenuPresented,
                    showControls: viewModel.showControls,
                    isTimelineFocused: viewModel.isTimelineFocused,
                    isSkipSegmentFocused: skipSegmentFocused
                )
            )
            .onMoveCommand { direction in
                guard !isWakingFromBackground else { return }
                switch direction {
                case .up:
                    if !viewModel.showControls {
                        withAnimation(.playerControls) {
                            viewModel.revealControls()
                        }
                    }
                case .down:
                    if !viewModel.showControls {
                        if viewModel.isSceneEnabled {
                            skipSegmentFocused = false
                            viewModel.openScene()
                        } else {
                            viewModel.suppressTimelineDownBriefly()
                            withAnimation(.playerControls) {
                                viewModel.revealControls()
                            }
                            skipSegmentFocused = false
                            requestedControlFocus = viewModel.isLiveStream ? .firstTransportButton : .timeline
                        }
                    } else {
                        viewModel.suppressTimelineDownBriefly()
                        skipSegmentFocused = false
                        requestedControlFocus = viewModel.isLiveStream ? .firstTransportButton : .timeline
                    }
                case .right:
                    if viewModel.showNextEpisodeCard {
                        skipSegmentFocused = false
                        focusNextEpisode(allowWhenControlsVisible: true)
                    } else {
                        skipSegmentFocused = false
                        requestedControlFocus = .firstTransportButton
                    }
                default:
                    break
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, 60)
            .padding(.bottom, viewModel.showControls ? 252 : 54)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(3)
        }
    }

    /// Whether the Next Episode card leads to the Skip button, or to the one in its place, which only works with the controls.
    private var canFocusSkipSegment: Bool { viewModel.showSkipSegmentCard || (viewModel.showMarkCard && viewModel.showControls) }

    /// Where the Skip button would be, to mark what nobody found. It never takes the focus by itself.
    @ViewBuilder
    var markLayer: some View {
        if viewModel.showMarkCard, !viewModel.isScrubbing, !viewModel.isHoldingSeek, !viewModel.showPauseOverlay {
            Button {
                guard !isWakingFromBackground else { return }
                skipSegmentFocused = false
                viewModel.startMarking(viewModel.unfound.first ?? .ending)
            } label: {
                MarkOverlay(label: viewModel.unfoundLabel, isFocused: skipSegmentFocused)
            }
            .buttonStyle(PosterCardButtonStyle())
            .focusEffectDisabledIfAvailable()
            .focused($skipSegmentFocused)
            .disabled(!viewModel.showControls || (viewModel.isTimelineFocused && !skipSegmentFocused))
            .onExitCommand(perform: handleRemoteBack)
            .onMoveCommand { direction in
                guard !isWakingFromBackground, direction == .down || direction == .right else { return }
                if direction == .down { viewModel.suppressTimelineDownBriefly() }
                skipSegmentFocused = false
                if direction == .right, viewModel.showNextEpisodeCard {
                    focusNextEpisode(allowWhenControlsVisible: true)
                } else {
                    requestedControlFocus = direction == .down ? .timeline : .firstTransportButton
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, 60)
            .padding(.bottom, viewModel.showControls ? 252 : 54)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(3)
        }
    }

    @ViewBuilder
    var stillWatchingLayer: some View {
        Group {
            if let remaining = viewModel.stillWatchingCountdown,
               let next = viewModel.nextEpisode {
                ZStack {
                    Color.black.opacity(0.72)
                        .ignoresSafeArea()
                    VStack(spacing: 24) {
                        Text(L10n.string("player_still_watching_title", fallback: "Are you still watching?"))
                            .font(.system(size: 40, weight: .bold))
                            .foregroundStyle(.white)
                        Text(next.title.isEmpty ? "S\(next.season) E\(next.episode)" : next.title)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                        Text(String(format: L10n.string("player_still_watching_countdown", fallback: "Closing in %ds"), remaining))
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(.white.opacity(0.6))
                        HStack(spacing: 24) {
                            Button(action: {
                                viewModel.continueFromStillWatchingPrompt()
                            }) {
                                Text(L10n.string("player_still_watching_continue", fallback: "Continue Watching"))
                                    .font(.system(size: 24, weight: .semibold))
                                    .padding(.horizontal, 36)
                                    .padding(.vertical, 16)
                            }
                            .buttonStyle(.borderedProminent)

                            Button(action: {
                                viewModel.stopFromStillWatchingPrompt()
                            }) {
                                Text(L10n.string("player_still_watching_stop", fallback: "Stop"))
                                    .font(.system(size: 24, weight: .semibold))
                                    .padding(.horizontal, 36)
                                    .padding(.vertical, 16)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(48)
                    .background(
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                }
                .transition(.opacity)
            }
        }
        .onChange(of: viewModel.didRequestStillWatchingExit) { _, shouldExit in
            if shouldExit { onBack() }
        }
        .zIndex(24)
    }

    @ViewBuilder
    var nextEpisodeLayer: some View {
        // Next-episode prompt, shown near the end. Auto-play occurs only
        // after the current episode reaches genuine end-of-media.
        if viewModel.showNextEpisodeCard
            && !viewModel.postPlayState.isVisible
            && !viewModel.showSettingsPanel
            && !viewModel.showScenePanel
            && !viewModel.isSceneDetailVisible
            && viewModel.sidePanel == nil
            && !viewModel.isScrubbing
            && !viewModel.isHoldingSeek,
           let next = viewModel.nextEpisode {
            VStack(spacing: 8) {
                Button(action: {
                    guard !isWakingFromBackground else { return }
                    viewModel.playNextEpisode()
                }) {
                    NextEpisodeOverlay(
                        episode: next,
                        isEpisodeWatched: trustedWatchedEpisodeKeys.contains(
                            EpisodeSpoilerPolicy.episodeKey(for: next)
                        ),
                        isRevealableNextEpisode: revealableNextEpisodeSpoilerKey
                            == EpisodeSpoilerPolicy.episodeKey(for: next),
                        isAdvancing: viewModel.isAdvancingEpisode,
                        isFocused: nextEpisodeFocused,
                        isAutoPlayCancelled: viewModel.isAutoPlayCancelled,
                        isShuffled: viewModel.isShufflingEpisodes,
                        isPlayableOverride: viewModel.hasPlayableNextEpisode
                    )
                }
                .buttonStyle(PosterCardButtonStyle())
                .focusEffectDisabledIfAvailable()
                .focused($nextEpisodeFocused)
                .disabled(isPlayerQuickMenuPresented)
                .onMoveCommand { direction in
                    guard !isWakingFromBackground else { return }
                    switch direction {
                    case .up:
                        if !viewModel.showControls {
                            withAnimation(.playerControls) {
                                viewModel.revealControls()
                            }
                        }
                    case .down:
                        if viewModel.nextEpisodeCountdown != nil {
                            nextEpisodeFocused = false
                            cancelAutoPlayFocused = true
                        } else if !viewModel.showControls {
                            if viewModel.isSceneEnabled {
                                nextEpisodeFocused = false
                                viewModel.openScene()
                            } else {
                                withAnimation(.playerControls) {
                                    viewModel.revealControls()
                                }
                                nextEpisodeFocused = false
                                requestedControlFocus = .settings
                            }
                        } else {
                            nextEpisodeFocused = false
                            requestedControlFocus = .settings
                        }
                    case .left:
                        if canFocusSkipSegment {
                            nextEpisodeFocused = false
                            focusSkipSegment()
                        } else if viewModel.showControls {
                            nextEpisodeFocused = false
                            requestedControlFocus = .settings
                        }
                    default:
                        break
                    }
                }

                if viewModel.nextEpisodeCountdown != nil {
                    Button(action: {
                        guard !isWakingFromBackground else { return }
                        viewModel.cancelAutoPlay()
                    }) {
                        Text(L10n.string("cancel", fallback: "Cancel"))
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(cancelAutoPlayFocused ? .black : .white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 8)
                            .background(
                                Capsule()
                                    .fill(cancelAutoPlayFocused ? Color.white : Color.white.opacity(0.15))
                            )
                    }
                    .buttonStyle(.plain)
                    .focused($cancelAutoPlayFocused)
                    .disabled(isPlayerQuickMenuPresented)
                    .onMoveCommand { direction in
                        guard !isWakingFromBackground else { return }
                        switch direction {
                        case .up:
                            cancelAutoPlayFocused = false
                            nextEpisodeFocused = true
                        case .down:
                            if !viewModel.showControls {
                                if viewModel.isSceneEnabled {
                                    cancelAutoPlayFocused = false
                                    viewModel.openScene()
                                } else {
                                    withAnimation(.playerControls) {
                                        viewModel.revealControls()
                                    }
                                    cancelAutoPlayFocused = false
                                    requestedControlFocus = .settings
                                }
                            } else {
                                cancelAutoPlayFocused = false
                                requestedControlFocus = .settings
                            }
                        case .left:
                            if canFocusSkipSegment {
                                cancelAutoPlayFocused = false
                                focusSkipSegment()
                            } else if viewModel.showControls {
                                cancelAutoPlayFocused = false
                                requestedControlFocus = .settings
                            }
                        default:
                            break
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 60)
            .padding(.bottom, viewModel.showControls ? 252 : 54)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(3)
        }
    }

    @ViewBuilder
    var playerControlsLayer: some View {
        if viewModel.currentErrorDiagnostic == nil {
            let isSeekingOrControlsVisible = (viewModel.showControls || viewModel.isScrubbing || viewModel.isHoldingSeek || viewModel.pendingSeekDelta != 0) && !viewModel.showScenePanel && !viewModel.isSceneDetailVisible
            let shouldShowControls = isSeekingOrControlsVisible
                && !isLoadingOverlayVisible
                && !viewModel.showSettingsPanel
                && !viewModel.showPauseOverlay
            PlayerControls(
                viewModel: viewModel,
                didReportPlaybackStarted: didReportPlaybackStarted,
                isSkipSegmentFocused: skipSegmentFocused,
                isNextEpisodeFocused: nextEpisodeFocused || cancelAutoPlayFocused,
                isQuickMenuPresented: $isPlayerQuickMenuPresented,
                isControlsLayerVisible: shouldShowControls,
                requestedFocus: $requestedControlFocus,
                onFocusSkipSegment: { focusSkipSegment() },
                onFocusNextEpisode: { focusNextEpisode(allowWhenControlsVisible: true) },
                onRemoteBackAction: { handleRemoteBack() },
                onOpenLiveMultiview: {
                    if let context = viewModel.prepareLiveMultiviewLaunch() {
                        onOpenLiveMultiview?(context)
                    }
                }
            )
            .offset(y: viewModel.showScenePanel ? -160 : 0)
            .opacity(shouldShowControls ? 1 : 0)
            .allowsHitTesting(shouldShowControls)
            .disabled(!shouldShowControls)
            .animation(.easeInOut(duration: 0.2), value: shouldShowControls)
            .animation(.easeInOut(duration: 0.2), value: viewModel.showScenePanel)
            .zIndex(20)
        }
    }

    @ViewBuilder
    var settingsPanelLayer: some View {
        // Settings panel (subtitles / audio / speed), over the dimmed video.
        if viewModel.marking?.isOnTV == true, let pictures = viewModel.markingPictures {
            SkipMarkingView(viewModel: viewModel, pictures: pictures, onBack: handleRemoteBack)
                .transition(.opacity)
                .zIndex(60)
        } else if viewModel.showSettingsPanel {
            PlayerSettingsPanel(viewModel: viewModel, didReportPlaybackStarted: didReportPlaybackStarted) {
                viewModel.showSettingsPanel = false
            }
            .transition(.opacity)
            .zIndex(15)
        }
    }

    @ViewBuilder
    var sidePanelLayer: some View {
        // Episodes / Sources side panels.
        if viewModel.sidePanel == .episodes {
            PlayerEpisodesPanel(viewModel: viewModel)
                .zIndex(25)
        } else if viewModel.sidePanel == .sources {
            PlayerSourcesPanel(viewModel: viewModel)
                .zIndex(25)
        } else if viewModel.sidePanel == .secondaryAudioSources {
            PlayerSourcesPanel(viewModel: viewModel, mode: .secondaryAudio)
                .zIndex(25)
        } else if viewModel.sidePanel == .liveChannels {
            PlayerLiveChannelsPanel(viewModel: viewModel)
                .zIndex(25)
        }
    }
}
