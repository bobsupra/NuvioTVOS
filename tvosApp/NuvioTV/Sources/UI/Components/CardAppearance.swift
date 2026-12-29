import SwiftUI

/// The settings every poster card reads, read once for the whole app instead of by each card.
///
/// A card used to hold its own `@AppStorage` for each of these, so every card that came on
/// screen while a row scrolled set up a dozen settings observers of its own. ContentView now
/// reads them once (against the active profile's settings) and hands them down; a change in
/// Settings still reaches every card at once.
struct CardAppearance: Equatable {
    var customPosterURLPattern = ""
    var customPosterEnabledScreens = "all"
    var trailersEnabled = true
    var trailerDelay = 7
    var cardCornerRadius = AppCardStyle.defaultCornerRadiusRaw
    var cardSize = AppCardStyle.defaultCardSizeRaw
    var liquidGlassCards = true
    var posterLabels = false
    var catalogQualityBadges = false
    var smoothFocus = true
    var focusHighlighter = false
    var amoled = false
    var amoledSurfaces = false
    var focusedPosterBackdropEnabled = true
    var continueWatchingLabels = CardLabelVisibility.always.rawValue
    var continueWatchingBlurNextUp = false
    var blurUnwatchedEpisodes = false
    var hideUnwatchedEpisodeTitles = false
    var hideUnwatchedEpisodeDescriptions = false
    var landscapeAlwaysBackdropLogo = false
    var trailerStartSeconds = 0
    var animatedArtworkOnFocus = false
    var cardDepth = CardDepthStyle()

    /// Card/poster width·height multiplier for the selected card size (1.0 = Standard).
    var sizeScale: CGFloat { AppCardStyle.cardSizeScale(for: cardSize) }

    /// The values saved in `defaults`, for views outside ContentView's tree.
    static func stored(in defaults: UserDefaults) -> CardAppearance {
        var appearance = CardAppearance()
        if let value = defaults.string(forKey: SettingsKey.customPosterURLPattern) { appearance.customPosterURLPattern = value }
        if let value = defaults.string(forKey: SettingsKey.customPosterEnabledScreens) { appearance.customPosterEnabledScreens = value }
        if let value = defaults.object(forKey: SettingsKey.trailersEnabled) as? Bool { appearance.trailersEnabled = value }
        if let value = defaults.object(forKey: SettingsKey.trailerDelay) as? Int { appearance.trailerDelay = value }
        if let value = defaults.string(forKey: SettingsKey.cardCornerRadius) { appearance.cardCornerRadius = value }
        if let value = defaults.string(forKey: SettingsKey.cardSize) { appearance.cardSize = value }
        if let value = defaults.object(forKey: SettingsKey.liquidGlassCards) as? Bool { appearance.liquidGlassCards = value }
        if let value = defaults.object(forKey: SettingsKey.posterLabels) as? Bool { appearance.posterLabels = value }
        if let value = defaults.object(forKey: SettingsKey.catalogQualityBadges) as? Bool { appearance.catalogQualityBadges = value }
        if let value = defaults.object(forKey: SettingsKey.smoothFocus) as? Bool { appearance.smoothFocus = value }
        if let value = defaults.object(forKey: SettingsKey.focusHighlighter) as? Bool { appearance.focusHighlighter = value }
        if let value = defaults.object(forKey: SettingsKey.amoled) as? Bool { appearance.amoled = value }
        if let value = defaults.object(forKey: SettingsKey.amoledSurfaces) as? Bool { appearance.amoledSurfaces = value }
        if let value = defaults.object(forKey: SettingsKey.focusedPosterBackdropEnabled) as? Bool { appearance.focusedPosterBackdropEnabled = value }
        if let value = defaults.string(forKey: SettingsKey.continueWatchingLabels) { appearance.continueWatchingLabels = value }
        if let value = defaults.object(forKey: SettingsKey.continueWatchingBlurNextUp) as? Bool { appearance.continueWatchingBlurNextUp = value }
        if let value = defaults.object(forKey: SettingsKey.blurUnwatchedEpisodes) as? Bool { appearance.blurUnwatchedEpisodes = value }
        if let value = defaults.object(forKey: SettingsKey.hideUnwatchedEpisodeTitles) as? Bool { appearance.hideUnwatchedEpisodeTitles = value }
        if let value = defaults.object(forKey: SettingsKey.hideUnwatchedEpisodeDescriptions) as? Bool { appearance.hideUnwatchedEpisodeDescriptions = value }
        if let value = defaults.object(forKey: SettingsKey.landscapeAlwaysBackdropLogo) as? Bool { appearance.landscapeAlwaysBackdropLogo = value }
        if let value = defaults.object(forKey: SettingsKey.trailerStartSeconds) as? Int { appearance.trailerStartSeconds = value }
        appearance.animatedArtworkOnFocus = AnimatedArtworkMode.playsOnFocus(defaults.string(forKey: SettingsKey.animatedArtwork))
        appearance.cardDepth = CardDepthStyle.stored(in: defaults)
        return appearance
    }
}


/// Settings → Poster Card Style → Animated artwork. The desktop app's
/// "Always" is left out: on Apple TV only the focused card animates.
enum AnimatedArtworkMode {
    static let off = "Off"
    static let onFocus = "On focus"
    static let options = [off, onFocus]

    static func playsOnFocus(_ stored: String?) -> Bool {
        stored == onFocus
    }

    /// Animated posters are recognised by their address, so no card has to
    /// download anything to find out.
    static func isAnimatedImageURL(_ urlString: String?) -> Bool {
        guard let urlString, let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return false
        }
        return url.pathExtension.lowercased() == "gif"
    }
}

#if os(tvOS)
/// An animated poster over a grid card, for Settings → Poster Card Style →
/// Animated artwork. Made only for a card whose poster is a GIF, with the
/// option on. Nothing is downloaded or played until focus has rested on the
/// card, and it stops when focus leaves.
struct FocusedAnimatedArtwork: View {
    let urlString: String
    let isFocused: Bool
    @State private var isArmed = false

    var body: some View {
        ZStack {
            if isFocused && isArmed {
                AnimatedRemoteGIFView(urlString: urlString, isActive: true, maxPixelSize: 640)
            }
        }
        .allowsHitTesting(false)
        .task(id: isFocused) {
            guard isFocused else {
                if isArmed { isArmed = false }
                return
            }
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
            } catch {
                return
            }
            isArmed = true
        }
    }
}
#endif

/// Settings → Poster Card Style → Card depth effect: a lit top edge and a
/// soft sheen on image cards. Edge, sheen and coverage run from 0 to 100,
/// as in the desktop app.
struct CardDepthStyle: Equatable {
    enum Surface {
        case posters, continueWatching, episodes, cast
    }

    static let defaultEdge = 28
    static let subtleEdge = 28
    static let defaultSheen = 0
    static let defaultCoverage = 0

    static let keys = [
        SettingsKey.cardDepthEnabled, SettingsKey.cardDepthEdge, SettingsKey.cardDepthSheen,
        SettingsKey.cardDepthCoverage, SettingsKey.cardDepthPosters, SettingsKey.cardDepthContinueWatching,
        SettingsKey.cardDepthEpisodes, SettingsKey.cardDepthCast
    ]

    var isEnabled = true
    var edge = CardDepthStyle.defaultEdge
    var sheen = CardDepthStyle.defaultSheen
    var coverage = CardDepthStyle.defaultCoverage
    var posters = true
    var continueWatching = true
    var episodes = true
    var cast = true

    /// Subtle with top-only coverage matches the classic Liquid Glass Cards border.
    var usesLiquidGlassEdge: Bool {
        edge == Self.subtleEdge && coverage == 0
    }

    func applies(to surface: Surface) -> Bool {
        guard isEnabled, usesLiquidGlassEdge || edge > 0 || sheen > 0 else { return false }
        switch surface {
        case .posters: return posters
        case .continueWatching: return continueWatching
        case .episodes: return episodes
        case .cast: return cast
        }
    }

    static func stored(in defaults: UserDefaults) -> CardDepthStyle {
        var style = CardDepthStyle()
        if let value = defaults.object(forKey: SettingsKey.cardDepthEnabled) as? Bool {
            style.isEnabled = value
        } else if let legacyGlass = defaults.object(forKey: SettingsKey.liquidGlassCards) as? Bool {
            style.isEnabled = legacyGlass
        }
        if let value = defaults.object(forKey: SettingsKey.cardDepthEdge) as? Int { style.edge = value }
        if let value = defaults.object(forKey: SettingsKey.cardDepthSheen) as? Int { style.sheen = value }
        if let value = defaults.object(forKey: SettingsKey.cardDepthCoverage) as? Int { style.coverage = value }
        if let value = defaults.object(forKey: SettingsKey.cardDepthPosters) as? Bool { style.posters = value }
        if let value = defaults.object(forKey: SettingsKey.cardDepthContinueWatching) as? Bool { style.continueWatching = value }
        if let value = defaults.object(forKey: SettingsKey.cardDepthEpisodes) as? Bool { style.episodes = value }
        if let value = defaults.object(forKey: SettingsKey.cardDepthCast) as? Bool { style.cast = value }
        return style
    }
}

/// The specular border drawn by Liquid Glass Cards and Card Depth Effect's Subtle preset.
struct LiquidGlassCardBorder<S: InsettableShape>: View {
    let shape: S
    var isFocused: Bool = false

    var body: some View {
        if isFocused {
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.55),
                            Color.white.opacity(0.20),
                            Color.white.opacity(0.35)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.5
                )
        } else {
            shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1.0)
        }
    }
}

/// Draws the card depth effect over a card. With the effect off, or off for
/// this kind of card, the overlay is empty and nothing is drawn.
struct CardDepthEffect<S: InsettableShape>: ViewModifier {
    let style: CardDepthStyle
    let surface: CardDepthStyle.Surface
    let shape: S
    var isFocused: Bool = false
    var allowsLiquidGlassEdge: Bool = true

    @Environment(\.cardAppearance) private var cardAppearance

    func body(content: Content) -> some View {
        let amoledSurfaces = cardAppearance.amoled && cardAppearance.amoledSurfaces
        content.overlay {
            if style.applies(to: surface) {
                CardDepthOverlay(
                    style: style,
                    shape: shape,
                    isFocused: isFocused,
                    allowsLiquidGlassEdge: allowsLiquidGlassEdge && !amoledSurfaces
                )
            }
        }
    }
}

private struct CardDepthOverlay<S: InsettableShape>: View {
    let style: CardDepthStyle
    let shape: S
    let isFocused: Bool
    let allowsLiquidGlassEdge: Bool

    var body: some View {
        let edge = Double(min(max(style.edge, 0), 100)) / 100
        let sheen = Double(min(max(style.sheen, 0), 100)) / 100
        let coverage = Double(min(max(style.coverage, 0), 100)) / 100
        ZStack {
            if sheen > 0 {
                // The sheen covers the top 22 percent of the card.
                LinearGradient(
                    colors: [.white.opacity(sheen), .white.opacity(0)],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.22)
                )
                .clipShape(shape)
            }
            if style.usesLiquidGlassEdge {
                if allowsLiquidGlassEdge {
                    LiquidGlassCardBorder(shape: shape, isFocused: isFocused)
                }
            } else if edge > 0 {
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(edge), location: 0),
                            .init(color: .white.opacity(edge * (0.33 + 0.67 * coverage)), location: 0.5),
                            .init(color: .white.opacity(edge * coverage), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 2
                )
            }
        }
        .allowsHitTesting(false)
    }
}

private struct CardAppearanceKey: EnvironmentKey {
    static var defaultValue: CardAppearance { .stored(in: ProfileSettings.current) }
}

extension EnvironmentValues {
    var cardAppearance: CardAppearance {
        get { self[CardAppearanceKey.self] }
        set { self[CardAppearanceKey.self] = newValue }
    }

    /// The selected card-size scale, derived from `cardAppearance`. Views that only need the
    /// size (not the full appearance) read this directly: `@Environment(\.cardSizeScale)`.
    var cardSizeScale: CGFloat { cardAppearance.sizeScale }
}

/// Reads the card settings once and hands them to every card below. Applied inside
/// `.defaultAppStorage`, so the values are the active profile's. Re-identifying the reader
/// when `profileID` changes ensures `@AppStorage` rebinds to the new profile's store.
struct CardAppearanceProvider: ViewModifier {
    var profileID: String? = nil
    @State private var observed: CardAppearance?
    @State private var observedProfileID: String?

    private var resolvedAppearance: CardAppearance {
        if let observed, observedProfileID == profileID {
            return observed
        }
        if let profileID {
            return CardAppearance.stored(in: ProfileSettings.store(for: profileID))
        }
        return observed ?? CardAppearance()
    }

    func body(content: Content) -> some View {
        content
            .environment(\.cardAppearance, resolvedAppearance)
            .background(
                CardAppearanceReader { value in
                    if observed != value || observedProfileID != profileID {
                        observed = value
                        observedProfileID = profileID
                    }
                }
                .id(profileID ?? "default")
            )
    }
}

private struct CardAppearanceReader: View {
    let onChange: (CardAppearance) -> Void

    @AppStorage(SettingsKey.customPosterURLPattern) private var customPosterURLPattern = ""
    @AppStorage(SettingsKey.customPosterEnabledScreens) private var customPosterEnabledScreens = "all"
    @AppStorage(SettingsKey.trailersEnabled) private var trailersEnabled = true
    @AppStorage(SettingsKey.trailerDelay) private var trailerDelay = 7
    @AppStorage(SettingsKey.cardCornerRadius) private var cardCornerRadius = AppCardStyle.defaultCornerRadiusRaw
    @AppStorage(SettingsKey.cardSize) private var cardSize = AppCardStyle.defaultCardSizeRaw
    @AppStorage(SettingsKey.liquidGlassCards) private var liquidGlassCards = true
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.catalogQualityBadges) private var catalogQualityBadges = false
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.amoledSurfaces) private var amoledSurfaces = false
    @AppStorage(SettingsKey.focusedPosterBackdropEnabled) private var focusedPosterBackdropEnabled = true
    @AppStorage(SettingsKey.continueWatchingLabels) private var continueWatchingLabels = CardLabelVisibility.always.rawValue
    @AppStorage(SettingsKey.continueWatchingBlurNextUp) private var continueWatchingBlurNextUp = false
    @AppStorage(SettingsKey.blurUnwatchedEpisodes) private var blurUnwatchedEpisodes = false
    @AppStorage(SettingsKey.hideUnwatchedEpisodeTitles) private var hideUnwatchedEpisodeTitles = false
    @AppStorage(SettingsKey.hideUnwatchedEpisodeDescriptions) private var hideUnwatchedEpisodeDescriptions = false
    @AppStorage(SettingsKey.landscapeAlwaysBackdropLogo) private var landscapeAlwaysBackdropLogo = false
    @AppStorage(SettingsKey.trailerStartSeconds) private var trailerStartSeconds = 0
    @AppStorage(SettingsKey.animatedArtwork) private var animatedArtwork = AnimatedArtworkMode.off
    @AppStorage(SettingsKey.cardDepthEnabled) private var cardDepthEnabled: Bool?
    @AppStorage(SettingsKey.cardDepthEdge) private var cardDepthEdge = CardDepthStyle.defaultEdge
    @AppStorage(SettingsKey.cardDepthSheen) private var cardDepthSheen = CardDepthStyle.defaultSheen
    @AppStorage(SettingsKey.cardDepthCoverage) private var cardDepthCoverage = CardDepthStyle.defaultCoverage
    @AppStorage(SettingsKey.cardDepthPosters) private var cardDepthPosters = true
    @AppStorage(SettingsKey.cardDepthContinueWatching) private var cardDepthContinueWatching = true
    @AppStorage(SettingsKey.cardDepthEpisodes) private var cardDepthEpisodes = true
    @AppStorage(SettingsKey.cardDepthCast) private var cardDepthCast = true

    private var appearance: CardAppearance {
        CardAppearance(
            customPosterURLPattern: customPosterURLPattern,
            customPosterEnabledScreens: customPosterEnabledScreens,
            trailersEnabled: trailersEnabled,
            trailerDelay: trailerDelay,
            cardCornerRadius: cardCornerRadius,
            cardSize: cardSize,
            liquidGlassCards: liquidGlassCards,
            posterLabels: posterLabels,
            catalogQualityBadges: catalogQualityBadges,
            smoothFocus: smoothFocus,
            focusHighlighter: focusHighlighter,
            amoled: amoled,
            amoledSurfaces: amoledSurfaces,
            focusedPosterBackdropEnabled: focusedPosterBackdropEnabled,
            continueWatchingLabels: continueWatchingLabels,
            continueWatchingBlurNextUp: continueWatchingBlurNextUp,
            blurUnwatchedEpisodes: blurUnwatchedEpisodes,
            hideUnwatchedEpisodeTitles: hideUnwatchedEpisodeTitles,
            hideUnwatchedEpisodeDescriptions: hideUnwatchedEpisodeDescriptions,
            landscapeAlwaysBackdropLogo: landscapeAlwaysBackdropLogo,
            trailerStartSeconds: trailerStartSeconds,
            animatedArtworkOnFocus: AnimatedArtworkMode.playsOnFocus(animatedArtwork),
            cardDepth: CardDepthStyle(
                isEnabled: cardDepthEnabled ?? liquidGlassCards,
                edge: cardDepthEdge,
                sheen: cardDepthSheen,
                coverage: cardDepthCoverage,
                posters: cardDepthPosters,
                continueWatching: cardDepthContinueWatching,
                episodes: cardDepthEpisodes,
                cast: cardDepthCast
            )
        )
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: appearance, initial: true) { _, value in
                onChange(value)
            }
    }
}

/// Grid/card metrics whose portrait size scales with the card-size setting. Conformers supply
/// the base `posterWidth`/`posterHeight`; the scaled accessors are provided once here instead of
/// each metrics type repeating `round(base * scale)`.
protocol ScalablePosterMetrics {
    static var posterWidth: CGFloat { get }
    static var posterHeight: CGFloat { get }
}

extension ScalablePosterMetrics {
    static func scaledWidth(_ scale: CGFloat) -> CGFloat { AppCardStyle.scaled(posterWidth, by: scale) }
    static func scaledHeight(_ scale: CGFloat) -> CGFloat { AppCardStyle.scaled(posterHeight, by: scale) }
}
