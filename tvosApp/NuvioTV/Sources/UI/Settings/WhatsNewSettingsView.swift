import SwiftUI

enum WhatsNewSettings {
    static let dismissedVersionKey = "nuvio.tv.settings.whatsNew.dismissedVersion"
    static let currentVersion = "3.5.9"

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
        in index: SettingsSearchIndex = .shared
    ) -> SettingsSearchEntry? {
        index.entries.first { entry in
            entry.title == title && (page.map { entry.pages.contains($0) } ?? true)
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
                title: L10n.string("tvos_settings_whats_new_latest", fallback: "Just Added"),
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
                .settingsEntryAnchor()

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

                SettingsActionRow(
                    title: L10n.string("tvos_settings_whats_new_automatic_fixes_title", fallback: "Automatic Improvements"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_automatic_fixes_subtitle",
                        fallback: "Direct episode-row landing from Calendar, Arabic/RTL subtitle guillemet & bracket repairs, and MDBList paused-row & server-skip handling."
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: { openSetting(title: "tvos_settings_subtitle_autosync", fallback: .playback) }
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
                        fallback: "When AutoSubSync can't match, listens with Silero VAD v5, locks early (~20 s), handles ±60 s & FPS drift, tests alternatives, and reuses Parakeet word-anchor or live English bridge (AetherEngine only)."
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
                        "tvos_settings_whats_new_live_tv_subtitle",
                        fallback: "Show Live TV with the expanded Sports Hub (Süper Lig, Saudi Pro League, Boxing, match details, and customization)"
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
    }

    private func openSetting(title: String, page: SettingsSearchPage? = nil, fallback: SettingsCategory) {
        if let entry = WhatsNewSettings.searchEntry(title: title, page: page) {
            onOpenSetting(entry)
        } else {
            onOpenCategory(fallback)
        }
    }
}
