import AetherEngine
import Foundation

/// The subtitles, the sound and the menus of a phone that plays by itself. They are those of the television's player: the
/// same rows in the same order, and the same rules for what is chosen without being asked.
extension PhoneOwn {
    struct Panel: Equatable {
        enum Page: Equatable { case root, language(String, isSecond: Bool), style, second, tab(String) }
        var menu: String
        var page = Page.root
    }

    // MARK: What there is

    var audioTracks: [AudioTrack] {
        guard let open = film else { return [] }
        return (open.copy.contents?.audioTracks ?? []).map {
            AudioTrack(id: "\($0.id)", name: $0.name, language: $0.language ?? "", isSelected: $0.id == open.audio, languageName: $0.language ?? "", detail: AetherPlaybackController.audioDetail($0))
        }
    }

    var subtitleTracks: [SubtitleTrack] {
        guard let open = film else { return [] }
        let inner = (open.copy.contents?.subtitleTracks ?? []).map { track in
            SubtitleTrack(
                id: "\(track.id)", name: track.name, language: track.language ?? "", isSelected: open.subtitle == .inner(track.id), isSecondarySelected: open.second == .inner(track.id),
                isForced: track.isForced || PlayerViewModel.isForcedSubtitleLabel(track.name), codec: track.codec)
        }
        return inner + open.files.map { file in
            SubtitleTrack(
                id: "ext-" + file.url, name: file.label ?? file.source ?? "", language: file.language, isSelected: open.subtitle == .outer(file.url), isSecondarySelected: open.second == .outer(file.url),
                externalFilename: file.url, isForced: PlayerViewModel.isForcedSubtitleLabel(file.label))
        }
    }

    private func subtitle(of track: SubtitleTrack) -> Subtitle? { track.externalFilename.isEmpty ? Int(track.id).map(Subtitle.inner) : .outer(track.externalFilename) }

    // MARK: Without being asked

    private func remembered(_ open: Film) -> PlayerTrackSelection? {
        PlayerViewModel.effectiveTrackSelection(
            stored: PlayerTrackSelectionStore.selection(for: trackKey(of: open.meta, open.episode)), session: tracksOf == open.meta.id ? tracks : nil, externalSubtitles: open.files)
    }

    private func trackKey(of meta: NuvioMeta, _ episode: NuvioVideo?) -> String {
        PlayerTrackSelectionStore.key(meta: meta, episode: episode.map { (season: $0.season, episode: $0.episode) })
    }

    /// The languages the sound is wanted in, the best one first.
    func wantedLanguages(of meta: NuvioMeta, _ episode: NuvioVideo?) -> [String] {
        let stored = PlayerTrackSelectionStore.selection(for: trackKey(of: meta, episode))
        let chosen = (tracksOf == meta.id ? tracks?.audio : nil) ?? stored?.audio
        return [chosen?.language, SubtitleLanguagePreferences.preferredAudioLanguage(meta: meta), SubtitleLanguagePreferences.secondaryAudioLanguage(meta: meta)].compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// The add-ons answer one after another. Each time it is looked again what fits best, unless the viewer chose.
    func askForSubtitles() {
        guard let open = film else { return }
        let meta = open.meta, episode = open.episode, number = open.number, stream = open.stream
        let context = SubtitleLookupContext(tmdbId: meta.tmdbId, title: meta.name, year: meta.year, season: episode?.season, episode: episode?.episode, filename: stream.filename)
        asking = Task {
            for await found in CinemetaCatalogRepository().subtitlesProgressively(
                id: episode?.id ?? meta.id, type: meta.type, videoHash: stream.videoHash, videoSize: stream.videoSize, filename: stream.filename, context: context) {
                guard !Task.isCancelled, film?.number == number else { return }
                let known = Set((film?.files ?? []).map(\.url)), new = found.filter { !$0.url.isEmpty && !known.contains($0.url) }
                guard !new.isEmpty else { continue }
                film?.files += new
                chooseSubtitle()
                PhoneRemote.shared.tell(self)
            }
            guard !Task.isCancelled, film?.number == number else { return }
            asking = nil
            chooseSubtitle()
            PhoneRemote.shared.tell(self)
        }
    }

    func chooseSubtitle() {
        guard let open = film, !open.isSubtitleChosen, open.copy.contents != nil else { return }
        let all = subtitleTracks
        if let kept = remembered(open)?.subtitle {
            switch kept.kind {
            case .off: return choose(nil, isFinal: true)
            case .embedded: if let track = PlayerViewModel.matchingEmbeddedSubtitleTrack(for: kept, in: all) { return choose(track, isFinal: true) }
            case .external: if let track = all.first(where: { !$0.externalFilename.isEmpty && $0.externalFilename == kept.externalURL }) { return choose(track, isFinal: true) }
            }
        }
        guard SubtitleLanguagePreferences.smartMatchingEnabled() else { return }
        let format = PlayerViewModel.preferredSubtitleFormat, tracks = audioTracks
        let policy = PlayerViewModel.automaticSubtitlePolicy(
            selectedAudio: tracks.first(where: \.isSelected) ?? tracks.first, preferredAudioLanguage: SubtitleLanguagePreferences.preferredAudioLanguage(meta: open.meta),
            preferredSubtitleLanguages: SubtitleLanguagePreferences.orderedFromDefaults(), allowForcedSubtitles: PlayerViewModel.allowsAutomaticForcedSubtitles, contentLanguage: open.meta.language)
        // Files are wanted first: the file's own ones only count once nobody else can answer.
        let files = all.filter { !$0.externalFilename.isEmpty }
        let sets = PlayerViewModel.prefersExternalSubtitles ? (asking == nil ? [files, all] : [files]) : [all]
        switch policy {
        case .forced(let language):
            choose(sets.lazy.compactMap { PlayerViewModel.matchingForcedSubtitle(in: $0, language: language, preferredFormat: format) }.first)
        case .preferredLanguages(let languages):
            choose(languages.lazy.flatMap { language in sets.lazy.compactMap { PlayerViewModel.matchingPreferredFullSubtitle(in: $0, language: language, preferredFormat: format) } }.first)
        case .off, nil: choose(nil)
        }
    }

    private func choose(_ track: SubtitleTrack?, isFinal: Bool = false) {
        if isFinal { film?.isSubtitleChosen = true }
        let wanted = track.flatMap(subtitle)
        if film?.subtitle != wanted { show(wanted) }
    }

    // MARK: Showing them

    func show(_ subtitle: Subtitle?, isSecond: Bool = false) {
        reading[isSecond]?.cancel()
        if isSecond { film?.second = subtitle } else { film?.subtitle = subtitle }
        guard case .outer(let address) = subtitle, film?.lines[address] == nil, let url = URL(string: address), let number = film?.number else { return }
        reading[isSecond] = Task {
            let read = try? await AetherEngine.subtitleCues(in: url)
            guard !Task.isCancelled, film?.number == number else { return }
            if let read, !read.cues.isEmpty { film?.lines[address] = read } else {
                if isSecond { film?.second = nil } else { film?.subtitle = nil }
                let isAsked = isSecond || film?.isSubtitleChosen == true
                // Another one may do.
                film?.files.removeAll { $0.url == address }
                if isAsked { PhoneRemote.shared.tell(self, "These subtitles can’t be loaded.") } else { chooseSubtitle() }
            }
            PhoneRemote.shared.tell(self)
        }
    }

    /// What the page draws: the lines around the place it is at.
    func lines(of open: Film) -> [String: Any] {
        let delay = Double(open.delay) / 1000
        func track(_ subtitle: Subtitle?) -> PhoneSubtitles.Track {
            switch subtitle {
            case .inner(let id):
                guard let info = open.copy.contents?.subtitleTracks.first(where: { $0.id == id }) else { return .init() }
                let cues = SecondScreenCopy.arePictures(info) ? open.copy.pictureCues(track: id, around: open.place - delay) : open.copy.subtitleCues(track: id)
                return .init(cues: cues, delay: delay, isStyled: ["ass", "ssa"].contains(info.codec))
            case .outer(let address): return open.lines[address].map { .init(cues: $0.cues, delay: delay, isStyled: $0.isStyled) } ?? .init()
            case nil: return .init()
            }
        }
        return drawn.lines(of: track(open.subtitle), and: track(open.second), around: open.place, shift: open.copy.sourceShiftSeconds, place: .current, style: .current)
    }

    /// The viewer's own choice, kept for this title as the television keeps it.
    private func pick(_ option: SubtitlePanelOption?, isSecond: Bool) {
        let track: SubtitleTrack? = switch option?.kind {
        case .track(let track): track
        case .external(let file): subtitleTracks.first { $0.externalFilename == file.url }
        case .generatedEnglish, nil: nil
        }
        show(track.flatMap(subtitle), isSecond: isSecond)
        guard !isSecond, let open = film else { return }
        film?.isSubtitleChosen = true
        let kept = track.map(PlayerViewModel.trackSelection) ?? .init(kind: .off)
        keepTracks(of: open) { $0.subtitle = kept }
        PlayerTrackSelectionStore.saveSubtitle(kept, for: trackKey(of: open.meta, open.episode))
    }

    private func keepTracks(of open: Film, _ change: (inout PlayerTrackSelection) -> Void) {
        var all = tracksOf == open.meta.id ? tracks ?? .init() : .init()
        change(&all)
        (tracksOf, tracks) = (open.meta.id, all)
    }

    /// Another track of the sound is another copy of the source, from the same place.
    private func hear(_ track: AudioTrack) {
        guard let open = film, let id = Int(track.id), open.audio != id else { return }
        let kept = PlayerTrackSelection.Audio(id: track.id, name: track.name, language: track.language, languageName: track.languageName)
        keepTracks(of: open) { $0.audio = kept }
        PlayerTrackSelectionStore.saveAudio(kept, for: trackKey(of: open.meta, open.episode))
        self.open(open.meta, open.episode, open.stream, open.url, open.headers, at: open.place, audio: id, live: open.live, source: open.source)
        film?.subtitle = open.subtitle
        film?.second = open.second
        film?.lines = open.lines
        film?.files = open.files
        film?.isSubtitleChosen = open.isSubtitleChosen
        film?.delay = open.delay
        film?.plays = open.plays
        film?.isDone = open.isDone
        PhoneRemote.shared.tell(self)
    }

    // MARK: The row of buttons

    /// Those of the television's own row that a browser can do. The engine is the browser's own.
    var buttons: [[String: Any]] {
        let settings = ProfileSettings.current
        func isOn(_ key: String) -> Bool { settings.object(forKey: key) as? Bool ?? true }
        let isOpen = film?.copy.contents != nil, isLive = film?.live != nil
        let shown = TVPlayerButtonOrder.currentOrder().filter { button in
            switch button {
            case .pip: isOpen && isOn(SettingsKey.playerShowPiP)
            case .episodes: film?.episode != nil && isOn(SettingsKey.playerShowEpisodes)
            case .sources: !isLive && isOn(SettingsKey.playerShowSources)
            case .subtitles: isOpen && !isLive && isOn(SettingsKey.playerShowSubtitles) && !subtitleTracks.isEmpty
            case .audio: isOpen && isOn(SettingsKey.playerShowAudio)
            case .speed: isOpen && !isLive && isOn(SettingsKey.playerShowSpeed)
            case .engine: false
            }
        }
        return shown.map { PhonePlayerMenu.line(for: $0) } + (isOpen && !isLive ? [PhonePlayerMenu.options] : [])
    }

    // MARK: The menus

    func act(_ way: String, on mark: String) {
        switch way {
        case "open": panel = ["subtitles", "audio", "speed"].contains(mark) ? Panel(menu: mark) : mark == "settings" ? Panel(menu: mark, page: .tab("subtitles")) : nil
        case "tab": panel = Panel(menu: "settings", page: .tab(mark))
        case "back":
            switch panel?.page {
            case .language(_, let isSecond): panel?.page = isSecond ? .second : .root
            case .style, .second: panel?.page = .root
            case .tab("fonts"): panel?.page = .tab("subtitles")
            default: break
            }
        case "shut": panel = nil
        case "do": acts[mark]?()
        default: break
        }
        PhoneRemote.shared.tell(self)
    }

    private func options(isSecond: Bool) -> [SubtitlePanelOption] {
        guard let open = film else { return [] }
        return onlyPreferredSubtitles(subtitleTracks.map { track in
            let isOn = isSecond ? track.isSecondarySelected : track.isSelected
            guard let file = open.files.first(where: { $0.url == track.externalFilename }) else {
                return SubtitlePanelOption(
                    id: "track-" + track.id, kind: .track(track), badge: "Built in", title: track.name, detail: nil,
                    language: SubtitleLanguageDisplay.name(for: track.language.isEmpty ? track.name : track.language), isSelected: isOn)
            }
            let language = SubtitleLanguageDisplay.name(for: file.language)
            return SubtitlePanelOption(
                id: track.id, kind: .external(file), badge: file.source ?? "External", title: language, detail: file.label.flatMap { $0.caseInsensitiveCompare(language) == .orderedSame ? nil : $0 },
                language: language, isSelected: isOn)
        })
    }

    private func chosen(isSecond: Bool) -> String? {
        options(isSecond: isSecond).first(where: \.isSelected).map { option in
            let name = SubtitleMenuFormatter.optionDisplayTitle(for: option)
            return name.caseInsensitiveCompare(option.language) == .orderedSame ? name : "\(option.language) · \(name)"
        }
    }

    var menuState: [String: Any] {
        guard film != nil, let panel else { return [:] }
        var lines = PhonePlayerMenu.Lines(), title = "", id = panel.menu
        var state: [String: Any] = ["m": panel.menu, "back": panel.page != .root]
        switch panel.page {
        case .root where panel.menu == "audio":
            title = L10n.string("player_audio_tracks", fallback: "Audio Tracks")
            sound(&lines)
        case .root where panel.menu == "speed":
            title = L10n.string("player_speed_title", fallback: "Playback Speed")
            for speed in PlaybackSpeed.allCases {
                lines.row("speed.\(speed.rawValue)", PlayerControls.speedTitle(for: speed), isOn: self.speed == speed, closes: true) { [weak self] in
                    guard let self else { return }
                    self.speed = speed
                    PhoneRemote.shared.tell(self, "Speed \(speed.label)")
                }
            }
        case .root:
            title = L10n.string("playback_section_subtitles", fallback: "Subtitles")
            subtitles(&lines)
        case .style:
            (title, id) = (L10n.string("subtitle_style_title", fallback: "Subtitle Style"), "style")
            let store = SubtitleStylePresetStore.shared, active = store.activePreset(for: .current)?.id
            for preset in store.allPresets() { lines.row("style." + preset.id, preset.name, isOn: active == preset.id, closes: true) { store.applyPreset(preset) } }
        case .second:
            (title, id) = (L10n.string("player_secondary_subtitle_title", fallback: "Secondary Subtitle"), "second")
            if hasOwnSettings {
                lines.row("second.place", L10n.string("player_secondary_subtitle_position", fallback: "Position"), DualSubtitlePosition.current.displayTitle, icon: "arrow.up.and.down") {
                    let all = DualSubtitlePosition.allCases
                    Self.setPlace(all[((all.firstIndex(of: .current) ?? 0) + 1) % all.count])
                }
                lines.rule()
            }
            lines.row("second.none", L10n.string("action_none", fallback: "None"), isOn: film?.second == nil, closes: true) { [weak self] in self?.pick(nil, isSecond: true) }
            languages(&lines, isSecond: true)
        case .language(let language, let isSecond):
            (title, id) = (language, language + (isSecond ? ".second" : ""))
            files(&lines, language, isSecond: isSecond)
        case .tab(let tab):
            (title, id) = (tab == "fonts" ? L10n.string("subtitle_font", fallback: "Font") : L10n.string("player_options", fallback: "Options"), tab)
            fill(&lines, with: tab)
            state["back"] = tab == "fonts"
            state["tabs"] = PhonePlayerMenu.tabs(of: tab)
        }
        state["t"] = PhonePlayer.plain(title)
        state["id"] = PhonePlayer.mark(id)
        state["l"] = lines.list
        acts = lines.acts
        return state
    }

    private func subtitles(_ lines: inout PhonePlayerMenu.Lines) {
        if hasOwnSettings {
            lines.row(
                "style", L10n.string("subtitle_style_title", fallback: "Subtitle Style"), SubtitleStylePresetStore.shared.activePresetTitle(for: .current), icon: "textformat", leads: true
            ) { [weak self] in self?.panel?.page = .style }
        }
        lines.row("second", L10n.string("player_secondary_subtitle_title", fallback: "Secondary Subtitle"), chosen(isSecond: true) ?? L10n.string("action_none", fallback: "None"), icon: "captions.bubble", leads: true) {
            [weak self] in self?.panel?.page = .second
        }
        lines.rule()
        lines.row("none", L10n.string("action_none", fallback: "None"), isOn: film?.subtitle == nil, closes: true) { [weak self] in self?.pick(nil, isSecond: false) }
        languages(&lines, isSecond: false)
        if asking != nil { lines.text(L10n.string("player_loading_subtitles", fallback: "Looking for more subtitles…")) }
    }

    private func languages(_ lines: inout PhonePlayerMenu.Lines, isSecond: Bool) {
        for group in PlayerControls.groupedSubtitleLanguages(from: options(isSecond: isSecond)) {
            let name = group.selectedOption.map { SubtitleMenuFormatter.optionDisplayTitle(for: $0) } ?? ""
            lines.row(
                "language.\(isSecond)." + group.language, group.language, name.caseInsensitiveCompare(group.language) == .orderedSame ? nil : name, isOn: group.hasSelected, leads: true
            ) { [weak self] in self?.panel?.page = .language(group.language, isSecond: isSecond) }
        }
    }

    private func files(_ lines: inout PhonePlayerMenu.Lines, _ language: String, isSecond: Bool) {
        guard let group = PlayerControls.groupedSubtitleLanguages(from: options(isSecond: isSecond)).first(where: { $0.language == language }) else { return }
        let hasBoth = !group.builtInOptions.isEmpty && !group.externalOptions.isEmpty
        if hasBoth { lines.header(L10n.string("tvos_settings_option_built_in", fallback: "Built-In")) }
        for option in group.builtInOptions {
            let labels = SubtitleMenuFormatter.builtInMenuLabels(option: option)
            lines.row(option.id, labels.title, labels.subtitle, isOn: option.isSelected, closes: true) { [weak self] in self?.pick(option, isSecond: isSecond) }
        }
        if hasBoth {
            lines.rule()
            lines.header(L10n.string("player_external_subtitles", fallback: "External Subtitles"))
        }
        for option in group.externalOptions.prefix(120) {
            let labels = SubtitleMenuFormatter.groupedExternalMenuLabels(option: option)
            lines.row(option.id, labels.title, labels.subtitle, isOn: option.isSelected, closes: true) { [weak self] in self?.pick(option, isSecond: isSecond) }
        }
    }

    private func sound(_ lines: inout PhonePlayerMenu.Lines) {
        let tracks = PlayerControls.orderedAudioTracks(audioTracks, preferredLanguage: SubtitleLanguagePreferences.preferredAudioLanguage(meta: film?.meta)) { track, language in
            SubtitleLanguagePreferences.trackMatchRank([track.language, track.name], target: language)
        }
        for track in tracks {
            lines.row("audio." + track.id, PlayerControls.audioMenuTrackTitle(for: track), track.detail, isOn: track.isSelected, closes: true) { [weak self] in self?.hear(track) }
        }
    }

    // MARK: Options

    /// The look of the subtitles is a setting of the profile. One that was never opened on this Apple TV has none here yet,
    /// so its phone goes by those of the television and leaves them alone.
    private var hasOwnSettings: Bool { otherProfile == nil || ProfileSettings.hasSettings(profile.id) }

    private static func setPlace(_ place: DualSubtitlePosition) { ProfileSettings.current.set(place.rawValue, forKey: SettingsKey.secondarySubtitlePosition) }

    private func fill(_ lines: inout PhonePlayerMenu.Lines, with tab: String) {
        switch tab {
        case "subtitles":
            lines.row("subtitles", L10n.string("playback_section_subtitles", fallback: "Subtitles"), chosen(isSecond: false) ?? L10n.string("action_none", fallback: "None"), icon: "captions.bubble", leads: true) {
                [weak self] in self?.panel = Panel(menu: "subtitles")
            }
            let delay = film?.delay ?? 0
            let setDelay: (Int) -> Void = { [weak self] in self?.film?.delay = min(max($0, -30_000), 30_000) }
            guard hasOwnSettings else {
                lines.step("delay", L10n.string("subtitle_tab_delay", fallback: "Delay"), "\(delay)ms", down: { setDelay(delay - 50) }, up: { setDelay(delay + 50) })
                return lines.text("Open the profile \(profile.name) once on the Apple TV to give its subtitles a look of their own.")
            }
            PhonePlayerMenu.style(&lines, .init(
                delay: delay, setDelay: setDelay, place: .current, setPlace: { Self.setPlace($0) }, openFonts: { [weak self] in self?.panel?.page = .tab("fonts") }))
        case "fonts":
            PhonePlayerMenu.fonts(&lines, now: SubtitleStyle.current.fontName) { [weak self] font in
                PhonePlayerMenu.restyle { $0.fontName = font }
                self?.panel?.page = .tab("subtitles")
            }
        case "audio":
            lines.row("audio", L10n.string("player_audio_tracks", fallback: "Audio Tracks"), audioTracks.first(where: \.isSelected).map(PhonePlayer.language), icon: "waveform", leads: true) {
                [weak self] in self?.panel = Panel(menu: "audio")
            }
        case "speed":
            if canMark {
                lines.header(L10n.string("player_options", fallback: "Options"))
                lines.row("mark", L10n.string("player_mark_by_hand", fallback: "Mark by Hand"), PhonePlayerMenu.markDetail(isFilm: isMarkingFilm), icon: "scissors", closes: true) { [weak self] in
                    self?.panel = nil
                    self?.byHand.act("open", on: "", 0)
                }
            }
            if hasOwnSettings {
                let settings = ProfileSettings.current, isOn = settings.object(forKey: SettingsKey.seekPreviewEnabled) as? Bool ?? true
                lines.toggle("previews", L10n.string("tvos_settings_seeking_preview", fallback: "Seeking Preview"), isOn) { settings.set(!isOn, forKey: SettingsKey.seekPreviewEnabled) }
            }
            lines.header("Playback Speed")
            for speed in PlaybackSpeed.allCases { lines.row("speed.\(speed.rawValue)", speed.label, isOn: self.speed == speed) { [weak self] in self?.speed = speed } }
            lines.header("Seek Step")
            for seconds in PlayerSeekSettings.validSteps { lines.row("seek.\(seconds)", "\(seconds)s", isOn: step == seconds) { [weak self] in self?.step = seconds } }
        case "picture":
            lines.header("Aspect Ratio")
            // Nothing in a browser looks for black bars.
            for mode in PlayerAspectMode.allCases where mode != .autoCrop { lines.row("aspect." + mode.rawValue, mode.label, mode.detail, isOn: shape == mode) { [weak self] in self?.shape = mode } }
        default: break
        }
    }

    /// The words about what plays, as the title on the page opens into.
    func details() -> [String: Any] {
        guard let open = film else { return [:] }
        var details = PhonePlayer.details(of: open.meta, isEpisode: open.episode != nil, about: open.episode?.overview ?? open.meta.description, stream: open.stream)
        if let track = audioTracks.first(where: \.isSelected) { details["audio"] = PhonePlayer.language(of: track) }
        if let shown = options(isSecond: false).first(where: \.isSelected) { details["sub"] = PhonePlayer.plain(shown.language) }
        return details
    }
}
