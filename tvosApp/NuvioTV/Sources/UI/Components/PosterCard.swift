//
//  PosterCard.swift
//  NuvioTV
//
//  Reusable poster card component for iOS/tvOS
//

import CryptoKit
import ImageIO
import SwiftUI
import Observation
#if os(tvOS)
import AVFoundation
import AVKit
import CoreMedia
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Card corner radius options available in Settings (matching Android TV & Apple TV styling)
enum CardCornerRadiusOption: String, CaseIterable, Identifiable {
    case sharp = "Sharp (0pt)"
    case subtle = "Subtle (8pt)"
    case classic = "Classic (16pt)"
    case rounded = "Rounded (22pt)"
    case pill = "Pill (28pt)"

    var id: String { rawValue }

    var radius: CGFloat {
        switch self {
        case .sharp: return 0
        case .subtle: return 8
        case .classic: return 16
        case .rounded: return 22
        case .pill: return 28
        }
    }

    var scale: CGFloat {
        radius / 16.0
    }

    static func from(rawValue: String?) -> CardCornerRadiusOption {
        guard let rawValue, !rawValue.isEmpty else { return .classic }
        if let match = CardCornerRadiusOption(rawValue: rawValue) {
            return match
        }
        let lower = rawValue.lowercased()
        if lower.contains("sharp") || rawValue == "0" { return .sharp }
        if lower.contains("subtle") || rawValue == "8" { return .subtle }
        if lower.contains("classic") || lower.contains("standard") || rawValue == "16" { return .classic }
        if lower.contains("rounded") || rawValue == "22" { return .rounded }
        if lower.contains("pill") || rawValue == "28" { return .pill }
        return .classic
    }
}

/// Card size options available in Settings (matching Android TV width & size presets)
enum CardSizeOption: String, CaseIterable, Identifiable {
    case compact = "Compact"
    case dense = "Dense"
    case standard = "Standard"
    case balanced = "Balanced"
    case comfort = "Comfort"
    case large = "Large"

    var id: String { rawValue }

    /// Width scaling multiplier (1.0 = standard 210pt on tvOS modern layout)
    var scale: CGFloat {
        switch self {
        case .compact: return 0.85
        case .dense: return 0.92
        case .standard: return 1.00
        case .balanced: return 1.06
        case .comfort: return 1.12
        case .large: return 1.18
        }
    }

    static func from(rawValue: String?) -> CardSizeOption {
        guard let rawValue, !rawValue.isEmpty else { return .standard }
        if let match = CardSizeOption(rawValue: rawValue) {
            return match
        }
        let lower = rawValue.lowercased()
        if lower.contains("compact") { return .compact }
        if lower.contains("dense") { return .dense }
        if lower.contains("standard") { return .standard }
        if lower.contains("balanced") { return .balanced }
        if lower.contains("comfort") { return .comfort }
        if lower.contains("large") { return .large }
        return .standard
    }
}

/// Shared Apple G2 (continuous curvature) panel corner radii across modals, sheets, and compact overlays.
enum AppPanelStyle {
    /// Primary floating panels, modal sheets, side panels, and settings/IPTV groups (`style: .continuous`).
    static let outerCornerRadius: CGFloat = 32
    /// Compact floating HUD banners, secondary cards, and nested group items (`style: .continuous`).
    static let compactCornerRadius: CGFloat = 24

    static func shape(_ cornerRadius: CGFloat = outerCornerRadius) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
}

/// Global card styling resolver
enum AppCardStyle {
    static let defaultCornerRadiusRaw = CardCornerRadiusOption.classic.rawValue
    static let defaultCardSizeRaw = CardSizeOption.standard.rawValue

    static func cornerRadius(for rawValue: String?, fallback: CGFloat = 16) -> CGFloat {
        guard let rawValue, !rawValue.isEmpty else { return fallback }
        return CardCornerRadiusOption.from(rawValue: rawValue).radius
    }

    static func cornerRadiusScale(for rawValue: String?) -> CGFloat {
        CardCornerRadiusOption.from(rawValue: rawValue).scale
    }

    static func cardSizeScale(for rawValue: String?) -> CGFloat {
        CardSizeOption.from(rawValue: rawValue).scale
    }

    /// A base dimension scaled by the card-size multiplier, rounded to whole points. The single
    /// definition every grid/card metric uses instead of its own `round(base * scale)` helper.
    static func scaled(_ base: CGFloat, by scale: CGFloat) -> CGFloat {
        round(base * scale)
    }

    /// How many columns of scaled cards fit the width `standardCount` standard cards occupy, so
    /// larger cards reflow into fewer columns (and smaller into more) without overflowing.
    static func columnsFitting(standardCount: Int, baseWidth: CGFloat, gap: CGFloat, scale: CGFloat) -> Int {
        let bound = baseWidth * CGFloat(standardCount) + gap * CGFloat(standardCount - 1)
        let step = scaled(baseWidth, by: scale) + gap
        guard step > 0 else { return 1 }
        return max(1, Int((bound + gap) / step))
    }

    static func posterWidth(base: CGFloat = 210, for sizeRawValue: String?) -> CGFloat {
        round(base * cardSizeScale(for: sizeRawValue))
    }

    static func posterHeight(base: CGFloat = 315, for sizeRawValue: String?) -> CGFloat {
        round(base * cardSizeScale(for: sizeRawValue))
    }

    static func episodeCornerRadius(for rawValue: String?) -> CGFloat {
        let opt = CardCornerRadiusOption.from(rawValue: rawValue)
        switch opt {
        case .sharp: return 0
        case .subtle: return 12
        case .classic: return 24
        case .rounded: return 30
        case .pill: return 38
        }
    }

    static func badgeCornerRadius(for rawValue: String?, base: CGFloat = 10) -> CGFloat {
        let opt = CardCornerRadiusOption.from(rawValue: rawValue)
        switch opt {
        case .sharp: return 0
        case .subtle: return max(4, base * 0.6)
        case .classic: return base
        case .rounded: return base * 1.3
        case .pill: return base * 1.8
        }
    }

    /// Computes the aspect-ratio-aware bounding box for seek preview cards,
    /// ensuring widescreen (2.39:1) and classic (4:3) content fit within maxWidth × maxHeight
    /// without edge cropping or vertical distortion.
    static func seekCardSize(
        for naturalSize: CGSize,
        maxWidth: CGFloat = 480,
        maxHeight: CGFloat = 270
    ) -> CGSize {
        guard naturalSize.width > 0, naturalSize.height > 0 else {
            return CGSize(width: maxWidth, height: maxHeight)
        }
        let aspect = naturalSize.width / naturalSize.height
        let targetAspect = maxWidth / maxHeight
        if aspect >= targetAspect {
            // Wider than 16:9 (e.g. 2.39:1) -> fit to width, scale height down
            return CGSize(width: maxWidth, height: max(1, round(maxWidth / aspect)))
        } else {
            // Taller than 16:9 (e.g. 4:3) -> fit to height, scale width down
            return CGSize(width: max(1, round(maxHeight * aspect)), height: maxHeight)
        }
    }
}

/// Home inputs captured by callbacks must invalidate cached cards when they change.
struct TVCardFocusCallbackContext: Equatable {
    var restrictFocusToCardKey: String? = nil
    var suppressFocusAnimations: Bool = false
}

/// Poster card component with focus animation (tvOS) and tap handling (iOS)
struct PosterCard: View {
    let meta: NuvioMeta
    var customPosterScreen: CustomPosterScreen = .home
    var isLandscape: Bool = false
    var isAlwaysLandscape: Bool = false
    var tileShape: CollectionTileShape = .poster
    var continueProgress: Double? = nil
    var continueRemainingText: String? = nil
    var continueEpisodeText: String? = nil
    var continueEpisodeTitleText: String? = nil
    /// The episode still is more useful than the series backdrop for an up-next
    /// card: it matches the episode title and the Android Continue Watching row.
    var continueEpisodeArtworkURL: String? = nil
    /// Fresh next-episode suggestion: the badge reads "Next Up" (or "New Episode"
    /// for a genuinely fresh drop) and the progress bar is hidden, since there's
    /// no real playback position yet.
    var continueIsUpNext: Bool = false
    /// Set only when this Up Next item is the one eligible successor in the
    /// watched series guide; Calendar cards never receive this evidence.
    var continueEpisodeSpoilerRevealable: Bool = false
    var continueIsPremiere = false
    var continueUpNextBadgeText: String? = nil
    var collectionOrigin: CollectionOriginPresentation? = nil
    /// Continue Watching: AniList's mark on an AniList title (as in Search) when no collection
    /// mark is shown.
    var showsAniListOrigin: Bool = false
    /// The mark of the service a row comes from (AniList, MyAnimeList).
    var sourceBadge: CollectionOriginPresentation? = nil
    var showsWatchedBadge: Bool = true
    var shouldRequestInitialFocus: Bool = false
    var onInitialFocusRequested: (() -> Void)? = nil
    var onFocus: ((NuvioMeta) -> Void)? = nil
    var onBlur: ((NuvioMeta) -> Void)? = nil
    /// Optional shared focus state so a parent can drive `.defaultFocus`
    /// restoration — e.g. returning to the exact card after the menu. Keyed by
    /// `externalFocusValue` (must be unique per card instance, since the same
    /// meta.id can appear in more than one row), falling back to meta.id.
    var externalFocus: FocusState<String?>.Binding? = nil
    var externalFocusValue: String? = nil
    /// Fired when the card is held (Siri Remote select press-and-hold), to raise
    /// the quick-actions menu. Nil disables the long-press.
    var onLongPress: ((NuvioMeta) -> Void)? = nil
    var onOpenDetails: (() -> Void)? = nil
    var onPlayManually: (() -> Void)? = nil
    var onStartFromBeginning: (() -> Void)? = nil
    var onRemoveFromContinueWatching: (() -> Void)? = nil
    var onRefreshCatalog: (() -> Void)? = nil
    var cardIndex: Int? = nil
    var layoutMode: String = "Modern"
    var showPosterLabels: Bool = false
    var smoothFocusAnimations: Bool = true
    /// Whether growing into the backdrop animates, when it differs from
    /// `smoothFocusAnimations`: Home's rows animate it even with Fast Horizontal
    /// Navigation, which stops the focus-move animations.
    var expandsWithAnimation: Bool? = nil
    var focusHighlighterEnabled: Bool = false
    /// Keeps the last-selected card visually outlined while an overlay owns
    /// tvOS focus. The parent supplies this for exactly one saved card.
    var retainFocusAppearance: Bool = false
    /// Lets Home retain off-window artwork without leaving every card in the
    /// tvOS focus graph.
    var allowsFocus: Bool = true
    var focusCallbackContext: TVCardFocusCallbackContext = TVCardFocusCallbackContext()
    /// Optional upward-focus fallback for Home's lazy vertical rows. The
    /// handler deliberately stays off the default path for other directions.
    var onMove: ((MoveCommandDirection) -> Void)? = nil
    /// An off-screen row being built a few cards at a time (see `TVCatalogRow.stagesCardBuild`):
    /// until its turn, the card is empty space of its own size.
    var buildsLater: Bool = false
    var isWatched: Bool? = nil
    let onClick: () -> Void

    @Environment(\.cardAppearance) private var cardAppearance
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// TV App's light page: no ring, the focused card grows and casts a shadow, and the label is dark.
    @Environment(\.tvAppLightPage) private var tvAppLightPage
    @Environment(\.tvAppPage) private var tvAppPage
    /// TV App: in Continue Watching, Upcoming or Today a landscape card is the smaller
    /// Continue Watching card.
    @Environment(\.tvAppContinueRow) private var tvAppContinueRow
    private var customPosterURLPattern: String { cardAppearance.customPosterURLPattern }
    private var customPosterEnabledScreens: String { cardAppearance.customPosterEnabledScreens }
    private var cardCornerRadiusSetting: String { cardAppearance.cardCornerRadius }
    private var cardSizeScale: CGFloat { cardAppearance.sizeScale }
    private var liquidGlassCards: Bool { cardAppearance.liquidGlassCards }
    private var focusedPosterBackdropEnabled: Bool { cardAppearance.focusedPosterBackdropEnabled }
    private var continueWatchingBlurNextUp: Bool { cardAppearance.continueWatchingBlurNextUp }
    private var blurUnwatchedEpisodes: Bool { cardAppearance.blurUnwatchedEpisodes }
    private var hideUnwatchedEpisodeTitles: Bool { cardAppearance.hideUnwatchedEpisodeTitles }

    private var showsContinueWatchingLabels: Bool {
        (CardLabelVisibility(rawValue: cardAppearance.continueWatchingLabels) ?? .always)
            .isVisible(isFocused: showsFocusedAppearance)
    }

    @AppStorage(SettingsKey.revealNextEpisodeSpoilers) private var revealNextEpisodeSpoilers = false
    @State private var loadedCustomLandscapeArtworkURL: String?

    private var shouldBlurNextUpArtwork: Bool {
        (continueWatchingBlurNextUp
            || (blurUnwatchedEpisodes
                && !(revealNextEpisodeSpoilers && continueEpisodeSpoilerRevealable)))
            && continueIsUpNext
            && continueEpisodeArtworkURL != nil
            && effectiveLandscape
            && imageUrl == continueEpisodeArtworkURL
    }

    #if os(tvOS)
    @FocusState private var isFocused: Bool
    @State private var didRequestInitialFocus = false
    @State private var landscapeArtworkPrepared = false
    private var trailersEnabled: Bool { cardAppearance.trailersEnabled }
    private var trailerDelay: Int { cardAppearance.trailerDelay }
    @AppStorage(SettingsKey.trailerPreviewSound) private var trailerPreviewSound = false
    @State private var isTrailerPreviewActive = false
    @State private var isTrailerPreviewReady = false
    @State private var didFinishTrailerPreview = false
    /// Rapid navigation should not start a separate backdrop/episode-art decode
    /// for every card passed over. Arm that preload only after focus has settled,
    /// matching Home's hero debounce.
    @State private var landscapePreloadArmed = false
    #endif

    var body: some View {
        #if os(tvOS)
        if buildsLater {
            Color.clear
                .frame(width: cardWidth, height: totalCardHeight, alignment: .topLeading)
        } else {
            focusableCard
        }
        #else
        Button(action: onClick) {
            posterContent
        }
        .buttonStyle(PosterCardButtonStyle())
        .titleActionsContextMenu(
            meta: meta,
            onOpenDetails: onOpenDetails ?? onClick,
            continueProgress: continueProgress,
            continueIsUpNext: continueIsUpNext,
            onPlayManually: onPlayManually,
            onStartFromBeginning: onStartFromBeginning,
            onRemoveFromContinueWatching: onRemoveFromContinueWatching,
            onRefreshCatalog: onRefreshCatalog
        )
        .frame(width: layoutWidth, height: totalCardHeight, alignment: .topLeading)
        #endif
    }

    #if os(tvOS)
    private var usesNativeTVAppCardStyle: Bool {
        TVAppHome.usesNativeCardButtonStyle(tvAppPage: tvAppPage)
    }

    private var canUseStatelessContinueOverlays: Bool {
        effectiveLandscape
            && (isTVAppBottomUpNextBadge || continueBadgeDisplayText == nil || !liquidGlassCards)
    }

    private var usesStatelessTVAppFocus: Bool {
        usesNativeTVAppCardStyle
            && !showsPosterTitle
            && (!isContinueOrUpcomingCard || canUseStatelessContinueOverlays)
            && !needsFocusedCardWork
            && !(cardAppearance.amoled && cardAppearance.amoledSurfaces)
    }

    /// The card's focus-only work (arming the landscape preload, the trailer's delay) is one
    /// task, which returns at once for a card that isn't focused.
    @ViewBuilder
    private var focusableCard: some View {
        if usesStatelessTVAppFocus {
            Button(action: onClick) {
                posterArtworkSurface(
                    focusedForEffects: false,
                    statelessContinueFocus: isContinueOrUpcomingCard
                )
                    .frame(width: cardWidth, height: cardHeight)
                    .background {
                        TVNativeFocusObserver(onFocusChange: reportNativeFocus)
                    }
            }
            .buttonStyle(.card)
            .buttonBorderShape(.roundedRectangle(radius: cardCornerRadius))
            .accessibilityIdentifier("poster-card-\(externalFocusValue ?? meta.id)")
            .disabled(!allowsFocus)
            .modifier(TVAppInitialFocusModifier(
                shouldRequestInitialFocus: shouldRequestInitialFocus,
                onInitialFocusRequested: onInitialFocusRequested
            ))
            .modifier(ExternalFocusBinding(binding: externalFocus, id: externalFocusValue ?? meta.id))
            .modifier(OptionalMoveCommandHandler(handler: onMove))
            .titleActionsContextMenu(
                meta: meta,
                onOpenDetails: onOpenDetails ?? onClick,
                continueProgress: continueProgress,
                continueIsUpNext: continueIsUpNext,
                onPlayManually: onPlayManually,
                onStartFromBeginning: onStartFromBeginning,
                onRemoveFromContinueWatching: onRemoveFromContinueWatching,
                onRefreshCatalog: onRefreshCatalog,
                isEnabled: true
            )
            .frame(width: cardWidth, height: totalCardHeight, alignment: .topLeading)
        } else if usesNativeTVAppCardStyle {
            VStack(alignment: .leading, spacing: 12) {
                Button(action: onClick) {
                    posterArtworkSurface
                        .frame(width: cardWidth, height: cardHeight)
                        .background {
                            TVNativeFocusObserver(onFocusChange: reportNativeFocus)
                        }
                }
                .buttonStyle(.card)
                .buttonBorderShape(.roundedRectangle(radius: cardCornerRadius))
                .accessibilityIdentifier("poster-card-\(externalFocusValue ?? meta.id)")
                .disabled(!allowsFocus)
                .focused($isFocused)
                .modifier(ExternalFocusBinding(binding: externalFocus, id: externalFocusValue ?? meta.id))
                .modifier(OptionalMoveCommandHandler(handler: onMove))
                .titleActionsContextMenu(
                    meta: meta,
                    onOpenDetails: onOpenDetails ?? onClick,
                    continueProgress: continueProgress,
                    continueIsUpNext: continueIsUpNext,
                    onPlayManually: onPlayManually,
                    onStartFromBeginning: onStartFromBeginning,
                    onRemoveFromContinueWatching: onRemoveFromContinueWatching,
                    onRefreshCatalog: onRefreshCatalog,
                    isEnabled: true
                )
                .onChange(of: isFocused) { _, focused in
                    if focused {
                        if didFinishTrailerPreview { didFinishTrailerPreview = false }
                    } else {
                        if landscapePreloadArmed { landscapePreloadArmed = false }
                        if isTrailerPreviewActive || isTrailerPreviewReady {
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { cancelTrailerPreview() }
                        }
                    }
                }
                .task(id: (isFocused && needsFocusedCardWork) ? trailerActivationIdentity : Self.unfocusedTaskKey) {
                    guard isFocused, needsFocusedCardWork else { return }
                    await runFocusedCardWork()
                }
                .onDisappear(perform: cancelTrailerPreview)
                .onAppear {
                    guard shouldRequestInitialFocus, !didRequestInitialFocus else {
                        return
                    }
                    didRequestInitialFocus = true
                    onInitialFocusRequested?()
                    DispatchQueue.main.async {
                        isFocused = true
                    }
                }
                .onChange(of: shouldRequestInitialFocus) { _, shouldRequest in
                    if shouldRequest {
                        guard !didRequestInitialFocus else { return }
                        didRequestInitialFocus = true
                        onInitialFocusRequested?()
                        DispatchQueue.main.async {
                            isFocused = true
                        }
                    } else {
                        didRequestInitialFocus = false
                    }
                }
                .frame(width: cardWidth, height: cardHeight, alignment: .topLeading)

                if showsPosterTitle {
                    posterTitleView
                        .offset(y: showsFocusedAppearance ? 8 : 0)
                        .animation(effectiveSmoothFocus ? TVAppHome.focusAnimation : nil, value: showsFocusedAppearance)
                }
            }
            .frame(width: cardWidth, height: totalCardHeight, alignment: .topLeading)
            .zIndex(showsFocusedAppearance ? 1 : 0)
        } else {
            legacyFocusableCard
        }
    }

    private var legacyFocusableCard: some View {
        // Keep directional input in tvOS's focus engine. Per-card move
        // handlers bypass the clickpad dead zone and can turn a light touch
        // into an immediate focus change.
        ZStack(alignment: .topLeading) {
            Button(action: onClick) {
                posterContent
            }
            .buttonStyle(PosterCardButtonStyle(onNativeFocusChange: reportNativeFocus))
            .accessibilityIdentifier("poster-card-\(externalFocusValue ?? meta.id)")
            .disabled(!allowsFocus)
            .focused($isFocused)
            .modifier(ExternalFocusBinding(binding: externalFocus, id: externalFocusValue ?? meta.id))
            .nuvioFocusEffectDisabledIfAvailable()
            .modifier(OptionalMoveCommandHandler(handler: onMove))
            .onChange(of: isFocused) { _, focused in
                if focused {
                    if didFinishTrailerPreview { didFinishTrailerPreview = false }
                } else {
                    if landscapePreloadArmed { landscapePreloadArmed = false }
                    if isTrailerPreviewActive || isTrailerPreviewReady {
                        // Focus moved on: the artwork is back in the same frame as the trailer
                        // goes. With the trailer's 0.32 s fade, the card showed empty for a few
                        // frames as the row moved, the trailer gone and the artwork barely in.
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { cancelTrailerPreview() }
                    }
                }
            }
            // An unfocused card's key is a constant: its task returns at once as it appears and
            // doesn't run again until the card is focused.
            .task(id: (isFocused && needsFocusedCardWork) ? trailerActivationIdentity : Self.unfocusedTaskKey) {
                guard isFocused, needsFocusedCardWork else { return }
                await runFocusedCardWork()
            }
            .onDisappear(perform: cancelTrailerPreview)
            .onAppear {
                guard shouldRequestInitialFocus, !didRequestInitialFocus else {
                    return
                }

                didRequestInitialFocus = true
                onInitialFocusRequested?()
                DispatchQueue.main.async {
                    isFocused = true
                }
            }
            .onChange(of: shouldRequestInitialFocus) { _, shouldRequest in
                if shouldRequest {
                    guard !didRequestInitialFocus else { return }
                    didRequestInitialFocus = true
                    onInitialFocusRequested?()
                    DispatchQueue.main.async {
                        isFocused = true
                    }
                } else {
                    didRequestInitialFocus = false
                }
            }
            .frame(width: layoutWidth, height: totalCardHeight, alignment: .topLeading)
        }
        .frame(width: cardWidth, height: totalCardHeight, alignment: .topLeading)
        // The menu is on the card's whole frame, not on the button inside it. A card that
        // opens into its backdrop keeps a poster-wide button, so that the row's layout stays
        // put, and tvOS opens the menu beside the view it is on: on the button, the menu
        // covered the right half of the open card.
        .titleActionsContextMenu(
            meta: meta,
            onOpenDetails: onOpenDetails ?? onClick,
            continueProgress: continueProgress,
            continueIsUpNext: continueIsUpNext,
            onPlayManually: onPlayManually,
            onStartFromBeginning: onStartFromBeginning,
            onRemoveFromContinueWatching: onRemoveFromContinueWatching,
            onRefreshCatalog: onRefreshCatalog
        )
        .zIndex(showsFocusedAppearance ? 1 : 0)
        // Critically damped, no overshoot, and the row's own curve for the same change.
        .animation(
            effectiveLandscape
                ? (animatesBackdropExpansion ? TVHomeLayout.backdropExpandAnimation : nil)
                : (effectiveSmoothFocus ? TVHomeLayout.backdropCollapseAnimation : nil),
            value: effectiveLandscape
        )
    }

    private static let unfocusedTaskKey = "unfocused"

    /// The focused card's work: arm the landscape preload once focus has rested 350 ms, and
    /// start the trailer after its delay.
    @MainActor
    private func runFocusedCardWork() async {
        if isTrailerPreviewActive { isTrailerPreviewActive = false }
        if isTrailerPreviewReady { isTrailerPreviewReady = false }
        if didFinishTrailerPreview { didFinishTrailerPreview = false }
        var waited: Double = 0
        if !landscapePreloadArmed {
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, isFocused else { return }
            landscapePreloadArmed = true
            TVHomeDebugTrace.log(
                "card.preload.arm meta=\(meta.id) landscapeURL=\(landscapeArtworkURL != nil) "
                    + "episodeArt=\(continueEpisodeArtworkURL != nil)"
            )
            waited = 0.35
        }
        guard effectiveLandscape, trailersEnabled, !isContinueOrUpcomingCard, meta.supportsTrailerLookup else { return }
        // The trailer's delay counts from when this task started (focus landing, or the card
        // turning landscape), as before.
        let delay = max(0, Double(min(15, max(0, trailerDelay))) - waited)
        do {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        } catch {
            return
        }
        guard !Task.isCancelled, isFocused, effectiveLandscape, trailersEnabled, !isContinueOrUpcomingCard, meta.supportsTrailerLookup else { return }
        isTrailerPreviewActive = true
    }
    #endif

    /// The landscape title, the progress bar, the badges and the watched mark are one overlay;
    /// the border is drawn without the glass modifier (whose settle task every card started,
    /// though a card whose artwork covers it never shows its glass) and, with the shadow, only on
    /// the focused card.
    private var posterContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            posterArtworkSurface
                .overlay {
                    if focusedBorderWidth > 0 {
                        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                            .stroke(AppFocusOutline.color, lineWidth: focusedBorderWidth)
                    }
                }
                .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius)
                .modifier(TVAppFocusLift(
                    isFocused: showsFocusedAppearance,
                    isActive: tvAppPage,
                    animates: smoothFocusAnimations
                ))

            if showsPosterTitle {
                posterTitleView
            }
        }
        .frame(width: layoutWidth, height: totalCardHeight, alignment: .topLeading)
    }

    private var posterTitleView: some View {
        MarqueeText(
            meta.name,
            size: effectiveHomeLayout == "Compact" ? 18 : 20, weight: showsFocusedAppearance ? .semibold : .medium,
            color: titleColor,
            isActive: showsFocusedAppearance && (!expandsToBackdrop || effectiveLandscape)
        )
        .frame(width: cardWidth, alignment: .leading)
    }

    private var posterArtworkSurface: some View {
        posterArtworkSurface(focusedForEffects: showsFocusedAppearance)
    }

    private func posterArtworkSurface(
        focusedForEffects: Bool,
        statelessContinueFocus: Bool = false
    ) -> some View {
        CachedPosterArtwork(
                urlString: imageUrl,
                preloadURLString: landscapePreloadURL,
                fallbackURLString: effectiveLandscape ? landscapeArtworkFallbackURL : portraitArtworkFallbackURL,
                preloadFallbackURLString: landscapePreloadURL == nil ? nil : landscapeArtworkFallbackURL,
                width: cardWidth,
                height: cardHeight,
                maximumWidth: artworkDecodeWidth,
                preloadMaximumWidth: landscapeArtworkDecodeWidth,
                minimumSwapDelay: 0,
                singleTask: true,
                showsTVAppBottomBlur: usesTVAppBakedBottomBlur,
                onPreloadFinished: { succeeded in
                    #if os(tvOS)
                    landscapeArtworkPrepared = succeeded
                    #endif
                },
                onArtworkLoaded: { loadedURL in
                    if loadedURL == customLandscapeArtworkURL {
                        loadedCustomLandscapeArtworkURL = loadedURL
                    } else if loadedURL == landscapeArtworkFallbackURL {
                        loadedCustomLandscapeArtworkURL = nil
                    }
                }
            ) {
                placeholderView
            }
            .frame(width: cardWidth, height: cardHeight)
            .scaleEffect(shouldBlurNextUpArtwork ? 1.08 : 1.0)
            .blur(radius: shouldBlurNextUpArtwork ? 16 : 0)
            .clipped()
            #if os(tvOS)
            // Cross-fade the landscape artwork away only once the resolved
            // trailer is ready to draw, avoiding a black frame on slow links.
            .opacity(isTrailerPreviewVisible ? 0 : 1)
            .overlay {
                // Settings → Poster Card Style → Animated artwork. Only the
                // focused card plays, once focus has rested on it, and only
                // when the picture it shows is a GIF. Other cards add nothing.
                // Not over a blurred Next Up picture, which it would reveal.
                if focusedForEffects, cardAppearance.animatedArtworkOnFocus, landscapePreloadArmed,
                   !isTrailerPreviewVisible, !shouldBlurNextUpArtwork,
                   let animatedURL = imageUrl, AnimatedArtworkMode.isAnimatedImageURL(animatedURL) {
                    AnimatedRemoteGIFView(urlString: animatedURL, isActive: true, maxPixelSize: 640)
                        .frame(width: cardWidth, height: cardHeight)
                        .clipped()
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                // Prepare during the delay, but keep playback and visibility
                // gated by isTrailerPreviewActive until the timer completes.
                if focusedForEffects && effectiveLandscape && trailersEnabled && meta.supportsTrailerLookup
                    && !isContinueOrUpcomingCard && !didFinishTrailerPreview {
                    TrailerPreviewPlayer(
                        meta: meta,
                        isActive: isTrailerPreviewActive,
                        soundEnabled: $trailerPreviewSound,
                        onPlaybackReady: {
                            guard isTrailerPreviewActive else { return }
                            isTrailerPreviewReady = true
                        },
                        onPlaybackFinished: finishTrailerPreview
                    )
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.32), value: isTrailerPreviewVisible)
            .animation(.easeInOut(duration: 0.32), value: didFinishTrailerPreview)
            #endif
            .overlay {
                ZStack {
                    if effectiveLandscape {
                        landscapeOverlay(statelessFocus: statelessContinueFocus)
                            #if os(tvOS)
                            .opacity(isTrailerPreviewVisible ? 0 : 1)
                            #endif
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                    if continueProgress != nil, !continueIsUpNext {
                        continueProgressOverlay(statelessFocus: statelessContinueFocus)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                    continueShuffleBadge
                    if continueBadgeDisplayText != nil {
                        continueBadge(statelessFocus: statelessContinueFocus)
                            .frame(
                                maxWidth: .infinity,
                                maxHeight: .infinity,
                                alignment: isTVAppBottomUpNextBadge
                                    ? .bottom
                                    : (effectiveLandscape ? .topTrailing : .top)
                            )
                    }
                    if let origin = shownOrigin {
                        CollectionOriginBadge(origin: origin)
                            .padding(.trailing, 22)
                            // The progress bar occupies the bottom 16...24 points.
                            // Leave a 10-point gap above it, or use the bottom inset
                            // directly when there is no progress bar.
                            .padding(.bottom, continueProgress != nil ? 34 : 16)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    }
                    if showsWatchedBadge {
                        WatchedCheckmarkBadge(meta: meta)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                }
            }
            // Mask the complete card interior after composing both the trailer
            // and landscape artwork overlays. The focus border remains outside
            // this mask so its stroke stays crisp.
            .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
            .modifier(
                PosterCardSurface(
                    cornerRadius: cardCornerRadius,
                    isFocused: focusedForEffects,
                    glass: false,
                    amoledSurfaces: cardAppearance.amoled && cardAppearance.amoledSurfaces
                )
            )
            // Settings → Appearance → Card Depth Effect. Drawn under the focus outline;
            // Subtle uses the Liquid Glass border (skipped on TV App's native card style).
            .modifier(
                CardDepthEffect(
                    style: cardAppearance.cardDepth,
                    surface: isContinueOrUpcomingCard ? .continueWatching : .posters,
                    shape: RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous),
                    isFocused: focusedForEffects,
                    allowsLiquidGlassEdge: !tvAppPage
                )
            )
    }

    // MARK: - Helper Views

    private var placeholderView: some View {
        ArtworkPlaceholder(
            hasArtworkURL: imageUrl?.isEmpty == false,
            cornerRadius: cardCornerRadius
        )
    }

    @ViewBuilder
    private func landscapeOverlay(statelessFocus: Bool = false) -> some View {
        if shouldShowLandscapeOverlay && !usesLoadedCustomLandscapeArtwork {
            ZStack(alignment: .bottomLeading) {
                if shouldShowLandscapeGradient {
                    if isTVAppLayout && !reduceTransparency {
                        if shouldBlurNextUpArtwork {
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.45)],
                                startPoint: .init(x: 0.5, y: 0.45),
                                endPoint: .bottom
                            )
                        }
                    } else if liquidGlassCards {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black.opacity(0.38), location: 0.35),
                                .init(color: .black.opacity(0.85), location: 0.85),
                                .init(color: .black.opacity(0.95), location: 1.0)
                            ],
                            startPoint: .center,
                            endPoint: .bottom
                        )
                    } else {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.78)],
                            startPoint: .center,
                            endPoint: .bottom
                        )
                    }
                }

                if continueEpisodeText != nil {
                    continueLandscapeSummary(statelessFocus: statelessFocus)
                } else if continueProgress != nil || continueRemainingText != nil {
                    let scale = landscapeOverlayScale
                    #if os(tvOS)
                    if statelessFocus {
                        TVAppFocusAwareMarquee(
                            text: meta.name,
                            size: 28 * scale,
                            weight: .semibold,
                            color: .white,
                            retainFocusAppearance: retainFocusAppearance,
                            minimumScaleFactor: 0.82
                        )
                        .frame(maxWidth: cardWidth * 0.82, alignment: .leading)
                        .padding(EdgeInsets(top: 22 * scale, leading: 22 * scale, bottom: 54 * scale, trailing: 22 * scale))
                    } else {
                        MarqueeText(meta.name, size: 28 * scale, weight: .semibold, color: .white,
                                    isActive: showsFocusedAppearance, minimumScaleFactor: 0.82)
                            .frame(maxWidth: cardWidth * 0.82, alignment: .leading)
                            .padding(EdgeInsets(top: 22 * scale, leading: 22 * scale, bottom: 54 * scale, trailing: 22 * scale))
                    }
                    #else
                    MarqueeText(meta.name, size: 28 * scale, weight: .semibold, color: .white,
                                isActive: showsFocusedAppearance, minimumScaleFactor: 0.82)
                        .frame(maxWidth: cardWidth * 0.82, alignment: .leading)
                        .padding(EdgeInsets(top: 22 * scale, leading: 22 * scale, bottom: 54 * scale, trailing: 22 * scale))
                    #endif
                } else if let logoURL = landscapeLogoURL {
                    CachedRemoteImage(
                        url: logoURL,
                        displayLength: max(landscapeLogoWidth, landscapeLogoHeight)
                    ) { image in
                        image
                            .resizable()
                            .scaledToFit()
                    } placeholder: {
                        fallbackTitle
                    }
                    .frame(width: landscapeLogoWidth, height: landscapeLogoHeight, alignment: .leading)
                    .padding(22)
                } else if !isEffectivelyAlwaysLandscape || !showsPosterTitle {
                    fallbackTitle
                        .frame(maxWidth: cardWidth * 0.62, alignment: .leading)
                        .padding(22)
                }
            }
        }
    }

    private var usesTVAppBakedBottomBlur: Bool {
        effectiveLandscape
            && shouldShowLandscapeOverlay
            && !usesLoadedCustomLandscapeArtwork
            && shouldShowLandscapeGradient
            && isTVAppLayout
            && !reduceTransparency
            && !shouldBlurNextUpArtwork
    }

    @ViewBuilder
    private func continueLandscapeSummary(statelessFocus: Bool = false) -> some View {
        let scale = landscapeOverlayScale
        let showsEpisodeTitle = !(hideUnwatchedEpisodeTitles
            && continueIsUpNext
            && !(revealNextEpisodeSpoilers && continueEpisodeSpoilerRevealable))
        #if os(tvOS)
        if statelessFocus {
            VStack(alignment: .leading, spacing: 3) {
                if let continueEpisodeText {
                    TVAppContinueLabelVisibilityGate(
                        visibilityRaw: cardAppearance.continueWatchingLabels,
                        retainFocusAppearance: retainFocusAppearance
                    ) {
                        TVAppFocusAwareMarquee(
                            text: continueEpisodeText,
                            size: 25 * scale,
                            weight: .medium,
                            color: .white,
                            retainFocusAppearance: retainFocusAppearance
                        )
                    }
                }

                TVAppFocusAwareMarquee(
                    text: meta.name,
                    size: 28 * scale,
                    weight: .semibold,
                    color: .white,
                    retainFocusAppearance: retainFocusAppearance,
                    minimumScaleFactor: 0.82
                )

                if let continueEpisodeTitleText, !continueEpisodeTitleText.isEmpty, showsEpisodeTitle {
                    TVAppContinueLabelVisibilityGate(
                        visibilityRaw: cardAppearance.continueWatchingLabels,
                        retainFocusAppearance: retainFocusAppearance
                    ) {
                        TVAppFocusAwareMarquee(
                            text: continueEpisodeTitleText,
                            size: 23 * scale,
                            weight: .medium,
                            color: .white.opacity(0.66),
                            retainFocusAppearance: retainFocusAppearance,
                            minimumScaleFactor: 0.82
                        )
                    }
                }
            }
            .frame(maxWidth: cardWidth * 0.70, alignment: .leading)
            .padding(EdgeInsets(top: 22 * scale, leading: 22 * scale, bottom: 54 * scale, trailing: 22 * scale))
        } else {
            VStack(alignment: .leading, spacing: 3) {
                if showsContinueWatchingLabels, let continueEpisodeText {
                    MarqueeText(continueEpisodeText, size: 25 * scale, weight: .medium, color: .white,
                                isActive: showsFocusedAppearance)
                }

                MarqueeText(meta.name, size: 28 * scale, weight: .semibold, color: .white,
                            isActive: showsFocusedAppearance, minimumScaleFactor: 0.82)

                if showsContinueWatchingLabels, let continueEpisodeTitleText, !continueEpisodeTitleText.isEmpty, showsEpisodeTitle {
                    MarqueeText(continueEpisodeTitleText, size: 23 * scale, weight: .medium, color: .white.opacity(0.66),
                                isActive: showsFocusedAppearance, minimumScaleFactor: 0.82)
                }
            }
            .frame(maxWidth: cardWidth * 0.70, alignment: .leading)
            .padding(EdgeInsets(top: 22 * scale, leading: 22 * scale, bottom: 54 * scale, trailing: 22 * scale))
        }
        #else
        VStack(alignment: .leading, spacing: 3) {
            if showsContinueWatchingLabels, let continueEpisodeText {
                MarqueeText(continueEpisodeText, size: 25 * scale, weight: .medium, color: .white,
                            isActive: showsFocusedAppearance)
            }

            MarqueeText(meta.name, size: 28 * scale, weight: .semibold, color: .white,
                        isActive: showsFocusedAppearance, minimumScaleFactor: 0.82)

            if showsContinueWatchingLabels, let continueEpisodeTitleText, !continueEpisodeTitleText.isEmpty, showsEpisodeTitle {
                MarqueeText(continueEpisodeTitleText, size: 23 * scale, weight: .medium, color: .white.opacity(0.66),
                            isActive: showsFocusedAppearance, minimumScaleFactor: 0.82)
            }
        }
        .frame(maxWidth: cardWidth * 0.70, alignment: .leading)
        .padding(EdgeInsets(top: 22 * scale, leading: 22 * scale, bottom: 54 * scale, trailing: 22 * scale))
        #endif
    }

    private var fallbackTitle: some View {
        Text(meta.name)
            .font(.appFont(size: 34, weight: .bold))
            .foregroundColor(.white)
            .lineLimit(2)
    }

    /// Source title logo trimmed of surrounding whitespace, or nil when blank
    /// or not a valid URL — in which case `landscapeOverlay` shows the title
    /// text fallback.
    private var landscapeLogoURL: URL? {
        guard let raw = meta.logoUrl?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty else {
            return nil
        }
        return URL(string: raw)
    }

    /// The mark in the bottom corner: the collection a title was started from (not on Up Next),
    /// else AniList's on an AniList title where asked.
    private var shownOrigin: CollectionOriginPresentation? {
        if let collectionOrigin, !continueIsUpNext { return collectionOrigin }
        if let sourceBadge { return sourceBadge }
        // A CloudStream extension's title: its logo.
        if let badge = CS3Badges.badge(for: meta.id) { return badge }
        if showsAniListOrigin, let badge = AnimeSource.badge(for: meta.id) { return badge }
        return nil
    }

    @ViewBuilder
    private func continueBadge(statelessFocus: Bool = false) -> some View {
        #if os(tvOS)
        if statelessFocus {
            if let continueBadgeDisplayText {
                TVAppContinueLabelVisibilityGate(
                    visibilityRaw: cardAppearance.continueWatchingLabels,
                    retainFocusAppearance: retainFocusAppearance
                ) {
                    continueBadgeBody(text: continueBadgeDisplayText, badgeGlassFocused: false)
                }
            }
        } else if showsContinueWatchingLabels, let continueBadgeDisplayText {
            continueBadgeBody(text: continueBadgeDisplayText, badgeGlassFocused: showsBadgeGlass)
        }
        #else
        if showsContinueWatchingLabels, let continueBadgeDisplayText {
            continueBadgeBody(text: continueBadgeDisplayText, badgeGlassFocused: showsBadgeGlass)
        }
        #endif
    }

    @ViewBuilder
    private func continueBadgeBody(text continueBadgeDisplayText: String, badgeGlassFocused: Bool) -> some View {
        if isTVAppBottomUpNextBadge {
            let scale = landscapeOverlayScale
            Text(continueBadgeDisplayText)
                .font(.system(size: 19 * scale, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18 * scale)
                .padding(.bottom, 14 * scale)
        } else {
            let badgeRadius = AppCardStyle.badgeCornerRadius(for: cardCornerRadiusSetting, base: 10)
            Text(continueBadgeDisplayText)
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background {
                    if reduceTransparency {
                        // Solid, so the poster doesn't show through: black under the fill.
                        RoundedRectangle(cornerRadius: badgeRadius, style: .continuous)
                            .fill(Color.black)
                            .overlay(
                                RoundedRectangle(cornerRadius: badgeRadius, style: .continuous)
                                    .fill(continueBadgeFill)
                            )
                    } else if liquidGlassCards {
                        RoundedRectangle(cornerRadius: badgeRadius, style: .continuous)
                            .fill(continueBadgeFill.opacity(0.75))
                            .modifier(
                                LiquidGlassBadgeModifier(
                                    cornerRadius: badgeRadius,
                                    isFocused: badgeGlassFocused
                                )
                            )
                    } else {
                        RoundedRectangle(cornerRadius: badgeRadius, style: .continuous)
                            .fill(continueBadgeFill)
                    }
                }
                .padding(.top, continueBadgeTopInset)
                .padding(.bottom, 16)
                .padding(.horizontal, effectiveLandscape ? 16 : 8)
        }
    }

    /// TV App places Continue Watching / Upcoming status labels (`NEXT UP`, `NEW EPISODE`,
    /// `AIRS …`, etc.) centered at the bottom over the frosted blur with no pill behind them.
    private var isTVAppBottomUpNextBadge: Bool {
        isTVAppLayout && continueIsUpNext && effectiveLandscape
    }

    /// Art from Settings → Custom Poster URL often has its own tags printed
    /// along the top (quality, "New Season", rankings). Over that art the
    /// badge sits below that strip instead of covering it.
    private var continueBadgeTopInset: CGFloat {
        let showsCustomArt = effectiveLandscape
            ? usesLoadedCustomLandscapeArtwork
            : customPortraitArtworkURL != nil
        return showsCustomArt ? 52 : 16
    }

    private var continueBadgeFill: Color {
        guard continueIsUpNext else { return Color.black.opacity(0.72) }
        let badge = (continueUpNextBadgeText ?? "Next Up").uppercased()
        if continueIsPremiere { return Color(red: 0x7C / 255, green: 0x3A / 255, blue: 0xED / 255) }
        if badge == "NEW SEASON" {
            return Color(red: 0xB4 / 255, green: 0x53 / 255, blue: 0x09 / 255)
        } else if badge == "NEW EPISODE" {
            return Color(red: 0x1D / 255, green: 0x4E / 255, blue: 0xD8 / 255)
        } else if badge == "AIRING TODAY"
            || badge == "DIFFUSION AUJOURD'HUI"
            || badge == L10n.string("calendar_home_today_badge", fallback: "AIRING TODAY").uppercased() {
            return Color(red: 0x05 / 255, green: 0x96 / 255, blue: 0x69 / 255)
        } else if badge.hasPrefix("AIRS IN") || badge == "COMING SOON" {
            return Color(red: 0x47 / 255, green: 0x55 / 255, blue: 0x69 / 255)
        } else {
            return Color.black.opacity(0.72)
        }
    }

    private var continueBadgeDisplayText: String? {
        if continueIsUpNext { return continueUpNextBadgeText ?? "Next Up" }
        guard let continueRemainingText else { return nil }
        if isTVAppLayout {
            // TV App shows remaining time beside the progress bar and keeps S# E# in the bottom-left summary.
            return continueProgress == nil ? continueRemainingText : nil
        }
        if let continueEpisodeText {
            return "\(continueEpisodeText) • \(continueRemainingText)"
        }
        return continueRemainingText
    }

    /// Continue Watching: the series is playing in shuffle, and resuming it
    /// keeps going in shuffle. Bottom right, above the progress bar.
    @ViewBuilder
    private var continueShuffleBadge: some View {
        if continueProgress != nil || continueIsUpNext,
           meta.isSeries,
           EpisodeShuffle.shared.isActive(seriesID: meta.id) {
            Image(systemName: "shuffle")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(.white)
                .padding(9)
                .background(Circle().fill(Color.black.opacity(reduceTransparency ? 1 : 0.62)))
                .padding(.trailing, 22)
                .padding(.bottom, continueProgress != nil && !continueIsUpNext ? 32 : 16)
                .frame(width: cardWidth, height: cardHeight, alignment: .bottomTrailing)
                .allowsHitTesting(false)
                .accessibilityLabel(L10n.string("details_shuffle_on", fallback: "Shuffle On"))
        }
    }

    @ViewBuilder
    private func continueProgressOverlay(statelessFocus: Bool = false) -> some View {
        if let continueProgress, !continueIsUpNext {
            let progress = CGFloat(min(max(continueProgress, 0), 1))
            let scale = landscapeOverlayScale
            let inset = 22 * scale
            let barHeight = 8 * scale
            #if os(tvOS)
            if statelessFocus, isTVAppLayout, let continueRemainingText {
                let visibility = CardLabelVisibility(rawValue: cardAppearance.continueWatchingLabels) ?? .always
                if visibility == .always {
                    continueProgressBarWithRemaining(
                        progress: progress,
                        scale: scale,
                        inset: inset,
                        barHeight: barHeight,
                        remainingText: continueRemainingText
                    )
                    .frame(width: cardWidth, height: cardHeight, alignment: .bottomLeading)
                } else {
                    TVAppContinueProgressBarWithRemaining(
                        progress: progress,
                        scale: scale,
                        inset: inset,
                        barHeight: barHeight,
                        cardWidth: cardWidth,
                        remainingText: continueRemainingText,
                        visibilityRaw: cardAppearance.continueWatchingLabels,
                        retainFocusAppearance: retainFocusAppearance
                    )
                    .frame(width: cardWidth, height: cardHeight, alignment: .bottomLeading)
                }
            } else {
                standardContinueProgressOverlay(
                    progress: progress,
                    scale: scale,
                    inset: inset,
                    barHeight: barHeight
                )
            }
            #else
            standardContinueProgressOverlay(
                progress: progress,
                scale: scale,
                inset: inset,
                barHeight: barHeight
            )
            #endif
        }
    }

    private func standardContinueProgressOverlay(
        progress: CGFloat,
        scale: CGFloat,
        inset: CGFloat,
        barHeight: CGFloat
    ) -> some View {
        let showsRemainingBesideBar = isTVAppLayout
            && showsContinueWatchingLabels
            && continueRemainingText != nil

        return Group {
            if showsRemainingBesideBar, let continueRemainingText {
                continueProgressBarWithRemaining(
                    progress: progress,
                    scale: scale,
                    inset: inset,
                    barHeight: barHeight,
                    remainingText: continueRemainingText
                )
            } else {
                VStack {
                    Spacer(minLength: 0)
                    let width = max(0, cardWidth - inset * 2)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.38))
                            .frame(width: width, height: barHeight)

                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(barHeight, width * progress), height: barHeight)
                    }
                    .padding(.leading, inset)
                    .padding(.bottom, 16 * scale)
                }
            }
        }
        .frame(width: cardWidth, height: cardHeight, alignment: .bottomLeading)
    }

    private func continueProgressBarWithRemaining(
        progress: CGFloat,
        scale: CGFloat,
        inset: CGFloat,
        barHeight: CGFloat,
        remainingText: String
    ) -> some View {
        VStack {
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 10 * scale) {
                GeometryReader { barProxy in
                    let barWidth = max(barHeight, barProxy.size.width)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.38))
                            .frame(width: barWidth, height: barHeight)

                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(barHeight, barWidth * progress), height: barHeight)
                    }
                    .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(height: 20 * scale)

                Text(remainingText)
                    .font(.system(size: 20 * scale, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.88))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, inset)
            .padding(.bottom, 14 * scale)
        }
    }

    // MARK: - Computed Properties

    #if os(tvOS)
    private var effectiveHomeLayout: String {
        layoutMode
    }

    /// The focused poster turns into its backdrop after a moment (Settings → Layout → Expand
    /// Focused Poster to Backdrop, Modern layout): its title waits for the wider card and scrolls
    /// only if it doesn't fit even there.
    private var expandsToBackdrop: Bool {
        focusedPosterBackdropEnabled && effectiveHomeLayout == "Modern" && !isEffectivelyAlwaysLandscape
    }

    private var effectivePosterLabels: Bool {
        showPosterLabels
    }

    private var effectiveSmoothFocus: Bool {
        smoothFocusAnimations
    }

    private var animatesBackdropExpansion: Bool {
        expandsWithAnimation ?? smoothFocusAnimations
    }

    private var effectiveFocusHighlighter: Bool {
        focusHighlighterEnabled
    }

    private var isEffectivelyAlwaysLandscape: Bool {
        isAlwaysLandscape || tileShape == .landscape || meta.tileShape == .landscape
    }

    private var isUsingAddonLandscapePoster: Bool {
        // With "Always backdrop with logo" the add-on's landscape poster is not used.
        guard !cardAppearance.landscapeAlwaysBackdropLogo else { return false }
        return Self.isUsingAddonLandscapePoster(
            meta: meta,
            isEffectivelyAlwaysLandscape: isEffectivelyAlwaysLandscape,
            hasCustomLandscapeArtwork: customLandscapeArtworkURL != nil
        )
    }

    static func isUsingAddonLandscapePoster(
        meta: NuvioMeta,
        isEffectivelyAlwaysLandscape: Bool,
        hasCustomLandscapeArtwork: Bool = false
    ) -> Bool {
        guard isEffectivelyAlwaysLandscape,
              let customLandscape = meta.landscapePosterUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !customLandscape.isEmpty else {
            return false
        }
        return !hasCustomLandscapeArtwork
    }

    static func shouldShowLandscapeOverlay(
        meta: NuvioMeta,
        isEffectivelyAlwaysLandscape: Bool,
        isContinueOrUpcomingCard: Bool = false,
        usesLoadedCustomLandscapeArtwork: Bool = false,
        showsPosterTitle: Bool = false
    ) -> Bool {
        if usesLoadedCustomLandscapeArtwork { return false }
        if isUsingAddonLandscapePoster(meta: meta, isEffectivelyAlwaysLandscape: isEffectivelyAlwaysLandscape) {
            return false
        }
        if isContinueOrUpcomingCard { return true }
        if isEffectivelyAlwaysLandscape {
            let hasLogo = meta.logoUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            return hasLogo || !showsPosterTitle
        }
        return true
    }

    private var shouldShowLandscapeOverlay: Bool {
        if usesLoadedCustomLandscapeArtwork { return false }
        if isUsingAddonLandscapePoster { return false }
        if isContinueOrUpcomingCard { return true }
        if isEffectivelyAlwaysLandscape {
            return landscapeLogoURL != nil || !showsPosterTitle
        }
        return true
    }

    private var shouldShowLandscapeGradient: Bool {
        if usesLoadedCustomLandscapeArtwork { return false }
        if isUsingAddonLandscapePoster { return false }
        if isContinueOrUpcomingCard { return true }
        if isEffectivelyAlwaysLandscape {
            return landscapeLogoURL != nil || !showsPosterTitle
        }
        return true
    }

    private var effectiveLandscape: Bool {
        if isEffectivelyAlwaysLandscape { return true }
        return isLandscape && (landscapeArtworkPrepared || landscapeArtworkURL == nil)
    }

    /// TV App: the Apple TV app's sizes, where each shape has a height of its own.
    private var isTVAppLayout: Bool { TVAppHome.isActive(effectiveHomeLayout) }

    /// The card's shape as drawn, for TV App's sizes.
    private var drawnShape: CollectionTileShape {
        if effectiveLandscape { return .landscape }
        return tileShape == .square || meta.tileShape == .square ? .square : .poster
    }

    private var cardWidth: CGFloat {
        if isTVAppLayout {
            return round(TVAppHome.cardSize(drawnShape, continueRow: tvAppContinueRow).width * cardSizeScale)
        }
        if effectiveLandscape {
            return round((effectiveHomeLayout == "Compact" ? 454 : 560) * cardSizeScale)
        }
        if tileShape == .square || meta.tileShape == .square {
            return round((effectiveHomeLayout == "Compact" ? 255 : 315) * cardSizeScale)
        }
        return round((effectiveHomeLayout == "Compact" ? 170 : 210) * cardSizeScale)
    }

    /// Keep the focusable surface aligned with the standard portrait column
    /// when a landscape card is displayed. The artwork remains landscape,
    /// but tvOS should use the leading edge for vertical row matching.
    private var layoutWidth: CGFloat {
        if tileShape == .square || meta.tileShape == .square, !effectiveLandscape {
            return cardWidth
        }
        if isTVAppLayout {
            return round(TVAppHome.cardSize(.poster).width * cardSizeScale)
        }
        return round((effectiveHomeLayout == "Compact" ? 170 : 210) * cardSizeScale)
    }

    private var cardHeight: CGFloat {
        if isTVAppLayout {
            return round(TVAppHome.cardSize(drawnShape, continueRow: tvAppContinueRow).height * cardSizeScale)
        }
        return round((effectiveHomeLayout == "Compact" ? 255 : 315) * cardSizeScale)
    }

    private var totalCardHeight: CGFloat {
        cardHeight + (showsPosterTitle ? 36 : 0)
    }

    /// TV App's landscape cards are 320 or 410 wide instead of 560, so the text, logo and
    /// progress bar drawn over them are smaller too.
    private var landscapeOverlayScale: CGFloat {
        isTVAppLayout ? 0.8 : 1
    }

    private var landscapeLogoWidth: CGFloat {
        275 * landscapeOverlayScale
    }

    private var landscapeLogoHeight: CGFloat {
        84 * landscapeOverlayScale
    }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    private var landscapeArtworkURL: String? {
        if continueEpisodeText != nil,
           let continueEpisodeArtworkURL, !continueEpisodeArtworkURL.isEmpty {
            return continueEpisodeArtworkURL
        }
        if let customLandscapeArtworkURL { return customLandscapeArtworkURL }
        return originalLandscapeArtworkURL
    }

    private var originalLandscapeArtworkURL: String? {
        Self.resolvedLandscapeArtworkURL(
            meta: meta,
            isEffectivelyAlwaysLandscape: isEffectivelyAlwaysLandscape,
            continueEpisodeText: continueEpisodeText,
            continueEpisodeArtworkURL: continueEpisodeArtworkURL,
            alwaysBackdrop: cardAppearance.landscapeAlwaysBackdropLogo
        )
    }

    static func preferredArtworkRequest(
        meta: NuvioMeta,
        tileShape: CollectionTileShape,
        homeLayout: String,
        isContinueOrUpcomingCard: Bool = false,
        continueEpisodeText: String? = nil,
        continueEpisodeArtworkURL: String? = nil,
        customPosterURLPattern: String = "",
        customPosterScreen: CustomPosterScreen = .home,
        customPosterEnabledScreens: String = "all",
        cardSizeScale: CGFloat = 1.0,
        displayScale: CGFloat = 2.0
    ) -> PosterArtworkCache.PrefetchRequest? {
        let effectiveLayout = homeLayout == "Classic" ? "Modern" : homeLayout
        // TV App: a landscape tile asks for TV App's Continue Watching size, at which PosterCard
        // draws Continue Watching, Upcoming and Today (`isContinueOrUpcomingCard`). Any other
        // tile asks for the poster size: Home passes .poster for its grid rows, and
        // PosterGridCard draws every title there at that size, square ones too.
        let isTVApp = TVAppHome.isActive(effectiveLayout)
        let tvAppSize = TVAppHome.cardSize(
            tileShape == .landscape ? .landscape : .poster,
            continueRow: isContinueOrUpcomingCard
        )
        let cardHeight: CGFloat = isTVApp
            ? round(tvAppSize.height * cardSizeScale)
            : round((effectiveLayout == "Compact" ? 255 : 315) * cardSizeScale)
        let isAlwaysLandscape = tileShape == .landscape
        let width: CGFloat
        let rawURL: String?

        if isAlwaysLandscape {
            width = isTVApp
                ? round(tvAppSize.width * cardSizeScale)
                : round((effectiveLayout == "Compact" ? 454 : 560) * cardSizeScale)
            if continueEpisodeText != nil,
               let continueEpisodeArtworkURL, !continueEpisodeArtworkURL.isEmpty {
                rawURL = continueEpisodeArtworkURL
            } else {
                rawURL = CustomPosterURLResolver.resolve(
                    pattern: customPosterURLPattern,
                    meta: meta,
                    screen: customPosterScreen,
                    enabledScreens: customPosterEnabledScreens,
                    shape: "landscape"
                ) ?? resolvedLandscapeArtworkURL(
                    meta: meta,
                    isEffectivelyAlwaysLandscape: true,
                    continueEpisodeText: continueEpisodeText,
                    continueEpisodeArtworkURL: continueEpisodeArtworkURL
                )
            }
        } else if tileShape == .square || meta.tileShape == .square {
            width = isTVApp ? round(tvAppSize.width * cardSizeScale) : cardHeight
            rawURL = CustomPosterURLResolver.resolve(
                pattern: customPosterURLPattern,
                meta: meta,
                screen: customPosterScreen,
                enabledScreens: customPosterEnabledScreens,
                shape: "square"
            ) ?? meta.posterUrl
        } else {
            width = isTVApp
                ? round(tvAppSize.width * cardSizeScale)
                : round((effectiveLayout == "Compact" ? 170 : 210) * cardSizeScale)
            rawURL = CustomPosterURLResolver.resolve(
                pattern: customPosterURLPattern,
                meta: meta,
                screen: customPosterScreen,
                enabledScreens: customPosterEnabledScreens,
                shape: "poster"
            ) ?? meta.posterUrl
        }

        guard let trimmed = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let url = URL(string: trimmed) else {
            return nil
        }
        let maxPixelSize = max(160, Int(ceil(max(width, cardHeight) * displayScale)))
        return PosterArtworkCache.PrefetchRequest(url: url, maxPixelSize: maxPixelSize)
    }

    static func resolvedLandscapeArtworkURL(
        meta: NuvioMeta,
        isEffectivelyAlwaysLandscape: Bool,
        continueEpisodeText: String? = nil,
        continueEpisodeArtworkURL: String? = nil,
        alwaysBackdrop: Bool = false
    ) -> String? {
        if continueEpisodeText != nil,
           let continueEpisodeArtworkURL, !continueEpisodeArtworkURL.isEmpty {
            return continueEpisodeArtworkURL
        }
        // "Always backdrop with logo" skips the landscape posters, so the
        // card shows the backdrop with the logo drawn over it.
        if isEffectivelyAlwaysLandscape, !alwaysBackdrop {
            if let customLandscape = meta.landscapePosterUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !customLandscape.isEmpty {
                return customLandscape
            }
            if meta.posterShape == "landscape" || meta.tileShape == .landscape {
                return meta.posterUrl ?? meta.backgroundUrl
            }
        }
        return meta.backgroundUrl ?? meta.landscapePosterUrl ?? meta.posterUrl
    }

    private var customPortraitArtworkURL: String? {
        CustomPosterURLResolver.resolve(
            pattern: customPosterURLPattern,
            meta: meta,
            screen: customPosterScreen,
            enabledScreens: customPosterEnabledScreens,
            shape: tileShape == .square || meta.tileShape == .square ? "square" : "poster"
        )
    }

    private var customLandscapeArtworkURL: String? {
        guard !cardAppearance.landscapeAlwaysBackdropLogo else { return nil }
        return CustomPosterURLResolver.resolve(
            pattern: customPosterURLPattern,
            meta: meta,
            screen: customPosterScreen,
            enabledScreens: customPosterEnabledScreens,
            shape: "landscape"
        )
    }

    private var portraitArtworkFallbackURL: String? {
        customPortraitArtworkURL == nil ? nil : meta.posterUrl
    }

    private var landscapeArtworkFallbackURL: String? {
        if isContinueOrUpcomingCard, continueEpisodeText != nil {
            return meta.backdropUrl
        }
        return customLandscapeArtworkURL == nil ? nil : originalLandscapeArtworkURL
    }

    private var usesLoadedCustomLandscapeArtwork: Bool {
        !isContinueOrUpcomingCard
            && customLandscapeArtworkURL != nil
            && loadedCustomLandscapeArtworkURL == customLandscapeArtworkURL
    }

    private var imageUrl: String? {
        if effectiveLandscape {
            return landscapeArtworkURL
        }
        return customPortraitArtworkURL ?? meta.posterUrl
    }

    private var landscapePreloadURL: String? {
        guard !effectiveLandscape else { return nil }
        return landscapePreloadArmed || isLandscape ? landscapeArtworkURL : nil
    }

    private var artworkDecodeWidth: CGFloat {
        effectiveLandscape ? landscapeArtworkDecodeWidth : cardWidth
    }

    private var landscapeArtworkDecodeWidth: CGFloat {
        if isTVAppLayout {
            return round(TVAppHome.cardSize(.landscape, continueRow: tvAppContinueRow).width * cardSizeScale)
        }
        return round((effectiveHomeLayout == "Compact" ? 454 : 560) * cardSizeScale)
    }

    /// No ring on TV App's page: the focused card grows instead (`TVAppFocusLift`).
    private var focusedBorderWidth: CGFloat {
        guard showsFocusedAppearance, !tvAppPage else { return 0 }
        return effectiveFocusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width
    }

    private func reportNativeFocus(_ focused: Bool) {
        if focused { onFocus?(meta) } else { onBlur?(meta) }
    }

    // Only the focused card casts a shadow. A shadow is drawn in a pass of its own for each
    // card, every frame a row moves, and the faint one under resting cards barely shows on
    // the dark background. On TV App's page `TVAppFocusLift` draws the shadow instead.
    private var shadowOpacity: Double {
        showsFocusedAppearance && !tvAppPage ? 0.24 : 0
    }

    private var shadowRadius: CGFloat {
        showsFocusedAppearance && !tvAppPage ? 10 : 0
    }

    private var titleColor: Color {
        let base: Color = tvAppLightPage ? TVAppHome.text : .white
        return showsFocusedAppearance ? base : base.opacity(tvAppLightPage ? 0.7 : 0.55)
    }

    private var showsFocusedAppearance: Bool {
        isFocused || retainFocusAppearance
    }

    /// The badge's glass comes in once focus rests on the card, as the card's own did.
    private var showsBadgeGlass: Bool {
        showsFocusedAppearance && landscapePreloadArmed
    }

    private var showsPosterTitle: Bool {
        effectivePosterLabels
    }

    private var isContinueOrUpcomingCard: Bool {
        continueProgress != nil || continueIsUpNext || continueRemainingText != nil || continueEpisodeText != nil || continueUpNextBadgeText != nil
    }

    private var needsFocusedCardWork: Bool {
        if expandsToBackdrop { return true }
        if effectiveLandscape && trailersEnabled && !isContinueOrUpcomingCard && meta.supportsTrailerLookup {
            return true
        }
        if cardAppearance.animatedArtworkOnFocus,
           let url = imageUrl,
           AnimatedArtworkMode.isAnimatedImageURL(url) {
            return true
        }
        return false
    }

    private var trailerActivationIdentity: String {
        "\(isFocused)\u{1f}\(effectiveLandscape)\u{1f}\(trailersEnabled)\u{1f}\(trailerDelay)\u{1f}\(isContinueOrUpcomingCard)"
    }

    private var isTrailerPreviewVisible: Bool {
        !isContinueOrUpcomingCard && isTrailerPreviewActive && isTrailerPreviewReady && !didFinishTrailerPreview
    }

    private func cancelTrailerPreview() {
        isTrailerPreviewActive = false
        isTrailerPreviewReady = false
    }

    private func finishTrailerPreview() {
        isTrailerPreviewActive = false
        isTrailerPreviewReady = false
        didFinishTrailerPreview = true
    }
    #else
    private var cardWidth: CGFloat {
        150
    }

    private var layoutWidth: CGFloat {
        150
    }

    private var cardHeight: CGFloat {
        225
    }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 8)
    }

    private var landscapeLogoWidth: CGFloat {
        0
    }

    private var landscapeLogoHeight: CGFloat {
        0
    }

    private var imageUrl: String? {
        meta.posterUrl
    }

    private var landscapePreloadURL: String? {
        nil
    }

    private var artworkDecodeWidth: CGFloat {
        cardWidth
    }

    private var landscapeArtworkDecodeWidth: CGFloat {
        cardWidth
    }

    private var effectiveLandscape: Bool {
        false
    }

    private var focusedBorderWidth: CGFloat {
        0
    }

    private var shadowOpacity: Double {
        !AppleTVCapability.current.supportsLiquidGlass ? 0 : 0.2
    }

    private var showsBadgeGlass: Bool {
        false
    }

    private var shadowRadius: CGFloat {
        4
    }

    private var titleColor: Color {
        .primary
    }

    private var totalCardHeight: CGFloat {
        cardHeight
    }

    private var showsPosterTitle: Bool {
        false
    }
    #endif
}

// Home's vertical offset animates at the parent level. Without an equality
// boundary, every parent focus update rebuilds the full poster subtree for
// every mounted row, even though almost every card is unchanged. Keep dynamic
// focus bindings inside the retained subtree while invalidating it only when a
// value that affects the card's rendering or focus eligibility changes.
extension PosterCard: Equatable {
    static func == (lhs: PosterCard, rhs: PosterCard) -> Bool {
        lhs.meta.id == rhs.meta.id
            && lhs.customPosterScreen == rhs.customPosterScreen
            && lhs.meta.name == rhs.meta.name
            && lhs.meta.posterUrl == rhs.meta.posterUrl
            && lhs.meta.backgroundUrl == rhs.meta.backgroundUrl
            && lhs.meta.landscapePosterUrl == rhs.meta.landscapePosterUrl
            && lhs.meta.logoUrl == rhs.meta.logoUrl
            && lhs.meta.imdbId == rhs.meta.imdbId
            && lhs.meta.tmdbId == rhs.meta.tmdbId
            && lhs.meta.type == rhs.meta.type
            && lhs.meta.trailerYtIds == rhs.meta.trailerYtIds
            && lhs.meta.trailerStreams == rhs.meta.trailerStreams
            && lhs.isLandscape == rhs.isLandscape
            && lhs.isAlwaysLandscape == rhs.isAlwaysLandscape
            && lhs.tileShape == rhs.tileShape
            && lhs.continueProgress == rhs.continueProgress
            && lhs.continueRemainingText == rhs.continueRemainingText
            && lhs.continueEpisodeText == rhs.continueEpisodeText
            && lhs.continueEpisodeTitleText == rhs.continueEpisodeTitleText
            && lhs.continueEpisodeArtworkURL == rhs.continueEpisodeArtworkURL
            && lhs.continueIsUpNext == rhs.continueIsUpNext
            && lhs.continueEpisodeSpoilerRevealable == rhs.continueEpisodeSpoilerRevealable
            && lhs.revealNextEpisodeSpoilers == rhs.revealNextEpisodeSpoilers
            && lhs.continueIsPremiere == rhs.continueIsPremiere
            && lhs.continueUpNextBadgeText == rhs.continueUpNextBadgeText
            && lhs.showsWatchedBadge == rhs.showsWatchedBadge
            && lhs.shouldRequestInitialFocus == rhs.shouldRequestInitialFocus
            && lhs.externalFocusValue == rhs.externalFocusValue
            && lhs.cardIndex == rhs.cardIndex
            && (lhs.onLongPress != nil) == (rhs.onLongPress != nil)
            && (lhs.onOpenDetails != nil) == (rhs.onOpenDetails != nil)
            && (lhs.onPlayManually != nil) == (rhs.onPlayManually != nil)
            && (lhs.onStartFromBeginning != nil) == (rhs.onStartFromBeginning != nil)
            && (lhs.onRemoveFromContinueWatching != nil) == (rhs.onRemoveFromContinueWatching != nil)
            && lhs.layoutMode == rhs.layoutMode
            && lhs.showPosterLabels == rhs.showPosterLabels
            && lhs.smoothFocusAnimations == rhs.smoothFocusAnimations
            && lhs.expandsWithAnimation == rhs.expandsWithAnimation
            && lhs.focusHighlighterEnabled == rhs.focusHighlighterEnabled
            && lhs.retainFocusAppearance == rhs.retainFocusAppearance
            && lhs.allowsFocus == rhs.allowsFocus
            && lhs.focusCallbackContext == rhs.focusCallbackContext
            && lhs.buildsLater == rhs.buildsLater
            && lhs.isWatched == rhs.isWatched
    }
}

#if os(tvOS)
final class TrailerPlayerLayerView: UIView {
    weak var trackedPlayer: AVPlayer?
    var sharesPlayer = false

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override static var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspectFill
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        playerLayer.videoGravity = .resizeAspectFill
        backgroundColor = .clear
    }
}

struct TrailerPlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    var currentItem: AVPlayerItem? = nil
    var videoGravity: AVLayerVideoGravity = .resizeAspectFill
    /// Another surface takes the player over (Details' backdrop and its fullscreen trailer): when
    /// this one goes away, it only lets go of the player instead of emptying it.
    var sharesPlayer = false
    var onLayerAvailable: ((AVPlayerLayer) -> Void)? = nil
    let onReadyForDisplay: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReadyForDisplay: onReadyForDisplay)
    }

    func makeUIView(context: Context) -> TrailerPlayerLayerView {
        let view = TrailerPlayerLayerView()
        view.playerLayer.videoGravity = videoGravity
        view.trackedPlayer = player
        view.sharesPlayer = sharesPlayer
        view.playerLayer.player = player
        context.coordinator.observe(layer: view.playerLayer, player: player, currentItem: currentItem)
        if let onLayerAvailable {
            let layer = view.playerLayer
            DispatchQueue.main.async {
                onLayerAvailable(layer)
            }
        }
        return view
    }

    func updateUIView(_ uiView: TrailerPlayerLayerView, context: Context) {
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
        if uiView.trackedPlayer !== player {
            uiView.trackedPlayer = player
            uiView.playerLayer.player = player
            context.coordinator.observe(layer: uiView.playerLayer, player: player, currentItem: currentItem)
            if let onLayerAvailable {
                let layer = uiView.playerLayer
                DispatchQueue.main.async {
                    onLayerAvailable(layer)
                }
            }
        } else if context.coordinator.needsReobserve(currentItem: currentItem) {
            context.coordinator.observe(layer: uiView.playerLayer, player: player, currentItem: currentItem)
        } else {
            context.coordinator.checkReadiness(layer: uiView.playerLayer)
        }
    }

    static func dismantleUIView(_ uiView: TrailerPlayerLayerView, coordinator: Coordinator) {
        uiView.isHidden = true
        coordinator.cleanup(deferKVODisposal: true)
        let player = uiView.trackedPlayer
        uiView.trackedPlayer = nil
        if uiView.sharesPlayer {
            uiView.playerLayer.player = nil
        } else if let player {
            TrailerPlayerHolder.detachLayerAfterTeardown(uiView: uiView, player: player)
        }
    }

    final class Coordinator {
        private static let observerQueue = DispatchQueue(
            label: "tv.nuvio.trailer-surface.observer",
            qos: .userInitiated
        )

        private final class TimeObserverBox: @unchecked Sendable {
            var token: Any?
            weak var player: AVPlayer?
            var activeGeneration: UInt64 = 0
        }

        private let onReadyForDisplay: () -> Void
        private var readyObserver: NSKeyValueObservation?
        private var currentItemObserver: NSKeyValueObservation?
        private var itemStatusObserver: NSKeyValueObservation?
        private weak var observedPlayer: AVPlayer?
        private weak var observedLayer: AVPlayerLayer?
        private weak var observedItem: AVPlayerItem?
        private let timeObserverBox = TimeObserverBox()
        private var observerGeneration: UInt64 = 0
        private var didNotify = false

        init(onReadyForDisplay: @escaping () -> Void) {
            self.onReadyForDisplay = onReadyForDisplay
        }

        func needsReobserve(currentItem: AVPlayerItem?) -> Bool {
            guard let currentItem else { return false }
            return currentItem !== observedItem
        }

        func observe(layer: AVPlayerLayer, player: AVPlayer, currentItem: AVPlayerItem? = nil) {
            cleanup()
            self.observedPlayer = player
            self.observedLayer = layer
            self.observedItem = currentItem
            self.didNotify = false
            self.observerGeneration &+= 1
            let expectedGeneration = self.observerGeneration

            if layer.isReadyForDisplay {
                notifyReady()
                return
            }

            readyObserver = layer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
                if layer.isReadyForDisplay {
                    self?.notifyReady()
                }
            }

            currentItemObserver = player.observe(\.currentItem, options: [.new]) { [weak self] _, change in
                guard let self else { return }
                let newItem = change.newValue ?? nil
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.observerGeneration == expectedGeneration, !self.didNotify else { return }
                    self.observedItem = newItem
                    self.observeCurrentItem(newItem)
                }
            }

            if let currentItem {
                observeCurrentItem(currentItem)
            } else {
                Self.observerQueue.async { [weak self, weak player] in
                    guard let player else { return }
                    let item = player.currentItem
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.observerGeneration == expectedGeneration, !self.didNotify, let item else { return }
                        self.observedItem = item
                        self.observeCurrentItem(item)
                    }
                }
            }

            let box = timeObserverBox
            Self.observerQueue.async { [weak self, weak player] in
                guard let player, box.activeGeneration < expectedGeneration else { return }
                box.activeGeneration = expectedGeneration
                if let oldToken = box.token, let oldPlayer = box.player {
                    oldPlayer.removeTimeObserver(oldToken)
                    box.token = nil
                    box.player = nil
                }
                let token = player.addPeriodicTimeObserver(
                    forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                    queue: Self.observerQueue
                ) { [weak self] time in
                    if time.seconds > 0 {
                        self?.notifyReady()
                    }
                }
                if box.activeGeneration == expectedGeneration {
                    box.player = player
                    box.token = token
                } else {
                    player.removeTimeObserver(token)
                }
            }
        }

        func checkReadiness(layer: AVPlayerLayer) {
            if !didNotify && layer.isReadyForDisplay {
                notifyReady()
            }
        }

        private func observeCurrentItem(_ item: AVPlayerItem?) {
            itemStatusObserver?.invalidate()
            itemStatusObserver = nil
            guard let item else { return }
            if item.status == .readyToPlay {
                notifyReady()
                return
            }
            itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                if item.status == .readyToPlay {
                    self?.notifyReady()
                }
            }
        }

        private func notifyReady() {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.didNotify, self.observedLayer != nil else { return }
                self.didNotify = true
                self.cleanup()
                self.onReadyForDisplay()
            }
        }

        func cleanup(deferKVODisposal: Bool = false) {
            observerGeneration &+= 1
            let clearedGeneration = observerGeneration
            let readyObs = readyObserver
            readyObserver = nil
            let itemObs = itemStatusObserver
            itemStatusObserver = nil
            let currentItemObs = currentItemObserver
            currentItemObserver = nil
            observedPlayer = nil
            observedLayer = nil
            observedItem = nil
            if !deferKVODisposal {
                readyObs?.invalidate()
                itemObs?.invalidate()
                currentItemObs?.invalidate()
            }
            let box = timeObserverBox
            Self.observerQueue.async {
                if deferKVODisposal {
                    readyObs?.invalidate()
                    itemObs?.invalidate()
                    currentItemObs?.invalidate()
                }
                if clearedGeneration > box.activeGeneration {
                    box.activeGeneration = clearedGeneration
                }
                if let token = box.token, let oldPlayer = box.player {
                    oldPlayer.removeTimeObserver(token)
                }
                box.token = nil
                box.player = nil
            }
        }

        deinit {
            cleanup()
        }
    }
}

/// Holds an `AVPlayer` for SwiftUI trailer surfaces so body rebuilds never
/// eagerly allocate and discard a throwaway `AVPlayer` (and its `PlayerRemoteXPC`
/// connection) on the main thread, prepares/loads `AVPlayerItem` instances and
/// drives playback/observer operations off the main thread, and detaches/releases
/// active players off the main thread.
// Main-actor confined for all UI/layer state; `AVPlayer` lifecycle/control run on dedicated queues.
class TrailerPlayerHolder: ObservableObject, @unchecked Sendable {
    enum PrepareResult {
        case invalidItem
        case cancelled
        case ready(AVPlayer, AVPlayerItem)
    }

    private final class ObserverState: @unchecked Sendable {
        var token: Any?
        weak var player: AVPlayer?
    }

    private static let teardownQueue = DispatchQueue(
        label: "tv.nuvio.trailer-preview.teardown",
        qos: .utility
    )
    private static let preparationQueue = DispatchQueue(
        label: "tv.nuvio.trailer-preview.prepare",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let controlQueue = DispatchQueue(
        label: "tv.nuvio.trailer-preview.control",
        qos: .userInitiated
    )

    @Published private(set) var player: AVPlayer?
    @MainActor private(set) var currentItem: AVPlayerItem?
    weak var attachedLayer: AVPlayerLayer?
    var latestPlaybackSeconds: Double = 0
    var latestPlaybackSource: TrailerPlaybackSource?

    private let observerState = ObserverState()
    private var loadGeneration: UInt64 = 0

    init() {}

    @MainActor
    @discardableResult
    func ensurePlayer() -> AVPlayer {
        if let player {
            return player
        }
        let created = AVPlayer()
        player = created
        return created
    }

    @MainActor
    func prepareAndLoad(
        itemBuilder: @escaping () -> AVPlayerItem?,
        soundEnabled: Bool,
        shouldPlay: Bool
    ) async -> PrepareResult {
        if currentItem != nil {
            detachAndReleasePlayer()
        }
        loadGeneration &+= 1
        let generation = loadGeneration
        let reusableEmptyPlayer = (currentItem == nil) ? player : nil

        let result: (AVPlayer, AVPlayerItem)? = await withCheckedContinuation { continuation in
            Self.preparationQueue.async {
                guard let item = itemBuilder() else {
                    continuation.resume(returning: nil)
                    return
                }
                let targetPlayer = reusableEmptyPlayer ?? AVPlayer()
                targetPlayer.isMuted = !soundEnabled
                targetPlayer.volume = soundEnabled ? 1 : 0
                targetPlayer.replaceCurrentItem(with: item)
                if shouldPlay {
                    targetPlayer.play()
                }
                continuation.resume(returning: (targetPlayer, item))
            }
        }

        guard let (preparedPlayer, item) = result else {
            return .invalidItem
        }
        if Task.isCancelled || loadGeneration != generation {
            if preparedPlayer !== player {
                Self.releasePlayerOffMain(preparedPlayer)
            }
            return .cancelled
        }
        currentItem = item
        if player !== preparedPlayer {
            player = preparedPlayer
        }
        return .ready(preparedPlayer, item)
    }

    @MainActor
    func play() {
        guard let target = player else { return }
        controlQueue.async {
            target.play()
        }
    }

    @MainActor
    func pause() {
        guard let target = player else { return }
        controlQueue.async {
            target.pause()
        }
    }

    @MainActor
    func setSoundEnabled(_ soundEnabled: Bool, activateAudioSession: Bool = false) {
        if let target = player {
            controlQueue.async {
                target.isMuted = !soundEnabled
                target.volume = soundEnabled ? 1 : 0
            }
        }
        if soundEnabled && activateAudioSession {
            PlaybackAudioSession.activateMoviePlayback()
        }
    }

    @MainActor
    func trackPlaybackTime(
        on player: AVPlayer,
        item: AVPlayerItem? = nil,
        interval: CMTime = CMTime(seconds: 0.25, preferredTimescale: 600),
        onTick: ((Double, Double) -> Void)? = nil
    ) {
        let trackedItem = item ?? currentItem
        let observerState = self.observerState
        let queue = self.controlQueue
        queue.async { [weak self, weak player, weak trackedItem] in
            if let token = observerState.token, let observerPlayer = observerState.player {
                observerPlayer.removeTimeObserver(token)
                observerState.token = nil
                observerState.player = nil
            }
            guard let player else { return }
            let token = player.addPeriodicTimeObserver(
                forInterval: interval,
                queue: queue
            ) { [weak self, weak player, weak trackedItem] time in
                let seconds = time.seconds
                let duration = onTick == nil
                    ? .nan
                    : (trackedItem ?? player?.currentItem)?.duration.seconds ?? .nan
                guard seconds.isFinite && seconds >= 0 else { return }
                DispatchQueue.main.async {
                    if seconds > 0.1 {
                        self?.latestPlaybackSeconds = seconds
                    }
                    onTick?(seconds, duration)
                }
            }
            observerState.player = player
            observerState.token = token
        }
    }

    @MainActor
    func cleanupTimeObserver() {
        let observerState = self.observerState
        controlQueue.async {
            if let token = observerState.token, let observerPlayer = observerState.player {
                observerPlayer.removeTimeObserver(token)
            }
            observerState.token = nil
            observerState.player = nil
        }
    }

    @MainActor
    static func detachLayerAfterTeardown(uiView: TrailerPlayerLayerView, player: AVPlayer) {
        uiView.isHidden = true
        uiView.trackedPlayer = nil
        teardownQueue.async {
            player.pause()
            player.replaceCurrentItem(with: nil)
            DispatchQueue.main.async {
                uiView.playerLayer.player = nil
            }
        }
    }

    @MainActor
    func detachAndReleasePlayer(deferLayerDetach: Bool = false) {
        loadGeneration &+= 1
        let hadItem = currentItem != nil
        let detachedLayer = attachedLayer
        attachedLayer = nil
        currentItem = nil
        latestPlaybackSeconds = 0
        latestPlaybackSource = nil
        let oldPlayer = player
        player = nil
        let observerState = self.observerState
        if deferLayerDetach && hadItem && oldPlayer != nil {
            detachedLayer?.isHidden = true
            let teardownTarget = oldPlayer!
            controlQueue.async {
                if let token = observerState.token, let observerPlayer = observerState.player {
                    observerPlayer.removeTimeObserver(token)
                }
                observerState.token = nil
                observerState.player = nil
                Self.teardownQueue.async {
                    teardownTarget.pause()
                    teardownTarget.replaceCurrentItem(with: nil)
                    if let detachedLayer {
                        DispatchQueue.main.async {
                            detachedLayer.player = nil
                        }
                    }
                }
            }
            return
        }
        detachedLayer?.player = nil
        controlQueue.async {
            if let token = observerState.token, let observerPlayer = observerState.player {
                observerPlayer.removeTimeObserver(token)
            }
            observerState.token = nil
            observerState.player = nil
            if let oldPlayer {
                Self.releasePlayerOffMain(oldPlayer)
            }
        }
    }

    private static func releasePlayerOffMain(_ oldPlayer: AVPlayer) {
        teardownQueue.async {
            oldPlayer.pause()
            oldPlayer.replaceCurrentItem(with: nil)
        }
    }

    deinit {
        if Thread.isMainThread {
            attachedLayer?.player = nil
        }
        attachedLayer = nil
        let oldPlayer = player
        let observerState = self.observerState
        let controlQueue = self.controlQueue
        controlQueue.async {
            if let token = observerState.token, let observerPlayer = observerState.player {
                observerPlayer.removeTimeObserver(token)
            }
            observerState.token = nil
            observerState.player = nil
            if let oldPlayer {
                Self.releasePlayerOffMain(oldPlayer)
            }
        }
    }
}

/// Shared video preview for Home cards and the focused Grid hero.
struct TrailerPreviewPlayer: View {
    let meta: NuvioMeta
    /// Prepare while the caller's delay runs; playback and visibility remain
    /// gated by its activation state.
    let isActive: Bool
    @Binding var soundEnabled: Bool
    let onPlaybackReady: () -> Void
    let onPlaybackFinished: () -> Void
    var onPlaybackProgress: ((Double, Double) -> Void)? = nil
    var onPlaybackUnavailable: (() -> Void)? = nil

    @StateObject private var playerHolder = TrailerPlayerHolder()
    @State private var isRenderReady = false
    @State private var currentPlaybackSource: TrailerPlaybackSource?
    @State private var diagnosticObserver: TrailerAVPlayerDiagnosticObserver?
    @State private var itemStatusObserver: NSKeyValueObservation?
    @State private var failedToEndObserver: NSObjectProtocol?
    @State private var didReportUnavailable = false
    @State private var isPlaybackUnavailable = false
    @State private var playbackActiveOverride: Bool?
    @Environment(\.cardAppearance) private var cardAppearance
    private let resolver = YouTubeTrailerResolver.shared

    var body: some View {
        Group {
            if let player = playerHolder.player {
                TrailerPlayerSurface(
                    player: player,
                    currentItem: playerHolder.currentItem,
                    onLayerAvailable: { layer in
                        playerHolder.attachedLayer = layer
                    }
                ) {
                    guard !isRenderReady else { return }
                    isRenderReady = true
                    if wantsPlayback {
                        onPlaybackReady()
                    }
                }
            } else {
                Color.clear
            }
        }
        // Keep the landscape artwork visible while the trailer URL is
        // resolving and buffering, only revealing the video when decoded & ready.
        .opacity(isVisible ? 1 : 0)
        .animation(.easeInOut(duration: 0.32), value: isVisible)
        .allowsHitTesting(false)
        .onAppear {
            playbackActiveOverride = isActive
        }
        .task(id: previewIdentity) {
            await startPreview()
        }
        .onChange(of: isActive) { _, active in
            playbackActiveOverride = active
            guard playerHolder.player != nil else { return }
            if active {
                if isPlaybackUnavailable {
                    reportPlaybackUnavailable()
                    return
                }
                playerHolder.setSoundEnabled(soundEnabled, activateAudioSession: true)
                playerHolder.play()
                if isRenderReady { onPlaybackReady() }
            } else {
                playerHolder.pause()
            }
        }
        .onChange(of: soundEnabled) { _, soundEnabled in
            guard playerHolder.player != nil else { return }
            playerHolder.setSoundEnabled(soundEnabled, activateAudioSession: wantsPlayback)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime).receive(on: RunLoop.main)
        ) { notification in
            guard let item = notification.object as? AVPlayerItem,
                  let currentItem = playerHolder.currentItem,
                  item === currentItem else {
                return
            }
            onPlaybackFinished()
        }
        .onDisappear {
            playbackActiveOverride = false
            isRenderReady = false
            let diag = diagnosticObserver
            diagnosticObserver = nil
            let statusObs = itemStatusObserver
            itemStatusObserver = nil
            if let failedToEndObserver {
                NotificationCenter.default.removeObserver(failedToEndObserver)
                self.failedToEndObserver = nil
            }
            if diag != nil || statusObs != nil {
                DispatchQueue.global(qos: .utility).async {
                    diag?.invalidate()
                    statusObs?.invalidate()
                }
            }
            playerHolder.cleanupTimeObserver()
            let seconds = playerHolder.latestPlaybackSeconds
            if seconds > 0.1 && !seconds.isNaN && !seconds.isInfinite {
                TrailerPlaybackHandoff.shared.recordHandoff(
                    metaId: meta.id,
                    time: seconds,
                    playbackSource: playerHolder.latestPlaybackSource ?? currentPlaybackSource
                )
            }
            playerHolder.detachAndReleasePlayer(deferLayerDetach: true)
        }
    }

    private var previewIdentity: String {
        let streams = meta.trailerStreams?.map(\.url).joined(separator: ",") ?? ""
        return "\(meta.id)\u{1f}\(meta.trailerYtIds?.joined(separator: ",") ?? "")\u{1f}\(streams)\u{1f}\(TrailerSettings.resolutionIdentity())"
    }

    private var isVisible: Bool {
        isActive && isRenderReady
    }

    // The resolving task can outlive the View value that launched it. Read
    // shared state after suspension instead of that value's initial isActive.
    private var wantsPlayback: Bool { playbackActiveOverride ?? isActive }

    @MainActor
    private func startPreview() async {
        isRenderReady = false
        didReportUnavailable = false
        isPlaybackUnavailable = false
        diagnosticObserver?.invalidate()
        diagnosticObserver = nil
        playerHolder.cleanupTimeObserver()
        cleanupFailureObservers()

        let playbackSource = await resolver.resolvePreview(for: meta)
        guard !Task.isCancelled else { return }
        let diagToken = TrailerPlaybackDiagnostics.shared.recordResolution(
            meta: meta,
            context: "Card Preview",
            source: playbackSource
        )
        guard let playbackSource else {
            reportPlaybackUnavailable()
            return
        }

        currentPlaybackSource = playbackSource
        playerHolder.latestPlaybackSource = playbackSource
        playerHolder.latestPlaybackSeconds = 0

        let initialSound = soundEnabled
        let initialWantsPlayback = wantsPlayback
        // Settings → Focus Preview → Trailer Start Time.
        let startSeconds = min(max(cardAppearance.trailerStartSeconds, 0), 5)
        let result = await playerHolder.prepareAndLoad(
            itemBuilder: {
                let item = playbackSource.makePlayerItem(preferredForwardBufferDuration: 2.0)
                if startSeconds > 0 {
                    // No completion handler: AVFoundation raises an exception for
                    // one on an item that is not ready yet. Without one the seek is
                    // held until the item loads.
                    item?.seek(to: CMTime(seconds: Double(startSeconds), preferredTimescale: 600), completionHandler: nil)
                }
                return item
            },
            soundEnabled: initialSound,
            shouldPlay: initialWantsPlayback
        )
        switch result {
        case .invalidItem:
            TrailerPlaybackDiagnostics.shared.recordPlaybackFailed(token: diagToken, errorDescription: "Invalid trailer URL")
            guard !Task.isCancelled else { return }
            reportPlaybackUnavailable()
            return
        case .cancelled:
            return
        case .ready(let player, let item):
            diagnosticObserver = TrailerAVPlayerDiagnosticObserver(item: item, token: diagToken)
            observePlaybackFailure(for: item)
            setupTimeObserver(for: player, item: item)

            let currentSound = soundEnabled
            let currentWantsPlayback = wantsPlayback
            if currentSound != initialSound || (currentSound && currentWantsPlayback) {
                playerHolder.setSoundEnabled(currentSound, activateAudioSession: currentWantsPlayback)
            }
            if currentWantsPlayback != initialWantsPlayback {
                if currentWantsPlayback {
                    playerHolder.play()
                } else {
                    playerHolder.pause()
                }
            }
        }
    }

    private func setupTimeObserver(for player: AVPlayer, item: AVPlayerItem) {
        let metaId = meta.id
        let source = currentPlaybackSource
        let progressCallback = onPlaybackProgress
        playerHolder.trackPlaybackTime(on: player, item: item) { seconds, duration in
            if let progressCallback, duration.isFinite, duration > 0 {
                progressCallback(seconds, duration)
            }
            if seconds > 0.1 {
                TrailerPlaybackHandoff.shared.recordHandoff(
                    metaId: metaId,
                    time: seconds,
                    playbackSource: source
                )
            }
        }
    }

    private func observePlaybackFailure(for item: AVPlayerItem) {
        guard onPlaybackUnavailable != nil else { return }
        itemStatusObserver?.invalidate()
        itemStatusObserver = item.observe(\.status, options: [.initial, .new]) { observedItem, _ in
            guard observedItem.status == .failed else { return }
            Task { @MainActor in
                guard observedItem === self.playerHolder.currentItem else { return }
                self.reportPlaybackUnavailable()
            }
        }
        failedToEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { notification in
            guard let failedItem = notification.object as? AVPlayerItem else { return }
            Task { @MainActor in
                guard failedItem === self.playerHolder.currentItem else { return }
                self.reportPlaybackUnavailable()
            }
        }
    }

    private func cleanupFailureObservers() {
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        if let failedToEndObserver {
            NotificationCenter.default.removeObserver(failedToEndObserver)
            self.failedToEndObserver = nil
        }
    }

    @MainActor
    private func reportPlaybackUnavailable() {
        isPlaybackUnavailable = true
        // Preparation may fail before the delay ends. Report it when playback
        // becomes active, so the parent's existing fallback guards still apply.
        guard wantsPlayback, let onPlaybackUnavailable, !didReportUnavailable else { return }
        didReportUnavailable = true
        onPlaybackUnavailable()
    }
}

/// Poster tile for the full-width grids — Search results and the Grid Home
/// previews — so both read as one card: art that lifts and outlines on focus,
/// plus the two-line title/subtitle pair when poster labels are on.
///
/// Distinct from `PosterCard`, which is the row-strip card: that one also has to
/// expand to landscape artwork, carry Continue Watching progress, and stay
/// cheap while a whole strip of it is mounted, so it deliberately stays flatter.
struct PosterGridCard: View {
    let meta: NuvioMeta
    var customPosterScreen: CustomPosterScreen = .search
    /// The mark of the service the row comes from (AniList, MyAnimeList).
    var sourceBadge: CollectionOriginPresentation? = nil
    var width: CGFloat = 210
    var height: CGFloat = 315
    var externalFocus: FocusState<String?>.Binding? = nil
    /// Defaults to `meta.id`. Home passes a section-scoped key, since the same
    /// title can appear in more than one catalog.
    var focusValue: String? = nil
    var retainFocusAppearance = false
    /// Pre-resolved watched state; `nil` lets the badge look it up itself.
    var isWatched: Bool? = nil
    var shouldRequestInitialFocus = false
    var onInitialFocusRequested: (() -> Void)? = nil
    var onFocus: ((NuvioMeta) -> Void)? = nil
    var onBlur: ((NuvioMeta) -> Void)? = nil
    var onLongPress: (() -> Void)? = nil
    /// Forces the title/subtitle caption to render regardless of the user's
    /// global poster-labels setting (used by Search's Netflix-style grid).
    var forceShowLabels = false
    var onRefreshCatalog: (() -> Void)? = nil
    /// Optional directional-command hook used by grid search views to transfer
    /// focus to their keyboard controls at a grid boundary.
    var onMove: ((MoveCommandDirection) -> Void)? = nil
    /// Told of each redraw of the card, so that a test can count them.
    var onRedraw: ((String) -> Void)? = nil
    let action: () -> Void

    @FocusState private var focused: Bool
    @State private var didRequestInitialFocus = false
    @Environment(\.cardAppearance) private var cardAppearance
    /// TV App's light page: dark labels and placeholders.
    @Environment(\.tvAppLightPage) private var tvAppLightPage
    /// TV App's page, light or dark: no ring, and a larger lift with a softer shadow.
    @Environment(\.tvAppPage) private var tvAppPage
    private var posterLabels: Bool { cardAppearance.posterLabels }
    private var smoothFocus: Bool { cardAppearance.smoothFocus }
    private var focusHighlighter: Bool { cardAppearance.focusHighlighter }
    private var cardCornerRadiusSetting: String { cardAppearance.cardCornerRadius }
    private var customPosterURLPattern: String { cardAppearance.customPosterURLPattern }
    private var customPosterEnabledScreens: String { cardAppearance.customPosterEnabledScreens }

    private var customPosterArtworkURL: String? {
        CustomPosterURLResolver.resolve(
            pattern: customPosterURLPattern,
            meta: meta,
            screen: customPosterScreen,
            enabledScreens: customPosterEnabledScreens,
            shape: meta.tileShape == .square ? "square" : "poster"
        )
    }

    private var showsFocusedAppearance: Bool { focused || retainFocusAppearance }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }

    var body: some View {
        let _ = onRedraw?(meta.id)
        let cardContent = VStack(alignment: .leading, spacing: 12) {
            CachedPosterArtwork(
                urlString: customPosterArtworkURL ?? meta.posterUrl,
                preloadURLString: nil,
                fallbackURLString: customPosterArtworkURL == nil ? nil : meta.posterUrl,
                width: width,
                height: height,
                maximumWidth: width,
                minimumSwapDelay: 0,
                onPreloadFinished: { _ in }
            ) {
                placeholder
            }
            .frame(width: width, height: height)
            #if os(tvOS)
            .overlay {
                // Settings → Poster Card Style → Animated artwork.
                if cardAppearance.animatedArtworkOnFocus,
                   let animatedURL = customPosterArtworkURL ?? meta.posterUrl,
                   AnimatedArtworkMode.isAnimatedImageURL(animatedURL) {
                    FocusedAnimatedArtwork(urlString: animatedURL, isFocused: focused)
                        .frame(width: width, height: height)
                        .clipped()
                }
            }
            #endif
            .clipShape(shape)
            .modifier(
                LiquidGlassCardModifier(
                    cornerRadius: cardCornerRadius,
                    isFocused: showsFocusedAppearance,
                    isEnabled: false,
                    coveredByArtwork: true
                )
            )
            // Settings → Appearance → Card Depth Effect.
            .modifier(
                CardDepthEffect(
                    style: cardAppearance.cardDepth,
                    surface: .posters,
                    shape: shape,
                    isFocused: showsFocusedAppearance
                )
            )
            .overlay(alignment: .topTrailing) {
                WatchedCheckmarkBadge(meta: meta)
            }
            .overlay(alignment: .bottomTrailing) {
                // Settings → Integrations → AniList: tells AniList's results from the add-ons'
                // copies of the same anime in Search.
                // A CloudStream extension's title: its logo.
                if let badge = sourceBadge
                    ?? (customPosterScreen == .search ? AnimeSource.badge(for: meta.id) : nil)
                    ?? CS3Badges.badge(for: meta.id) {
                    CollectionOriginBadge(origin: badge)
                        .padding(10)
                }
            }
            .overlay(
                shape.stroke(
                    showsFocusedAppearance && !tvAppPage ? AppFocusOutline.color : .clear,
                    lineWidth: focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width
                )
            )
            // Only the focused card casts a shadow (see PosterCard).
            .shadow(
                color: .black.opacity(
                    showsFocusedAppearance ? (tvAppPage ? TVAppHome.focusShadowOpacity : 0.5) : 0
                ),
                radius: showsFocusedAppearance ? (tvAppPage ? TVAppHome.focusShadowRadius : 16) : 0,
                y: showsFocusedAppearance && tvAppPage ? TVAppHome.focusShadowY : 0
            )

            if posterLabels || forceShowLabels {
                let labelColor: Color = tvAppLightPage ? TVAppHome.text : .white
                VStack(alignment: .leading, spacing: 3) {
                    MarqueeText(meta.name, size: 20, weight: .semibold,
                                color: showsFocusedAppearance ? labelColor : labelColor.opacity(0.78),
                                isActive: showsFocusedAppearance)
                    Text(subtitle)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(labelColor.opacity(tvAppLightPage ? 0.6 : 0.45))
                        .lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
            }
        }
        Button(action: action) {
            cardContent
                .scaleEffect(showsFocusedAppearance ? (tvAppPage ? TVAppHome.focusScale : 1.06) : 1.0)
        }
        .buttonStyle(PosterCardButtonStyle(onNativeFocusChange: { focused in
            if focused { onFocus?(meta) } else { onBlur?(meta) }
        }))
        .focused($focused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: focusValue ?? meta.id))
        .focusEffectDisabledIfAvailable()
        .modifier(OptionalMoveCommandHandler(handler: onMove))
        .titleActionsContextMenu(
            meta: meta,
            onOpenDetails: action,
            onRefreshCatalog: onRefreshCatalog
        )
        .onAppear {
            guard shouldRequestInitialFocus, !didRequestInitialFocus else { return }
            didRequestInitialFocus = true
            onInitialFocusRequested?()
            DispatchQueue.main.async { focused = true }
        }
        .onChange(of: shouldRequestInitialFocus) { _, shouldRequest in
            if shouldRequest {
                guard !didRequestInitialFocus else { return }
                didRequestInitialFocus = true
                onInitialFocusRequested?()
                DispatchQueue.main.async { focused = true }
            } else {
                didRequestInitialFocus = false
            }
        }
        .animation(
            smoothFocus
                ? (AppleTVCapability.current.supportsLiquidGlass
                    ? .spring(response: 0.28, dampingFraction: 0.75)
                    : .easeOut(duration: 0.14))
                : nil,
            value: showsFocusedAppearance
        )
    }

    private var placeholder: some View {
        // Dark on TV App's light page, where a faint white card would not show.
        let ink: Color = tvAppLightPage ? TVAppHome.text : .white
        return ZStack {
            Rectangle().fill(ink.opacity(tvAppLightPage ? 0.1 : 0.07))
            Image(systemName: meta.type == "series" ? "tv" : "film")
                .font(.system(size: 40))
                .foregroundColor(ink.opacity(tvAppLightPage ? 0.35 : 0.25))
        }
    }

    private var subtitle: String {
        let typeLabel = meta.type == "series"
            ? L10n.string("type_series", fallback: "Series")
            : L10n.string("type_movie", fallback: "Movie")
        var parts: [String] = [typeLabel]
        if let year = meta.year { parts.append(String(year)) }
        if let rating = meta.rating, rating > 0 { parts.append(String(format: "★ %.1f", rating)) }
        return parts.joined(separator: "  ·  ")
    }
}

struct OptionalMoveCommandHandler: ViewModifier {
    let handler: ((MoveCommandDirection) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let handler {
            content.onMoveCommand(perform: handler)
        } else {
            content
        }
    }
}

#endif

#if canImport(UIKit)
/// Liquid Glass surface shared by collection folder covers and loading cards, so
/// the two cannot drift apart. tvOS 26+ uses real `glassEffect`; older systems
/// get frosted material.
struct LiquidGlassSurface: ViewModifier {
    let cornerRadius: CGFloat
    var prominent: Bool = false
    var isEnabled: Bool = true

    @Environment(\.cardAppearance) private var cardAppearance
    private var amoled: Bool { cardAppearance.amoled }
    private var amoledSurfaces: Bool { cardAppearance.amoledSurfaces }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if amoled && amoledSurfaces {
            content
                .background(Color.black, in: shape)
                .overlay(
                    shape.strokeBorder(
                        Color.white.opacity(prominent ? 0.30 : 0.10),
                        lineWidth: prominent ? 1.5 : 1
                    )
                )
        } else if !isEnabled {
            content
                .background(
                    Color.white.opacity(prominent ? 0.14 : 0.07),
                    in: shape
                )
        } else {
            #if os(tvOS)
            if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
                content
                    .glassEffect(.regular, in: shape)
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .background(
                        Color.white.opacity(prominent ? 0.16 : 0.08),
                        in: shape
                    )
            }
            #else
            content
                .background(.ultraThinMaterial, in: shape)
                .background(Color.white.opacity(prominent ? 0.16 : 0.08), in: shape)
            #endif
        }
    }
}

/// Liquid Glass surface modifier for card shapes (posters, landscape cards, episode tiles).
/// Uses native frosted glass only while focused; unfocused cards retain the
/// specular highlight with a lightweight translucent fill.
///
/// Real glass is costly to create and to redraw while the card scales or expands, and it
/// redraws whenever what is behind it changes. So it comes in once focus has rested on the
/// card (and the card has finished changing shape); while focus moves across a row the cheap
/// fill stands in for it. A card whose artwork covers it (`coveredByArtwork`) gets no live
/// glass at all: there it would only show while the artwork loads.
///
/// The specular gradient border is drawn through a mask, for every card, every frame a row
/// moves; resting cards get a plain border of the same brightness, the focused one the gradient.
struct LiquidGlassCardModifier: ViewModifier {
    static let glassSettleDelay: UInt64 = 450_000_000

    let cornerRadius: CGFloat
    var isFocused: Bool = false
    var isEnabled: Bool = true
    /// Changes when the card changes shape (a poster expanding to landscape), so the glass
    /// waits for that too.
    var layoutKey: Bool = false
    /// The card's artwork fills it, so live glass behind it would not be seen.
    var coveredByArtwork: Bool = false

    @Environment(\.cardAppearance) private var cardAppearance
    @State private var glassSettled = false

    private var amoled: Bool { cardAppearance.amoled }
    private var amoledSurfaces: Bool { cardAppearance.amoledSurfaces }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private struct SettleKey: Hashable {
        let focused: Bool
        let layout: Bool
    }

    @ViewBuilder
    private var cardFill: some View {
        #if os(tvOS)
        if isFocused {
            if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
                if glassSettled {
                    Color.clear
                        .glassEffect(.regular, in: shape)
                } else {
                    shape.fill(Color.white.opacity(0.16))
                }
            } else {
                shape
                    .fill(.ultraThinMaterial)
                    .overlay(shape.fill(Color.white.opacity(0.14)))
            }
        } else {
            shape
                .fill(Color.white.opacity(0.07))
        }
        #else
        if isFocused {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(Color.white.opacity(0.14)))
        } else {
            shape.fill(Color.white.opacity(0.07))
        }
        #endif
    }

    func body(content: Content) -> some View {
        styled(content)
            .task(id: SettleKey(focused: isFocused && isEnabled && !coveredByArtwork, layout: layoutKey)) {
                if glassSettled { glassSettled = false }
                guard isFocused, isEnabled, !coveredByArtwork else { return }
                do {
                    try await Task.sleep(nanoseconds: Self.glassSettleDelay)
                } catch {
                    return
                }
                guard !Task.isCancelled, isFocused else { return }
                glassSettled = true
            }
    }

    @ViewBuilder
    private func styled(_ content: Content) -> some View {
        if amoled && amoledSurfaces {
            content
                .background(Color.black, in: shape)
                .overlay {
                    shape.strokeBorder(
                        Color.white.opacity(isFocused ? 0.34 : 0.08),
                        lineWidth: isFocused ? 1.5 : 1
                    )
                }
        } else if isEnabled {
            content
                .background {
                    // Under artwork that covers the card the fill can't be seen; leave it out,
                    // one shape less to draw for every card while rows move and cards resize.
                    if !coveredByArtwork {
                        cardFill
                    }
                }
                .overlay {
                    LiquidGlassCardBorder(shape: shape, isFocused: isFocused)
                }
        } else {
            content
        }
    }
}

/// What `LiquidGlassCardModifier` draws on a poster card, whose artwork covers it (so it never
/// shows its glass): the border, and the black surface for AMOLED surfaces. Without the
/// modifier's settle task, which every card started as it came on screen, and with nothing at
/// all when glass is off.
struct PosterCardSurface: ViewModifier {
    let cornerRadius: CGFloat
    let isFocused: Bool
    let glass: Bool
    let amoledSurfaces: Bool

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if amoledSurfaces {
            content
                .background(Color.black, in: shape)
                .overlay {
                    shape.strokeBorder(
                        Color.white.opacity(isFocused ? 0.34 : 0.08),
                        lineWidth: isFocused ? 1.5 : 1
                    )
                }
        } else if glass {
            content
                .overlay {
                    LiquidGlassCardBorder(shape: shape, isFocused: isFocused)
                }
        } else {
            content
        }
    }
}

/// Frosted liquid glass pill/badge modifier for metadata tags, episode chips, and progress overlays.
struct LiquidGlassBadgeModifier: ViewModifier {
    let cornerRadius: CGFloat
    var isFocused: Bool = true

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if isFocused {
            #if os(tvOS)
            if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
                content
                    .glassEffect(.regular, in: shape)
                    .overlay(
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.40), Color.white.opacity(0.12)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                    )
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .overlay(
                        shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                    )
            }
            #else
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                )
            #endif
        } else {
            content.overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            )
        }
    }
}

extension View {
    func liquidGlassCard(cornerRadius: CGFloat, isFocused: Bool = false, isEnabled: Bool = true) -> some View {
        self.modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius, isFocused: isFocused, isEnabled: isEnabled))
    }

    func liquidGlassBadge(cornerRadius: CGFloat, isFocused: Bool = true) -> some View {
        self.modifier(LiquidGlassBadgeModifier(cornerRadius: cornerRadius, isFocused: isFocused))
    }
}

/// A card standing in for one whose row has no data yet.
///
/// Keeps focusable geometry for a catalog that is still loading. The shared
/// row-level spinner lives in `TVLoadingCatalogRow`; placeholder cards stay inert.
struct LoadingPosterCard: View {
    let width: CGFloat
    let height: CGFloat
    var cornerRadius: CGFloat = 16
    var isFocused: Bool = false
    var isLiquidGlassEnabled: Bool = true

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    var body: some View {
        Color.clear
        .frame(width: width, height: height)
        .background {
            if !isLiquidGlassEnabled {
                shape
                    .fill(Color.white.opacity(isFocused ? 0.14 : 0.07))
            }
        }
        .overlay {
            if !isLiquidGlassEnabled {
                shape
                    .strokeBorder(
                        isFocused ? AppFocusOutline.color : Color.white.opacity(0.14),
                        lineWidth: isFocused ? AppFocusOutline.width : 1
                    )
            }
        }
        .modifier(LiquidGlassCardModifier(
            cornerRadius: cornerRadius,
            isFocused: isFocused,
            isEnabled: isLiquidGlassEnabled
        ))
        .clipShape(shape)
    }
}

/// What a card shows when it has no artwork on screen.
///
/// Matches the Android app, where `AsyncImage` is given the same flat card
/// painter for `placeholder`, `error` and `fallback`: loading and failed look
/// identical, so a poster that never arrives is a quiet empty card rather than
/// a spinner with no exit. An add-on that generates art on demand answers some
/// titles in milliseconds and others never, and only the card knows which — a
/// progress indicator promises an arrival nothing can guarantee.
///
/// A title with no artwork URL at all keeps the glyph, the same distinction
/// Android draws with `MonochromePosterPlaceholder`.
struct ArtworkPlaceholder: View {
    let hasArtworkURL: Bool
    let cornerRadius: CGFloat
    /// TV App's light page: a faint white card would not show on it, so it is drawn dark.
    @Environment(\.tvAppLightPage) private var tvAppLightPage

    var body: some View {
        let ink: Color = tvAppLightPage ? TVAppHome.text : .white
        ZStack {
            Color.clear

            if !hasArtworkURL {
                Image(systemName: "photo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 42, height: 42)
                    .foregroundColor(ink.opacity(tvAppLightPage ? 0.35 : 0.38))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(ink.opacity(tvAppLightPage ? 0.1 : 0.07))
        )
    }
}

struct CachedPosterArtwork<Placeholder: View>: View {
    let urlString: String?
    var preloadURLString: String? = nil
    var fallbackURLString: String? = nil
    var preloadFallbackURLString: String? = nil
    let width: CGFloat
    let height: CGFloat
    var maximumWidth: CGFloat? = nil
    var preloadMaximumWidth: CGFloat? = nil
    var minimumSwapDelay: TimeInterval = 0
    /// The load and the preload in one task instead of two (poster cards).
    var singleTask = false
    /// TV App landscape cards bake the bottom frosted blur into one static opaque texture.
    var showsTVAppBottomBlur = false
    var onPreloadFinished: (Bool) -> Void = { _ in }
    var onArtworkLoaded: (String?) -> Void = { _ in }
    @ViewBuilder let placeholder: Placeholder

    init(
        urlString: String?,
        preloadURLString: String? = nil,
        fallbackURLString: String? = nil,
        preloadFallbackURLString: String? = nil,
        width: CGFloat,
        height: CGFloat,
        maximumWidth: CGFloat? = nil,
        preloadMaximumWidth: CGFloat? = nil,
        minimumSwapDelay: TimeInterval = 0,
        singleTask: Bool = false,
        showsTVAppBottomBlur: Bool = false,
        onPreloadFinished: @escaping (Bool) -> Void = { _ in },
        onArtworkLoaded: @escaping (String?) -> Void = { _ in },
        @ViewBuilder placeholder: () -> Placeholder
    ) {
        self.urlString = urlString
        self.preloadURLString = preloadURLString
        self.fallbackURLString = fallbackURLString
        self.preloadFallbackURLString = preloadFallbackURLString
        self.width = width
        self.height = height
        self.maximumWidth = maximumWidth
        self.preloadMaximumWidth = preloadMaximumWidth
        self.minimumSwapDelay = minimumSwapDelay
        self.singleTask = singleTask
        self.showsTVAppBottomBlur = showsTVAppBottomBlur
        self.onPreloadFinished = onPreloadFinished
        self.onArtworkLoaded = onArtworkLoaded
        self.placeholder = placeholder()
    }

    private struct CardArtworkState {
        var image: UIImage?
        var loadedKey: String?
        var loadedSourceURL: String?
        var previousImage: UIImage?
        var previousLoadedKey: String?
        var previousLoadedSourceURL: String?
        var preloadedImage: UIImage?
        var preloadedKey: String?
        var preloadedSourceURL: String?
    }

    @State private var state = CardArtworkState()

    private var maxPixelSize: Int {
        let displayScale = UIScreen.main.scale
        let targetMaxWidth = maximumWidth ?? width
        return max(160, Int(ceil(max(targetMaxWidth, height) * displayScale)))
    }

    private var preloadMaxPixelSize: Int {
        let displayScale = UIScreen.main.scale
        let targetMaxWidth = preloadMaximumWidth ?? maximumWidth ?? width
        return max(160, Int(ceil(max(targetMaxWidth, height) * displayScale)))
    }

    private var cacheKey: String {
        "\(urlString ?? "")#fallback:\(fallbackURLString ?? "")#\(maxPixelSize)"
    }

    private var preloadCacheKey: String? {
        guard preloadURLString != nil || preloadFallbackURLString != nil else { return nil }
        return "\(preloadURLString ?? "")#fallback:\(preloadFallbackURLString ?? "")#\(preloadMaxPixelSize)"
    }

    var body: some View {
        Group {
            if singleTask {
                artwork
                    .task(id: "\(cacheKey)\u{1}\(preloadCacheKey ?? "")") {
                        await load()
                        await preload()
                    }
            } else {
                artwork
                    .task(id: cacheKey) {
                        await load()
                    }
                    .task(id: preloadCacheKey) {
                        await preload()
                    }
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: PosterArtworkCache.didUpdateArtworkNotification)
                .receive(on: RunLoop.main)
        ) { note in
            guard let updatedURLString = note.userInfo?["urlString"] as? String else { return }
            handleArtworkUpdated(updatedURLString: updatedURLString)
        }
    }

    private var artwork: some View {
        ZStack(alignment: .center) {
            if let image = displayedImage {
                StaticPosterArtworkImage(
                    image: image,
                    width: width,
                    height: height,
                    showsTVAppBottomBlur: showsTVAppBottomBlur
                )
                .equatable()
            } else {
                placeholder
            }
        }
        .onDisappear {
            state.preloadedImage = nil
            state.preloadedKey = nil
            state.preloadedSourceURL = nil
            state.previousImage = nil
            state.previousLoadedKey = nil
            state.previousLoadedSourceURL = nil
        }
    }

    private var displayedImage: UIImage? {
        if state.loadedKey == cacheKey { return state.image }
        if state.preloadedKey == cacheKey { return state.preloadedImage }
        if state.previousLoadedKey == cacheKey { return state.previousImage }
        // Already decoded in memory (a card coming back on screen, Home rebuilt on returning
        // to its tab): shown in the card's first frame. Asked for through the cache's actor, it
        // came a few frames later, and the card showed its placeholder meanwhile (50-110 ms).
        if let remembered = memoryCachedImage { return remembered }

        // While a brand-new variant is loading, keep real artwork on screen.
        // For landscape expansion this naturally starts with a zoomed poster;
        // for collapse the matching portrait is normally `previousImage`.
        return state.image ?? state.previousImage
    }

    /// The artwork this card asks for first, if it is already decoded in memory.
    private var memoryCachedImage: UIImage? {
        guard let rawURL = urlString ?? fallbackURLString, let url = URL(string: rawURL) else { return nil }
        return PosterArtworkCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize)
    }

    @MainActor
    private func load() async {
        guard !Task.isCancelled else { return }
        guard urlString != nil || fallbackURLString != nil else {
            state.image = nil
            state.loadedKey = nil
            state.loadedSourceURL = nil
            state.previousImage = nil
            state.previousLoadedKey = nil
            state.previousLoadedSourceURL = nil
            onArtworkLoaded(nil)
            return
        }

        let key = cacheKey
        let traceLoad = preloadURLString != nil
        let started = TVHomeDebugTrace.now()
        let logHost = (urlString ?? fallbackURLString).flatMap(URL.init(string:))?.host ?? "unknown"
        if traceLoad { TVHomeDebugTrace.log("art.load.begin host=\(logHost) key=\(key)") }
        let loadStartedAt = Date()
        if state.loadedKey == key {
            onArtworkLoaded(state.loadedSourceURL)
            return
        }

        if state.preloadedKey == key, let preloadedImage = state.preloadedImage {
            state.previousImage = state.image
            state.previousLoadedKey = state.loadedKey
            state.previousLoadedSourceURL = state.loadedSourceURL
            state.image = preloadedImage
            state.loadedKey = key
            state.loadedSourceURL = state.preloadedSourceURL
            onArtworkLoaded(state.loadedSourceURL)
            if traceLoad {
                TVHomeDebugTrace.log(
                    "art.load.end source=preloaded ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
                )
            }
            return
        }

        // Moving back from landscape to portrait should be synchronous. The
        // portrait was retained when the landscape artwork replaced it, so
        // promote it without waiting for even an in-memory actor lookup.
        if state.previousLoadedKey == key, let previousImage = state.previousImage {
            state.image = previousImage
            state.loadedKey = key
            state.loadedSourceURL = state.previousLoadedSourceURL
            state.previousImage = nil
            state.previousLoadedKey = nil
            state.previousLoadedSourceURL = nil
            onArtworkLoaded(state.loadedSourceURL)
            if traceLoad {
                TVHomeDebugTrace.log(
                    "art.load.end source=previous ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
                )
            }
            return
        }

        if let loaded = await cachedImage(
            primaryURLString: urlString,
            fallbackURLString: fallbackURLString,
            maxPixelSize: maxPixelSize
        ) {
            let remainingDelay = minimumSwapDelay - Date().timeIntervalSince(loadStartedAt)
            if remainingDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remainingDelay * 1_000_000_000))
            }
            guard !Task.isCancelled, key == cacheKey else { return }
            state.previousImage = state.image
            state.previousLoadedKey = state.loadedKey
            state.previousLoadedSourceURL = state.loadedSourceURL
            state.image = loaded.image
            state.loadedKey = key
            state.loadedSourceURL = loaded.urlString
            onArtworkLoaded(loaded.urlString)
        } else {
            guard !Task.isCancelled, key == cacheKey else { return }
            onArtworkLoaded(nil)
        }
        if traceLoad {
            TVHomeDebugTrace.log(
                "art.load.end source=cache ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
            )
        }
    }

    @MainActor
    private func preload() async {
        guard !Task.isCancelled else { return }
        guard let key = preloadCacheKey else { return }
        let started = TVHomeDebugTrace.now()
        let logHost = (preloadURLString ?? preloadFallbackURLString).flatMap(URL.init(string:))?.host ?? "unknown"
        TVHomeDebugTrace.log("art.preload.begin host=\(logHost) key=\(key)")
        if state.loadedKey == key, let image = state.image {
            state.preloadedImage = image
            state.preloadedKey = key
            state.preloadedSourceURL = state.loadedSourceURL
            onPreloadFinished(true)
            onArtworkLoaded(state.preloadedSourceURL)
            TVHomeDebugTrace.log(
                "art.preload.end source=loaded ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
            )
            return
        }
        if state.preloadedKey == key, state.preloadedImage != nil {
            onPreloadFinished(true)
            onArtworkLoaded(state.preloadedSourceURL)
            TVHomeDebugTrace.log(
                "art.preload.end source=preloaded ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
            )
            return
        }

        let loaded = await cachedImage(
            primaryURLString: preloadURLString,
            fallbackURLString: preloadFallbackURLString,
            maxPixelSize: preloadMaxPixelSize
        )
        guard !Task.isCancelled, key == preloadCacheKey else { return }
        if let loaded {
            state.preloadedImage = loaded.image
            state.preloadedKey = key
            state.preloadedSourceURL = loaded.urlString
        }
        onPreloadFinished(loaded != nil)
        onArtworkLoaded(loaded?.urlString)
        TVHomeDebugTrace.log(
            "art.preload.end source=cache hit=\(loaded != nil) "
                + "ms=\(TVHomeDebugTrace.elapsedMilliseconds(since: started))"
        )
    }

    @MainActor
    private func handleArtworkUpdated(updatedURLString: String) {
        let matchesPrimaryOrFallback = updatedURLString == urlString || updatedURLString == fallbackURLString
        let matchesPreload = updatedURLString == preloadURLString || updatedURLString == preloadFallbackURLString

        if matchesPreload, state.preloadedKey == preloadCacheKey {
            state.preloadedImage = nil
            state.preloadedKey = nil
            state.preloadedSourceURL = nil
            Task { @MainActor in
                await preload()
            }
        }

        guard matchesPrimaryOrFallback else { return }
        let targetKey = cacheKey
        if let rawURL = urlString ?? fallbackURLString,
           let url = URL(string: rawURL),
           url.absoluteString == updatedURLString,
           let freshImage = PosterArtworkCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) {
            state.image = freshImage
            state.loadedKey = targetKey
            state.loadedSourceURL = rawURL
            onArtworkLoaded(rawURL)
            return
        }

        let targetPrimary = urlString
        let targetFallback = fallbackURLString
        let targetMaxPixelSize = maxPixelSize
        Task { @MainActor in
            guard let loaded = await cachedImage(
                primaryURLString: targetPrimary,
                fallbackURLString: targetFallback,
                maxPixelSize: targetMaxPixelSize
            ), !Task.isCancelled, targetKey == cacheKey else { return }
            state.image = loaded.image
            state.loadedKey = targetKey
            state.loadedSourceURL = loaded.urlString
            onArtworkLoaded(loaded.urlString)
        }
    }

    @MainActor
    private func cachedImage(
        primaryURLString: String?,
        fallbackURLString: String?,
        maxPixelSize: Int
    ) async -> (image: UIImage, urlString: String)? {
        var attempted: Set<String> = []
        for rawURL in [primaryURLString, fallbackURLString].compactMap({ $0 }) {
            // A vanished card must not start another fallback download. Keep
            // any existing shared request available to its other consumers.
            guard !Task.isCancelled else { return nil }
            guard attempted.insert(rawURL).inserted,
                  let url = URL(string: rawURL),
                  let image = await PosterArtworkCache.shared.image(for: url, maxPixelSize: maxPixelSize) else {
                continue
            }
            guard !Task.isCancelled else { return nil }
            return (image, rawURL)
        }
        return nil
    }
}

private struct StaticPosterArtworkImage: View, Equatable {
    let image: UIImage
    let width: CGFloat
    let height: CGFloat
    let showsTVAppBottomBlur: Bool

    static func == (lhs: StaticPosterArtworkImage, rhs: StaticPosterArtworkImage) -> Bool {
        lhs.image === rhs.image
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.showsTVAppBottomBlur == rhs.showsTVAppBottomBlur
    }

    var body: some View {
        if showsTVAppBottomBlur {
            ZStack(alignment: .center) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height, alignment: .center)
                    .clipped()

                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width, height: height, alignment: .center)
                        .blur(radius: 18)
                        .clipped()

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.32)],
                        startPoint: .init(x: 0.5, y: 0.45),
                        endPoint: .bottom
                    )
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black.opacity(0.32), location: 0.32),
                            .init(color: .black.opacity(0.84), location: 0.68),
                            .init(color: .black, location: 1.0)
                        ],
                        startPoint: .init(x: 0.5, y: 0.34),
                        endPoint: .bottom
                    )
                )
            }
            .frame(width: width, height: height, alignment: .center)
            .clipped()
            .drawingGroup(opaque: true)
        } else {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: width, height: height, alignment: .center)
                .clipped()
        }
    }
}

actor PosterArtworkCache {
    static let shared = PosterArtworkCache()
    static let didUpdateArtworkNotification = Notification.Name("nuvio.tv.posterArtworkDidUpdate")
    static let revalidationCooldown: TimeInterval = 10 * 60
    private static let tracker = NSCacheMemoryTracker(
        maxCost: {
            if !AppleTVCapability.current.supportsLiquidGlass {
                return 80 * 1024 * 1024 // 80 MB (Apple TV 4K Gen 1 / HD)
            }
            let gib = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
            if gib > 3.5 {
                // Full at 140 MB (about 1 MB a poster): moving down Home read and decoded
                // the rows it came back to from disk again, and their cards waited 50-130 ms.
                return 200 * 1024 * 1024 // 200 MB (Apple TV 4K Gen 2/3)
            } else if gib > 2.5 {
                return 100 * 1024 * 1024 // 100 MB
            } else {
                return 60 * 1024 * 1024  // 60 MB (Apple TV HD)
            }
        }()
    )

    static func telemetryMetrics() -> (count: Int, totalBytes: Int, maxCost: Int) {
        tracker.metrics()
    }

    struct MemoryEntryRecord {
        let maxPixelSize: Int
        var metadata: PosterHTTPCacheMetadata?
        var lastRevalidatedAt: Date?
    }

    /// NSCache is safe to read from any thread: the cards read it as they are drawn.
    nonisolated(unsafe) private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var memoryKeysByURL: [URL: Set<NSString>] = [:]
    /// Weak: an image counts as in memory while the cache or a mounted card keeps it. A card
    /// does not ask again for a poster the cache dropped under it.
    private var memoryImagesByURL: [URL: NSHashTable<UIImage>] = [:]
    private(set) var memoryRecordsByURL: [URL: MemoryEntryRecord] = [:]
    private var activeRevalidations: Set<URL> = []

    private nonisolated static func memoryKey(for url: URL, maxPixelSize: Int) -> NSString {
        let boundedPixelSize = min(max(maxPixelSize, 160), 1400)
        return "\(url.absoluteString)#\(boundedPixelSize)" as NSString
    }

    /// The decoded poster when it is already in memory, at once: never loads.
    nonisolated func cachedImage(for url: URL, maxPixelSize: Int) -> UIImage? {
        cache.object(forKey: Self.memoryKey(for: url, maxPixelSize: maxPixelSize))
    }

    init() {
        let gib = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        if !AppleTVCapability.current.supportsLiquidGlass {
            cache.countLimit = 120
            cache.totalCostLimit = Self.tracker.maxCost
        } else if gib > 3.5 {
            cache.countLimit = 320
            cache.totalCostLimit = Self.tracker.maxCost
        } else if gib > 2.5 {
            cache.countLimit = 160
            cache.totalCostLimit = Self.tracker.maxCost
        } else {
            cache.countLimit = 90
            cache.totalCostLimit = Self.tracker.maxCost
        }
        cache.delegate = Self.tracker
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task {
                await PosterArtworkCache.shared.purge()
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task(priority: .background) {
                await PosterArtworkCache.shared.revalidateStaleEntries(forceCooldownReset: false)
            }
        }
        NotificationCenter.default.addObserver(
            forName: TVHomeCatalogOrder.forceRefreshNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task(priority: .background) {
                await PosterArtworkCache.shared.revalidateStaleEntries(forceCooldownReset: true)
            }
        }
        #endif
    }

    func purge() {
        cache.removeAllObjects()
        Self.tracker.reset()
        memoryKeysByURL.removeAll()
        memoryImagesByURL.removeAll()
        memoryRecordsByURL.removeAll()
        activeRevalidations.removeAll()
    }

    static func clearAllArtwork() async {
        await shared.purge()
        await PosterDiskCache.shared.clear()
        posterURLSession.configuration.urlCache?.removeAllCachedResponses()
        URLCache.shared.removeAllCachedResponses()
    }

    private func insertMemoryImage(_ image: UIImage, for url: URL, key: NSString) {
        let cost = image.decodedByteCost
        cache.setObject(image, forKey: key, cost: cost)
        Self.tracker.recordInsertion(cost: cost)
        memoryKeysByURL[url, default: []].insert(key)
        let images = memoryImagesByURL[url] ?? NSHashTable(options: [.weakMemory, .objectPointerPersonality])
        images.add(image)
        memoryImagesByURL[url] = images
    }

    private func evictMemoryImages(for url: URL) {
        if let keys = memoryKeysByURL.removeValue(forKey: url) {
            for key in keys {
                cache.removeObject(forKey: key)
            }
        }
    }

    private func recordMemoryMetadata(
        for url: URL,
        maxPixelSize: Int,
        metadata: PosterHTTPCacheMetadata?,
        lastRevalidatedAt: Date? = nil
    ) {
        var existing = memoryRecordsByURL[url]
        let mergedRevalidated = lastRevalidatedAt ?? existing?.lastRevalidatedAt
        existing = MemoryEntryRecord(
            maxPixelSize: maxPixelSize,
            metadata: metadata ?? existing?.metadata,
            lastRevalidatedAt: mergedRevalidated
        )
        memoryRecordsByURL[url] = existing
    }

    private func beginBackgroundRevalidation(
        for url: URL,
        now: Date = Date(),
        forceCooldownReset: Bool = false
    ) -> Bool {
        guard !activeRevalidations.contains(url) else { return false }
        if !forceCooldownReset,
           let last = memoryRecordsByURL[url]?.lastRevalidatedAt,
           now.timeIntervalSince(last) < Self.revalidationCooldown {
            return false
        }
        activeRevalidations.insert(url)
        if var existing = memoryRecordsByURL[url] {
            existing.lastRevalidatedAt = now
            memoryRecordsByURL[url] = existing
        } else {
            memoryRecordsByURL[url] = MemoryEntryRecord(
                maxPixelSize: 600,
                metadata: nil,
                lastRevalidatedAt: now
            )
        }
        return true
    }

    private func finishBackgroundRevalidation(
        url: URL,
        maxPixelSize: Int,
        key: NSString,
        previousData: Data?,
        previousMetadata: PosterHTTPCacheMetadata?,
        result: PosterDownloadResult?
    ) async {
        defer { activeRevalidations.remove(url) }
        guard let result else { return }

        let now = Date()
        switch result {
        case .notModified(let responseMetadata):
            let merged = PosterArtworkCachePolicy.mergedMetadata(
                previous: previousMetadata,
                from304: responseMetadata,
                now: now
            )
            await PosterDiskCache.shared.refreshMetadata(merged, for: url)
            recordMemoryMetadata(for: url, maxPixelSize: maxPixelSize, metadata: merged, lastRevalidatedAt: now)

        case .data(let freshData, let freshMetadata):
            let resolvedPreviousData: Data?
            if let previousData {
                resolvedPreviousData = previousData
            } else {
                resolvedPreviousData = await PosterDiskCache.shared.data(for: url, now: now)?.data
            }

            if let resolvedPreviousData, resolvedPreviousData == freshData {
                let effectiveMeta = freshMetadata ?? PosterHTTPCacheMetadata(
                    etag: previousMetadata?.etag,
                    lastModified: previousMetadata?.lastModified,
                    validatedAt: now,
                    maxAge: previousMetadata?.maxAge,
                    noCache: previousMetadata?.noCache ?? false,
                    noStore: previousMetadata?.noStore ?? false
                )
                await PosterDiskCache.shared.refreshMetadata(effectiveMeta, for: url)
                recordMemoryMetadata(for: url, maxPixelSize: maxPixelSize, metadata: effectiveMeta, lastRevalidatedAt: now)
                return
            }

            await PosterDiskCache.shared.store(freshData, metadata: freshMetadata, for: url)
            recordMemoryMetadata(for: url, maxPixelSize: maxPixelSize, metadata: freshMetadata, lastRevalidatedAt: now)
            guard let freshImage = await PosterDecodeLimiter.shared.image(
                from: freshData,
                maxPixelSize: maxPixelSize
            ) else { return }

            evictMemoryImages(for: url)
            insertMemoryImage(freshImage, for: url, key: key)
            await MainActor.run {
                NotificationCenter.default.post(
                    name: Self.didUpdateArtworkNotification,
                    object: nil,
                    userInfo: [
                        "url": url,
                        "urlString": url.absoluteString
                    ]
                )
            }
        }
    }

    private func scheduleRevalidation(
        url: URL,
        maxPixelSize: Int,
        key: NSString,
        previousData: Data?,
        previousMetadata: PosterHTTPCacheMetadata?,
        forceCooldownReset: Bool = false
    ) {
        guard beginBackgroundRevalidation(for: url, forceCooldownReset: forceCooldownReset) else { return }
        Task.detached(priority: .background) {
            let result = await downloadPosterRevalidation(
                url: url,
                etag: previousMetadata?.etag,
                lastModified: previousMetadata?.lastModified
            )
            await PosterArtworkCache.shared.finishBackgroundRevalidation(
                url: url,
                maxPixelSize: maxPixelSize,
                key: key,
                previousData: previousData,
                previousMetadata: previousMetadata,
                result: result
            )
        }
    }

    /// The stale posters to re-check with their host. A return to the app leaves out those no
    /// longer in memory: `image(for:maxPixelSize:)` re-checks them when their card is shown
    /// again. A Home refresh asks for every one.
    static func revalidationCandidates(
        records: [URL: MemoryEntryRecord],
        now: Date,
        forceCooldownReset: Bool,
        isInMemory: (URL) -> Bool
    ) -> [(url: URL, record: MemoryEntryRecord)] {
        records.compactMap { url, record in
            guard PosterArtworkCachePolicy.shouldTrackRevalidation(url: url, metadata: record.metadata) else {
                return nil
            }
            if !forceCooldownReset,
               let last = record.lastRevalidatedAt,
               now.timeIntervalSince(last) < Self.revalidationCooldown {
                return nil
            }
            guard !PosterArtworkCachePolicy.isDiskEntryFresh(
                url: url,
                metadata: record.metadata,
                fileModified: record.metadata?.validatedAt,
                now: now
            ) else {
                return nil
            }
            guard forceCooldownReset || isInMemory(url) else { return nil }
            return (url, record)
        }
    }

    func revalidateStaleEntries(forceCooldownReset: Bool, now: Date = Date()) async {
        let candidates = Self.revalidationCandidates(
            records: memoryRecordsByURL,
            now: now,
            forceCooldownReset: forceCooldownReset,
            isInMemory: { memoryImagesByURL[$0]?.allObjects.isEmpty == false }
        )
        guard !candidates.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            var iterator = candidates.makeIterator()
            func enqueueNext() {
                guard !Task.isCancelled, let candidate = iterator.next() else { return }
                let url = candidate.url
                let record = candidate.record
                let key = Self.memoryKey(for: url, maxPixelSize: record.maxPixelSize)
                guard beginBackgroundRevalidation(for: url, now: now, forceCooldownReset: forceCooldownReset) else {
                    enqueueNext()
                    return
                }
                group.addTask(priority: .background) {
                    let stored = await PosterDiskCache.shared.data(for: url, now: now)
                    let effectiveMeta = record.metadata ?? stored?.metadata
                    let result = await downloadPosterRevalidation(
                        url: url,
                        etag: effectiveMeta?.etag,
                        lastModified: effectiveMeta?.lastModified
                    )
                    await PosterArtworkCache.shared.finishBackgroundRevalidation(
                        url: url,
                        maxPixelSize: record.maxPixelSize,
                        key: key,
                        previousData: stored?.data,
                        previousMetadata: effectiveMeta,
                        result: result
                    )
                }
            }
            let limit = max(1, min(3, candidates.count))
            for _ in 0..<limit { enqueueNext() }
            while await group.next() != nil {
                enqueueNext()
            }
        }
    }

    struct PrefetchRequest: Hashable, Sendable {
        let url: URL
        let maxPixelSize: Int
    }

    /// Pre-warms memory/disk caches for upcoming Home posters while keeping
    /// concurrent work bounded and deduplicated through `image(for:maxPixelSize:)`.
    func prefetch(_ requests: [PrefetchRequest], maxConcurrent: Int = 3) async {
        guard !requests.isEmpty, !Task.isCancelled else { return }
        var unique: [PrefetchRequest] = []
        unique.reserveCapacity(requests.count)
        var seen = Set<String>()
        for request in requests {
            let key = Self.memoryKey(for: request.url, maxPixelSize: request.maxPixelSize) as String
            if seen.insert(key).inserted,
               cachedImage(for: request.url, maxPixelSize: request.maxPixelSize) == nil {
                unique.append(request)
            }
        }
        guard !unique.isEmpty, !Task.isCancelled else { return }

        await withTaskGroup(of: Void.self) { group in
            var iterator = unique.makeIterator()
            func enqueueNext() {
                guard !Task.isCancelled, let request = iterator.next() else { return }
                group.addTask(priority: .background) {
                    _ = await self.image(for: request.url, maxPixelSize: request.maxPixelSize)
                }
            }
            let limit = max(1, min(maxConcurrent, unique.count))
            for _ in 0..<limit { enqueueNext() }
            while await group.next() != nil {
                enqueueNext()
            }
        }
    }

    func image(for url: URL, maxPixelSize: Int) async -> UIImage? {
        let boundedPixelSize = min(max(maxPixelSize, 160), 1400)
        let key = Self.memoryKey(for: url, maxPixelSize: maxPixelSize)

        if let cached = cache.object(forKey: key) {
            if let record = memoryRecordsByURL[url],
               PosterArtworkCachePolicy.shouldTrackRevalidation(url: url, metadata: record.metadata),
               !PosterArtworkCachePolicy.isDiskEntryFresh(
                   url: url,
                   metadata: record.metadata,
                   fileModified: record.metadata?.validatedAt,
                   now: Date()
               ) {
                scheduleRevalidation(
                    url: url,
                    maxPixelSize: boundedPixelSize,
                    key: key,
                    previousData: nil,
                    previousMetadata: record.metadata
                )
            }
            return cached
        }

        if let task = inFlight[key as String] {
            return await task.value
        }

        let task = Task.detached(priority: .utility) { () -> (image: UIImage, metadata: PosterHTTPCacheMetadata?, needsRevalidation: Bool, diskData: Data?)? in
            // Disk before network (Stale-While-Revalidate). The bytes are keyed by URL alone,
            // so one stored poster serves every size a card asks for.
            if let stored = await PosterDiskCache.shared.data(for: url),
               let image = await PosterDecodeLimiter.shared.image(
                   from: stored.data,
                   maxPixelSize: boundedPixelSize
               ) {
                let needsRevalidation = !stored.isFresh
                    && PosterArtworkCachePolicy.shouldTrackRevalidation(url: url, metadata: stored.metadata)
                return (image, stored.metadata, needsRevalidation, stored.data)
            }

            guard let downloaded = await downloadPosterResult(url: url) else { return nil }
            await PosterDiskCache.shared.store(downloaded.data, metadata: downloaded.metadata, for: url)
            guard let image = await PosterDecodeLimiter.shared.image(
                from: downloaded.data,
                maxPixelSize: boundedPixelSize
            ) else { return nil }
            return (image, downloaded.metadata, false, nil)
        }

        inFlight[key as String] = Task { await task.value?.image }
        let result = await task.value
        inFlight[key as String] = nil

        if let result {
            insertMemoryImage(result.image, for: url, key: key)
            recordMemoryMetadata(
                for: url,
                maxPixelSize: boundedPixelSize,
                metadata: result.metadata
            )
            if result.needsRevalidation {
                scheduleRevalidation(
                    url: url,
                    maxPixelSize: boundedPixelSize,
                    key: key,
                    previousData: result.diskData,
                    previousMetadata: result.metadata
                )
            }
        }
        return result?.image
    }
}

/// A remote image drawn through `PosterArtworkCache`, for the places `AsyncImage` was used on
/// rows that scroll.
///
/// `AsyncImage` keeps nothing. Each time a row came back into view every image in it was
/// requested again and decoded at its full size as the view committed, on the main thread, with
/// the placeholder showing in between. This reads the decoded, display-sized image from memory
/// at once when it is there. Otherwise it loads it off the main thread through the same disk
/// cache, request de-duplication and decode limit as the posters.
struct CachedRemoteImage<Content: View, Placeholder: View>: View {
    private let url: URL
    private let maxPixelSize: Int
    private let content: (Image) -> Content
    private let placeholder: () -> Placeholder

    @State private var loaded: LoadedImage?

    private struct LoadedImage {
        let request: Request
        let image: UIImage
    }

    private struct Request: Hashable {
        let url: URL
        let maxPixelSize: Int
    }

    /// - Parameter displayLength: the longer side the image is shown at, in points.
    init(
        url: URL,
        displayLength: CGFloat,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.maxPixelSize = max(160, Int((max(displayLength, 1) * UIScreen.main.scale).rounded(.up)))
        self.content = content
        self.placeholder = placeholder
    }

    private var request: Request {
        Request(url: url, maxPixelSize: maxPixelSize)
    }

    private var resolvedImage: UIImage? {
        if let loaded, loaded.request == request { return loaded.image }
        return PosterArtworkCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize)
    }

    var body: some View {
        Group {
            if let image = resolvedImage {
                content(Image(uiImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: request) {
            let pending = request
            guard loaded?.request != pending else { return }
            // Kept like one that had to be loaded: the cache can drop it while it is on screen,
            // and the next redraw would find nothing.
            if let remembered = resolvedImage {
                loaded = LoadedImage(request: pending, image: remembered)
                return
            }
            guard let image = await PosterArtworkCache.shared.image(
                for: pending.url,
                maxPixelSize: pending.maxPixelSize
            ), !Task.isCancelled else { return }
            loaded = LoadedImage(request: pending, image: image)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: PosterArtworkCache.didUpdateArtworkNotification)
                .receive(on: RunLoop.main)
        ) { note in
            guard let updatedURLString = note.userInfo?["urlString"] as? String,
                  updatedURLString == url.absoluteString else { return }
            let pending = request
            if let fresh = PosterArtworkCache.shared.cachedImage(for: pending.url, maxPixelSize: pending.maxPixelSize) {
                loaded = LoadedImage(request: pending, image: fresh)
                return
            }
            Task { @MainActor in
                guard let image = await PosterArtworkCache.shared.image(
                    for: pending.url,
                    maxPixelSize: pending.maxPixelSize
                ), !Task.isCancelled, request == pending else { return }
                loaded = LoadedImage(request: pending, image: image)
            }
        }
    }
}

/// Coil naturally keeps decode work bounded. Match that behavior so mounting a
/// newly visible Home shelf cannot fan out into a burst of AppleJPEG workers.
private actor PosterDecodeLimiter {
    static let shared = PosterDecodeLimiter(maxConcurrentDecodes: 3)

    private let maxConcurrentDecodes: Int
    private var activeDecodes = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrentDecodes: Int) {
        self.maxConcurrentDecodes = max(1, maxConcurrentDecodes)
    }

    func image(from data: Data, maxPixelSize: Int) async -> UIImage? {
        await acquire()
        defer { release() }

        guard !Task.isCancelled else { return nil }
        return await Task.detached(priority: .utility) {
            downsamplePosterImage(data: data, maxPixelSize: maxPixelSize)
        }.value
    }

    private func acquire() async {
        if activeDecodes < maxConcurrentDecodes {
            activeDecodes += 1
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if waiters.isEmpty {
            activeDecodes -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Poster bytes that survive relaunch, mirroring the Android image loader's
/// 200 MB Coil disk cache.
///
/// tvOS gives `URLCache` no disk store, so without this every cold start
/// re-requests every poster. Against an add-on that renders art on demand that
/// also re-triggers every slow generation, which is why the same Home looks
/// worse on Apple TV than on Android for identical add-ons. Stored raw and
/// keyed by URL alone — decoding happens per card, at that card's size.
actor PosterDiskCache {
    static let shared = PosterDiskCache()

    private let directory: URL
    private let maximumBytes: Int
    private let fileManager = FileManager.default
    /// Walking the directory on every write would cost more than the eviction
    /// saves, so the sweep runs once per batch of new artwork.
    private var bytesWrittenSinceTrim = 0
    private let trimInterval = 20 * 1024 * 1024
    /// The count restarts with the process, so launches that each write less
    /// than a batch never swept: the first write of a launch sweeps too.
    private var hasTrimmedSinceLaunch = false
    static let freshnessTTL: TimeInterval = 24 * 60 * 60
    static let volatileFreshnessTTL: TimeInterval = 15 * 60
    /// Refresh artwork cached by releases that treated generated poster bytes
    /// as immutable. Future freshness is governed by `freshnessTTL` and HTTP validators.
    private static let storageVersion = "v2"

    init(directory: URL? = nil, maximumBytes: Int = 200 * 1024 * 1024) {
        self.maximumBytes = maximumBytes
        if let directory {
            self.directory = directory
        } else {
            let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.directory = caches.appendingPathComponent("poster_artwork", isDirectory: true)
        }
        try? fileManager.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    /// Reads do not take the actor's turn. Isolated, a card's cached poster waited behind every
    /// queued `store` (an atomic write each) and behind `trim`, which walks the whole directory,
    /// so a row scrolled into view during a prefetch burst showed placeholders for art already
    /// on disk. A read touches only the immutable `directory`; a file is replaced by an atomic
    /// rename and a mapped file outlives its removal, so it sees a whole file or none.
    /// `async` keeps the read off the caller's actor (the cards ask from the main actor).
    nonisolated func data(
        for url: URL,
        now: Date = Date()
    ) async -> (data: Data, isFresh: Bool, metadata: PosterHTTPCacheMetadata?)? {
        let file = fileURL(for: url)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            return nil
        }
        let metaFile = metaFileURL(for: url)
        let metadata = (try? Data(contentsOf: metaFile))
            .flatMap { try? JSONDecoder().decode(PosterHTTPCacheMetadata.self, from: $0) }
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let modified = attributes?[.modificationDate] as? Date
        let fresh = PosterArtworkCachePolicy.isDiskEntryFresh(
            url: url,
            metadata: metadata,
            fileModified: modified,
            now: now
        )
        return (data, fresh, metadata)
    }

    func store(_ data: Data, metadata: PosterHTTPCacheMetadata? = nil, for url: URL) {
        let file = fileURL(for: url)
        let metaFile = metaFileURL(for: url)
        if metadata?.noStore == true {
            try? fileManager.removeItem(at: file)
            try? fileManager.removeItem(at: metaFile)
            return
        }

        try? data.write(to: file, options: .atomic)
        if let metadata, let encoded = try? JSONEncoder().encode(metadata) {
            try? encoded.write(to: metaFile, options: .atomic)
        } else {
            try? fileManager.removeItem(at: metaFile)
        }

        bytesWrittenSinceTrim += data.count
        guard bytesWrittenSinceTrim >= trimInterval || !hasTrimmedSinceLaunch else { return }
        bytesWrittenSinceTrim = 0
        hasTrimmedSinceLaunch = true
        trim()
    }

    func refreshMetadata(_ metadata: PosterHTTPCacheMetadata, for url: URL) {
        let file = fileURL(for: url)
        guard fileManager.fileExists(atPath: file.path) else { return }
        let metaFile = metaFileURL(for: url)
        if let encoded = try? JSONEncoder().encode(metadata) {
            try? encoded.write(to: metaFile, options: .atomic)
        }
        try? fileManager.setAttributes([.modificationDate: metadata.validatedAt], ofItemAtPath: file.path)
    }

    nonisolated private func fileURL(for url: URL) -> URL {
        // A poster URL can carry query parameters and characters a file name
        // cannot, so hash it rather than sanitising it.
        let digest = SHA256.hash(data: Data("\(Self.storageVersion):\(url.absoluteString)".utf8))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined())
    }

    nonisolated private func metaFileURL(for url: URL) -> URL {
        fileURL(for: url).appendingPathExtension("meta")
    }

    private func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys
        ) else {
            return
        }

        var entries: [(url: URL, modified: Date, size: Int)] = []
        var total = 0
        for file in files {
            guard file.pathExtension != "meta" else { continue }
            guard let values = try? file.resourceValues(forKeys: Set(keys)),
                  let size = values.fileSize else { continue }
            entries.append((file, values.contentModificationDate ?? .distantPast, size))
            total += size
        }

        guard total > maximumBytes else { return }
        for entry in entries.sorted(by: { $0.modified < $1.modified }) {
            guard total > maximumBytes else { break }
            try? fileManager.removeItem(at: entry.url)
            try? fileManager.removeItem(at: entry.url.appendingPathExtension("meta"))
            total -= entry.size
        }
    }

    func clear() {
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return }
        for file in files {
            try? fileManager.removeItem(at: file)
        }
        bytesWrittenSinceTrim = 0
    }
}

/// Pure freshness rule for deterministic boundary tests.
enum PosterDiskCacheFreshness {
    static func isFresh(modified: Date, now: Date, ttl: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(modified)
        return age >= 0 && age <= ttl
    }
}

private let posterURLSession: URLSession = {
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = 10
    config.timeoutIntervalForResource = 20
    config.httpMaximumConnectionsPerHost = 10
    let totalRam = ProcessInfo.processInfo.physicalMemory
    let isLegacyDevice = totalRam <= 2_500_000_000 || !AppleTVCapability.current.supportsLiquidGlass
    config.urlCache = URLCache(
        memoryCapacity: isLegacyDevice ? (8 * 1024 * 1024) : (20 * 1024 * 1024),
        diskCapacity: isLegacyDevice ? (50 * 1024 * 1024) : (100 * 1024 * 1024),
        diskPath: "nuvio_poster_urlcache"
    )
    return URLSession(configuration: config)
}()

struct PosterHTTPCacheMetadata: Codable, Equatable, Sendable {
    var etag: String?
    var lastModified: String?
    var validatedAt: Date
    var maxAge: TimeInterval?
    var noCache: Bool
    var noStore: Bool

    var hasValidators: Bool {
        !(etag?.isEmpty ?? true) || !(lastModified?.isEmpty ?? true)
    }
}

enum PosterDownloadResult: Sendable {
    case data(Data, PosterHTTPCacheMetadata?)
    case notModified(PosterHTTPCacheMetadata)
}

/// Matches what the Android loader gets from OkHttp's defaults: a 10s ceiling
/// instead of `URLSession`'s 60s, and a non-2xx response treated as a failure
/// instead of being handed to the decoder as if it were image bytes.
enum PosterArtworkCachePolicy {
    private static let volatileHosts = [
        "xperience-app.com", "btttr.cc", "ratingposterdb.com", "top-posters.com",
        "easyratingsdb.com", "extendedratings.com", "postersplus.elfhosted.com",
        "postersplus.cc", "slokker.cc", "stremio.ru",
        "pictorium.elfhosted.com", "pictorium.app"
    ]

    static func isVolatile(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return volatileHosts.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    static func parseHTTPCacheMetadata(
        from response: HTTPURLResponse,
        now: Date = Date()
    ) -> PosterHTTPCacheMetadata {
        let rawEtag = response.value(forHTTPHeaderField: "ETag")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let etag = (rawEtag?.isEmpty == false) ? rawEtag : nil
        let rawLastModified = response.value(forHTTPHeaderField: "Last-Modified")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lastModified = (rawLastModified?.isEmpty == false) ? rawLastModified : nil
        let cacheControlRaw = response.value(forHTTPHeaderField: "Cache-Control") ?? ""
        let directives = cacheControlRaw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        var noStore = false
        var noCache = false
        var maxAge: TimeInterval?
        var sMaxAge: TimeInterval?

        for directive in directives {
            if directive == "no-store" {
                noStore = true
            } else if directive == "no-cache" || directive.hasPrefix("no-cache=") {
                noCache = true
            } else if directive.hasPrefix("max-age=") {
                let value = directive.dropFirst("max-age=".count).trimmingCharacters(in: .whitespacesAndNewlines)
                if let seconds = TimeInterval(value) {
                    maxAge = max(0, seconds)
                }
            } else if directive.hasPrefix("s-maxage=") {
                let value = directive.dropFirst("s-maxage=".count).trimmingCharacters(in: .whitespacesAndNewlines)
                if let seconds = TimeInterval(value) {
                    sMaxAge = max(0, seconds)
                }
            }
        }

        let resolvedMaxAge = maxAge ?? sMaxAge
        return PosterHTTPCacheMetadata(
            etag: etag,
            lastModified: lastModified,
            validatedAt: now,
            maxAge: noCache ? 0 : resolvedMaxAge,
            noCache: noCache,
            noStore: noStore
        )
    }

    static func mergedMetadata(
        previous: PosterHTTPCacheMetadata?,
        from304 responseMetadata: PosterHTTPCacheMetadata,
        now: Date = Date()
    ) -> PosterHTTPCacheMetadata {
        PosterHTTPCacheMetadata(
            etag: responseMetadata.etag ?? previous?.etag,
            lastModified: responseMetadata.lastModified ?? previous?.lastModified,
            validatedAt: now,
            maxAge: responseMetadata.maxAge ?? previous?.maxAge,
            noCache: responseMetadata.noCache || ((previous?.noCache ?? false) && responseMetadata.maxAge == nil),
            noStore: responseMetadata.noStore
        )
    }

    static func shouldTrackRevalidation(url: URL, metadata: PosterHTTPCacheMetadata?) -> Bool {
        if isVolatile(url) { return true }
        guard let metadata else { return false }
        return metadata.noCache || metadata.noStore || metadata.hasValidators || metadata.maxAge != nil
    }

    static func isDiskEntryFresh(
        url: URL,
        metadata: PosterHTTPCacheMetadata?,
        fileModified: Date?,
        now: Date = Date(),
        volatileTTL: TimeInterval = PosterDiskCache.volatileFreshnessTTL,
        defaultTTL: TimeInterval = PosterDiskCache.freshnessTTL
    ) -> Bool {
        let volatile = isVolatile(url)
        if let metadata {
            if metadata.noStore || metadata.noCache {
                return false
            }
            if let maxAge = metadata.maxAge {
                let effectiveTTL = volatile ? min(maxAge, volatileTTL) : maxAge
                return PosterDiskCacheFreshness.isFresh(
                    modified: metadata.validatedAt,
                    now: now,
                    ttl: effectiveTTL
                )
            }
            if metadata.hasValidators {
                let effectiveTTL = volatile ? volatileTTL : defaultTTL
                return PosterDiskCacheFreshness.isFresh(
                    modified: metadata.validatedAt,
                    now: now,
                    ttl: effectiveTTL
                )
            }
            if volatile {
                return PosterDiskCacheFreshness.isFresh(
                    modified: metadata.validatedAt,
                    now: now,
                    ttl: volatileTTL
                )
            }
            return true
        }

        guard volatile else { return true }
        guard let fileModified else { return false }
        return PosterDiskCacheFreshness.isFresh(modified: fileModified, now: now, ttl: volatileTTL)
    }
}

private actor PosterResultRequests {
    static let shared = PosterResultRequests()

    private var inFlight: [URL: Task<(data: Data, metadata: PosterHTTPCacheMetadata?)?, Never>] = [:]

    func request(
        url: URL,
        fetcher: @Sendable @escaping () async -> (data: Data, metadata: PosterHTTPCacheMetadata?)?
    ) -> Task<(data: Data, metadata: PosterHTTPCacheMetadata?)?, Never> {
        if let existing = inFlight[url] { return existing }

        let task = Task {
            let result = await fetcher()
            inFlight.removeValue(forKey: url)
            return result
        }
        inFlight[url] = task
        return task
    }
}

private func downloadPosterResult(url: URL) async -> (data: Data, metadata: PosterHTTPCacheMetadata?)? {
    let task = await PosterResultRequests.shared.request(url: url) {
        let result = await fetchPosterResult(url: url, revalidate: false, etag: nil, lastModified: nil)
        guard case .data(let data, let metadata) = result else { return nil }
        return (data, metadata)
    }
    return await task.value
}

private func downloadPosterRevalidation(
    url: URL,
    etag: String?,
    lastModified: String?
) async -> PosterDownloadResult? {
    await fetchPosterResult(url: url, revalidate: true, etag: etag, lastModified: lastModified)
}

private func fetchPosterResult(
    url: URL,
    revalidate: Bool,
    etag: String?,
    lastModified: String?
) async -> PosterDownloadResult? {
    var request = URLRequest(url: url)
    request.timeoutInterval = 10
    if revalidate {
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified, !lastModified.isEmpty {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }
    }

    guard let (data, response) = try? await posterURLSession.data(for: request) else {
        return nil
    }
    guard let http = response as? HTTPURLResponse else {
        return data.isEmpty ? nil : .data(data, nil)
    }
    let metadata = PosterArtworkCachePolicy.parseHTTPCacheMetadata(from: http)
    if revalidate && http.statusCode == 304 {
        return .notModified(metadata)
    }
    guard (200..<300).contains(http.statusCode), !data.isEmpty else {
        return nil
    }
    return .data(data, metadata)
}

private func downsamplePosterImage(data: Data, maxPixelSize: Int) -> UIImage? {
    let sourceOptions: [CFString: Any] = [
        kCGImageSourceShouldCache: false
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
        return UIImage(data: data)
    }
    guard CGImageSourceGetCount(source) > 0, CGImageSourceGetType(source) != nil else {
        return UIImage(data: data)
    }

    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]

    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        return UIImage(data: data)
    }
    return UIImage(cgImage: cgImage)
}

#endif

/// Deduplicates full-series metadata requests made by catalog badges. Catalog
/// previews usually omit `videos`, so completion cannot be decided until the
/// episode guide is available. Only series with watched episode rows reach this
/// cache, avoiding a request for every untouched poster on screen.
struct CatalogWatchedGuideResolution {
    let profileId: String?
    let titleIdentityKeys: Set<String>

    init(profileId: String?, meta: NuvioMeta) {
        self.profileId = profileId
        titleIdentityKeys = CatalogWatchedBadgeIdentity.titleIdentityKeys(for: meta)
    }
}

enum CatalogWatchedBadgeIdentity {
    static func titleIdentityKeys(for meta: NuvioMeta) -> Set<String> {
        var keys = WatchedStore.catalogTitleIdentityKeys(for: meta)
        guard let year = meta.year else { return keys }
        let title = WatchedStore.normalizedCatalogTitle(meta.name)
        guard !title.isEmpty else { return keys }
        keys.insert("title:\(meta.canonicalType.lowercased()):\(title):\(year)")
        return keys
    }
}

@MainActor
final class CatalogWatchedMetadataCache {
    static let shared = CatalogWatchedMetadataCache()
    static let fullSeriesGuideResolvedNotification = Notification.Name(
        "nuvio.tv.watched.fullSeriesGuideResolved"
    )
    nonisolated private static let tracker = SimpleCountTracker()

    nonisolated static func telemetryCount() -> Int {
        tracker.count
    }

    private let repository = CinemetaCatalogRepository()
    private var metadataByKey: [String: NuvioMeta] = [:]
    private var inFlightByKey: [String: Task<NuvioMeta?, Never>] = [:]
    private var notifiedGuideKeys: Set<String> = []
    private var decisionsByKey: [String: Int] = [:]
    private struct DecisionOwner {
        let profileId: String?
        let titleIdentityKeys: Set<String>
    }
    struct DecisionToken: Equatable {
        let globalGeneration: UInt64
        let keyGeneration: UInt64
    }
    private var decisionOwnersByKey: [String: DecisionOwner] = [:]
    private var decisionGenerationsByKey: [String: UInt64] = [:]
    private var generation: UInt64 = 0
    private var decisionGeneration: UInt64 = 0
    private let notificationCenter: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private let metadataFetcher: (@MainActor (String, String) async -> NuvioMeta?)?

    init(
        notificationCenter: NotificationCenter = .default,
        metadataFetcher: (@MainActor (String, String) async -> NuvioMeta?)? = nil
    ) {
        self.notificationCenter = notificationCenter
        self.metadataFetcher = metadataFetcher
        let watchedVisibilityNotifications = [
            WatchedStore.changedNotification,
            TraktSettingsStore.continueWatchingChangedNotification,
            TraktAuthStore.changedNotification,
            SimklAuthStore.changedNotification,
            MdbListAuthStore.changedNotification,
            WeTrakrAuthStore.changedNotification,
            TraktSettingsStore.libraryChangedNotification
        ]
        for name in watchedVisibilityNotifications {
            observers.append(notificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.invalidateDecisions()
                }
            })
        }
        var purgeNotifications = [AppCacheManager.didClearCacheNotification]
        #if canImport(UIKit)
        purgeNotifications.append(UIApplication.didReceiveMemoryWarningNotification)
        #endif
        for name in purgeNotifications {
            observers.append(notificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.purgeTransientValues()
                }
            })
        }
    }

    deinit {
        for observer in observers { notificationCenter.removeObserver(observer) }
    }

    /// Drop reconstructible badge data without changing watched history or
    /// cancelling a metadata request that a user action may still need.
    func purgeTransientValues() {
        generation &+= 1
        metadataByKey.removeAll()
        decisionsByKey.removeAll()
        decisionOwnersByKey.removeAll()
        decisionGenerationsByKey.removeAll()
        notifiedGuideKeys.removeAll()
        inFlightByKey.removeAll()
        Self.tracker.set(count: 0)
    }

    func cachedDecision(for key: String) -> Int? {
        decisionsByKey[key]
    }

    func setDecision(_ watchCount: Int, for key: String, ifGenerationMatches expectedGeneration: UInt64? = nil) {
        if let expectedGeneration, expectedGeneration != decisionGeneration { return }
        decisionsByKey[key] = max(0, watchCount)
        decisionOwnersByKey.removeValue(forKey: key)
    }

    func decisionGenerationToken() -> UInt64 {
        decisionGeneration
    }

    func decisionGenerationToken(for key: String) -> DecisionToken {
        DecisionToken(
            globalGeneration: decisionGeneration,
            keyGeneration: decisionGenerationsByKey[key, default: 0]
        )
    }

    func isCurrent(_ token: DecisionToken, for key: String) -> Bool {
        token.globalGeneration == decisionGeneration
            && token.keyGeneration == decisionGenerationsByKey[key, default: 0]
    }

    func setDecision(
        _ watchCount: Int,
        for key: String,
        ifTokenMatches token: DecisionToken,
        profileId: String?,
        titleIdentityKeys: Set<String>
    ) {
        guard isCurrent(token, for: key) else { return }
        decisionsByKey[key] = max(0, watchCount)
        decisionOwnersByKey[key] = DecisionOwner(
            profileId: profileId,
            titleIdentityKeys: titleIdentityKeys
        )
    }

    func invalidateDecisions(matching resolution: CatalogWatchedGuideResolution) {
        let matchingKeys = decisionOwnersByKey.compactMap { key, owner -> String? in
            guard owner.profileId == resolution.profileId,
                  !owner.titleIdentityKeys.isDisjoint(with: resolution.titleIdentityKeys) else { return nil }
            return key
        }
        for key in matchingKeys {
            decisionsByKey.removeValue(forKey: key)
            decisionOwnersByKey.removeValue(forKey: key)
            decisionGenerationsByKey[key, default: 0] &+= 1
        }
    }

    private func invalidateDecisions() {
        decisionGeneration &+= 1
        decisionsByKey.removeAll()
        decisionOwnersByKey.removeAll()
        decisionGenerationsByKey.removeAll()
    }

    func fullMetadata(metaId: String, type: String, preview: NuvioMeta?) async -> NuvioMeta? {
        let requestGeneration = generation
        let key = metadataKey(metaId: metaId, type: type)
        if let cached = metadataByKey[key] { return cached }
        if let inFlight = inFlightByKey[key] { return await inFlight.value }

        let task: Task<NuvioMeta?, Never> = Task(priority: .utility) {
            if let metadataFetcher {
                return await metadataFetcher(metaId, type) ?? preview
            }
            // Reuses memory/disk cached metadata instead of forcing full network downloads
            if let cached = try? await repository.getMetadata(id: metaId, type: type) {
                return cached
            }
            // Keep an already supplied guide as a useful offline fallback.
            return preview
        }
        inFlightByKey[key] = task
        let resolved = await task.value
        // An older completion must not repopulate a purged cache or remove
        // the replacement request registered under the same key.
        guard generation == requestGeneration else { return resolved }
        inFlightByKey[key] = nil
        if let resolved {
            metadataByKey[key] = resolved
            Self.tracker.set(count: metadataByKey.count)
        }
        return resolved
    }

    /// Library series actions must not treat a compact preview as a complete
    /// guide. If an earlier catalog badge cached that preview after an offline
    /// lookup, discard only the incomplete value and retry on the next menu use.
    func fullSeriesMetadata(metaId: String, type: String, preview: NuvioMeta?) async -> NuvioMeta? {
        let key = metadataKey(metaId: metaId, type: type)
        let profileId = WatchedStore.activeProfileId
        if let cached = metadataByKey[key], cached.isSeries, cached.videos?.isEmpty == false {
            notifyGuideResolutionIfNeeded(key: key, profileId: profileId, meta: cached)
            return cached
        }
        removeIncompleteGuideIfNeeded(for: key)

        let resolved = await fullMetadata(metaId: metaId, type: type, preview: preview)
        guard let resolved, resolved.isSeries, resolved.videos?.isEmpty == false else {
            removeIncompleteGuideIfNeeded(for: key)
            return nil
        }
        notifyGuideResolutionIfNeeded(key: key, profileId: profileId, meta: resolved)
        return resolved
    }

    private func notifyGuideResolutionIfNeeded(key: String, profileId: String?, meta: NuvioMeta) {
        guard notifiedGuideKeys.insert(key).inserted else { return }
        let resolution = CatalogWatchedGuideResolution(profileId: profileId, meta: meta)
        invalidateDecisions(matching: resolution)
        notificationCenter.post(name: Self.fullSeriesGuideResolvedNotification, object: resolution)
    }

    private func metadataKey(metaId: String, type: String) -> String {
        "\(WatchedStore.activeProfileId ?? "default")\u{1f}\(type.lowercased())\u{1f}\(metaId.lowercased())"
    }

    private func removeIncompleteGuideIfNeeded(for key: String) {
        guard let cached = metadataByKey[key], cached.videos?.isEmpty != false else { return }
        metadataByKey.removeValue(forKey: key)
        Self.tracker.set(count: metadataByKey.count)
    }
}

struct WatchedCheckmarkIcon: View {
    var size: CGFloat = 38
    var watchCount: Int = 1

    private var presentation: WatchedCheckmarkPresentation {
        WatchedCheckmarkPresentation(watchCount: watchCount)
    }

    var body: some View {
        Group {
            switch presentation.content {
            case .checkmark:
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.48, weight: .bold))
            case let .count(count):
                Text("\(count)")
                    .font(.system(size: size * 0.43, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.48)
                    .frame(width: size * 0.84, height: size)
            }
        }
        .foregroundColor(.white)
        .frame(width: size, height: size)
        .background(
            Circle()
                .fill(Color(red: 0.10, green: 0.68, blue: 0.34))
        )
        .overlay(
            Circle()
                .stroke(Color.white.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        .padding(12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityHidden(watchCount <= 0)
    }
}

struct WatchedCheckmarkPresentation: Equatable {
    enum Content: Equatable {
        case checkmark
        case count(Int)
    }

    let content: Content

    init(watchCount: Int) {
        content = watchCount > 1 ? .count(watchCount) : .checkmark
    }

    var accessibilityLabel: String {
        switch content {
        case .checkmark:
            return L10n.string("watched_accessibility", fallback: "Watched")
        case let .count(count):
            return L10n.format(
                "watched_repeat_count_accessibility",
                fallback: "Watched %d times",
                count
            )
        }
    }
}

enum CatalogWatchedBadgeCountResolver {
    static func movieWatchCount(
        snapshot: WatchedSnapshot,
        metaId: String,
        type: String,
        resolvedMeta: NuvioMeta? = nil
    ) -> Int {
        let identityMeta = NuvioMeta(id: metaId, name: "", type: type)
        guard let resolvedMeta else {
            return snapshot.watchCount(meta: identityMeta)
        }
        return snapshot.watchCount(meta: resolvedMeta, additionalMeta: identityMeta)
    }
}

struct WatchedCheckmarkBadge: View {
    let metaId: String
    let type: String
    let meta: NuvioMeta?
    var libraryWatchedContext: LibraryWatchedContext? = nil
    var isLibraryContextCurrent = true
    var size: CGFloat = 38

    @State private var watchCount = 0
    @Environment(\.isEnabled) private var isEnabled

    init(metaId: String, type: String, size: CGFloat = 38) {
        self.metaId = metaId
        self.type = type
        self.meta = nil
        self.libraryWatchedContext = nil
        self.size = size
    }

    init(
        meta: NuvioMeta,
        libraryWatchedContext: LibraryWatchedContext? = nil,
        isLibraryContextCurrent: Bool = true,
        size: CGFloat = 38
    ) {
        self.metaId = meta.id
        self.type = meta.type
        self.meta = meta
        self.libraryWatchedContext = libraryWatchedContext
        self.isLibraryContextCurrent = isLibraryContextCurrent
        self.size = size
    }

    /// The lookup is re-run by `WatchedBadgeSignals` (one set of observers for every badge)
    /// instead of eight subscriptions of the badge's own, and the icon is drawn only for a
    /// watched title. An empty frame stays mounted meanwhile (Search remains alive behind the
    /// Details overlay), so the badge still hears of a change while its title is unwatched.
    var body: some View {
        let signals = WatchedBadgeSignals.shared
        let guideVersion = signals.guideVersion(profileId: badgeProfileId) {
            CatalogWatchedBadgeIdentity.titleIdentityKeys(for: meta ?? NuvioMeta(id: metaId, name: "", type: type))
        }
        return ZStack(alignment: .topTrailing) {
            Color.clear
                .frame(width: 0, height: 0)
            if watchCount > 0 {
                WatchedCheckmarkIcon(size: size, watchCount: watchCount)
            }
        }
        .accessibilityHidden(watchCount <= 0)
        .task(id: "\(refreshTaskIdentity)\u{1f}\(signals.generation)\u{1f}\(guideVersion)") {
            await refresh()
        }
    }

    private var badgeProfileId: String? {
        if let libraryWatchedContext {
            return libraryWatchedContext.profileId
        }
        return WatchedStore.activeProfileId
    }

    /// Re-runs the lookup whenever the card's identity changes. Search results
    /// arrive IMDb-only and gain TMDB aliases when their background `/meta`
    /// enrichment lands — without those aliases in the identity, the badge
    /// would never recalculate and would miss a TMDB-first watched record.
    private var refreshIdentity: String {
        let imdb = meta?.imdbId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        let tmdb = meta?.tmdbId.map(String.init) ?? ""
        let profile: String
        if let libraryWatchedContext {
            profile = libraryWatchedContext.profileId ?? "legacy"
        } else {
            profile = WatchedStore.activeProfileId ?? "default"
        }
        let scope = libraryWatchedContext?.source.rawValue ?? "global"
        return "\(scope)\u{1f}\(profile)\u{1f}\(type.lowercased())\u{1f}\(metaId)\u{1f}\(imdb)\u{1f}\(tmdb)"
    }

    private var refreshTaskIdentity: String {
        "\(refreshIdentity)\u{1f}\(isEnabled)\u{1f}\(isLibraryContextCurrent)"
    }

    @MainActor
    private func refresh() async {
        let decisionCache = CatalogWatchedMetadataCache.shared
        let decisionGeneration = decisionCache.decisionGenerationToken(for: refreshIdentity)
        if let cached = decisionCache.cachedDecision(for: refreshIdentity) {
            watchCount = cached
            return
        }

        if let libraryWatchedContext {
            await refreshLibraryScopedWatchedState(
                using: libraryWatchedContext,
                decisionCache: decisionCache,
                decisionGeneration: decisionGeneration
            )
            return
        }

        let snapshot = WatchedStore.currentSnapshot()
        let isSeries = meta?.isSeries ?? NuvioMeta.isSeriesType(type)
        let titleWasWatched = meta.map { snapshot.containsCatalogTitle(meta: $0) }
            ?? snapshot.contains(metaId: metaId, type: type)

        guard isSeries else {
            if let meta {
                let result = snapshot.watchCount(meta: meta)
                watchCount = result
                cacheDecision(result, in: decisionCache, token: decisionGeneration, resolvedMeta: meta)
                return
            }

            let knownCount = CatalogWatchedBadgeCountResolver.movieWatchCount(
                snapshot: snapshot,
                metaId: metaId,
                type: type
            )
            watchCount = knownCount

            guard titleWasWatched || knownCount > 0 else {
                watchCount = 0
                cacheDecision(0, in: decisionCache, token: decisionGeneration)
                return
            }

            let fullMeta = await decisionCache.fullMetadata(
                metaId: metaId,
                type: type,
                preview: nil
            )
            guard !Task.isCancelled, decisionCache.isCurrent(decisionGeneration, for: refreshIdentity) else { return }

            let result: Int
            if let fullMeta {
                let freshSnapshot = WatchedStore.currentSnapshot()
                let resolvedCount = CatalogWatchedBadgeCountResolver.movieWatchCount(
                    snapshot: freshSnapshot,
                    metaId: metaId,
                    type: type,
                    resolvedMeta: fullMeta
                )
                result = max(resolvedCount, titleWasWatched ? 1 : 0)
            } else {
                result = max(knownCount, titleWasWatched ? 1 : 0)
            }
            watchCount = result
            cacheDecision(result, in: decisionCache, token: decisionGeneration, resolvedMeta: fullMeta)
            return
        }

        // A whole-title marker is a legacy one-watch fallback, but episode
        // counts can represent a higher completed-season repeat count. Resolve
        // the guide before caching the fallback whenever episode history exists.
        let previewEpisodeCounts = meta.map { snapshot.catalogEpisodeWatchCounts(meta: $0) } ?? [:]
        let hasEpisodeHistory = !previewEpisodeCounts.isEmpty
            || !snapshot.watchedEpisodeKeys(metaId: metaId).isEmpty
        let previewCount = meta.map { snapshot.catalogWatchCount(meta: $0) } ?? 0

        guard hasEpisodeHistory else {
            let result = max(previewCount, titleWasWatched ? 1 : 0)
            watchCount = result
            cacheDecision(result, in: decisionCache, token: decisionGeneration, resolvedMeta: meta)
            return
        }

        let suppliedGuide = meta?.videos?.isEmpty == false
        let fullMeta: NuvioMeta?
        if suppliedGuide {
            fullMeta = meta
        } else {
            fullMeta = await decisionCache.fullMetadata(
                metaId: metaId,
                type: type,
                preview: meta
            )
        }
        guard !Task.isCancelled, decisionCache.isCurrent(decisionGeneration, for: refreshIdentity) else { return }

        let freshSnapshot = WatchedStore.currentSnapshot()
        let resolvedCount: Int
        if let fullMeta, fullMeta.videos?.isEmpty == false {
            resolvedCount = freshSnapshot.catalogWatchCount(meta: fullMeta)
        } else if let meta {
            // Preserve a model-derived count if metadata is unavailable; an
            // explicit title watch still supplies the legacy checkmark.
            resolvedCount = snapshot.catalogWatchCount(meta: meta)
        } else {
            resolvedCount = 0
        }
        let hasTitleMarker = (fullMeta.map { freshSnapshot.containsCatalogTitle(meta: $0) } ?? false)
            || titleWasWatched
        let result = max(resolvedCount, hasTitleMarker ? 1 : 0)
        watchCount = result
        cacheDecision(result, in: decisionCache, token: decisionGeneration, resolvedMeta: fullMeta ?? meta)
    }

    @MainActor
    private func refreshLibraryScopedWatchedState(
        using context: LibraryWatchedContext,
        decisionCache: CatalogWatchedMetadataCache,
        decisionGeneration: CatalogWatchedMetadataCache.DecisionToken
    ) async {
        watchCount = 0
        guard isLibraryContextCurrent else { return }
        var resolvedMeta = meta
        let initialSnapshot = WatchedStore.librarySnapshot(for: context.source, profileId: context.profileId)
        let isSeries = meta?.isSeries ?? NuvioMeta.isSeriesType(type)
        let titleWasWatched = meta.map { initialSnapshot.containsCatalogTitle(meta: $0) }
            ?? initialSnapshot.contains(metaId: metaId, type: type)

        guard isSeries else {
            let result = CatalogWatchedBadgeCountResolver.movieWatchCount(
                snapshot: initialSnapshot,
                metaId: metaId,
                type: type,
                resolvedMeta: meta
            )
            watchCount = result
            cacheDecision(result, in: decisionCache, token: decisionGeneration, resolvedMeta: meta)
            return
        }

        let episodeHistory = meta.map { initialSnapshot.catalogEpisodeWatchCounts(meta: $0) } ?? [:]
        let hasEpisodeHistory = !episodeHistory.isEmpty
            || !(meta.map { initialSnapshot.catalogWatchedEpisodeKeys(meta: $0) }
                ?? initialSnapshot.watchedEpisodeKeys(metaId: metaId)).isEmpty
        guard hasEpisodeHistory else {
            let result = max(meta.map { initialSnapshot.catalogWatchCount(meta: $0) } ?? 0, titleWasWatched ? 1 : 0)
            watchCount = result
            cacheDecision(result, in: decisionCache, token: decisionGeneration, resolvedMeta: meta)
            return
        }

        if resolvedMeta?.videos?.isEmpty != false {
            resolvedMeta = await decisionCache.fullMetadata(metaId: metaId, type: type, preview: meta)
        }
        guard !Task.isCancelled,
              isLibraryContextCurrent,
              decisionCache.isCurrent(decisionGeneration, for: refreshIdentity) else { return }

        guard resolvedMeta?.videos?.isEmpty == false else {
            // Episode completion cannot be determined from a compact preview.
            // Leave this decision uncached so a later full-guide resolution can
            // trigger a fresh badge query.
            watchCount = titleWasWatched ? 1 : 0
            return
        }

        let freshSnapshot = WatchedStore.librarySnapshot(for: context.source, profileId: context.profileId)
        let resolvedCount: Int
        if let resolvedMeta {
            resolvedCount = freshSnapshot.catalogWatchCount(meta: resolvedMeta)
        } else {
            resolvedCount = 0
        }
        let hasTitleMarker = (resolvedMeta.map { freshSnapshot.containsCatalogTitle(meta: $0) } ?? false)
            || titleWasWatched
        let result = max(resolvedCount, hasTitleMarker ? 1 : 0)
        watchCount = result
        cacheDecision(result, in: decisionCache, token: decisionGeneration, resolvedMeta: resolvedMeta)
    }

    private func cacheDecision(
        _ result: Int,
        in cache: CatalogWatchedMetadataCache,
        token: CatalogWatchedMetadataCache.DecisionToken,
        resolvedMeta: NuvioMeta? = nil
    ) {
        let identityMeta = meta ?? NuvioMeta(id: metaId, name: "", type: type)
        var identityKeys = CatalogWatchedBadgeIdentity.titleIdentityKeys(for: identityMeta)
        if let resolvedMeta {
            identityKeys.formUnion(CatalogWatchedBadgeIdentity.titleIdentityKeys(for: resolvedMeta))
        }
        let profileId: String?
        if let libraryWatchedContext {
            profileId = libraryWatchedContext.profileId
        } else {
            profileId = WatchedStore.activeProfileId
        }
        cache.setDecision(
            result,
            for: refreshIdentity,
            ifTokenMatches: token,
            profileId: profileId,
            titleIdentityKeys: identityKeys
        )
    }
}

/// What makes a watched badge look its title up again, observed once for all of them. Each badge subscribed to the same eight notifications itself: a row of 14
/// cards coming on screen set up 112 observers, and took them down as it left.
@MainActor
@Observable
final class WatchedBadgeSignals {
    static let shared = WatchedBadgeSignals()

    /// Bumped by any change that can change any badge (watched marks, sign-ins, sync settings).
    private(set) var generation = 0
    /// Bumped by each full episode guide that came in; `guideVersion` says whether it was the
    /// badge's own title.
    private(set) var guideGeneration = 0
    @ObservationIgnored private var guideVersions: [String: Int] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        let names = [
            WatchedStore.changedNotification,
            TraktAuthStore.changedNotification,
            SimklAuthStore.changedNotification,
            MdbListAuthStore.changedNotification,
            WeTrakrAuthStore.changedNotification,
            TraktSettingsStore.continueWatchingChangedNotification,
            TraktSettingsStore.libraryChangedNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.generation &+= 1 }
            })
        }
        observers.append(center.addObserver(
            forName: CatalogWatchedMetadataCache.fullSeriesGuideResolvedNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let resolution = notification.object as? CatalogWatchedGuideResolution else { return }
            MainActor.assumeIsolated { self?.noteGuide(resolution) }
        })
    }

    private func noteGuide(_ resolution: CatalogWatchedGuideResolution) {
        guideGeneration &+= 1
        if guideVersions.count > 4_000 { guideVersions.removeAll() }
        let profile = resolution.profileId ?? ""
        for key in resolution.titleIdentityKeys {
            guideVersions["\(profile)\u{1f}\(key)"] = guideGeneration
        }
    }

    /// The last guide that came in for one of `keys` (0 for none). Read in a badge's body, so
    /// a guide coming in redraws the badges, and only the matching ones look their title up.
    func guideVersion(profileId: String?, keys: () -> Set<String>) -> Int {
        _ = guideGeneration
        guard !guideVersions.isEmpty else { return 0 }
        let profile = profileId ?? ""
        return keys().reduce(0) { max($0, guideVersions["\(profile)\u{1f}\($1)"] ?? 0) }
    }
}

/// Custom button style for poster cards
struct PosterCardButtonStyle: ButtonStyle {
    var onNativeFocusChange: ((Bool) -> Void)? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            #if os(tvOS)
            .background {
                if let onNativeFocusChange {
                    TVNativeFocusObserver(onFocusChange: onNativeFocusChange)
                }
            }
            #endif
            #if os(tvOS)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            #else
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            #endif
            .animation(.easeInOut(duration: 0.2), value: configuration.isPressed)
    }
}

#if os(tvOS)
private struct TVAppFocusAwareMarquee: View {
    let text: String
    let size: CGFloat
    let weight: Font.Weight
    let color: Color
    let retainFocusAppearance: Bool
    var minimumScaleFactor: CGFloat = 1.0

    @Environment(\.isFocused) private var isFocused

    var body: some View {
        MarqueeText(
            text,
            size: size,
            weight: weight,
            color: color,
            isActive: isFocused || retainFocusAppearance,
            minimumScaleFactor: minimumScaleFactor
        )
    }
}

private struct TVAppContinueLabelVisibilityGate<Content: View>: View {
    let visibilityRaw: String
    let retainFocusAppearance: Bool
    @ViewBuilder let content: () -> Content

    @Environment(\.isFocused) private var isFocused

    var body: some View {
        if (CardLabelVisibility(rawValue: visibilityRaw) ?? .always)
            .isVisible(isFocused: isFocused || retainFocusAppearance) {
            content()
        }
    }
}

private struct TVAppContinueProgressBarWithRemaining: View {
    let progress: CGFloat
    let scale: CGFloat
    let inset: CGFloat
    let barHeight: CGFloat
    let cardWidth: CGFloat
    let remainingText: String
    let visibilityRaw: String
    let retainFocusAppearance: Bool

    @Environment(\.isFocused) private var isFocused

    var body: some View {
        let showsRemaining = (CardLabelVisibility(rawValue: visibilityRaw) ?? .always)
            .isVisible(isFocused: isFocused || retainFocusAppearance)
        VStack {
            Spacer(minLength: 0)
            if showsRemaining {
                HStack(alignment: .center, spacing: 10 * scale) {
                    GeometryReader { barProxy in
                        let barWidth = max(barHeight, barProxy.size.width)
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.38))
                                .frame(width: barWidth, height: barHeight)

                            Capsule()
                                .fill(Color.white)
                                .frame(width: max(barHeight, barWidth * progress), height: barHeight)
                        }
                        .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: 20 * scale)

                    Text(remainingText)
                        .font(.system(size: 20 * scale, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.88))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, inset)
                .padding(.bottom, 14 * scale)
            } else {
                let width = max(0, cardWidth - inset * 2)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.38))
                        .frame(width: width, height: barHeight)

                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(barHeight, width * progress), height: barHeight)
                }
                .padding(.leading, inset)
                .padding(.bottom, 16 * scale)
            }
        }
    }
}

struct TVAppInitialFocusModifier: ViewModifier {
    let shouldRequestInitialFocus: Bool
    let onInitialFocusRequested: (() -> Void)?

    @FocusState private var isFocused: Bool
    @State private var didRequestInitialFocus = false

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .onAppear {
                guard shouldRequestInitialFocus, !didRequestInitialFocus else { return }
                didRequestInitialFocus = true
                onInitialFocusRequested?()
                DispatchQueue.main.async {
                    isFocused = true
                }
            }
            .onChange(of: shouldRequestInitialFocus) { _, shouldRequest in
                if shouldRequest {
                    guard !didRequestInitialFocus else { return }
                    didRequestInitialFocus = true
                    onInitialFocusRequested?()
                    DispatchQueue.main.async {
                        isFocused = true
                    }
                } else {
                    didRequestInitialFocus = false
                }
            }
    }
}

/// Observe the focus environment inside a focused surface's descendants.
/// Unlike a FocusState write, this reports focus granted by the native engine.
struct TVNativeFocusObserver: View {
    @Environment(\.isFocused) private var isFocused
    @State private var reportedFocus = false
    let onFocusChange: (Bool) -> Void

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                if isFocused {
                    reportedFocus = true
                    onFocusChange(true)
                }
            }
            .onChange(of: isFocused) { _, focused in
                reportedFocus = focused
                onFocusChange(focused)
            }
            .onDisappear {
                if reportedFocus { onFocusChange(false) }
            }
    }
}

extension View {
    @ViewBuilder
    func nuvioFocusEffectDisabledIfAvailable() -> some View {
        if #available(tvOS 17.0, *) {
            focusEffectDisabled()
        } else {
            self
        }
    }
}

/// Binds a view's focus to a shared `FocusState<String?>` (no-op when nil),
/// so a parent can track/restore which card is focused.
struct ExternalFocusBinding: ViewModifier {
    let binding: FocusState<String?>.Binding?
    let id: String

    func body(content: Content) -> some View {
        if let binding {
            content.focused(binding, equals: id)
        } else {
            content
        }
    }
}

struct DefaultFocusBindingModifier<V: Hashable>: ViewModifier {
    let binding: FocusState<V?>.Binding?
    let value: V?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let binding, let value {
            if #available(tvOS 17.0, *) {
                content.defaultFocus(binding, value)
            } else {
                content
            }
        } else {
            content
        }
    }
}

extension View {
    /// `.defaultFocus` guarded for tvOS 17+ (no-op below). Lets a focus scope
    /// restore to a specific value when it regains focus (e.g. from the menu,
    /// or returning to a sidebar's selected item).
    @ViewBuilder
    func defaultFocusIfAvailable<V: Hashable>(_ binding: FocusState<V>.Binding, _ value: V) -> some View {
        if #available(tvOS 17.0, *) {
            self.defaultFocus(binding, value)
        } else {
            self
        }
    }

    @ViewBuilder
    func defaultFocusIfAvailable(
        _ binding: FocusState<Bool>.Binding,
        enabled: Bool,
        priority: DefaultFocusEvaluationPriority = .automatic
    ) -> some View {
        if enabled {
            if #available(tvOS 17.0, *) {
                self.defaultFocus(binding, true, priority: priority)
            } else {
                self
            }
        } else {
            self
        }
    }

    @ViewBuilder
    func defaultFocusIfAvailable<V: Hashable>(_ binding: FocusState<V?>.Binding?, _ value: V?) -> some View {
        self.modifier(DefaultFocusBindingModifier(binding: binding, value: value))
    }
}
#endif

// MARK: - Preview

#if DEBUG
struct PosterCard_Previews: PreviewProvider {
    static var previews: some View {
        let sampleMeta = NuvioMeta(
            id: "1",
            name: "Sample Movie",
            description: "A sample movie description",
            posterUrl: "https://via.placeholder.com/300x450",
            backgroundUrl: nil,
            logoUrl: nil,
            imdbId: "tt1234567",
            tmdbId: nil,
            type: "movie",
            year: 2024,
            genres: ["Action", "Drama"],
            rating: 8.5,
            releaseInfo: nil,
            runtime: "120 min",
            cast: nil,
            director: nil,
            writer: nil,
            certification: nil,
            country: nil,
            released: nil
        )

        PosterCard(meta: sampleMeta) {
            print("Tapped!")
        }
        .previewLayout(.sizeThatFits)
        .padding()
        .background(Color.black)
    }
}
#endif

// MARK: - Title actions native context menu

enum LibraryWatchedMenuStatePolicy {
    static func resolvedState(
        _ state: Bool?,
        identity: String?,
        currentIdentity: String
    ) -> Bool? {
        guard identity == currentIdentity else { return nil }
        return state
    }

    static func isGuideResolutionPending(
        isSeries: Bool,
        hasFullGuide: Bool,
        resolvedIdentity: String?,
        currentIdentity: String
    ) -> Bool {
        isSeries && !hasFullGuide && resolvedIdentity != currentIdentity
    }
}

enum WatchedMenuIntentPolicy {
    static func needsMutation(currentlyWatched: Bool, desiredIsWatched: Bool) -> Bool {
        currentlyWatched != desiredIsWatched
    }
}

/// Native tvOS/iOS context menu for titles (Go to details / Add to library / Mark as watched / Continue watching actions)
struct TitleActionsMenuContent: View {
    let meta: NuvioMeta
    var libraryWatchedContext: LibraryWatchedContext? = nil
    var onOpenLibraryDetails: ((LibraryWatchedContext) -> Void)? = nil
    var onOpenDetails: (() -> Void)? = nil
    var continueProgress: Double? = nil
    var continueIsUpNext: Bool = false
    var onPlayManually: (() -> Void)? = nil
    var onStartFromBeginning: (() -> Void)? = nil
    var onRemoveFromContinueWatching: (() -> Void)? = nil
    var onRefreshCatalog: (() -> Void)? = nil
    @State private var libraryWatchedState: Bool?
    @State private var resolvedLibraryWatchedTaskIdentity: String?
    @State private var libraryWatchedRefreshVersion = 0
    /// "Find on AniList / MyAnimeList" for an anime the offline tables map (`AnimeFind`).
    @State private var animeTargets: AnimeFind.Targets?
    @State private var animeIconLoaded = false

    var body: some View {
        contextMenuContent
            .task(id: libraryWatchedTaskIdentity) {
                await refreshLibraryWatchedState()
            }
            .task(id: meta.id) {
                let found = await AnimeFind.targets(for: meta)
                guard !Task.isCancelled else { return }
                animeTargets = found
                if found?.aniList != nil, AnimeFind.aniListIcon == nil {
                    await AnimeFind.loadAniListIcon()
                    animeIconLoaded = AnimeFind.aniListIcon != nil
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: WatchedStore.changedNotification).receive(on: RunLoop.main)) { _ in
                libraryWatchedRefreshVersion &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: TraktSettingsStore.libraryChangedNotification).receive(on: RunLoop.main)) { _ in
                libraryWatchedRefreshVersion &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: TraktAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
                libraryWatchedRefreshVersion &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: SimklAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
                libraryWatchedRefreshVersion &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: MdbListAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
                libraryWatchedRefreshVersion &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: WeTrakrAuthStore.changedNotification).receive(on: RunLoop.main)) { _ in
                libraryWatchedRefreshVersion &+= 1
            }
    }

    private var isLibraryWatched: Bool {
        guard let libraryWatchedContext else { return false }
        if let resolved = LibraryWatchedMenuStatePolicy.resolvedState(
            libraryWatchedState,
            identity: resolvedLibraryWatchedTaskIdentity,
            currentIdentity: libraryWatchedTaskIdentity
        ) {
            return resolved
        }
        return WatchedStore.isWatchedForLibrary(
            meta: meta,
            source: libraryWatchedContext.source,
            profileId: libraryWatchedContext.profileId
        )
    }

    private var isLibraryWatchedResolutionPending: Bool {
        guard let libraryWatchedContext else { return false }
        guard libraryWatchedContext.isCurrentScope,
              libraryWatchedContext.isCurrent else { return true }
        return LibraryWatchedMenuStatePolicy.isGuideResolutionPending(
            isSeries: meta.isSeries,
            hasFullGuide: meta.videos?.isEmpty == false,
            resolvedIdentity: resolvedLibraryWatchedTaskIdentity,
            currentIdentity: libraryWatchedTaskIdentity
        )
    }

    private var libraryWatchedTaskIdentity: String {
        "\(libraryWatchedContext?.cacheIdentity ?? "global")\u{1f}\(meta.id)\u{1f}\(meta.type)\u{1f}\(libraryWatchedRefreshVersion)"
    }

    private func scheduleOpenDetails() {
        if let libraryWatchedContext, let onOpenLibraryDetails {
            guard let capturedContext = libraryWatchedContext.recaptureForCurrentAction() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                onOpenLibraryDetails(capturedContext)
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                onOpenDetails?()
            }
        }
    }

    @MainActor
    private func refreshLibraryWatchedState() async {
        libraryWatchedState = nil
        resolvedLibraryWatchedTaskIdentity = nil
        guard let context = libraryWatchedContext else {
            return
        }
        var resolvedMeta = meta
        if meta.isSeries, meta.videos?.isEmpty != false {
            guard let fullSeriesMeta = await CatalogWatchedMetadataCache.shared.fullSeriesMetadata(
                metaId: meta.id,
                type: meta.type,
                preview: meta
            ) else { return }
            resolvedMeta = fullSeriesMeta
        }
        guard !Task.isCancelled, context.isCurrentScope else { return }
        libraryWatchedState = WatchedStore.isWatchedForLibrary(
            meta: resolvedMeta,
            source: context.source,
            profileId: context.profileId
        )
        resolvedLibraryWatchedTaskIdentity = libraryWatchedTaskIdentity
    }

    @ViewBuilder
    private var contextMenuContent: some View {
        if continueProgress != nil || continueIsUpNext {
            Button {
                scheduleOpenDetails()
            } label: {
                Label(L10n.string("action_go_to_details", fallback: "Go to details"), systemImage: "info.circle")
            }

            animeFindButtons

            episodeNoticesButton

            if let onPlayManually {
                Button {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        onPlayManually()
                    }
                } label: {
                    Label(L10n.string("action_play_manually", fallback: "Play manually"), systemImage: "play.fill")
                }
            }

            if let onStartFromBeginning, !continueIsUpNext {
                Button {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        onStartFromBeginning()
                    }
                } label: {
                    Label(L10n.string("action_start_from_beginning", fallback: "Start from beginning"), systemImage: "arrow.counterclockwise")
                }
            }

            if let onRemoveFromContinueWatching {
                Button(role: .destructive) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        onRemoveFromContinueWatching()
                    }
                } label: {
                    Label(L10n.string("action_remove", fallback: "Remove"), systemImage: "trash")
                }
            }
        } else {
            let inLibrary = SelectedLibraryService.isInLibrary(meta: meta)
            let isItemWatched = libraryWatchedContext == nil
                ? WatchedStore.contains(meta: meta)
                : isLibraryWatched

            Button {
                scheduleOpenDetails()
            } label: {
                Label(L10n.string("action_go_to_details", fallback: "Go to details"), systemImage: "info.circle")
            }

            animeFindButtons

            episodeNoticesButton

            Button {
                scheduleWatchedToggle(desiredIsWatched: !isItemWatched)
            } label: {
                Label(
                    isItemWatched
                        ? L10n.string("details_mark_as_unwatched", fallback: "Mark as unwatched")
                        : L10n.string("details_mark_as_watched", fallback: "Mark as watched"),
                    systemImage: isItemWatched ? "eye.slash" : "eye"
                )
            }
            .disabled(isLibraryWatchedResolutionPending)

            if let onRefreshCatalog {
                Button {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        onRefreshCatalog()
                    }
                } label: {
                    Label(L10n.string("action_refresh_catalog", fallback: "Refresh Catalog"), systemImage: "arrow.clockwise")
                }
            }

            if inLibrary {
                Button(role: .destructive) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        TitleActions.setInLibrary(false, meta)
                    }
                } label: {
                    Label(L10n.string("action_remove", fallback: "Remove"), systemImage: "trash")
                }
            } else {
                Button {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        TitleActions.setInLibrary(true, meta)
                    }
                } label: {
                    Label(L10n.string("action_add_to_library", fallback: "Add to library"), systemImage: "plus")
                }
            }
        }
    }

    /// Whether the phones that ask for new episodes hear of this series.
    @ViewBuilder
    private var episodeNoticesButton: some View {
        if meta.isSeries, EpisodeNoticeChoices.isOffered {
            let isOn = EpisodeNoticeChoices.isOn(for: meta)
            Button {
                Task { await EpisodeNoticeChoices.set(!isOn, for: meta) }
            } label: {
                Label(
                    isOn
                        ? L10n.string("action_episode_notices_off", fallback: "Stop episode alerts")
                        : L10n.string("action_episode_notices_on", fallback: "Get episode alerts"),
                    systemImage: isOn ? "bell.slash" : "bell"
                )
            }
        }
    }

    /// The anime's AniList, MyAnimeList and Kitsu titles, each with its logo.
    @ViewBuilder
    private var animeFindButtons: some View {
        let _ = animeIconLoaded
        if let target = animeTargets?.aniList {
            Button {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    AnimeFind.open(target, type: meta.type)
                }
            } label: {
                Label {
                    Text(L10n.string("action_find_on_anilist", fallback: "Find on AniList"))
                } icon: {
                    if let icon = AnimeFind.aniListIcon {
                        Image(uiImage: icon).renderingMode(.original)
                    } else {
                        Image(systemName: "magnifyingglass")
                    }
                }
            }
        }
        if let target = animeTargets?.mal {
            Button {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    AnimeFind.open(target, type: meta.type)
                }
            } label: {
                Label {
                    Text(L10n.string("action_find_on_mal", fallback: "Find on MyAnimeList"))
                } icon: {
                    Image(MALEpisodeRatings.assetName).renderingMode(.original)
                }
            }
        }
        if let target = animeTargets?.kitsu {
            Button {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    AnimeFind.open(target, type: meta.type)
                }
            } label: {
                Label {
                    Text(L10n.string("action_find_on_kitsu", fallback: "Find on Kitsu"))
                } icon: {
                    Image("rating_kitsu").renderingMode(.original)
                }
            }
        }
    }

    private func scheduleWatchedToggle(desiredIsWatched: Bool) {
        let capturedContext = libraryWatchedContext?.recaptureForCurrentAction()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
            guard libraryWatchedContext != nil else {
                TitleActions.setWatched(desiredIsWatched, meta)
                return
            }
            guard let capturedContext else { return }
            Task { await TitleActions.setWatched(desiredIsWatched, meta, in: capturedContext) }
        }
    }
}

/// What the menu of a title does, from here and from the remote on the phone.
@MainActor
enum TitleActions {
    static func setInLibrary(_ isWanted: Bool, _ meta: NuvioMeta) {
        guard TraktSettingsStore.librarySourceMode != .local else {
            let isInLibrary = LibraryStore.toggle(meta: meta)
            TrackingAddonService.sendLibraryMembership(isInLibrary, meta: meta)
            return
        }

        // Captured now: the write and its report belong to this profile and account.
        guard SelectedLibraryService.isSelectedAndAuthenticated,
              let context = SelectedLibraryMutationContext() else { return }

        TrackingAddonLibraryChanges.perform(isWanted, meta: meta, owner: .init(context: context)) {
            await SelectedLibraryService.setWatchlist(meta, isInWatchlist: isWanted, context: context)
        }
    }

    /// Tracking add-ons hear of a watched change only once it is applied
    /// (below), never for one that ends up not happening.
    static func setWatched(_ isWanted: Bool, _ meta: NuvioMeta, in context: LibraryWatchedContext) async {
        var resolvedMeta = meta
        if meta.isSeries, meta.videos?.isEmpty != false {
            guard let fullSeriesMeta = await CatalogWatchedMetadataCache.shared.fullSeriesMetadata(
                metaId: meta.id,
                type: meta.type,
                preview: meta
            ) else { return }
            resolvedMeta = fullSeriesMeta
        }
        guard !Task.isCancelled, context.isCurrent else { return }
        guard !meta.isSeries || resolvedMeta.videos?.isEmpty == false else { return }
        if context.setWatchedUsingCapturedAction(resolvedMeta, isWatched: isWanted) {
            TrackingAddonService.sendWatched(isWanted, meta: meta)
        }
    }

    static func setWatched(_ isWanted: Bool, _ meta: NuvioMeta) {
        let isSeries = ["series", "tv", "show", "tvshow"].contains(meta.type.lowercased())
        guard isSeries else {
            let currentlyWatched = WatchedStore.contains(meta: meta)
            guard WatchedMenuIntentPolicy.needsMutation(
                currentlyWatched: currentlyWatched,
                desiredIsWatched: isWanted
            ) else { return }
            TrackingAddonService.sendWatched(WatchedStore.toggle(meta: meta), meta: meta)
            return
        }

        Task {
            let fullMeta = await CatalogWatchedMetadataCache.shared.fullMetadata(
                metaId: meta.id,
                type: meta.type,
                preview: meta
            ) ?? meta
            guard !Task.isCancelled else { return }
            let currentlyWatched = WatchedStore.isWatchedForDisplay(meta: fullMeta)
            guard WatchedMenuIntentPolicy.needsMutation(
                currentlyWatched: currentlyWatched,
                desiredIsWatched: isWanted
            ) else { return }
            let isWatched = WatchedStore.toggle(meta: fullMeta)
            TrackingAddonService.sendWatched(isWatched, meta: meta)
        }
    }
}

/// Whether a card's long-press menu is on screen, opening or closing. tvOS presents the menu
/// from the window's view controllers and moves focus into it, so the card under it loses
/// focus without focus having moved to another card.
@MainActor
enum CardContextMenuPresence {
    static var isPresented: Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).contains { window in
            var top = window.rootViewController
            while let next = top?.presentedViewController { top = next }
            guard let top, top !== window.rootViewController else { return false }
            return String(describing: type(of: top)).contains("ContextMenu")
        }
    }
}

struct TitleActionsContextMenu: ViewModifier {
    let meta: NuvioMeta
    var libraryWatchedContext: LibraryWatchedContext? = nil
    var onOpenLibraryDetails: ((LibraryWatchedContext) -> Void)? = nil
    var isEnabled = true
    var onOpenDetails: (() -> Void)? = nil
    var continueProgress: Double? = nil
    var continueIsUpNext: Bool = false
    var onPlayManually: (() -> Void)? = nil
    var onStartFromBeginning: (() -> Void)? = nil
    var onRemoveFromContinueWatching: (() -> Void)? = nil
    var onRefreshCatalog: (() -> Void)? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .contextMenu {
                    TitleActionsMenuContent(
                        meta: meta,
                        libraryWatchedContext: libraryWatchedContext,
                        onOpenLibraryDetails: onOpenLibraryDetails,
                        onOpenDetails: onOpenDetails,
                        continueProgress: continueProgress,
                        continueIsUpNext: continueIsUpNext,
                        onPlayManually: onPlayManually,
                        onStartFromBeginning: onStartFromBeginning,
                        onRemoveFromContinueWatching: onRemoveFromContinueWatching,
                        onRefreshCatalog: onRefreshCatalog
                    )
                }
        } else {
            content
        }
    }
}

extension View {
    func titleActionsContextMenu(
        meta: NuvioMeta,
        libraryWatchedContext: LibraryWatchedContext? = nil,
        onOpenLibraryDetails: ((LibraryWatchedContext) -> Void)? = nil,
        onOpenDetails: (() -> Void)? = nil,
        continueProgress: Double? = nil,
        continueIsUpNext: Bool = false,
        onPlayManually: (() -> Void)? = nil,
        onStartFromBeginning: (() -> Void)? = nil,
        onRemoveFromContinueWatching: (() -> Void)? = nil,
        onRefreshCatalog: (() -> Void)? = nil,
        isEnabled: Bool = true
    ) -> some View {
        modifier(
            TitleActionsContextMenu(
                meta: meta,
                libraryWatchedContext: libraryWatchedContext,
                onOpenLibraryDetails: onOpenLibraryDetails,
                isEnabled: isEnabled,
                onOpenDetails: onOpenDetails,
                continueProgress: continueProgress,
                continueIsUpNext: continueIsUpNext,
                onPlayManually: onPlayManually,
                onStartFromBeginning: onStartFromBeginning,
                onRemoveFromContinueWatching: onRemoveFromContinueWatching,
                onRefreshCatalog: onRefreshCatalog
            )
        )
    }
}
