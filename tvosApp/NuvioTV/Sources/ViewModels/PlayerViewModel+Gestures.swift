import Foundation

/// What the remote gestures do. Each action says what it did in a short
/// bubble at the top, as the gestures have no other feedback.
extension PlayerViewModel {
    func performGestureAction(_ action: PlayerGestureAction) {
        switch action {
        case .nextChapter:
            jumpChapter(forward: true)
        case .previousChapter:
            jumpChapter(forward: false)
        case .openChapters:
            if isSceneEnabled {
                openScene()
            } else {
                showPlayerToast("InSight is off")
            }
        case .skipIntro:
            skipSegmentByGesture()
        case .forward30:
            jumpBy(30)
        case .back30:
            jumpBy(-30)
        case .playPause:
            togglePlayPause()
        case .nextEpisode:
            if nextEpisode != nil {
                showPlayerToast("Next episode")
                playNextEpisode()
            } else {
                showPlayerToast("No next episode")
            }
        case .toggleSubtitles:
            toggleSubtitlesByGesture()
        case .cycleAudio:
            cycleAudioByGesture()
        case .faster:
            let speeds = PlaybackSpeed.allCases
            let index = speeds.firstIndex(of: playbackSpeed) ?? 0
            let next = speeds[(index + 1) % speeds.count]
            setSpeed(next)
            showPlayerToast("Speed \(next.label)")
        case .toggleDebugOverlay:
            // The same switch as Playback Debug Overlay in the player's panel and in Settings.
            togglePlaybackDebugHUD()
            showPlayerToast(isPlaybackDebugEnabled ? "Debug overlay on" : "Debug overlay off")
        }
    }

    /// Next: the chapter after the playhead. Previous: the start of this chapter, or the one before
    /// when the playhead is within its first 3 seconds.
    private func jumpChapter(forward: Bool) {
        let chapters = self.chapters
        guard !chapters.isEmpty else {
            showPlayerToast("No chapters in this file")
            return
        }
        let position = time.current
        let current = PlaybackChapters.index(at: position, in: chapters) ?? 0
        let target: Int
        if forward {
            guard current + 1 < chapters.count else {
                showPlayerToast("Last chapter")
                return
            }
            target = current + 1
        } else {
            target = position - chapters[current].startSeconds > 3 ? current : max(current - 1, 0)
        }
        seek(to: chapters[target].startSeconds)
        showPlayerToast("Chapter \(target + 1) · \(PlaybackChapters.displayName(chapters[target], index: target))")
    }

    /// What was said about the video on screen.
    func performVoice(_ action: VoicePlayerAction) {
        switch action {
        case .pause: if engine.isTransportPlaying { togglePlayPause() }
        case .play: if !engine.isTransportPlaying { togglePlayPause() }
        case .stop, .close: break
        case .nextEpisode: if nextEpisode != nil { playNextEpisode() } else { showPlayerToast("No next episode") }
        case .previousEpisode:
            if let previousEpisode { selectEpisode(previousEpisode) } else { showPlayerToast("No previous episode") }
        case .open(let panel):
            switch panel {
            case .episodes where previousEpisode != nil || nextEpisode != nil: openSidePanel(.episodes)
            case .episodes: showPlayerToast("No other episodes")
            case .sources: openSidePanel(.sources)
            case .subtitles, .audio, .speed:
                if sidePanel != nil { closeSidePanel() }
                spokenPanel = panel
                showSettingsPanel = true
            }
        case .faster: changeSpeedByVoice(1)
        case .slower: changeSpeedByVoice(-1)
        case .normalSpeed: setSpeedByVoice(.normal)
        case .speed(let wanted):
            setSpeedByVoice(PlaybackSpeed.allCases.min { abs(Double($0.rawValue) - wanted) < abs(Double($1.rawValue) - wanted) } ?? .normal)
        case .unknown: showPlayerToast("Nuvio can't do that")
        case .skipIntro: skipSegmentByGesture()
        case .watch(let kind): watchByVoice(kind)
        case .scene: sceneByVoice()
        case .refuse(let kind): refuseByVoice(kind)
        case .mark(let what): markByVoice(what)
        case .removeMarks:
            if markedSkipIntervals.isEmpty { showPlayerToast("You have set no times here") } else { removeAllMarks() }
        case .restart: seek(to: 0)
        case .nextChapter: jumpChapter(forward: true)
        case .previousChapter: jumpChapter(forward: false)
        case .subtitles(let on):
            if subtitles.contains(where: { $0.isSelected && $0.id != "off" }) != on { toggleSubtitlesByGesture() }
        case .skip(let seconds, let forward):
            if let seconds { jumpByVoice(forward ? seconds : -seconds) } else if forward { skipForward() } else { skipBackward() }
        case .seek(let seconds): jumpByVoice(seconds - time.current, toast: Duration.seconds(seconds).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond)))
        }
    }

    private func watchByVoice(_ kind: PlaybackChapters.Kind) {
        guard let segment = skipSegments.first(where: { kind == .opening ? $0.isIntro : $0.isEnding || $0.isMovieCredits }) else {
            showPlayerToast(kind == .opening ? "No opening is known here" : "No ending is known here")
            return
        }
        watchInterval(segment)
        showPlayerToast(kind == .opening ? "Opening" : "Ending")
    }

    /// The next scene between or after the credits, or the last one again.
    private func sceneByVoice() {
        let duration = time.duration
        let scenes = skipSegments.compactMap { $0.followingPostCreditsScene(intervals: skipSegments, duration: duration) }.filter { !$0.isPreview }.map(\.startTime)
        guard let scene = scenes.filter({ $0 > time.current }).min() ?? scenes.max() else {
            showPlayerToast("No scene after the credits is known here")
            return
        }
        seek(to: scene)
        showPlayerToast("Scene after the credits")
    }

    /// Without a word of what to mark the screen asks first.
    private func markByVoice(_ what: SkipMarking.What?) {
        guard canMark else {
            showPlayerToast("Nothing can be marked here")
            return
        }
        guard marking == nil else { return }
        if sidePanel != nil { closeSidePanel() }
        startMarking(what ?? .ending)
        // A movie has no opening and no recap to mark, and a scene lies in an ending that is known.
        let canChoose = switch what {
        case .opening, .recap: !isMarkingFilm
        case .ending: true
        case .scene: canMarkScene
        case nil: false
        }
        if let what, canChoose { chooseMark(what) }
    }

    private func refuseByVoice(_ kind: PlaybackChapters.Kind) {
        if kind == .ending, areCreditsRefused == false { refuseCredits(); return }
        guard isRefused(kind) == false else {
            showPlayerToast(kind == .opening ? "No opening is known here" : "No ending is known here")
            return
        }
        refuse(kind)
    }

    /// Not past the end, which would start the next episode: a misheard number.
    private func jumpByVoice(_ seconds: Double, toast: String? = nil) {
        let target = time.current + seconds
        // Without a known length, only what the player can seek to.
        if time.duration > 0 ? target > time.duration - 1 : Self.watchPartySeekMilliseconds(target) == nil {
            showPlayerToast("The video is not that long")
        } else {
            jumpBy(seconds)
            if let toast { showPlayerToast(toast) }
        }
    }

    private func changeSpeedByVoice(_ steps: Int) {
        let speeds = PlaybackSpeed.allCases
        let index = (speeds.firstIndex(of: playbackSpeed) ?? 0) + steps
        setSpeedByVoice(speeds[min(max(index, 0), speeds.count - 1)])
    }

    private func setSpeedByVoice(_ speed: PlaybackSpeed) {
        setSpeed(speed)
        showPlayerToast("Speed \(speed.label)")
    }

    private func jumpBy(_ seconds: Double) {
        let duration = time.duration
        let target = max(0, min(time.current + seconds, duration > 0 ? duration - 1 : time.current + seconds))
        seek(to: target)
        showPlayerToast(seconds > 0 ? "+\(Int(seconds)) s" : "−\(Int(-seconds)) s")
    }

    /// The opening or ending at `position` (the Skip card's, or one from IntroDB / the chapters).
    func segmentToSkip(at position: Double) -> SkipInterval? {
        activeSkipInterval ?? skipSegments.first { $0.startTime <= position && position < skippableEnd(of: $0) - 1 }
    }

    private func skipSegmentByGesture() {
        if let segment = segmentToSkip(at: time.current) {
            skipInterval(segment)
            showPlayerToast("Skipped")
        } else {
            showPlayerToast("Nothing to skip here")
        }
    }

    /// Off, and back on to the subtitle that was on (or the first one).
    private func toggleSubtitlesByGesture() {
        if let selected = subtitles.first(where: { $0.isSelected && $0.id != "off" }) {
            gestureLastSubtitleID = selected.id
            if let off = subtitles.first(where: { $0.id == "off" }) {
                selectSubtitle(off)
            }
            showPlayerToast("Subtitles off")
            return
        }
        let candidates = subtitles.filter { $0.id != "off" }
        guard let track = candidates.first(where: { $0.id == gestureLastSubtitleID }) ?? candidates.first else {
            showPlayerToast("No subtitles")
            return
        }
        selectSubtitle(track)
        showPlayerToast("Subtitles: \(track.name.isEmpty ? track.language : track.name)")
    }

    private func cycleAudioByGesture() {
        let tracks = audioTracks
        guard tracks.count > 1 else {
            showPlayerToast(tracks.isEmpty ? "No audio tracks" : "Only one audio track")
            return
        }
        let index = tracks.firstIndex(where: \.isSelected) ?? -1
        let next = tracks[(index + 1) % tracks.count]
        selectAudio(next)
        let name = next.languageName.isEmpty ? next.name : next.languageName
        showPlayerToast("Audio: \(name)")
    }
}

extension PlayerViewModel {
    func setGesturesEnabled(_ enabled: Bool) {
        PlayerGestureSettings.setEnabled(enabled)
        areGesturesEnabled = enabled
    }

    func setCustomGestureShapes(_ shapes: [CustomGestureShape]) {
        CustomGestureStore.save(shapes)
        customGestureShapes = shapes
    }

    func setGestureSensitivity(_ sensitivity: PlayerGestureSensitivity) {
        PlayerGestureSettings.save(sensitivity)
        gestureTuning = sensitivity.tuning
    }

    /// Switches between the ready-made gestures and one's own.
    func setGestureExpert(_ expert: Bool) {
        PlayerGestureSettings.setExpert(expert)
        isGestureExpert = expert
        gestureTuning = PlayerGestureSettings.activeSensitivity().tuning
        customGestureShapes = PlayerGestureSettings.activeShapes()
    }
}
