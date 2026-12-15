import Lottie
import SwiftUI
import UIKit
import os

private let brandingLog = Logger(subsystem: "com.pyksel.nuviotvos", category: "branding")

/// Settings > Look > Appearance > Nuvio Android TV Styling > Nuvio Branding:
/// the Nuvio look of the Android TV and desktop apps, that is the Nuvio app
/// icon, the launch banner, the sign-in screen and the profile loading screen.
/// Off by default, which keeps the app's own look.
///
/// The choice belongs to this Apple TV, not to a profile or the account: the
/// sign-in screen shows before any profile exists, and the icon belongs to the
/// app. Both keys live in the standard defaults, outside settings sync.
enum NuvioBranding {
    static let key = "nuvio.tv.device.nuvioBranding"
    /// The Nuvio icon chosen under App Icon, used while the switch is on.
    static let appIconKey = "nuvio.tv.device.appIcon"

    /// Reads the switch as `@AppStorage` does, so a `-nuvio.tv.device.nuvioBranding YES`
    /// launch argument counts too.
    static var isOn: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static var appIcon: NuvioAppIcon {
        NuvioAppIcon(rawValue: UserDefaults.standard.string(forKey: appIconKey) ?? "") ?? .original
    }

    /// Puts the Home Screen icon in line with the switch and the chosen icon:
    /// the app's own icon with the switch off, the chosen Nuvio icon with it
    /// on. tvOS shows its own notice when the icon changes.
    @MainActor
    static func applyIcon() {
        let app = UIApplication.shared
        guard app.supportsAlternateIcons else { return }
        let wanted: String? = isOn ? appIcon.alternateIconName : nil
        guard app.alternateIconName != wanted else { return }
        app.setAlternateIconName(wanted) { error in
            if let error {
                brandingLog.error("App icon change failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/// The Nuvio app icons, the same six the desktop app offers. All six are
/// alternate icons; the app's primary icon stays its own.
enum NuvioAppIcon: String, CaseIterable, Identifiable {
    case original
    case arcticBlue = "arctic_blue"
    case emerald
    case roseGold = "rose_gold"
    case copper
    case graphite

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: return L10n.string("tvos_app_icon_original", fallback: "Original")
        case .arcticBlue: return L10n.string("tvos_app_icon_arctic_blue", fallback: "Arctic Blue")
        case .emerald: return L10n.string("tvos_app_icon_emerald", fallback: "Emerald")
        case .roseGold: return L10n.string("tvos_app_icon_rose_gold", fallback: "Rose Gold")
        case .copper: return L10n.string("tvos_app_icon_copper", fallback: "Copper")
        case .graphite: return L10n.string("tvos_app_icon_graphite", fallback: "Graphite")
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
        }
    }

    /// The icon's name in the asset catalog. Project.swift lists every name in
    /// `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`.
    var alternateIconName: String { "NuvioIcon\(assetSuffix)" }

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

    /// The animation with only the layers that draw the name.
    static func wordmarkAnimationData(from data: Data) -> Data? {
        guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let layers = json["layers"] as? [[String: Any]] else { return nil }
        let nameLayers = layers.filter { wordmarkLayerNames.contains($0["nm"] as? String ?? "") }
        guard nameLayers.count == wordmarkLayerNames.count else { return nil }
        json["layers"] = nameLayers
        return try? JSONSerialization.data(withJSONObject: json)
    }

    @State private var visible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Read once: the splash belongs to this launch.
    private let nuvioBranding = NuvioBranding.isOn
    private let icon = NuvioBranding.appIcon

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
        case .original:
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

    /// The whole animation with the symbol in the chosen icon's colours.
    private static func logoAnimation(for icon: NuvioAppIcon) -> LottieAnimation? {
        if let cached = logoAnimations[icon] { return cached }
        guard let data = animationData else { return nil }
        let coloured = symbolColours(for: icon).flatMap { recolouredAnimationData(from: data, colours: $0) } ?? data
        let animation = try? LottieAnimation.from(data: coloured)
        logoAnimations[icon] = animation
        return animation
    }

    @MainActor private static var logoAnimations: [NuvioAppIcon: LottieAnimation] = [:]

    private static let wordmarkAnimation: LottieAnimation? = animationData
        .flatMap(wordmarkAnimationData(from:))
        .flatMap { try? LottieAnimation.from(data: $0) }

    private var kind: Kind {
        let nameOnly = !nuvioBranding
        return Self.kind(
            nuvioBranding: nuvioBranding,
            reduceMotion: reduceMotion,
            hasAnimation: (nameOnly ? Self.wordmarkAnimation : Self.logoAnimation(for: icon)) != nil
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
        if visible {
            Group {
                switch kind {
                case .logoAnimation:
                    ZStack {
                        Self.animationBackground
                        LottieView(animation: Self.logoAnimation(for: icon))
                            .resizable()
                            .playing(loopMode: .playOnce)
                            .frame(width: Self.animationSide, height: Self.animationSide)
                            .offset(y: Self.animationOffsetY)
                    }
                case .wordmarkAnimation:
                    ZStack {
                        Color("SplashScreenBackground")
                        LottieView(animation: Self.wordmarkAnimation)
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
                    }
                case .wordmark:
                    // The app's own launch screen: the wordmark fitted to
                    // the screen on the splash background.
                    ZStack {
                        Color("SplashScreenBackground")
                        Image("SplashScreenLegacy")
                            .resizable()
                            .aspectRatio(contentMode: .fit)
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
            }
        }
    }
}
