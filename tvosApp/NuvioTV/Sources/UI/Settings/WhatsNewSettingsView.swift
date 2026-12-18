import SwiftUI

enum WhatsNewSettings {
    static let dismissedVersionKey = "nuvio.tv.settings.whatsNew.dismissedVersion"
    static let currentVersion = "3.5.8"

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
}

struct WhatsNewSettingsView: View {
    let accentColor: Color
    let onOpenCategory: (SettingsCategory) -> Void
    let onDismiss: () -> Void

    @AppStorage(SettingsKey.homeAddonCatalogsVisible) private var showsAddonCatalogs = true
    @AppStorage(SettingsKey.jellyfinLocalRowEnabled) private var showsJellyfinOnHome = true
    @AppStorage(SettingsKey.continueWatchingPerishAnimation) private var continueWatchingPerishAnimation = false

    @AppStorage(NuvioSeason.key, store: .standard) private var seasonalEffects = NuvioSeason.defaultEnabled
    @AppStorage(NuvioBranding.appIconKey, store: .standard) private var appIcon = NuvioAppIcon.classic.rawValue

    @AppStorage(SettingsKey.fastVODStart) private var fastVODStart = AetherPlaybackController.defaultFastVODStartEnabled
    @AppStorage(SettingsKey.hdmiBitstreamPassthrough) private var hdmiBitstreamPassthrough = "off"
    @AppStorage(SettingsKey.lowResUpscaling) private var lowResUpscaling = AetherPlaybackController.defaultUpscalingEnabled
    @AppStorage(SettingsKey.upscaleScaler) private var upscaleScaler = "smart"
    @AppStorage(SettingsKey.upscaleLanczosMode) private var upscaleLanczosMode = "off"
    @AppStorage(SettingsKey.progressiveDeinterlacing) private var progressiveDeinterlacing = AetherPlaybackController.defaultProgressiveDeinterlacingEnabled

    @AppStorage(SettingsKey.nativeIPTVEnabled) private var nativeIPTVEnabled = false

    private let hdmiBitstreamPassthroughModes = ["off", "compressed", "lossless"]
    private let ewaLanczosModes = ["off", "ewaLanczos", "ewaLanczosSharp", "ewaLanczos4Sharpest"]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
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
                        fallback: "Sends undecoded IEC 61937 bitstreams over HDMI when tvOS Continuous Audio Connection is off. Compressed covers AC-3, E-AC-3 Atmos, and DTS core (works via TV/eARC); Lossless adds TrueHD and DTS-HD MA for AVRs connected directly to Apple TV. Applies next playback."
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
                    action: { onOpenCategory(.integrations) }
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
}
