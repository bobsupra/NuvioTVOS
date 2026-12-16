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

    static func wantedIconName(appIcon: NuvioAppIcon, seasonalHat: Bool) -> String? {
        seasonalHat ? appIcon.seasonalHomeScreenIconName : appIcon.homeScreenIconName
    }

    /// Puts the Home Screen icon in line with the chosen icon and Seasonal Effects.
    /// tvOS shows its own notice when the icon changes.
    @MainActor
    static func applyIcon(date: Date = Date()) {
        let app = UIApplication.shared
        guard app.supportsAlternateIcons else { return }
        let seasonalHat = NuvioSeason.showsHat(enabled: NuvioSeason.isEnabled(), date: date)
        let wanted = wantedIconName(appIcon: appIcon, seasonalHat: seasonalHat)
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

    /// The animation with only the layers that draw the name, and the seasonal hat when it has
    /// one (`NuvioSeason.animationDataWithHat`).
    static func wordmarkAnimationData(from data: Data) -> Data? {
        guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let layers = json["layers"] as? [[String: Any]] else { return nil }
        let kept = layers.filter {
            let name = $0["nm"] as? String ?? ""
            return wordmarkLayerNames.contains(name) || name == NuvioSeason.hatLayerName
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
    private let seasonalHat = NuvioSeason.showsHat(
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

    /// The animation's data, with the seasonal hat when it is worn.
    private static func animationData(hat: Bool) -> Data? {
        guard let data = animationData else { return nil }
        return hat ? NuvioSeason.animationDataWithHat(from: data) ?? data : data
    }

    /// The whole animation with the symbol in the chosen icon's colours.
    private static func logoAnimation(for icon: NuvioAppIcon, hat: Bool) -> LottieAnimation? {
        let key = "\(icon.rawValue)|\(hat)"
        if let cached = animations[key] { return cached }
        guard let data = animationData(hat: hat) else { return nil }
        let coloured = symbolColours(for: icon).flatMap { recolouredAnimationData(from: data, colours: $0) } ?? data
        let animation = try? LottieAnimation.from(data: coloured)
        animations[key] = animation
        return animation
    }

    /// The name alone.
    private static func wordmarkAnimation(hat: Bool) -> LottieAnimation? {
        let key = "wordmark|\(hat)"
        if let cached = animations[key] { return cached }
        let animation = animationData(hat: hat)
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
                ? Self.wordmarkAnimation(hat: seasonalHat)
                : Self.logoAnimation(for: icon, hat: seasonalHat)) != nil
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
                        // The seasonal hat, when worn, is part of the animation.
                        LottieView(animation: Self.logoAnimation(for: icon, hat: seasonalHat))
                            .resizable()
                            .playing(loopMode: .playOnce)
                            .frame(width: Self.animationSide, height: Self.animationSide)
                            .offset(y: Self.animationOffsetY)
                    }
                case .wordmarkAnimation:
                    ZStack {
                        Color("SplashScreenBackground")
                        LottieView(animation: Self.wordmarkAnimation(hat: seasonalHat))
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
                            .overlay { if seasonalHat { StillChristmasHat() } }
                    }
                case .wordmark:
                    // The app's own launch screen: the wordmark fitted to
                    // the screen on the splash background.
                    ZStack {
                        Color("SplashScreenBackground")
                        Image("SplashScreenLegacy")
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .overlay { if seasonalHat { StillChristmasHat(nameOnly: true) } }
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

    /// The animation's frame at which the name's "n" is drawn, in both the whole animation and
    /// the name alone, which plays the same frames from 30. The hat fades in from here.
    static let hatFirstFrame: CGFloat = 51
    /// The hat's fade in, in frames: 0.2 s at the animation's 60 frames a second.
    static let hatFadeFrames: CGFloat = 12
    static let hatLayerName = "Seasonal hat"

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

    /// The Nuvio logo wears the hat in the season with the switch on, with or without Nuvio
    /// Branding: the name alone, shown with Branding off, is the logo most people see.
    static func showsHat(enabled: Bool, date: Date) -> Bool {
        enabled && isChristmas(date)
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

/// The hat on the "n" of the still NuvioWordmark image, on the sign-in and profile loading
/// screens. Lay it over the image after its frame, so it gets the image's size.
struct SeasonalWordmarkHat: View {
    var hat: NuvioSeason.WordmarkHat = .nuvio
    @AppStorage(NuvioSeason.key, store: .standard) private var enabled = NuvioSeason.defaultEnabled

    var body: some View {
        if NuvioSeason.showsHat(enabled: enabled, date: Date()) {
            GeometryReader { proxy in
                let placement = NuvioSeason.wordmarkHatPlacement(hat, in: proxy.size)
                ChristmasHatDrawing()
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
