import Lottie
import SwiftUI
import UIKit
import os

private let brandingLog = Logger(subsystem: "com.pyksel.nuviotvos", category: "branding")

/// Settings > Look > Appearance > Styling > Nuvio Branding: the Nuvio look of
/// the Android TV and desktop apps, that is the launch banner, the sign-in
/// screen and the profile loading screen. Off by default, which keeps the
/// app's own look. App Icon, in the same section, is a choice of its own.
///
/// Both choices belong to this Apple TV, not to a profile or the account: the
/// sign-in screen shows before any profile exists, and the icon belongs to the
/// app. The keys live in the standard defaults, outside settings sync.
enum NuvioBranding {
    static let key = "nuvio.tv.device.nuvioBranding"
    /// The icon chosen under App Icon.
    static let appIconKey = "nuvio.tv.device.appIcon.v2"
    /// Where the icon was stored while App Icon depended on the switch.
    static let legacyAppIconKey = "nuvio.tv.device.appIcon"
    /// Alternate primary watermark icon wearing the Christmas hat in season.
    static let brandSeasonalIconName = "BrandIconSeasonal"
    /// Alternate primary watermark icon wearing the New Year party hat and fireworks.
    static let brandNewYearIconName = "BrandIconNewYear"

    /// App Icon used to work only while Nuvio Branding was on. The first launch without that
    /// rule keeps the icon that was showing: the app's own icon where the switch was off, the
    /// chosen Nuvio icon otherwise.
    static func migrateAppIconIfNeeded(defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: appIconKey) == nil else { return }
        let saved = defaults.string(forKey: legacyAppIconKey).flatMap(NuvioAppIcon.init(rawValue:))
        let icon: NuvioAppIcon = defaults.bool(forKey: key) ? (saved ?? .original) : .classic
        defaults.set(icon.rawValue, forKey: appIconKey)
    }

    /// Reads the switch as `@AppStorage` does, so a `-nuvio.tv.device.nuvioBranding YES`
    /// launch argument counts too.
    static var isOn: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static var appIcon: NuvioAppIcon {
        NuvioAppIcon(rawValue: UserDefaults.standard.string(forKey: appIconKey) ?? "") ?? .classic
    }

    static func wantedIconName(appIcon: NuvioAppIcon, seasonalHat: Bool, newYear: Bool = false) -> String? {
        if newYear { return appIcon.newYearHomeScreenIconName }
        return seasonalHat ? appIcon.seasonalHomeScreenIconName : appIcon.homeScreenIconName
    }

    /// Puts the Home Screen icon in line with the chosen icon and Seasonal Effects.
    /// tvOS shows its own notice when the icon changes.
    @MainActor
    static func applyIcon(date: Date = Date()) {
        let app = UIApplication.shared
        guard app.supportsAlternateIcons else { return }
        let enabled = NuvioSeason.isEnabled()
        let newYear = NuvioSeason.showsNewYear(enabled: enabled, date: date)
        let seasonalHat = NuvioSeason.showsHat(enabled: enabled, date: date)
        let wanted = wantedIconName(appIcon: appIcon, seasonalHat: seasonalHat, newYear: newYear)
        guard app.alternateIconName != wanted else { return }
        app.setAlternateIconName(wanted) { error in
            if let error {
                brandingLog.error("App icon change failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/// The app icons: the six the desktop app offers, Liquid Glass, and the app's
/// own icon. The first seven are alternate icons; the app's own stays the
/// primary one.
enum NuvioAppIcon: String, CaseIterable, Identifiable {
    case original
    case arcticBlue = "arctic_blue"
    case emerald
    case roseGold = "rose_gold"
    case copper
    case graphite
    case liquidGlass = "liquid_glass"
    /// The app's own icon, last in the picker: the one icon that is not a Nuvio mark.
    case classic

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: return L10n.string("tvos_app_icon_original", fallback: "Original")
        case .arcticBlue: return L10n.string("tvos_app_icon_arctic_blue", fallback: "Arctic Blue")
        case .emerald: return L10n.string("tvos_app_icon_emerald", fallback: "Emerald")
        case .roseGold: return L10n.string("tvos_app_icon_rose_gold", fallback: "Rose Gold")
        case .copper: return L10n.string("tvos_app_icon_copper", fallback: "Copper")
        case .graphite: return L10n.string("tvos_app_icon_graphite", fallback: "Graphite")
        case .liquidGlass: return L10n.string("tvos_app_icon_liquid_glass", fallback: "Liquid Glass")
        case .classic: return "NuvioTVOS"
        }
    }

    private var assetSuffix: String {
        switch self {
        case .original: return "Original"
        case .arcticBlue: return "ArcticBlue"
        case .emerald: return "Emerald"
        case .roseGold: return "RoseGold"
        case .copper: return "Copper"
        case .graphite: return "Graphite"
        case .liquidGlass: return "LiquidGlass"
        case .classic: return "Classic"
        }
    }

    /// The icon's name in the asset catalog. Project.swift lists every name in
    /// `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`.
    var alternateIconName: String { "NuvioIcon\(assetSuffix)" }

    /// What `setAlternateIconName` takes for this icon: nil for the app's own, the primary icon.
    var homeScreenIconName: String? { self == .classic ? nil : alternateIconName }

    /// What `setAlternateIconName` takes while Seasonal Effects wears the hat.
    var seasonalHomeScreenIconName: String {
        self == .classic ? NuvioBranding.brandSeasonalIconName : "\(alternateIconName)Seasonal"
    }

    /// What `setAlternateIconName` takes while Seasonal Effects shows the New Year icon (30 Dec – 2 Jan).
    var newYearHomeScreenIconName: String {
        self == .classic ? NuvioBranding.brandNewYearIconName : "\(alternateIconName)NewYear"
    }

    var previewImageName: String { "NuvioIconPreview\(assetSuffix)" }
}

/// What the launch splash waits for. The app sets `appIsPreparing` while it covers Home to
/// prepare the first profile; the splash stays up over that cover and fades once it has
/// lifted, so nothing else is seen between the launch animation and Home, the profile
/// picker or the sign-in screen.
@MainActor @Observable
final class LaunchSplashGate {
    static let shared = LaunchSplashGate()
    var appIsPreparing = false

    /// The splash never stays longer than this, whatever the app is doing.
    nonisolated static let longestStay: Duration = .seconds(6)
    /// After the app's own cover has lifted, the splash waits for that cover's fade to end.
    nonisolated static let settleAfterCover: Duration = .milliseconds(300)

    /// The splash goes once its own time is up and the app is not preparing a profile, or when
    /// it has stayed its longest.
    nonisolated static func splashShouldLeave(elapsed: Duration, hold: Duration, appIsPreparing: Bool) -> Bool {
        if elapsed >= longestStay { return true }
        return elapsed >= hold && !appIsPreparing
    }
}

/// The splash over the app's first second. It stands in for the launch
/// screen, which tvOS fixes at build time and so can't follow the Nuvio
/// Branding switch or the icon. The launch screen itself shows only the
/// splash background colour.
///
/// It plays the launch animation of Nuvio's other apps
/// (`NuvioLaunchAnimation.json`, 1.2 s): the play symbol forms and the
/// name is drawn in, with the symbol in the chosen icon's colours. With
/// Nuvio Branding off, which shows the app's own wordmark, only the name is
/// drawn in, on the app's own splash background. It plays once for this
/// launch: the overlay is made with the app's window and is gone after it.
/// With Reduce Motion on, or if the file can't be read, the still banner
/// or the still wordmark shows instead.
struct LaunchSplashOverlay: View {
    /// What the splash shows.
    enum Kind: Equatable {
        /// The whole animation, with the play symbol.
        case logoAnimation
        /// The name being drawn, with Nuvio Branding off.
        case wordmarkAnimation
        /// The still banner, where `logoAnimation` can't play.
        case banner
        /// The app's own still wordmark, where `wordmarkAnimation` can't play.
        case wordmark
    }

    /// The name alone goes with Nuvio Branding off, which has always shown the app's own
    /// wordmark. With it on, the logo has the play symbol.
    static func kind(nuvioBranding: Bool, reduceMotion: Bool, hasAnimation: Bool) -> Kind {
        let nameOnly = !nuvioBranding
        if reduceMotion || !hasAnimation { return nameOnly ? .wordmark : .banner }
        return nameOnly ? .wordmarkAnimation : .logoAnimation
    }

    /// How long the splash stays before it fades. The whole animation is 1.2 s and holds its
    /// last frame for a moment. The name alone is drawn in 0.7 s, inside the 1.2 s the still
    /// splash was always held.
    static func holdSeconds(_ kind: Kind) -> Double {
        kind == .logoAnimation ? 1.5 : 1.2
    }

    /// The layers of the animation that draw the name.
    static let wordmarkLayerNames: Set<String> = ["N", "U", "V", "I", "O"]
    /// The name's first letter appears at this frame of the animation's 72.
    static let wordmarkFirstFrame: CGFloat = 30
    static let lastFrame: CGFloat = 72

    /// The animation with only the layers that draw the name, and the seasonal hat / fireworks
    /// when present (`NuvioSeason.animationDataWithHat` / `animationDataWithNewYear`).
    static func wordmarkAnimationData(from data: Data) -> Data? {
        guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let layers = json["layers"] as? [[String: Any]] else { return nil }
        let kept = layers.filter {
            let name = $0["nm"] as? String ?? ""
            return wordmarkLayerNames.contains(name)
                || name == NuvioSeason.hatLayerName
                || name == NuvioSeason.fireworksLayerName
        }
        guard kept.filter({ wordmarkLayerNames.contains($0["nm"] as? String ?? "") }).count
            == wordmarkLayerNames.count else { return nil }
        json["layers"] = kept
        return try? JSONSerialization.data(withJSONObject: json)
    }

    @State private var visible = true
    @State private var hasAppliedLaunchIcon = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    /// Read once: the splash belongs to this launch.
    private let nuvioBranding = NuvioBranding.isOn
    private let icon = NuvioBranding.appIcon
    private let seasonalAccessory = NuvioSeason.accessory(
        enabled: NuvioSeason.isEnabled(),
        date: Date()
    )

    private static let banner: UIImage? = {
        guard let path = Bundle.main.path(forResource: "NuvioLaunchBanner", ofType: "png") else { return nil }
        return UIImage(contentsOfFile: path)
    }()

    private static let animationData: Data? = {
        guard let path = Bundle.main.path(forResource: "NuvioLaunchAnimation", ofType: "json") else { return nil }
        return try? Data(contentsOf: URL(fileURLWithPath: path))
    }()

    /// The colours of an icon's symbol for the animation's five gradient layers, first stop
    /// and last, sampled from the icon's own artwork. Nil for Original, which is the
    /// animation's own colours.
    static func symbolColours(for icon: NuvioAppIcon) -> [String: (UInt32, UInt32)]? {
        switch icon {
        case .original, .liquidGlass, .classic:
            return nil
        case .arcticBlue:
            return [
                "Aqua": (0x43DAFE, 0x4BE3FF), "Iris": (0x3769D3, 0x4D63F3), "Indigo": (0x2BA0E5, 0x3769D3),
                "Upper fold": (0x32AEEF, 0x37CBF5), "Lower fold": (0x3476D4, 0x4567F3),
            ]
        case .emerald:
            return [
                "Aqua": (0x69EC7F, 0x7AF88B), "Iris": (0x1CB371, 0x14CA99), "Indigo": (0x37CD65, 0x1CB371),
                "Upper fold": (0x41D86C, 0x5AE273), "Lower fold": (0x24B66B, 0x14CC90),
            ]
        case .roseGold:
            return [
                "Aqua": (0xD858FD, 0xCC5BFF), "Iris": (0xD3677B, 0xFF9B7D), "Indigo": (0xE054CB, 0xD3677B),
                "Upper fold": (0xEB59DD, 0xD850F3), "Lower fold": (0xCE678F, 0xFF887A),
            ]
        case .copper:
            return [
                "Aqua": (0xCC5A40, 0xD25E47), "Iris": (0xC58247, 0xF1B561), "Indigo": (0xC35E36, 0xC58247),
                "Upper fold": (0xCA603A, 0xC75538), "Lower fold": (0xC27844, 0xEDAA59),
            ]
        case .graphite:
            return [
                "Aqua": (0xF0F0F0, 0xFEFEFE), "Iris": (0x969696, 0x939393), "Indigo": (0xC6C6C6, 0x969696),
                "Upper fold": (0xD1D1D1, 0xE4E4E4), "Lower fold": (0xA2A2A2, 0x9C9C9C),
            ]
        }
    }

    /// The animation with its symbol in `colours`: each named layer's gradient runs from the
    /// first colour to the second, at the stops the layer already has.
    static func recolouredAnimationData(from data: Data, colours: [String: (UInt32, UInt32)]) -> Data? {
        guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let layers = json["layers"] as? [[String: Any]] else { return nil }

        func channels(_ hex: UInt32) -> [Double] {
            [Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255]
        }
        func stops(_ values: [Any], count: Int, from: [Double], to: [Double]) -> [Any] {
            var values = values
            guard count > 0, values.count >= count * 4 else { return values }
            for index in 0..<count {
                let t = count == 1 ? 0 : Double(index) / Double(count - 1)
                for channel in 0..<3 {
                    values[index * 4 + 1 + channel] = from[channel] + (to[channel] - from[channel]) * t
                }
            }
            return values
        }
        func recoloured(_ shapes: [[String: Any]], from: [Double], to: [Double]) -> [[String: Any]] {
            shapes.map { shape in
                var shape = shape
                if let items = shape["it"] as? [[String: Any]] {
                    shape["it"] = recoloured(items, from: from, to: to)
                }
                guard shape["ty"] as? String == "gf",
                      var gradient = shape["g"] as? [String: Any],
                      let count = gradient["p"] as? Int,
                      var colours = gradient["k"] as? [String: Any] else { return shape }
                if let values = colours["k"] as? [Double] {
                    colours["k"] = stops(values, count: count, from: from, to: to)
                } else if let keyframes = colours["k"] as? [[String: Any]] {
                    colours["k"] = keyframes.map { keyframe in
                        var keyframe = keyframe
                        if let values = keyframe["s"] as? [Any] {
                            keyframe["s"] = stops(values, count: count, from: from, to: to)
                        }
                        return keyframe
                    }
                } else if let values = colours["k"] as? [Any] {
                    colours["k"] = stops(values, count: count, from: from, to: to)
                }
                gradient["k"] = colours
                shape["g"] = gradient
                return shape
            }
        }

        json["layers"] = layers.map { layer in
            guard let name = layer["nm"] as? String, let pair = colours[name],
                  let shapes = layer["shapes"] as? [[String: Any]] else { return layer }
            var layer = layer
            layer["shapes"] = recoloured(shapes, from: channels(pair.0), to: channels(pair.1))
            return layer
        }
        return try? JSONSerialization.data(withJSONObject: json)
    }

    /// The animation's data, with the seasonal hat or New Year party hat + fireworks when worn.
    private static func animationData(
        accessory: NuvioSeason.Accessory,
        icon: NuvioAppIcon,
        nameOnly: Bool
    ) -> Data? {
        guard let data = animationData else { return nil }
        switch accessory {
        case .none:
            return data
        case .christmasHat:
            return NuvioSeason.animationDataWithHat(from: data) ?? data
        case .newYearPartyHat:
            return NuvioSeason.animationDataWithNewYear(
                from: data,
                accentRGB: NuvioSeason.newYearAccentRGB(for: icon),
                nameOnly: nameOnly
            ) ?? data
        }
    }

    /// The whole animation with the symbol in the chosen icon's colours.
    private static func logoAnimation(for icon: NuvioAppIcon, accessory: NuvioSeason.Accessory) -> LottieAnimation? {
        let key = "\(icon.rawValue)|\(accessory.rawValue)"
        if let cached = animations[key] { return cached }
        guard let data = animationData(accessory: accessory, icon: icon, nameOnly: false) else { return nil }
        let coloured = symbolColours(for: icon).flatMap { recolouredAnimationData(from: data, colours: $0) } ?? data
        let animation = try? LottieAnimation.from(data: coloured)
        animations[key] = animation
        return animation
    }

    /// The name alone.
    private static func wordmarkAnimation(for icon: NuvioAppIcon, accessory: NuvioSeason.Accessory) -> LottieAnimation? {
        let key = "wordmark|\(icon.rawValue)|\(accessory.rawValue)"
        if let cached = animations[key] { return cached }
        let animation = animationData(accessory: accessory, icon: icon, nameOnly: true)
            .flatMap(wordmarkAnimationData(from:))
            .flatMap { try? LottieAnimation.from(data: $0) }
        animations[key] = animation
        return animation
    }

    @MainActor private static var animations: [String: LottieAnimation] = [:]

    /// Whether Lottie can read this animation data.
    static func canPlay(_ data: Data) -> Bool {
        (try? LottieAnimation.from(data: data)) != nil
    }

    private var kind: Kind {
        let nameOnly = !nuvioBranding
        return Self.kind(
            nuvioBranding: nuvioBranding,
            reduceMotion: reduceMotion,
            hasAnimation: (nameOnly
                ? Self.wordmarkAnimation(for: icon, accessory: seasonalAccessory)
                : Self.logoAnimation(for: icon, accessory: seasonalAccessory)) != nil
        )
    }

    /// The banner's background without its logo: its dark blue, with its violet glow rising
    /// from the bottom edge.
    private static let animationBackground = RadialGradient(
        colors: [
            Color(red: 49 / 255, green: 30 / 255, blue: 79 / 255),
            Color(red: 14 / 255, green: 16 / 255, blue: 31 / 255),
        ],
        center: .bottom,
        startRadius: 0,
        endRadius: 1000
    )

    /// The side of the animation's square canvas on screen, so its finished logo and name are
    /// the size of the banner's.
    private static let animationSide: CGFloat = 1540
    /// The banner's logo sits a little above the middle of the screen.
    private static let animationOffsetY: CGFloat = -18
    /// The canvas for the name alone, so the finished name is the size of the app's own still
    /// wordmark, about 570 points wide.
    private static let wordmarkSide: CGFloat = 1237
    /// In the animation the name sits to the right of the symbol. Alone, it is moved back to
    /// the middle of the screen.
    private static let wordmarkOffsetX: CGFloat = -151

    var body: some View {
        Group {
            if visible {
                Group {
                switch kind {
                case .logoAnimation:
                    ZStack {
                        Self.animationBackground
                        // The seasonal hat/party hat and fireworks, when worn, are part of the animation.
                        LottieView(animation: Self.logoAnimation(for: icon, accessory: seasonalAccessory))
                            .resizable()
                            .playing(loopMode: .playOnce)
                            .frame(width: Self.animationSide, height: Self.animationSide)
                            .offset(y: Self.animationOffsetY)
                    }
                case .wordmarkAnimation:
                    ZStack {
                        Color("SplashScreenBackground")
                        LottieView(animation: Self.wordmarkAnimation(for: icon, accessory: seasonalAccessory))
                            .resizable()
                            .playing(.fromFrame(Self.wordmarkFirstFrame, toFrame: Self.lastFrame, loopMode: .playOnce))
                            .frame(width: Self.wordmarkSide, height: Self.wordmarkSide)
                            .offset(x: Self.wordmarkOffsetX)
                    }
                case .banner:
                    if let banner = Self.banner {
                        Image(uiImage: banner)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .overlay {
                                if seasonalAccessory == .christmasHat {
                                    StillChristmasHat()
                                } else if seasonalAccessory == .newYearPartyHat {
                                    NewYearFireworksBackdrop(accentRGB: NuvioSeason.newYearAccentRGB(for: icon), nameOnly: false)
                                    StillNewYearPartyHat()
                                }
                            }
                    }
                case .wordmark:
                    // The app's own launch screen: the wordmark fitted to
                    // the screen on the splash background.
                    ZStack {
                        Color("SplashScreenBackground")
                        if seasonalAccessory == .newYearPartyHat {
                            NewYearFireworksBackdrop(accentRGB: NuvioSeason.newYearAccentRGB(for: icon), nameOnly: true)
                        }
                        Image("SplashScreenLegacy")
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .overlay {
                                if seasonalAccessory == .christmasHat {
                                    StillChristmasHat(nameOnly: true)
                                } else if seasonalAccessory == .newYearPartyHat {
                                    StillNewYearPartyHat(nameOnly: true)
                                }
                            }
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
            .task {
                let clock = ContinuousClock()
                let start = clock.now
                let hold = Duration.seconds(Self.holdSeconds(kind))
                var waitedForApp = false
                while !LaunchSplashGate.splashShouldLeave(
                    elapsed: clock.now - start,
                    hold: hold,
                    appIsPreparing: LaunchSplashGate.shared.appIsPreparing
                ) {
                    if clock.now - start >= hold { waitedForApp = true }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if waitedForApp { try? await Task.sleep(for: LaunchSplashGate.settleAfterCover) }
                withAnimation(.easeOut(duration: 0.35)) { visible = false }
                try? await Task.sleep(for: .milliseconds(400))
                hasAppliedLaunchIcon = true
                NuvioBranding.applyIcon()
            }
        }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, hasAppliedLaunchIcon {
                NuvioBranding.applyIcon()
            }
        }
    }
}

enum NuvioSeason {
    static let key = "nuvio.tv.device.seasonalEffects"
    static let defaultEnabled = true

    /// Reads the switch like `@AppStorage(wrappedValue: defaultEnabled)`: on until turned off,
    /// while still honouring `-nuvio.tv.device.seasonalEffects NO`.
    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: key) != nil else { return defaultEnabled }
        return defaults.bool(forKey: key)
    }

    static func isChristmas(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day], from: date)
        return parts.month == 12 || (parts.month == 1 && (parts.day ?? 31) <= 6)
    }

    /// New Year Home Screen icon window: 30 December through 2 January inclusive, local time.
    static func isNewYear(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day], from: date)
        guard let month = parts.month, let day = parts.day else { return false }
        return (month == 12 && day >= 30) || (month == 1 && day <= 2)
    }

    /// What seasonal accessory the logo, launch splash, and wordmarks wear.
    enum Accessory: String, Equatable {
        case none
        case christmasHat
        case newYearPartyHat
    }

    static func accessory(
        enabled: Bool,
        date: Date,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> Accessory {
        guard enabled else { return .none }
        if isNewYear(date, timeZone: timeZone) { return .newYearPartyHat }
        if isChristmas(date, timeZone: timeZone) { return .christmasHat }
        return .none
    }

    /// Secondary starburst firework accent matching each chosen app icon.
    static func newYearAccentRGB(for icon: NuvioAppIcon) -> [Double] {
        switch icon {
        case .original: return [0.44, 0.89, 1.00]
        case .arcticBlue: return [0.47, 0.82, 1.00]
        case .emerald: return [0.42, 0.94, 0.63]
        case .roseGold: return [1.00, 0.62, 0.78]
        case .copper: return [1.00, 0.69, 0.42]
        case .graphite: return [0.86, 0.89, 0.93]
        case .liquidGlass: return [0.55, 0.87, 1.00]
        case .classic: return [1.00, 0.91, 0.71]
        }
    }

    /// The animation's frame at which the name's "n" is drawn, in both the whole animation and
    /// the name alone, which plays the same frames from 30. The hat fades in from here.
    static let hatFirstFrame: CGFloat = 51
    /// The hat's fade in, in frames: 0.2 s at the animation's 60 frames a second.
    static let hatFadeFrames: CGFloat = 12
    static let hatLayerName = "Seasonal hat"
    static let fireworksLayerName = "Seasonal fireworks"

    /// A still wordmark image, in its own units, and the hat on its "n".
    struct WordmarkHat: Equatable {
        let imageSize: CGSize
        /// The box of the "n" in the image.
        let letter: CGRect
        let center: CGPoint
        let scale: CGFloat

        /// NuvioWordmark, the symbol and the name, shown with Nuvio Branding on. Its "n" is the
        /// animation's "N" glyph at the same size, so the hat sits where the hat layer does.
        static let nuvio = WordmarkHat(
            imageSize: CGSize(width: 1085, height: 344),
            letter: CGRect(x: 380, y: 96, width: 135, height: 124),
            center: CGPoint(x: 438, y: 63),
            scale: 0.758
        )
        /// BrandWordmark, the name alone, shown on the sign-in screen with Nuvio Branding off.
        static let brand = WordmarkHat(
            imageSize: CGSize(width: 278, height: 66),
            letter: CGRect(x: 3, y: 6, width: 51, height: 52),
            center: CGPoint(x: 24.9, y: -7.5),
            scale: 0.2855
        )
    }

    /// The hat's centre and scale on the wordmark drawn to fit `size`, as `scaledToFit` draws it.
    static func wordmarkHatPlacement(_ hat: WordmarkHat = .nuvio, in size: CGSize) -> (center: CGPoint, scale: CGFloat) {
        let image = hat.imageSize
        let fit = min(size.width / image.width, size.height / image.height)
        let left = (size.width - image.width * fit) / 2
        let top = (size.height - image.height * fit) / 2
        return (CGPoint(x: left + hat.center.x * fit, y: top + hat.center.y * fit), hat.scale * fit)
    }

    /// The Nuvio logo wears the Christmas hat in season outside the New Year window.
    static func showsHat(enabled: Bool, date: Date) -> Bool {
        accessory(enabled: enabled, date: date) == .christmasHat
    }

    /// The Home Screen icon, launch splash, and wordmarks switch to the New Year edition
    /// from 30 Dec to 2 Jan when Seasonal Effects is on.
    static func showsNewYear(enabled: Bool, date: Date) -> Bool {
        accessory(enabled: enabled, date: date) == .newYearPartyHat
    }

    /// The launch animation with the hat added as a layer of the "N", from `hatFirstFrame`.
    ///
    /// The hat is part of the animation, so Core Animation draws it with the letters, in step
    /// with them, while the app's main thread builds Home. Drawn over the animation by SwiftUI,
    /// it had to wait for the main thread and on the Apple TV could miss the splash altogether.
    /// As a child of the "N" it moves and scales with the letter, in the whole animation and in
    /// the name alone. The file itself is not changed: the hat is added to this launch's copy.
    static func animationDataWithHat(from data: Data) -> Data? {
        guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var layers = json["layers"] as? [[String: Any]],
              let n = layers.first(where: { $0["nm"] as? String == "N" }),
              let nIndex = n["ind"] as? Int else { return nil }
        let nextIndex = (layers.compactMap { $0["ind"] as? Int }.max() ?? 0) + 1
        let lastFrame = (json["op"] as? Double) ?? 72
        // On top of the letters.
        layers.insert(hatLayer(index: nextIndex, parent: nIndex, lastFrame: lastFrame), at: 0)
        json["layers"] = layers
        return try? JSONSerialization.data(withJSONObject: json)
    }

    /// The hat as a Lottie shape layer: a red cap with a white brim and pom-pom, drawn in a
    /// 234 by 150 box, turned 13° and set on the "n". Its place is in the "N" layer's own
    /// coordinates, where the letter ends centred at the canvas' middle.
    private static func hatLayer(index: Int, parent: Int, lastFrame: Double) -> [String: Any] {
        func value(_ v: Any) -> [String: Any] { ["a": 0, "k": v] }
        func group(_ name: String, _ items: [[String: Any]]) -> [String: Any] {
            let transform: [String: Any] = [
                "ty": "tr", "p": value([0, 0]), "a": value([0, 0]), "s": value([100, 100]),
                "r": value(0), "o": value(100), "sk": value(0), "sa": value(0),
            ]
            return ["ty": "gr", "nm": name, "it": items + [transform]]
        }
        let white: [String: Any] = ["ty": "fl", "c": value([1, 1, 1, 1]), "o": value(100), "r": 1]
        // The cap: two curves from the brim's left end to the pom-pom and back to the brim.
        let cap: [String: Any] = [
            "ty": "sh",
            "ks": value([
                "c": true,
                "v": [[38, 112], [212, 106], [157, 74], [177, 120]],
                "i": [[0, 0], [-50.67, -126.67], [17.33, 0.67], [0, 0]],
                "o": [[65.33, -130.67], [-19.33, -20.67], [0, 0], [0, 0]],
            ] as [String: Any]),
        ]
        let capFill: [String: Any] = [
            "ty": "gf", "o": value(100), "r": 1, "t": 1,
            "s": value([65, 35]), "e": value([145, 129]),
            "g": ["p": 2, "k": value([0, 1, 0, 0, 1, 0.65, 0.02, 0.08])] as [String: Any],
        ]
        let brim: [String: Any] = ["ty": "rc", "d": 1, "p": value([107, 120.5]), "s": value([168, 45]), "r": value(22)]
        let pomPom: [String: Any] = ["ty": "el", "d": 1, "p": value([210, 108]), "s": value([44, 44])]
        let fadeIn: [String: Any] = [
            "a": 1,
            "k": [
                ["t": Double(hatFirstFrame), "s": [0], "o": ["x": [0.42], "y": [0]], "i": ["x": [1], "y": [1]]],
                ["t": Double(hatFirstFrame + hatFadeFrames), "s": [100]],
            ],
        ]
        return [
            "ddd": 0, "ind": index, "ty": 4, "nm": hatLayerName, "parent": parent, "sr": 1, "ao": 0,
            "ip": Double(hatFirstFrame), "op": lastFrame, "st": 0, "bm": 0,
            "ks": [
                "o": fadeIn,
                "r": value(-13),
                "p": value([-104, -109, 0]),
                "a": value([117, 75, 0]),
                "s": value([75.8, 75.8, 100]),
            ] as [String: Any],
            // Drawn top to bottom: the pom-pom over the brim over the cap.
            "shapes": [
                group("Pom-pom", [pomPom, white]),
                group("Brim", [brim, white]),
                group("Cap", [cap, capFill]),
            ],
        ]
    }

    /// The launch animation with the New Year midnight-and-gold party hat on top of the "N"
    /// and two popping starburst fireworks behind the logo, both parented to "N".
    static func animationDataWithNewYear(
        from data: Data,
        accentRGB: [Double] = [0.44, 0.89, 1.00],
        nameOnly: Bool = false
    ) -> Data? {
        guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var layers = json["layers"] as? [[String: Any]],
              let n = layers.first(where: { $0["nm"] as? String == "N" }),
              let nIndex = n["ind"] as? Int else { return nil }
        let baseIndex = (layers.compactMap { $0["ind"] as? Int }.max() ?? 0) + 1
        let lastFrame = (json["op"] as? Double) ?? 72
        // Party hat on top of the letters; fireworks behind everything.
        layers.insert(newYearPartyHatLayer(index: baseIndex, parent: nIndex, lastFrame: lastFrame), at: 0)
        layers.append(newYearFireworksLayer(
            index: baseIndex + 1,
            parent: nIndex,
            lastFrame: lastFrame,
            accentRGB: accentRGB,
            nameOnly: nameOnly
        ))
        json["layers"] = layers
        return try? JSONSerialization.data(withJSONObject: json)
    }

    private static func newYearPartyHatLayer(index: Int, parent: Int, lastFrame: Double) -> [String: Any] {
        func value(_ v: Any) -> [String: Any] { ["a": 0, "k": v] }
        func group(_ name: String, _ items: [[String: Any]]) -> [String: Any] {
            let transform: [String: Any] = [
                "ty": "tr", "p": value([0, 0]), "a": value([0, 0]), "s": value([100, 100]),
                "r": value(0), "o": value(100), "sk": value(0), "sa": value(0),
            ]
            return ["ty": "gr", "nm": name, "it": items + [transform]]
        }
        func sparklePath(cx: Double, cy: Double, size: Double) -> [String: Any] {
            let inner = size * 0.24
            return [
                "ty": "sh",
                "ks": value([
                    "c": true,
                    "v": [[cx, cy - size], [cx + size, cy], [cx, cy + size], [cx - size, cy]],
                    "i": [[-inner, 0], [0, -inner], [inner, 0], [0, inner]],
                    "o": [[inner, 0], [0, inner], [-inner, 0], [0, -inner]],
                ] as [String: Any]),
            ]
        }

        // Midnight-navy cone inside the same 234 x 150 hat coordinate box as the Christmas hat.
        let cone: [String: Any] = [
            "ty": "sh",
            "ks": value([
                "c": true,
                "v": [[48, 126], [116, 28], [184, 126]],
                "i": [[0, 0], [0, 0], [-42, 16]],
                "o": [[0, 0], [0, 0], [0, 0]],
            ] as [String: Any]),
        ]
        let coneFill: [String: Any] = [
            "ty": "gf", "o": value(100), "r": 1, "t": 1,
            "s": value([50, 75]), "e": value([182, 95]),
            "g": ["p": 3, "k": value([0, 0.08, 0.10, 0.18, 0.36, 0.20, 0.24, 0.36, 1, 0.05, 0.07, 0.14])] as [String: Any],
        ]
        let goldFill: [String: Any] = [
            "ty": "gf", "o": value(100), "r": 1, "t": 1,
            "s": value([40, 120]), "e": value([190, 50]),
            "g": ["p": 3, "k": value([0, 0.78, 0.58, 0.22, 0.45, 0.99, 0.90, 0.62, 1, 0.84, 0.64, 0.28])] as [String: Any],
        ]
        let goldSolid: [String: Any] = ["ty": "fl", "c": value([0.98, 0.86, 0.52, 1]), "o": value(100), "r": 1]
        // Three diagonal gold stripes across the cone
        let stripe1: [String: Any] = [
            "ty": "sh",
            "ks": value([
                "c": true,
                "v": [[63, 105], [156, 86], [163, 96], [56, 115]],
                "i": [[0, 0], [0, 0], [0, 0], [0, 0]],
                "o": [[0, 0], [0, 0], [0, 0], [0, 0]],
            ] as [String: Any]),
        ]
        let stripe2: [String: Any] = [
            "ty": "sh",
            "ks": value([
                "c": true,
                "v": [[83, 76], [139, 61], [145, 70], [77, 85]],
                "i": [[0, 0], [0, 0], [0, 0], [0, 0]],
                "o": [[0, 0], [0, 0], [0, 0], [0, 0]],
            ] as [String: Any]),
        ]
        let brim: [String: Any] = ["ty": "rc", "d": 1, "p": value([116, 126]), "s": value([148, 22]), "r": value(11)]
        let pomPom: [String: Any] = ["ty": "el", "d": 1, "p": value([116, 20]), "s": value([30, 30])]
        let pomFill: [String: Any] = [
            "ty": "gf", "o": value(100), "r": 1, "t": 2,
            "s": value([110, 14]), "e": value([128, 30]),
            "g": ["p": 3, "k": value([0, 1.0, 0.98, 0.86, 0.5, 0.97, 0.80, 0.38, 1, 0.72, 0.49, 0.16])] as [String: Any],
        ]
        let sparkleRight = sparklePath(cx: 196, cy: 56, size: 15)
        let sparkleLeft = sparklePath(cx: 40, cy: 68, size: 10)
        let fadeIn: [String: Any] = [
            "a": 1,
            "k": [
                ["t": Double(hatFirstFrame), "s": [0], "o": ["x": [0.42], "y": [0]], "i": ["x": [1], "y": [1]]],
                ["t": Double(hatFirstFrame + hatFadeFrames), "s": [100]],
            ],
        ]
        return [
            "ddd": 0, "ind": index, "ty": 4, "nm": hatLayerName, "parent": parent, "sr": 1, "ao": 0,
            "ip": Double(hatFirstFrame), "op": lastFrame, "st": 0, "bm": 0,
            "ks": [
                "o": fadeIn,
                "r": value(-13),
                "p": value([-104, -109, 0]),
                "a": value([117, 75, 0]),
                "s": value([75.8, 75.8, 100]),
            ] as [String: Any],
            // Drawn top to bottom: sparkles, pom-pom, brim, stripes, cone.
            "shapes": [
                group("Sparkle right", [sparkleRight, goldSolid]),
                group("Sparkle left", [sparkleLeft, goldSolid]),
                group("Pom-pom", [pomPom, pomFill]),
                group("Brim", [brim, goldFill]),
                group("Stripe 1", [stripe1, goldFill]),
                group("Stripe 2", [stripe2, goldFill]),
                group("Cone", [cone, coneFill]),
            ],
        ]
    }

    /// Two popping geometric starburst fireworks behind the logo in "N"'s coordinate space.
    private static func newYearFireworksLayer(
        index: Int,
        parent: Int,
        lastFrame: Double,
        accentRGB: [Double],
        nameOnly: Bool
    ) -> [String: Any] {
        func value(_ v: Any) -> [String: Any] { ["a": 0, "k": v] }
        func identityTransform() -> [String: Any] {
            [
                "ty": "tr", "p": value([0, 0]), "a": value([0, 0]), "s": value([100, 100]),
                "r": value(0), "o": value(100), "sk": value(0), "sa": value(0),
            ]
        }
        func lineShape(from: [Double], to: [Double]) -> [String: Any] {
            [
                "ty": "sh",
                "ks": value([
                    "c": false,
                    "v": [from, to],
                    "i": [[0, 0], [0, 0]],
                    "o": [[0, 0], [0, 0]],
                ] as [String: Any]),
            ]
        }
        func strokeGroup(name: String, shapes: [[String: Any]], color: [Double], opacity: Double, width: Double) -> [String: Any]? {
            guard !shapes.isEmpty else { return nil }
            let stroke: [String: Any] = [
                "ty": "st", "c": value(color + [1]), "o": value(opacity),
                "w": value(width), "lc": 2, "lj": 2, "ml": 4,
            ]
            return ["ty": "gr", "nm": name, "it": shapes + [stroke, identityTransform()]]
        }
        func fillGroup(name: String, shapes: [[String: Any]], color: [Double], opacity: Double) -> [String: Any]? {
            guard !shapes.isEmpty else { return nil }
            let fill: [String: Any] = [
                "ty": "fl", "c": value(color + [1]), "o": value(opacity), "r": 1,
            ]
            return ["ty": "gr", "nm": name, "it": shapes + [fill, identityTransform()]]
        }
        func burstGroup(
            name: String,
            center: [Double],
            radius: Double,
            rayCount: Int,
            primary: [Double],
            secondary: [Double]?,
            startFrame: Double
        ) -> [String: Any] {
            var primaryRays: [[String: Any]] = []
            var secondaryRays: [[String: Any]] = []
            var primaryMidRays: [[String: Any]] = []
            var secondaryMidRays: [[String: Any]] = []
            var primaryDots: [[String: Any]] = []
            var secondaryDots: [[String: Any]] = []

            for i in 0..<rayCount {
                let angle = Double(i) * (2.0 * .pi / Double(rayCount))
                let ca = cos(angle), sa = sin(angle)
                let jitter = 1.0 + sin(Double(i * 17) * 1.37) * 0.07
                let rIn = radius * 0.28
                let rOut = radius * 0.94 * jitter
                let ray = lineShape(from: [ca * rIn, sa * rIn], to: [ca * rOut, sa * rOut])
                let dotR = rOut + radius * 0.11
                let dotSize = (i % 2 == 0 ? 5.8 : 4.2) * (radius / 110.0)
                let dot: [String: Any] = [
                    "ty": "el", "d": 1, "p": value([ca * dotR, sa * dotR]), "s": value([dotSize, dotSize]),
                ]
                if secondary != nil && i % 2 == 1 {
                    secondaryRays.append(ray)
                    secondaryDots.append(dot)
                } else {
                    primaryRays.append(ray)
                    primaryDots.append(dot)
                }

                // Shorter alternating inner ray for depth
                let midAngle = (Double(i) + 0.5) * (2.0 * .pi / Double(rayCount))
                let mca = cos(midAngle), msa = sin(midAngle)
                let mOut = radius * 0.66
                let midRay = lineShape(
                    from: [mca * radius * 0.30, msa * radius * 0.30],
                    to: [mca * mOut, msa * mOut]
                )
                if secondary != nil && i % 2 == 0 {
                    secondaryMidRays.append(midRay)
                } else {
                    primaryMidRays.append(midRay)
                }
            }

            var items: [[String: Any]] = []
            if let g = fillGroup(name: "Primary dots", shapes: primaryDots, color: primary, opacity: 100) {
                items.append(g)
            }
            if let sec = secondary, let g = fillGroup(name: "Accent dots", shapes: secondaryDots, color: sec, opacity: 100) {
                items.append(g)
            }
            if let g = strokeGroup(name: "Primary rays", shapes: primaryRays, color: primary, opacity: 95, width: max(2.6, radius * 0.036)) {
                items.append(g)
            }
            if let sec = secondary, let g = strokeGroup(name: "Accent rays", shapes: secondaryRays, color: sec, opacity: 95, width: max(2.6, radius * 0.036)) {
                items.append(g)
            }
            if let g = strokeGroup(name: "Primary inner rays", shapes: primaryMidRays, color: primary, opacity: 82, width: max(1.9, radius * 0.026)) {
                items.append(g)
            }
            if let sec = secondary, let g = strokeGroup(name: "Accent inner rays", shapes: secondaryMidRays, color: sec, opacity: 82, width: max(1.9, radius * 0.026)) {
                items.append(g)
            }

            let endFrame = min(lastFrame, startFrame + 13)
            let popScale: [String: Any] = [
                "a": 1,
                "k": [
                    ["t": startFrame, "s": [28, 28], "o": ["x": [0.16, 0.16], "y": [1, 1]], "i": ["x": [0.3, 0.3], "y": [1, 1]]],
                    ["t": endFrame, "s": [100, 100]],
                ],
            ]
            let popOpacity: [String: Any] = [
                "a": 1,
                "k": [
                    ["t": startFrame, "s": [0], "o": ["x": [0.2], "y": [0]], "i": ["x": [0.4], "y": [1]]],
                    ["t": min(lastFrame, startFrame + 6), "s": [100]],
                ],
            ]
            let tr: [String: Any] = [
                "ty": "tr", "p": value(center), "a": value([0, 0]),
                "s": popScale, "r": value(0), "o": popOpacity,
                "sk": value(0), "sa": value(0),
            ]
            return ["ty": "gr", "nm": name, "it": items + [tr]]
        }

        let gold = [0.98, 0.85, 0.52]
        let rightCenter: [Double] = nameOnly ? [398, -198] : [438, -210]
        let leftCenter: [Double] = nameOnly ? [-230, -184] : [-322, -212]
        let rightBurst = burstGroup(
            name: "Firework right",
            center: rightCenter,
            radius: nameOnly ? 92 : 112,
            rayCount: 16,
            primary: gold,
            secondary: nil,
            startFrame: Double(hatFirstFrame)
        )
        let leftBurst = burstGroup(
            name: "Firework left",
            center: leftCenter,
            radius: nameOnly ? 62 : 76,
            rayCount: 14,
            primary: gold,
            secondary: accentRGB,
            startFrame: Double(hatFirstFrame) + 3
        )
        return [
            "ddd": 0, "ind": index, "ty": 4, "nm": fireworksLayerName, "parent": parent, "sr": 1, "ao": 0,
            "ip": Double(hatFirstFrame), "op": lastFrame, "st": 0, "bm": 0,
            "ks": [
                "o": value(100),
                "r": value(0),
                "p": value([0, 0, 0]),
                "a": value([0, 0, 0]),
                "s": value([100, 100, 100]),
            ] as [String: Any],
            "shapes": [rightBurst, leftBurst],
        ]
    }
}

/// The seasonal hat on a still splash, the banner or the wordmark shown with Reduce Motion on.
/// It shows at once, with nothing to keep in step. The animated splashes have the hat inside the
/// animation (`NuvioSeason.animationDataWithHat`), drawn the same way.
/// The hat in the hat layer's own coordinates: a 234 by 150 box centred on its anchor.
private struct ChristmasHatDrawing: View {
    var body: some View {
        Canvas { context, _ in
            var cap = Path()
            cap.move(to: CGPoint(x: 38, y: 112))
            cap.addQuadCurve(to: CGPoint(x: 212, y: 106), control: CGPoint(x: 136, y: -84))
            cap.addQuadCurve(to: CGPoint(x: 157, y: 74), control: CGPoint(x: 183, y: 75))
            cap.addLine(to: CGPoint(x: 177, y: 120))
            cap.closeSubpath()
            context.fill(cap, with: .linearGradient(
                Gradient(colors: [.red, Color(red: 0.65, green: 0.02, blue: 0.08)]),
                startPoint: CGPoint(x: 65, y: 35), endPoint: CGPoint(x: 145, y: 129)))
            context.fill(Path(roundedRect: CGRect(x: 23, y: 98, width: 168, height: 45),
                              cornerRadius: 22), with: .color(.white))
            context.fill(Path(ellipseIn: CGRect(x: 188, y: 86, width: 44, height: 44)), with: .color(.white))
        }
        .frame(width: 234, height: 150)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct StillChristmasHat: View {
    var nameOnly = false

    var body: some View {
        // Align the brim with the first letter in each finished wordmark.
        ChristmasHatDrawing()
            .scaleEffect(nameOnly ? 0.61 : 0.76)
            .rotationEffect(.degrees(-13))
            .offset(x: nameOnly ? -235 : -104, y: nameOnly ? -87 : -109)
    }
}

/// The New Year party hat in the exact 234 by 150 hat coordinate box, for still splashes
/// (Reduce Motion) and the Sign-In / Profile Loading wordmarks during 30 Dec – 2 Jan.
private struct NewYearPartyHatDrawing: View {
    var body: some View {
        Canvas { context, _ in
            let cone = Path { path in
                path.move(to: CGPoint(x: 48, y: 126))
                path.addLine(to: CGPoint(x: 116, y: 28))
                path.addLine(to: CGPoint(x: 184, y: 126))
                path.addQuadCurve(to: CGPoint(x: 48, y: 126), control: CGPoint(x: 116, y: 142))
                path.closeSubpath()
            }
            context.fill(cone, with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.08, green: 0.10, blue: 0.18),
                    Color(red: 0.20, green: 0.24, blue: 0.36),
                    Color(red: 0.05, green: 0.07, blue: 0.14),
                ]),
                startPoint: CGPoint(x: 50, y: 75),
                endPoint: CGPoint(x: 182, y: 95)
            ))
            let goldGradient = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [
                    Color(red: 0.78, green: 0.58, blue: 0.22),
                    Color(red: 0.99, green: 0.90, blue: 0.62),
                    Color(red: 0.84, green: 0.64, blue: 0.28),
                ]),
                startPoint: CGPoint(x: 40, y: 120),
                endPoint: CGPoint(x: 190, y: 50)
            )
            let stripe1 = Path { p in
                p.move(to: CGPoint(x: 63, y: 105))
                p.addLine(to: CGPoint(x: 156, y: 86))
                p.addLine(to: CGPoint(x: 163, y: 96))
                p.addLine(to: CGPoint(x: 56, y: 115))
                p.closeSubpath()
            }
            let stripe2 = Path { p in
                p.move(to: CGPoint(x: 83, y: 76))
                p.addLine(to: CGPoint(x: 139, y: 61))
                p.addLine(to: CGPoint(x: 145, y: 70))
                p.addLine(to: CGPoint(x: 77, y: 85))
                p.closeSubpath()
            }
            context.fill(stripe1, with: goldGradient)
            context.fill(stripe2, with: goldGradient)
            context.fill(
                Path(roundedRect: CGRect(x: 42, y: 115, width: 148, height: 22), cornerRadius: 11),
                with: goldGradient
            )
            context.fill(
                Path(ellipseIn: CGRect(x: 101, y: 5, width: 30, height: 30)),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 1.0, green: 0.98, blue: 0.86),
                        Color(red: 0.97, green: 0.80, blue: 0.38),
                        Color(red: 0.72, green: 0.49, blue: 0.16),
                    ]),
                    center: CGPoint(x: 111, y: 14),
                    startRadius: 1,
                    endRadius: 18
                )
            )
            func sparkle(cx: CGFloat, cy: CGFloat, s: CGFloat) -> Path {
                let k = s * 0.24
                return Path { p in
                    p.move(to: CGPoint(x: cx, y: cy - s))
                    p.addQuadCurve(to: CGPoint(x: cx + s, y: cy), control: CGPoint(x: cx + k, y: cy - k))
                    p.addQuadCurve(to: CGPoint(x: cx, y: cy + s), control: CGPoint(x: cx + k, y: cy + k))
                    p.addQuadCurve(to: CGPoint(x: cx - s, y: cy), control: CGPoint(x: cx - k, y: cy + k))
                    p.addQuadCurve(to: CGPoint(x: cx, y: cy - s), control: CGPoint(x: cx - k, y: cy - k))
                    p.closeSubpath()
                }
            }
            let gold = Color(red: 0.98, green: 0.86, blue: 0.52)
            context.fill(sparkle(cx: 196, cy: 56, s: 15), with: .color(gold))
            context.fill(sparkle(cx: 40, cy: 68, s: 10), with: .color(gold))
        }
        .frame(width: 234, height: 150)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct StillNewYearPartyHat: View {
    var nameOnly = false

    var body: some View {
        NewYearPartyHatDrawing()
            .scaleEffect(nameOnly ? 0.61 : 0.76)
            .rotationEffect(.degrees(-13))
            .offset(x: nameOnly ? -235 : -104, y: nameOnly ? -87 : -109)
    }
}

/// Two subtle still starburst fireworks behind the Reduce Motion splash logo/wordmark.
private struct NewYearFireworksBackdrop: View {
    let accentRGB: [Double]
    var nameOnly = false

    var body: some View {
        Canvas { context, size in
            let gold = Color(red: 0.98, green: 0.85, blue: 0.52)
            let accent = Color(red: accentRGB[0], green: accentRGB[1], blue: accentRGB[2])
            func drawBurst(center: CGPoint, radius: CGFloat, rayCount: Int, secondary: Color?) {
                for i in 0..<rayCount {
                    let angle = CGFloat(i) * (2 * .pi / CGFloat(rayCount))
                    let color = (secondary != nil && i % 2 == 1) ? secondary! : gold
                    let rIn = radius * 0.28
                    let rOut = radius * 0.94
                    var line = Path()
                    line.move(to: CGPoint(x: center.x + cos(angle) * rIn, y: center.y + sin(angle) * rIn))
                    line.addLine(to: CGPoint(x: center.x + cos(angle) * rOut, y: center.y + sin(angle) * rOut))
                    context.stroke(line, with: .color(color.opacity(0.85)), style: StrokeStyle(lineWidth: max(2.2, radius * 0.034), lineCap: .round))
                    let dotR = rOut + radius * 0.11
                    let dSize = max(3.5, radius * 0.05)
                    let dotRect = CGRect(
                        x: center.x + cos(angle) * dotR - dSize / 2,
                        y: center.y + sin(angle) * dotR - dSize / 2,
                        width: dSize, height: dSize
                    )
                    context.fill(Path(ellipseIn: dotRect), with: .color(color))

                    let midAngle = (CGFloat(i) + 0.5) * (2 * .pi / CGFloat(rayCount))
                    var midLine = Path()
                    midLine.move(to: CGPoint(x: center.x + cos(midAngle) * radius * 0.30, y: center.y + sin(midAngle) * radius * 0.30))
                    midLine.addLine(to: CGPoint(x: center.x + cos(midAngle) * radius * 0.66, y: center.y + sin(midAngle) * radius * 0.66))
                    let midColor = (secondary != nil && i % 2 == 0) ? secondary! : gold
                    context.stroke(midLine, with: .color(midColor.opacity(0.72)), style: StrokeStyle(lineWidth: max(1.6, radius * 0.024), lineCap: .round))
                }
            }
            let cx = size.width / 2
            let cy = size.height / 2
            if nameOnly {
                drawBurst(center: CGPoint(x: cx + 260, y: cy - 170), radius: 74, rayCount: 16, secondary: nil)
                drawBurst(center: CGPoint(x: cx - 320, y: cy - 165), radius: 52, rayCount: 14, secondary: accent)
            } else {
                drawBurst(center: CGPoint(x: cx + 430, y: cy - 220), radius: 102, rayCount: 16, secondary: nil)
                drawBurst(center: CGPoint(x: cx - 335, y: cy - 225), radius: 70, rayCount: 14, secondary: accent)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// The hat on the "n" of the still NuvioWordmark image, on the sign-in and profile loading
/// screens. Lay it over the image after its frame, so it gets the image's size.
struct SeasonalWordmarkHat: View {
    var hat: NuvioSeason.WordmarkHat = .nuvio
    @AppStorage(NuvioSeason.key, store: .standard) private var enabled = NuvioSeason.defaultEnabled

    var body: some View {
        let accessory = NuvioSeason.accessory(enabled: enabled, date: Date())
        if accessory != .none {
            GeometryReader { proxy in
                let placement = NuvioSeason.wordmarkHatPlacement(hat, in: proxy.size)
                Group {
                    if accessory == .newYearPartyHat {
                        NewYearPartyHatDrawing()
                    } else {
                        ChristmasHatDrawing()
                    }
                }
                .scaleEffect(placement.scale)
                .rotationEffect(.degrees(-13))
                .position(placement.center)
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
    }
}

struct SeasonalHomeSnow: View {
    @AppStorage(NuvioSeason.key, store: .standard) private var enabled = NuvioSeason.defaultEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if enabled && !reduceMotion && phase == .active {
            TimelineView(.everyMinute) { clock in
                if NuvioSeason.isChristmas(clock.date) {
                    TimelineView(.animation(minimumInterval: 1.0 / 24)) { tick in
                        Canvas { context, size in
                            let time = tick.date.timeIntervalSinceReferenceDate
                            for i in 0..<32 {
                                let seed = Double(i)
                                let progress = (time / (9 + Double(i % 7)) + seed * 0.37)
                                    .truncatingRemainder(dividingBy: 1)
                                let x = (seed + 0.5) * size.width / 32 + 14 * sin(time * 0.5 + seed)
                                let y = progress * size.height - 6
                                let diameter = CGFloat(2 + i % 4)
                                let flake = CGRect(x: x, y: y, width: diameter, height: diameter)
                                context.fill(Path(ellipseIn: flake), with: .color(.white.opacity(0.32 * (1 - progress))))
                            }
                        }
                        .frame(maxHeight: 220)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .ignoresSafeArea()
                    }
                }
            }
        }
    }
}
