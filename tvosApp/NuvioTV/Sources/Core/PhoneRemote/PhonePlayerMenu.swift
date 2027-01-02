import Combine
import SwiftUI

/// The player's menus (subtitles, audio, speed, engine) and its settings on the phone's page. The menus are the TV's own
/// ones: the same rows in the same order, done by the same code. Nothing of it opens on the TV.
@MainActor
final class PhonePlayerMenu {
    private enum Place {
        case menu(PlayerQuickMenu, PlayerQuickMenuPhonePage)
        case settings(String)
    }

    private weak var player: PlayerViewModel?
    private var place: Place?
    private var acts: [String: () -> Void] = [:]
    private var changes: AnyCancellable?

    func watch(_ player: PlayerViewModel?) {
        self.player = player
        place = nil
        changes = nil
    }

    // MARK: The row of buttons

    /// The buttons of the TV's own row, in their order there.
    static func buttons(of player: PlayerViewModel) -> [[String: Any]] {
        let settings = ProfileSettings.current
        func isOn(_ key: String, _ fallback: Bool = true) -> Bool { settings.object(forKey: key) as? Bool ?? fallback }
        let shown = PlayerControls.buttons(TVPlayerButtonOrder.currentOrder(), of: player, hasStarted: player.hasRenderedFirstFrame || player.status == .playing || player.status == .paused) { button in
            switch button {
            case .pip: isOn(SettingsKey.playerShowPiP)
            case .episodes: isOn(SettingsKey.playerShowEpisodes)
            case .sources: isOn(SettingsKey.playerShowSources)
            case .subtitles: isOn(SettingsKey.playerShowSubtitles)
            case .audio: isOn(SettingsKey.playerShowAudio)
            case .speed: isOn(SettingsKey.playerShowSpeed)
            case .engine: isOn(SettingsKey.playerShowEngineSwitch, false)
            }
        }
        var lines: [[String: Any]] = []
        if player.canShowLiveChannelsPanel {
            lines += [line("up", L10n.string("iptv_player_prev_channel", fallback: "Previous Channel"), "chevron.up"), line("down", L10n.string("iptv_player_next_channel", fallback: "Next Channel"), "chevron.down")]
        }
        return lines + shown.map { line(for: $0, isShuffled: player.isShufflingEpisodes) } + [options]
    }

    private static func line(_ id: String, _ name: String, _ icon: String) -> [String: Any] { ["i": id, "n": name, "p": PhoneStreams.shared.symbol(icon)] }

    static var options: [String: Any] { line("settings", L10n.string("player_options", fallback: "Options"), "ellipsis") }

    static func line(for button: TVPlayerButton, isShuffled: Bool = false) -> [String: Any] {
        switch button {
        case .pip: line("pip", button.title, "pip.enter")
        case .episodes: line("episodes", "Episodes", isShuffled ? "shuffle" : "list.bullet")
        case .sources: line("sources", L10n.string("player_sources_panel_title", fallback: "Sources"), "square.stack.3d.up")
        case .subtitles: line("subtitles", L10n.string("playback_section_subtitles", fallback: "Subtitles"), "captions.bubble")
        case .audio: line("audio", L10n.string("player_audio_tracks", fallback: "Audio"), "waveform")
        case .speed: line("speed", L10n.string("player_speed_title", fallback: "Playback Speed"), "gauge.with.dots.needle.bottom.50percent")
        case .engine: line("engine", L10n.string("player_engine_title", fallback: "Playback Engine"), "arrow.triangle.2.circlepath")
        }
    }

    // MARK: From the phone

    func act(_ way: String, on mark: String) {
        guard let player, !player.didShutdown else { return }
        switch way {
        case "open":
            switch mark {
            case "subtitles": show(.menu(.subtitles, .init()))
            case "audio": show(.menu(.audio, .init()))
            case "speed": show(.menu(.speed, .init()))
            case "engine": show(.menu(.engine, .init()))
            case "settings": show(.settings(player.discTitles.isEmpty ? "subtitles" : "titles"))
            case "pip": player.togglePictureInPicture()
            case "up": player.zapLiveChannel(delta: -1)
            case "down": player.zapLiveChannel(delta: 1)
            case "shuffle": player.turnOffShuffle()
            default: break
            }
        case "tab": show(.settings(mark))
        case "back":
            switch place {
            case .menu(_, let page): page.back()
            case .settings("fonts"): place = .settings("subtitles")
            default: break
            }
        case "shut": show(nil)
        case "do":
            acts[mark]?()
            if mark == PhonePlayer.mark("audio.secondary.pick") { PhoneRemote.shared.tell(L10n.string("phone_opened_on_tv", fallback: "Opened on the Apple TV")) }
        default: break
        }
        PhoneRemote.shared.tellPlayerMenu()
    }

    private func show(_ new: Place?) {
        place = new
        changes = new == nil ? nil : player?.objectWillChange.debounce(for: .milliseconds(180), scheduler: DispatchQueue.main)
            .sink { _ in MainActor.assumeIsolated { PhoneRemote.shared.tellPlayerMenu() } }
    }

    // MARK: To the phone

    /// Empty when no menu is open.
    var state: [String: Any] {
        guard let player, !player.didShutdown, let place else { return [:] }
        var lines = Lines()
        var state: [String: Any]
        switch place {
        case .menu(let menu, let page):
            let made = PlayerControls(viewModel: player, isQuickMenuPresented: .constant(false), requestedFocus: .constant(nil), phonePage: page).buildQuickMenuSnapshot(for: menu)
            for item in made.content.items.prefix(170) {
                switch item {
                case .separator: lines.rule()
                case .sectionHeader(_, let title, _): lines.header(title)
                case .row(let row):
                    lines.row(row.id, row.title, row.subtitle, icon: row.systemImage, isOn: row.isSelected, isOff: row.isDisabled, leads: row.showsChevron, closes: row.closesMenu, made.actions[row.id])
                }
            }
            state = ["m": Self.name(of: menu), "t": PhonePlayer.plain(made.content.header), "back": made.content.canPopBack, "id": PhonePlayer.mark(made.content.pageID)]
        case .settings(let tab):
            fill(&lines, with: tab, of: player)
            state = [
                "m": "settings", "t": tab == "fonts" ? L10n.string("subtitle_font", fallback: "Font") : L10n.string("player_options", fallback: "Options"), "back": tab == "fonts", "id": tab,
                "tabs": Self.tabs(of: tab, hasTitles: !player.discTitles.isEmpty),
            ]
        }
        state["l"] = lines.list
        acts = lines.acts
        return state
    }

    static func tabs(of tab: String, hasTitles: Bool = false) -> [[String: Any]] {
        let all = (hasTitles ? [("titles", L10n.string("settings_anilist_section_titles", fallback: "Titles"))] : []) + [("subtitles", L10n.string("player_subtitles_title", fallback: "Subtitles")), ("audio", L10n.string("plex_stream_audio", fallback: "Audio")), ("speed", "Speed"), ("picture", "Picture")]
        return all.map { ["i": $0.0, "n": $0.1, "on": $0.0 == tab || $0.0 == "subtitles" && tab == "fonts"] }
    }

    static func markDetail(isFilm: Bool) -> String {
        isFilm ? L10n.string("player_mark_row_movie", fallback: "Credits or a scene in them") : L10n.string("player_mark_row_episode", fallback: "Opening, ending or a scene")
    }

    private static func name(of menu: PlayerQuickMenu) -> String {
        switch menu {
        case .subtitles: "subtitles"
        case .audio: "audio"
        case .speed: "speed"
        case .engine: "engine"
        }
    }

    /// The rows on the page. It gets a mark for each, the add-ons put addresses into names and ids.
    @MainActor struct Lines {
        var list: [[String: Any]] = []
        var acts: [String: () -> Void] = [:]

        private mutating func mark(_ id: String, _ act: (() -> Void)?) -> String {
            let mark = PhonePlayer.mark(id)
            acts[mark] = act
            return mark
        }

        mutating func rule() { list.append(["k": "-"]) }
        mutating func header(_ title: String) { list.append(["k": "h", "n": title]) }
        mutating func text(_ text: String) { list.append(["k": "t", "n": text]) }

        mutating func row(
            _ id: String, _ title: String, _ detail: String? = nil, icon: String? = nil, isOn: Bool = false, isOff: Bool = false, leads: Bool = false, closes: Bool = false, _ act: (() -> Void)?
        ) {
            var line: [String: Any] = ["k": "r", "i": mark(id, act), "n": title.contains("://") ? "" : String(title.prefix(90))]
            if let detail, !detail.isEmpty, !detail.contains("://") { line["s"] = String(detail.prefix(120)) }
            if let icon { line["p"] = PhoneStreams.shared.symbol(icon) }
            for (key, value) in [("on", isOn), ("off", isOff), ("go", leads), ("x", closes)] where value { line[key] = true }
            list.append(line)
        }

        mutating func toggle(_ id: String, _ title: String, _ isOn: Bool, _ act: @escaping () -> Void) {
            list.append(["k": "s", "i": mark(id, act), "n": title, "o": isOn])
        }

        mutating func value(_ id: String, _ title: String, _ value: String, _ act: @escaping () -> Void) {
            list.append(["k": "v", "i": mark(id, act), "n": title, "v": String(value.prefix(60))])
        }

        mutating func step(_ id: String, _ title: String, _ value: String, _ detail: String = "", isOff: Bool = false, down: (() -> Void)?, up: (() -> Void)?) {
            var line: [String: Any] = ["k": "n", "n": title, "v": value]
            if !detail.isEmpty { line["s"] = detail }
            if !isOff, let down { line["dn"] = mark(id + ".down", down) }
            if !isOff, let up { line["up"] = mark(id + ".up", up) }
            list.append(line)
        }

        mutating func colors(_ id: String, _ title: String, _ all: [String], _ now: String, isOff: Bool = false, _ act: @escaping (String) -> Void) {
            let dots = all.map { color in ["i": mark(id + color, { act(color) }), "c": color, "on": color.caseInsensitiveCompare(now) == .orderedSame] as [String: Any] }
            list.append(["k": "c", "n": title, "l": dots, "off": isOff])
        }
    }

    // MARK: Options, as the TV's own panel has them

    private func fill(_ lines: inout Lines, with tab: String, of player: PlayerViewModel) {
        switch tab {
        case "titles":
            for title in player.discTitles {
                let length = PlayerSettingsPanel.formatTitleDuration(title.durationSeconds)
                lines.row("title.\(title.id)", title.name, length, isOn: player.selectedDiscTitleId == title.id) { player.selectDiscTitle(title.id) }
            }
        case "subtitles": subtitles(&lines, player)
        case "fonts": Self.fonts(&lines, now: player.subtitleStyle.fontName) { [weak self] in self?.pick(font: $0) }
        case "audio": audio(&lines, player)
        case "speed": speed(&lines, player)
        case "picture":
            lines.header("Aspect Ratio")
            for mode in PlayerAspectMode.allCases {
                lines.row("aspect." + mode.rawValue, mode.label, mode.detail, isOn: player.aspectMode == mode) { player.setAspectMode(mode) }
            }
        default: break
        }
    }

    static func fonts(_ lines: inout Lines, now: String, pick: @escaping (String) -> Void) {
        for option in SubtitleFontOption.allCases { lines.row("font." + option.rawValue, option.displayName, isOn: now == option.rawValue) { pick(option.rawValue) } }
        for family in SubtitleFontLibrary.shared.familyNames { lines.row("font.own." + family, family, L10n.string("player_subtitle_font_uploaded", fallback: "Uploaded"), isOn: now == family) { pick(family) } }
    }

    private func pick(font: String) {
        guard let player else { return }
        restyle(player) { $0.fontName = font }
        place = .settings("subtitles")
    }

    private func restyle(_ player: PlayerViewModel, _ change: (inout SubtitleStyle) -> Void) {
        Self.restyle(change)
        player.applySubtitleStyle()
    }

    static func restyle(_ change: (inout SubtitleStyle) -> Void) {
        var style = SubtitleStyle.current
        change(&style)
        PlayerSettingsPanel.keep(style)
    }

    /// Whose subtitles the rows are about: the player's, or those of a phone that plays by itself.
    struct Shown {
        let delay: Int, setDelay: (Int) -> Void
        let place: DualSubtitlePosition, setPlace: (DualSubtitlePosition) -> Void
        let openFonts: () -> Void
        /// Another look is in the settings.
        var changed: () -> Void = {}
    }

    private func subtitles(_ lines: inout Lines, _ player: PlayerViewModel) {
        if player.canPickSubtitles {
            let chosen = subtitlePanelOptions(for: player).first(where: \.isSelected).map { PhonePlayer.plain($0.language) }
            lines.row("subtitles", L10n.string("playback_section_subtitles", fallback: "Subtitles"), chosen ?? L10n.string("action_none", fallback: "None"), icon: "captions.bubble", leads: true) { [weak self] in
                self?.show(.menu(.subtitles, .init()))
            }
        }
        Self.style(&lines, Shown(
            delay: player.subtitleDelayMs, setDelay: { player.setSubtitleDelayMs($0) }, place: player.secondarySubtitlePosition, setPlace: { player.setSecondarySubtitlePosition($0) },
            openFonts: { [weak self] in self?.place = .settings("fonts") }, changed: { player.applySubtitleStyle() })
        ) { lines in
            if let subtitle = player.activeAddonSubtitle, let state = player.subtitleAutoSyncStates[subtitle.url] {
                lines.value("autosync", L10n.string("player_subtitle_autosync", fallback: "AutoSubSync"), PlayerSettingsPanel.autoSyncValue(state, usingOriginal: player.isSubtitleAutoSyncUsingOriginal(subtitle.url))) {
                    if case .synced = state { player.toggleSubtitleAutoSyncTiming() } else { player.runSubtitleAutoSyncNow() }
                }
            }
            if player.canManuallyToggleAISubtitleTranslation {
                let isOn = player.isAISubtitleTranslationManuallyEnabled
                lines.toggle("translation", L10n.string("settings_ai_subtitles_action_title", fallback: "AI Subtitle Translation"), isOn) { player.setAISubtitleTranslationManuallyEnabled(!isOn) }
            }
        }
    }

    /// - Parameter more: what comes after the delay.
    static func style(_ lines: inout Lines, _ shown: Shown, more: (inout Lines) -> Void = { _ in }) {
        let style = SubtitleStyle.current, store = SubtitleStylePresetStore.shared
        func change(_ mutate: @escaping (inout SubtitleStyle) -> Void) -> () -> Void { { restyle(mutate); shown.changed() } }
        lines.header(L10n.string("subtitle_style_title", fallback: "Subtitle Style"))
        lines.value("preset", L10n.string("subtitle_style_preset", fallback: "Preset Style"), store.activePresetTitle(for: style)) {
            let all = store.allPresets(), now = all.firstIndex { $0.id == store.activePreset(for: style)?.id } ?? -1
            guard !all.isEmpty else { return }
            store.applyPreset(all[(now + 1) % all.count])
            shown.changed()
        }
        lines.step("delay", L10n.string("subtitle_tab_delay", fallback: "Delay"), "\(shown.delay)ms", down: { shown.setDelay(shown.delay - 50) }, up: { shown.setDelay(shown.delay + 50) })
        more(&lines)
        lines.step("size", L10n.string("subtitle_style_font_size", fallback: "Font Size"), "\(style.textSize)%", down: change { $0.textSize = max($0.textSize - 5, 5) }, up: change { $0.textSize = min($0.textSize + 5, 220) })
        let places = SubtitleStyleDefaults.bottomOffsetRange
        lines.step(
            "height", L10n.string("tvos_settings_vertical_position", fallback: "Vertical Position"), "\(style.bottomOffset)",
            down: change { $0.bottomOffset = max($0.bottomOffset - 4, places.lowerBound) }, up: change { $0.bottomOffset = min($0.bottomOffset + 4, places.upperBound) }
        )
        lines.value("font", L10n.string("subtitle_font", fallback: "Font"), style.fontName, shown.openFonts)
        lines.toggle("bold", L10n.string("subtitle_style_bold", fallback: "Bold"), style.bold, change { $0.bold.toggle() })
        let isTop = style.verticalAlignment.caseInsensitiveCompare("Top") == .orderedSame
        lines.value(
            "position", L10n.string("subtitle_position", fallback: "Position"),
            isTop ? L10n.string("subtitle_position_top", fallback: "Top") : L10n.string("subtitle_position_bottom", fallback: "Bottom"), change { $0.verticalAlignment = isTop ? "Bottom" : "Top" }
        )
        lines.value("second", L10n.string("player_secondary_subtitle_position", fallback: "Secondary Position"), shown.place.displayTitle) {
            let all = DualSubtitlePosition.allCases
            shown.setPlace(all[((all.firstIndex(of: shown.place) ?? 0) + 1) % all.count])
        }
        lines.colors("color", L10n.string("subtitle_style_text_color", fallback: "Text Color"), PlayerSettingsPanel.palette, style.textColorHex) { color in change { $0.textColorHex = color }() }
        lines.step("opacity", L10n.string("subtitle_style_text_opacity", fallback: "Text Opacity"), "\(style.textOpacity)%", down: change { $0.textOpacity = max($0.textOpacity - 5, 20) }, up: change { $0.textOpacity = min($0.textOpacity + 5, 100) })
        lines.toggle("outline", L10n.string("subtitle_style_outline", fallback: "Outline"), style.outlineEnabled, change { $0.outlineEnabled.toggle() })
        lines.step(
            "outline.width", L10n.string("subtitle_outline_width", fallback: "Outline Thickness"), "\(style.outlineWidth)pt", isOff: !style.outlineEnabled,
            down: change { $0.outlineWidth = max($0.outlineWidth - 1, 1) }, up: change { $0.outlineWidth = min($0.outlineWidth + 1, 6) }
        )
        lines.toggle("back", L10n.string("subtitle_background", fallback: "Background"), style.backgroundEnabled, change { $0.backgroundEnabled.toggle() })
        lines.colors("back.color", L10n.string("subtitle_background_color", fallback: "Background Color"), PlayerSettingsPanel.backgroundPalette, style.backgroundColorHex, isOff: !style.backgroundEnabled) { color in change { $0.backgroundColorHex = color }() }
        lines.step(
            "back.opacity", L10n.string("subtitle_background_opacity", fallback: "Background Opacity"), "\(style.backgroundOpacity)%", isOff: !style.backgroundEnabled,
            down: change { $0.backgroundOpacity = max($0.backgroundOpacity - 5, 10) }, up: change { $0.backgroundOpacity = min($0.backgroundOpacity + 5, 100) }
        )
        lines.toggle("shadow", L10n.string("subtitle_shadow", fallback: "Drop shadow"), style.hasShadow, change { $0.shadowEnabled = !$0.hasShadow })
        let shade = Int((style.resolvedShadowOpacity * 100).rounded()), sizes = SubtitleStyleDefaults.shadowSizeRange
        lines.step("shadow.opacity", L10n.string("subtitle_shadow_opacity", fallback: "Shadow opacity"), "\(shade)%", isOff: !style.hasShadow, down: change { $0.shadowOpacity = max(shade - 5, 0) }, up: change { $0.shadowOpacity = min(shade + 5, 100) })
        lines.step(
            "shadow.size", L10n.string("subtitle_shadow_size", fallback: "Shadow size"), "\(style.resolvedShadowSize)", isOff: !style.hasShadow,
            down: change { $0.shadowSize = max($0.resolvedShadowSize - 1, sizes.lowerBound) }, up: change { $0.shadowSize = min($0.resolvedShadowSize + 1, sizes.upperBound) }
        )
    }

    private func audio(_ lines: inout Lines, _ player: PlayerViewModel) {
        let chosen = player.audioTracks.first(where: \.isSelected).map(PhonePlayer.language)
        lines.row("audio", L10n.string("player_audio_tracks", fallback: "Audio Tracks"), chosen, icon: "waveform", leads: true) { [weak self] in self?.show(.menu(.audio, .init())) }
        lines.header(L10n.string("player_audio_adjustments", fallback: "Audio Adjustments"))
        if let other = player.externalAudioState.activeInfo {
            let now = Int((other.offsetSeconds * 1000).rounded()), most = ExternalAudioFormatting.maxOffsetMs
            lines.step(
                "other.offset", "Secondary Audio Offset", ExternalAudioFormatting.offsetLabel(seconds: other.offsetSeconds),
                down: now <= -most ? nil : { player.adjustExternalAudioOffsetMs(-50) }, up: now >= most ? nil : { player.adjustExternalAudioOffsetMs(50) }
            )
        }
        lines.step(
            "audio.delay", L10n.string("player_audio_delay", fallback: "Audio Delay"), String(format: "%.3fs", Double(player.audioDelayMs) / 1000), L10n.string("player_audio_delay_range", fallback: "Range: -3.00s to 3.00s"),
            down: player.audioDelayMs <= -3000 ? nil : { player.setAudioDelayMs(player.audioDelayMs - 50) }, up: player.audioDelayMs >= 3000 ? nil : { player.setAudioDelayMs(player.audioDelayMs + 50) }
        )
        let cannot = player.activeEngineKind == .aether, boost = player.audioAmplificationDb
        lines.step(
            "audio.boost", L10n.string("player_audio_amplification", fallback: "Amplification (PCM)"), "\(boost) dB",
            cannot ? L10n.string("player_unavailable_with_aether", fallback: "Unavailable with Aether") : L10n.string("player_amplification_range", fallback: "Range: 0 dB to 10 dB"),
            down: cannot || boost <= 0 ? nil : { player.setAudioAmplificationDb(boost - 1) }, up: cannot || boost >= 10 ? nil : { player.setAudioAmplificationDb(boost + 1) }
        )
        lines.toggle("audio.keep", L10n.string("player_persist_between_sessions", fallback: "Persist between sessions"), player.isAudioDelayPersistEnabled) { player.setAudioDelayPersistEnabled(!player.isAudioDelayPersistEnabled) }
        lines.toggle("audio.device", L10n.string("player_remember_audio_delay_per_device", fallback: "Remember per audio device"), player.isAudioDelayPerDeviceEnabled) {
            player.setAudioDelayPerDeviceEnabled(!player.isAudioDelayPerDeviceEnabled)
        }
    }

    private func speed(_ lines: inout Lines, _ player: PlayerViewModel) {
        if player.canMark {
            lines.header(L10n.string("player_options", fallback: "Options"))
            lines.row("mark", L10n.string("player_mark_by_hand", fallback: "Mark by Hand"), Self.markDetail(isFilm: player.isMarkingFilm), icon: "slider.horizontal.below.rectangle") { [weak self] in
                self?.show(nil)
                PhoneRemote.shared.video.marking.act("open", on: "", 0)
            }
        }
        lines.toggle("status", L10n.string("playback_show_loading_status", fallback: "Show loading status"), player.isShowLoadingStatusEnabled) { player.setShowLoadingStatusEnabled(!player.isShowLoadingStatusEnabled) }
        lines.toggle("previews", L10n.string("tvos_settings_seeking_preview", fallback: "Seeking Preview"), player.isSeekPreviewEnabled) { player.setSeekPreviewEnabled(!player.isSeekPreviewEnabled) }
        lines.toggle("debug", L10n.string("tvos_settings_playback_debug_overlay", fallback: "Playback Debug Overlay"), player.isPlaybackDebugEnabled) { player.togglePlaybackDebugHUD() }
        lines.header("Playback Speed")
        for speed in PlaybackSpeed.allCases { lines.row("speed.\(speed.rawValue)", speed.label, isOn: player.playbackSpeed == speed) { player.setSpeed(speed) } }
        lines.header("Seek Step")
        for seconds in PlayerSeekSettings.validSteps { lines.row("seek.\(seconds)", "\(seconds)s", isOn: player.seekStepSeconds == seconds) { player.setSeekStepSeconds(seconds) } }
    }
}
