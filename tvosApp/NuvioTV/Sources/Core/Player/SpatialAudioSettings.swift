import Foundation
import AetherEngine

/// TrueHD Atmos/DTS:X conversion (opt-in, tvOS 26+), read at load time so profile switches and
/// enabling it take effect on the next playback. Codec, sample-rate and route eligibility remain
/// engine decisions.
enum SpatialAudioSettings {
    static let defaultLayout: SpatialSpeakerLayout = .l916

    /// Off until the viewer turns it on, as docs/truehd-spatial-audio.md describes it.
    ///
    /// The render (object decode, a 16-channel bed, the APAC encode) runs on the engine's segment
    /// pump, the one thread that also demuxes and muxes the video. The engine measured a 4K Dolby
    /// Vision remux with TrueHD Atmos at 1.15-1.25x real time on an A15 Apple TV 4K with this on
    /// (AetherEngine `PumpRelaxationRateProbe`, AE#850). At that rate the forward buffer never
    /// fills, and every seek or network hiccup shows as a freeze however fast the link is. No
    /// current Apple TV is faster than the A15, so no device gets it by default.
    static let defaultEnabled = false

    static var isSupported: Bool {
        if #available(tvOS 26.0, *) { return true }
        return false
    }

    static func isEnabled(defaults: UserDefaults = ProfileSettings.current) -> Bool {
        defaults.object(forKey: SettingsKey.trueHDSpatialAudio) as? Bool ?? defaultEnabled
    }

    static func layout(defaults: UserDefaults = ProfileSettings.current) -> SpatialSpeakerLayout {
        defaults.string(forKey: SettingsKey.trueHDSpatialAudioLayout)
            .flatMap(SpatialSpeakerLayout.init(rawValue:)) ?? defaultLayout
    }

    static func rendering(
        defaults: UserDefaults = ProfileSettings.current,
        supportsAPAC: Bool = isSupported
    ) -> ObjectAudioRendering {
        guard supportsAPAC, isEnabled(defaults: defaults) else {
            return .off
        }
        return .render(layout(defaults: defaults))
    }
}
