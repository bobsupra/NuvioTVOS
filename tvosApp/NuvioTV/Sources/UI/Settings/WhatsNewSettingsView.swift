import SwiftUI

enum WhatsNewSettings {
    static let dismissedVersionKey = "nuvio.tv.settings.whatsNew.dismissedVersion"
    static let currentVersion = "3.6.2"

    static func isDismissed(defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: dismissedVersionKey) == currentVersion
    }

    static func dismiss(defaults: UserDefaults = .standard) {
        defaults.set(currentVersion, forKey: dismissedVersionKey)
    }

    static func visibleCategories(isDismissed: Bool) -> [SettingsCategory] {
        isDismissed
            ? SettingsCategory.allCases.filter { $0 != .whatsNew }
            : SettingsCategory.allCases
    }

    static func visibleGroups(isDismissed: Bool) -> [SettingsPageGroup] {
        isDismissed
            ? SettingsPageGroup.allCases.filter { $0 != .whatsNew }
            : SettingsPageGroup.allCases
    }

    static func searchEntry(
        title: String,
        page: SettingsSearchPage? = nil,
        leaf: SettingsLeaf? = nil,
        in index: SettingsSearchIndex = .shared
    ) -> SettingsSearchEntry? {
        index.entries.first { entry in
            entry.title == title
                && (page.map { entry.pages.contains($0) } ?? true)
                && (leaf.map { entry.settingsLeaf == $0 } ?? true)
        }
    }
}

struct WhatsNewSettingsView: View {
    let accentColor: Color
    let onOpenSetting: (SettingsSearchEntry) -> Void
    let onOpenCategory: (SettingsCategory) -> Void
    let onDismiss: () -> Void

    @AppStorage(NuvioSeason.key, store: .standard) private var seasonalEffects = NuvioSeason.defaultEnabled
    @AppStorage(NuvioBranding.appIconKey, store: .standard) private var appIcon = NuvioAppIcon.classic.rawValue

    @AppStorage(SettingsKey.openingBySound) private var openingBySound = true
    @AppStorage(SettingsKey.showDownloadsTab) private var showDownloadsTab = true
    @AppStorage(SettingsKey.useDesktopSettingsLayout) private var useDesktopSettingsLayout = false
    @AppStorage(SettingsKey.catalogQualityBadges) private var catalogQualityBadges = false
    @AppStorage(SettingsKey.showLibraryPremieres) private var showLibraryPremieres = true
    @AppStorage(SubtitleStyleKey.shadowEnabled) private var shadowEnabled = SubtitleStyleDefaults.shadowEnabled
    @AppStorage(SettingsKey.nativeIPTVEnabled) private var nativeIPTVEnabled = false
    @AppStorage(SettingsKey.essentialModeEnabled) private var essentialModeEnabled = false
    @AppStorage(SettingsKey.stillWatchingPromptEnabled) private var stillWatchingPromptEnabled = false
    @AppStorage(SettingsKey.audioDelayPerDeviceEnabled) private var audioDelayPerDeviceEnabled = false
    @AppStorage(SettingsKey.subtitleAutoSync) private var subtitleAutoSync = false
    @AppStorage(SettingsKey.subtitleAutoSyncAudioFallback) private var subtitleAutoSyncAudioFallback = false
    @State private var usenetAutoFallback = UsenetSettings.autoFallback()
    @State private var showingPhoneSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup(
                title: L10n.string("tvos_settings_whats_new_362", fallback: "Just Added in 3.6.2"),
                subtitle: ""
            ) {
                SettingsActionRow(
                    title: L10n.string("phone_remote", fallback: "Phone Remote"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_phone_remote_subtitle",
                        fallback: "Use your phone as a remote with a lasting address, live loading progress, auto-opening typing, flick gestures, and links."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { openSetting(title: "phone_remote", leaf: .cd, fallback: .layout) }
                )
                .settingsEntryAnchor()

                SettingsActionRow(
                    title: L10n.string("tvos_layout_layout", fallback: "Layout"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_home_layout_subtitle",
                        fallback: "Choose TV App (full-screen hero above catalog rows), Desktop (scrolling slideshow hero), or Grid View hero from collections — plus desktop options tvOS can honor."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { openSetting(title: "tvos_layout_layout", leaf: .home, fallback: .layout) }
                )

                SettingsToggleRow(
                    title: L10n.string("tvos_layout_catalog_quality_badges", fallback: "Catalog Quality Badges"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_quality_badges_subtitle",
                        fallback: "Show 4K/HD and Blu-ray/Digital badges on posters and the hero strip when available. Search also adds a dedicated People filter for actors and directors."
                    ),
                    isOn: $catalogQualityBadges,
                    accentColor: accentColor
                )

                SettingsActionRow(
                    title: L10n.string("tvos_settings_card_depth_title", fallback: "Card Depth Effect"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_card_depth_subtitle",
                        fallback: "Subtle uses the Liquid Glass border; Balanced and Bold draw a brighter lit edge with fine-tuned glow, sheen, coverage, and per-surface toggles."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { openSetting(title: "tvos_settings_card_depth_title", leaf: .poster, fallback: .appearance) }
                )

                SettingsToggleRow(
                    title: L10n.string("layout_show_premieres_in_cw", fallback: "Show Premieres in Continue Watching"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_premieres_subtitle",
                        fallback: "Show the first episode of new Library series in Continue Watching for a week after release (and up to a week before with Show Unaired Next Up)."
                    ),
                    isOn: $showLibraryPremieres,
                    accentColor: accentColor
                )

                SettingsActionRow(
                    title: L10n.string("nav_downloads", fallback: "Downloads"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_downloads_362_subtitle",
                        fallback: "Download Usenet and P2P torrents (in parts while asleep) with a shared download speed limit and libtorrent 2.1.3 for quicker starts and seeks."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { openSetting(title: "tvos_settings_p2p_enabled_title", leaf: .pbP2p, fallback: .integrations) }
                )

                SettingsActionRow(
                    title: L10n.string("usenet_direct_title", fallback: "Usenet Direct"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_usenet_direct_subtitle",
                        fallback: "Install Usenet Direct with one press and inspect plugin search activity in the new Statistics window."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { openSetting(title: "usenet_direct_title", leaf: .usenet, fallback: .integrations) }
                )

                SettingsToggleRow(
                    title: L10n.string("subtitle_shadow", fallback: "Drop shadow"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_subtitle_shadow_subtitle",
                        fallback: "Separate subtitles from bright scenes with soft drop shadow opacity and size controls in Subtitle Style and the in-player settings panel."
                    ),
                    isOn: $shadowEnabled,
                    accentColor: accentColor
                )

                SettingsActionRow(
                    title: L10n.string("tvos_settings_whats_new_automatic_fixes_title", fallback: "Automatic Improvements"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_automatic_fixes_362_subtitle",
                        fallback: "Sound-based opening/ending recognition now in MPVKit too (with chapter snapping, next-episode prefetch, and cross-season fallback), faster launch, Home, Details & playback, and fixes across streams, sync, trailers, and voice search."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { onOpenCategory(.playback) }
                )
            }

            SettingsGroup(
                title: L10n.string("tvos_settings_whats_new_earlier_361", fallback: "Earlier in 3.6.1"),
                subtitle: ""
            ) {
                SettingsToggleRow(
                    title: L10n.string("tvos_settings_opening_by_sound", fallback: "Recognize Openings and Endings by Sound"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_openings_subtitle",
                        fallback: "On-device ShazamKit matching for 14,600+ anime songs and learned TV intros — Skip buttons fit every release with zero extra bandwidth (on by default, AetherEngine)."
                    ),
                    isOn: $openingBySound,
                    accentColor: accentColor
                )

                SettingsToggleRow(
                    title: L10n.string("nav_downloads", fallback: "Downloads"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_downloads_subtitle",
                        fallback: "Download movies and shows or record Live TV programs to this Apple TV or a NAS (WebDAV)."
                    ),
                    isOn: $showDownloadsTab,
                    accentColor: accentColor
                )

                SettingsActionRow(
                    title: L10n.string("tvos_settings_whats_new_voice_title", fallback: "Voice Search & Commands"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_voice_subtitle",
                        fallback: "Press and hold the remote's microphone button to search and run playback or navigation commands. Browse the full command list in Settings."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { openSetting(title: "tvos_voice", fallback: .layout) }
                )

                SettingsActionRow(
                    title: L10n.string("tvos_settings_addon_install_browser_title", fallback: "Install Add-on via Browser"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_browser_subtitle",
                        fallback: "Use the built-in browser to configure and install add-ons or open atvloadly directly on Apple TV."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { openSetting(title: "tvos_settings_addon_install_browser_title", leaf: .addons, fallback: .integrations) }
                )

                SettingsToggleRow(
                    title: L10n.string("settings_desktop_layout", fallback: "Desktop Settings Layout"),
                    subtitle: L10n.string(
                        "settings_desktop_layout_subtitle",
                        fallback: "Group Settings into You, Look, Media, Services, and System pages with section headings, like the desktop app. Kept on this Apple TV."
                    ),
                    isOn: $useDesktopSettingsLayout,
                    accentColor: accentColor
                )

                SettingsActionRow(
                    title: L10n.string("tvos_settings_whats_new_automatic_fixes_title", fallback: "Automatic Improvements"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_automatic_fixes_361_subtitle",
                        fallback: "TV App Home & Details polish (native scrolling, hero layout, airs badge & folder card picker), 7.1.4 default Atmos/DTS:X spatial layout, Trakt/Simkl credential sync, Home layout iCloud backup, hybrid disk cache & adaptive VOD buffering, and faster Calendar & XMLTV."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { onOpenCategory(.appearance) }
                )
            }

            SettingsGroup(
                title: L10n.string("tvos_settings_whats_new_earlier_359", fallback: "Earlier in 3.5.9"),
                subtitle: ""
            ) {
                SettingsToggleRow(
                    title: L10n.string("settings_essential_mode_title", fallback: "Essential Mode"),
                    subtitle: L10n.string(
                        "settings_essential_mode_subtitle",
                        fallback: "Hide advanced diagnostics and power-user settings for a simpler experience. You can switch back anytime in Account."
                    ),
                    isOn: $essentialModeEnabled,
                    accentColor: accentColor
                )

                SettingsActionRow(
                    title: L10n.string("settings_phone_setup_title", fallback: "Set Up From Phone (QR)"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_phone_setup_subtitle",
                        fallback: "Back up or restore settings JSON (no secrets), add Stremio add-ons, and edit Debrid Stream Templates with live preview from your phone."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { showingPhoneSetup = true }
                )

                SettingsToggleRow(
                    title: L10n.string("usenet_auto_fallback_title", fallback: "Automatic Usenet Fallback"),
                    subtitle: L10n.string(
                        "usenet_auto_fallback_subtitle",
                        fallback: "Try up to 5 following Usenet sources when an NZB fails during preparation or playback."
                    ),
                    isOn: Binding(
                        get: { usenetAutoFallback },
                        set: { value in
                            usenetAutoFallback = value
                            UsenetSettings.setAutoFallback(value)
                        }
                    ),
                    accentColor: accentColor
                )

                SettingsToggleRow(
                    title: L10n.string("tvos_settings_still_watching_prompt", fallback: "Still Watching Prompt"),
                    subtitle: L10n.string(
                        "tvos_settings_still_watching_prompt_subtitle",
                        fallback: "Pause after 3 consecutive auto-played episodes with a 60-second countdown."
                    ),
                    isOn: $stillWatchingPromptEnabled,
                    accentColor: accentColor
                )

                SettingsToggleRow(
                    title: L10n.string("player_remember_audio_delay_per_device", fallback: "Remember Audio Delay per Device"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_audio_delay_route_subtitle",
                        fallback: "Save separate audio delays for HDMI TV, AVR, AirPlay, and AirPods/Bluetooth outputs and switch automatically when the route changes."
                    ),
                    isOn: $audioDelayPerDeviceEnabled,
                    accentColor: accentColor
                )
            }
            .sheet(isPresented: $showingPhoneSetup) {
                PhoneSetupSheet(accentColor: accentColor)
                    .presentationBackground(.clear)
            }

            SettingsGroup(
                title: L10n.string("tvos_settings_whats_new_appearance", fallback: "Appearance & Branding"),
                subtitle: ""
            ) {
                SettingsToggleRow(
                    title: L10n.string("tvos_settings_seasonal_effects", fallback: "Seasonal Effects"),
                    subtitle: L10n.string(
                        "tvos_settings_seasonal_effects_subtitle",
                        fallback: "A Christmas hat on the Nuvio logo and light snow on Home, from 1 December to 6 January. Kept on this Apple TV."
                    ),
                    isOn: $seasonalEffects,
                    accentColor: accentColor
                )
                .onChange(of: seasonalEffects) { _, _ in NuvioBranding.applyIcon() }

                SettingsAppIconRow(
                    selection: $appIcon,
                    accentColor: accentColor,
                    title: L10n.string("tvos_settings_app_icon", fallback: "App Icon"),
                    subtitle: (NuvioAppIcon(rawValue: appIcon) ?? .classic).label
                )
                .onChange(of: appIcon) { _, _ in NuvioBranding.applyIcon() }
            }

            SettingsGroup(
                title: L10n.string("tvos_settings_whats_new_subtitles", fallback: "Subtitles"),
                subtitle: ""
            ) {
                SettingsToggleRow(
                    title: L10n.string("tvos_settings_subtitle_autosync", fallback: "Use AutoSubSync"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_subtitle_autosync_subtitle",
                        fallback: "Upgraded for MKV and MP4 with SDH/ASS filtering, split/merge group alignment, drift & cut detection, and parallel alternative matching (Aether & MPV)."
                    ),
                    isOn: $subtitleAutoSync,
                    accentColor: accentColor
                )

                SettingsToggleRow(
                    title: L10n.string("tvos_settings_subtitle_autosync_audio_fallback", fallback: "Sync by Audio Fallback"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_subtitle_audio_fallback_subtitle",
                        fallback: "When AutoSubSync can't match, listens with Silero VAD v5, locks early (~20 s), handles ±60 s & FPS drift, adds Ultra timing mode, and supports non-English audio with Apple Speech first and Cohere Nano fallback (AetherEngine only)."
                    ),
                    isOn: $subtitleAutoSyncAudioFallback,
                    accentColor: accentColor
                )
                .disabled(!subtitleAutoSync)
                .opacity(subtitleAutoSync ? 1 : 0.46)
            }

            SettingsGroup(
                title: L10n.string("tvos_settings_whats_new_more", fallback: "More to Explore"),
                subtitle: ""
            ) {
                SettingsToggleRow(
                    title: L10n.string("nav_live_tv", fallback: "Live TV"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_live_tv_361_subtitle",
                        fallback: "Show Live TV with TV recording and the expanded Sports Hub (Süper Lig, Saudi Pro League, Boxing, PDC Darts, TheSportsDB v2, match details, and customization)."
                    ),
                    isOn: $nativeIPTVEnabled,
                    accentColor: accentColor
                )
            }

            SettingsGroup(
                title: L10n.string("tvos_settings_whats_new_done_group", fallback: "All Done?"),
                subtitle: ""
            ) {
                SettingsActionRow(
                    title: L10n.string("tvos_settings_whats_new_remove_tab", fallback: "Remove What's New Tab"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_remove_tab_subtitle",
                        fallback: "Hide this tab from Settings when you're done exploring"
                    ),
                    value: "",
                    accentColor: accentColor,
                    action: onDismiss
                )
            }
        }
        .environment(\.isSettingsSearchTarget, false)
    }

    private func openSetting(
        title: String,
        page: SettingsSearchPage? = nil,
        leaf: SettingsLeaf? = nil,
        fallback: SettingsCategory
    ) {
        if let entry = WhatsNewSettings.searchEntry(title: title, page: page, leaf: leaf) {
            onOpenSetting(entry)
        } else {
            onOpenCategory(fallback)
        }
    }
}
