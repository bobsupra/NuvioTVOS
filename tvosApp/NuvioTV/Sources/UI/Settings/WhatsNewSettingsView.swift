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

    @AppStorage(SettingsKey.homeAddonCatalogsVisible) private var showsAddonCatalogs = true
    @AppStorage(SettingsKey.jellyfinLocalRowEnabled) private var showsJellyfinOnHome = true
    @AppStorage(SettingsKey.continueWatchingPerishAnimation) private var continueWatchingPerishAnimation = false

    @AppStorage(NuvioSeason.key, store: .standard) private var seasonalEffects = NuvioSeason.defaultEnabled
    @AppStorage(NuvioBranding.appIconKey, store: .standard) private var appIcon = NuvioAppIcon.classic.rawValue

    @AppStorage(SettingsKey.fastVODStart) private var fastVODStart = AetherPlaybackController.defaultFastVODStartEnabled
    @AppStorage(SettingsKey.hdmiBitstreamPassthrough) private var hdmiBitstreamPassthrough = "off"
    @AppStorage(SettingsKey.hdmiBitstreamDTSHDHighBitRate) private var hdmiBitstreamDTSHDHighBitRate = false
    @AppStorage(SettingsKey.lowResUpscaling) private var lowResUpscaling = AetherPlaybackController.defaultUpscalingEnabled
    @AppStorage(SettingsKey.upscaleScaler) private var upscaleScaler = "smart"
    @AppStorage(SettingsKey.upscaleLanczosMode) private var upscaleLanczosMode = "off"
    @AppStorage(SettingsKey.progressiveDeinterlacing) private var progressiveDeinterlacing = AetherPlaybackController.defaultProgressiveDeinterlacingEnabled

    @AppStorage(SettingsKey.nativeIPTVEnabled) private var nativeIPTVEnabled = false
    @AppStorage(SettingsKey.essentialModeEnabled) private var essentialModeEnabled = false
    @AppStorage(SettingsKey.stillWatchingPromptEnabled) private var stillWatchingPromptEnabled = false
    @AppStorage(SettingsKey.audioDelayPerDeviceEnabled) private var audioDelayPerDeviceEnabled = false
    @AppStorage(SettingsKey.subtitleAutoSync) private var subtitleAutoSync = false
    @AppStorage(SettingsKey.subtitleAutoSyncAudioFallback) private var subtitleAutoSyncAudioFallback = false
    @State private var usenetAutoFallback = UsenetSettings.autoFallback()
    @State private var showingPhoneSetup = false

    private let hdmiBitstreamPassthroughModes = ["off", "compressed", "dtshd", "truehd", "lossless"]
    private let ewaLanczosModes = ["off", "ewaLanczos", "ewaLanczosSharp", "ewaLanczos4Sharpest"]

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
                        fallback: "Hide advanced diagnostics and power-user settings for a simpler experience. You can switch back anytime in Appearance."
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
                title: L10n.string("tvos_settings_whats_new_home_libraries", fallback: "Home & Libraries"),
                subtitle: ""
            ) {
                SettingsToggleRow(
                    title: L10n.string("home_addon_catalogs_visible", fallback: "Show Add-on Catalogs"),
                    subtitle: L10n.string(
                        "home_addon_catalogs_visible_subtitle",
                        fallback: "Show your add-ons' catalog rows on Home. When this is off, Home keeps Continue Watching, your media server libraries and your collections. Add-ons keep working for Search, Details and streams."
                    ),
                    isOn: $showsAddonCatalogs,
                    accentColor: accentColor
                )

                SettingsToggleRow(
                    title: L10n.string("jellyfin_show_on_home", fallback: "Show on Home"),
                    subtitle: L10n.string(
                        "jellyfin_show_on_home_subtitle",
                        fallback: "Show your Jellyfin and Emby libraries as rows on Home. Their streams keep working when this is off."
                    ),
                    isOn: $showsJellyfinOnHome,
                    accentColor: accentColor
                )

                SettingsToggleRow(
                    title: L10n.string("layout_dissolve_removed_cards", fallback: "Dissolve Removed Cards"),
                    subtitle: L10n.string(
                        "appearance_cw_perish_animation_subtitle",
                        fallback: "Dissolve a card into drifting particles when removing it from Continue Watching"
                    ),
                    isOn: $continueWatchingPerishAnimation,
                    accentColor: accentColor
                )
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
                title: L10n.string("tvos_settings_whats_new_playback", fallback: "Playback & Processing"),
                subtitle: ""
            ) {
                SettingsToggleRow(
                    title: L10n.string("tvos_settings_fast_vod_start", fallback: "Fast VOD Start & Seeking"),
                    subtitle: L10n.string(
                        "tvos_settings_fast_vod_start_subtitle",
                        fallback: "Starts and seeks remote movies and shows sooner using shorter segment cuts, prompt start once buffered faster than real time, larger MKV index prefetch, and bounded resume reads (AetherEngine only)."
                    ),
                    isOn: $fastVODStart,
                    accentColor: accentColor
                )

                SettingsOptionRow(
                    title: L10n.string(
                        "tvos_settings_hdmi_bitstream_passthrough",
                        fallback: "HDMI Bitstream Passthrough (Experimental)"
                    ),
                    subtitle: L10n.string(
                        "tvos_settings_hdmi_bitstream_passthrough_subtitle",
                        fallback: "Sends undecoded IEC 61937 bitstreams over HDMI. Turn off tvOS Continuous Audio Connection and Navigation Clicks (UI clicks mix into bitstreams as loud static). Compressed: AC-3, E-AC-3 Atmos, DTS core; DTS-HD + Compressed: adds 2-ch DTS-HD (for Q990C / Denon / Sony); TrueHD + Compressed: adds TrueHD (for Sonos); Lossless: adds TrueHD and DTS-HD. Applies next playback."
                    ),
                    selection: Binding(
                        get: {
                            hdmiBitstreamPassthroughModes.contains(hdmiBitstreamPassthrough)
                                ? hdmiBitstreamPassthrough
                                : "off"
                        },
                        set: { hdmiBitstreamPassthrough = $0 }
                    ),
                    options: hdmiBitstreamPassthroughModes,
                    accentColor: accentColor,
                    optionLabel: { mode in
                        switch mode {
                        case "compressed":
                            return L10n.string(
                                "tvos_settings_hdmi_bitstream_compressed",
                                fallback: "Compressed (AC-3 / E-AC-3 / DTS)"
                            )
                        case "dtshd":
                            return L10n.string(
                                "tvos_settings_hdmi_bitstream_dtshd",
                                fallback: "DTS-HD + Compressed (No TrueHD)"
                            )
                        case "truehd":
                            return L10n.string(
                                "tvos_settings_hdmi_bitstream_truehd",
                                fallback: "TrueHD + Compressed (No DTS-HD)"
                            )
                        case "lossless":
                            return L10n.string(
                                "tvos_settings_hdmi_bitstream_lossless",
                                fallback: "Lossless (+ TrueHD / DTS-HD)"
                            )
                        default:
                            return L10n.string("tvos_settings_upscale_off", fallback: "Off")
                        }
                    }
                )

                if hdmiBitstreamPassthrough == "lossless" {
                    SettingsToggleRow(
                        title: L10n.string(
                            "tvos_settings_hdmi_bitstream_dtshd_hbr",
                            fallback: "DTS-HD High Bit Rate (8-Channel)"
                        ),
                        subtitle: L10n.string(
                            "tvos_settings_hdmi_bitstream_dtshd_hbr_subtitle",
                            fallback: "Sends DTS-HD MA and DTS:X over 8-channel 192 kHz PCM (HDMI HBR) instead of stereo so high-bitrate DTS:X peaks fit whole. Helps Samsung Q990D/Q990F soundbars; plays as noise on Q990C, Sony, and Denon AVRs. Applies next playback."
                        ),
                        isOn: $hdmiBitstreamDTSHDHighBitRate,
                        accentColor: accentColor
                    )
                }

                let ewaLanczosAvailable = lowResUpscaling && upscaleScaler != "off" && upscaleScaler != "lineArt"
                SettingsOptionRow(
                    title: L10n.string("tvos_settings_upscale_ewa_lanczos", fallback: "EWA Lanczos Upscaling"),
                    subtitle: L10n.string(
                        "tvos_settings_upscale_ewa_lanczos_subtitle",
                        fallback: "Uses radial EWA Lanczos instead of standard Lanczos-3 when upscaling 720p or 1080p SDR video to 4K to smooth diagonal stair-stepping. Automatically falls back to standard Lanczos-3 if GPU time runs high. Applies next playback."
                    ),
                    selection: Binding(
                        get: {
                            guard ewaLanczosAvailable else { return "off" }
                            return ewaLanczosModes.contains(upscaleLanczosMode)
                                ? upscaleLanczosMode
                                : "off"
                        },
                        set: { upscaleLanczosMode = $0 }
                    ),
                    options: ewaLanczosModes,
                    accentColor: accentColor,
                    optionLabel: { mode in
                        switch mode {
                        case "ewaLanczos":
                            return L10n.string("tvos_settings_upscale_ewa_balanced", fallback: "Balanced (EWA Lanczos)")
                        case "ewaLanczosSharp":
                            return L10n.string("tvos_settings_upscale_ewa_sharp", fallback: "Sharp (EWA Sharp)")
                        case "ewaLanczos4Sharpest":
                            return L10n.string("tvos_settings_upscale_ewa_sharpest", fallback: "Sharpest (4-Tap)")
                        default:
                            return L10n.string("tvos_settings_upscale_ewa_off", fallback: "Off (Standard Lanczos-3)")
                        }
                    }
                )
                .disabled(!ewaLanczosAvailable)
                .opacity(ewaLanczosAvailable ? 1 : 0.46)

                SettingsToggleRow(
                    title: L10n.string(
                        "tvos_settings_progressive_deinterlacing",
                        fallback: "Progressive-Aware Deinterlacing"
                    ),
                    subtitle: L10n.string(
                        "tvos_settings_progressive_deinterlacing_subtitle",
                        fallback: "Weaves progressive frames carried inside 1080i or 480i interlaced streams to keep full vertical detail on A14+ Apple TVs, while still deinterlacing true motion. Applies next playback."
                    ),
                    isOn: $progressiveDeinterlacing,
                    accentColor: accentColor
                )
            }

            SettingsGroup(
                title: L10n.string("tvos_settings_whats_new_subtitles", fallback: "Subtitles"),
                subtitle: ""
            ) {
                GeneratedSubtitlesSettingsRow(accentColor: accentColor)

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

                SettingsActionRow(
                    title: L10n.string("tvos_settings_whats_new_ai_title", fallback: "AI/ML API Provider"),
                    subtitle: L10n.string(
                        "tvos_settings_whats_new_ai_subtitle",
                        fallback: "New provider option for Surprise Me and Settings Assistant"
                    ),
                    value: L10n.string("tvos_settings_open", fallback: "Open"),
                    accentColor: accentColor,
                    action: {
                        // Surprise Me is a page of its own here, not a sheet.
                        openSetting(title: "surprise_me_ai_provider", leaf: .surprise, fallback: .integrations)
                    }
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
