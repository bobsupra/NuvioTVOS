//
//  TVCatalogRow.swift
//  NuvioTV
//
//  Created for NuvioTVOS modularization.
//

import Combine
import SwiftUI
import Foundation
#if os(tvOS)
import UIKit
#endif

/// Shared Home vertical rhythm for catalog *and* collection folder rows.
enum TVHomeLayout {
    /// Grid View, Desktop and TV App share the hero slideshow and grid catalog code.
    static func isGrid(_ layout: String) -> Bool {
        layout == "Grid View" || layout == "Desktop" || TVAppHome.isActive(layout)
    }
    /// Switching into TV App from another layout should land on the hero slideshow
    /// instead of restoring the previous layout's saved card and scrolling down to it.
    static func shouldResetToHeroOnLayoutSwitch(
        from previousLayout: String?,
        to newLayout: String,
        heroEnabled: Bool,
        hasHeroItems: Bool
    ) -> Bool {
        guard let previousLayout,
              previousLayout != newLayout,
              TVAppHome.isActive(newLayout),
              heroEnabled,
              hasHeroItems else { return false }
        return true
    }
    /// Desktop and TV App: one row per catalog with every title, as the desktop app's Home
    /// and the Apple TV app's.
    static func showsOneRowPerCatalog(_ layout: String) -> Bool {
        layout == "Desktop" || TVAppHome.isActive(layout)
    }
    static func effectiveGridRows(_ stored: Int, layout: String) -> Int {
        showsOneRowPerCatalog(layout) ? 1 : stored
    }
    static func effectiveGridItemsPerRow(_ stored: Int, layout: String) -> Int {
        showsOneRowPerCatalog(layout) ? TVHomeGridLayout.seeAllItemsPerRow : stored
    }
    /// Whether `homeGrid` renders `section` with `TVCatalogRow` instead of the portrait
    /// `TVHomeCatalogGridSection`.
    /// **TV App** renders all sections with `TVCatalogRow` (supporting row-owned focus,
    /// `.equatable()`, `stagesCardBuild`, and exact metrics); **Grid View** keeps its existing
    /// behavior for Continue Watching, Upcoming and Today only.
    static func usesCatalogRowInGrid(
        sectionID: String,
        effectiveTileShape: CollectionTileShape,
        homeLayout: String
    ) -> Bool {
        if TVAppHome.isActive(homeLayout) {
            return true
        }
        return sectionID == TVHomeSection.continueWatchingId
            || sectionID == TVHomeSection.upcomingId
            || sectionID == TVHomeSection.calendarTodayId
    }
    static let sectionSpacing: CGFloat = 28
    /// Keep the first catalog heading close to the hero description.
    static let heroBottomPadding: CGFloat = 20
    static let rowsTopPadding: CGFloat = 4
    /// Extra scroll room so the last row can reach the same fixed anchor as
    /// earlier rows instead of being clamped to the viewport bottom.
    static let finalRowScrollRunway: CGFloat = 24
    /// Focus breathing room above/below cards inside a strip.
    static let stripVerticalPadding: CGFloat = 24
    /// Section title line (~30pt) + VStack spacing under the title (~10pt) + slack.
    static let rowTitleBlock: CGFloat = 56

    /// Horizontal strip motion preserving momentum across continuous remote presses.
    static let scrollAnimation = Animation.interactiveSpring(response: 0.24, dampingFraction: 0.86, blendDuration: 0.18)
    /// A focused card growing into its backdrop, and the cards beside it making room.
    /// The card and the row use the same curve, so the gap between them stays even.
    static let backdropExpandAnimation = Animation.spring(response: 0.42, dampingFraction: 1.0)
    /// The backdrop shrinking back to a poster as focus moves on: quicker than the
    /// expansion, so it doesn't trail behind the move.
    static let backdropCollapseAnimation = Animation.spring(response: 0.26, dampingFraction: 1.0)

    /// The curve for a backdrop change, by its direction.
    static func backdropAnimation(expanding: Bool) -> Animation {
        expanding ? backdropExpandAnimation : backdropCollapseAnimation
    }

    /// A row's curve for a backdrop change. With Smooth Focus on, the expansion animates
    /// even with Fast Horizontal Navigation: it starts only once focus has rested, so it
    /// doesn't slow a move. The collapse comes with a focus move, so Fast Horizontal
    /// Navigation keeps it instant.
    static func backdropRowAnimation(expanding: Bool, smooth: Bool, fast: Bool) -> Animation? {
        guard smooth else { return nil }
        if expanding { return backdropExpandAnimation }
        return fast ? nil : backdropCollapseAnimation
    }
    /// Gliding horizontal strip motion that mimics native momentum with smooth fluid deceleration.
    static let horizontalGlideAnimation = Animation.interactiveSpring(response: 0.34, dampingFraction: 0.90, blendDuration: 0.24)
    /// Gliding vertical row transition preserving momentum with smooth, bounce-free settle.
    static let verticalScrollAnimation = Animation.interactiveSpring(response: 0.34, dampingFraction: 0.96, blendDuration: 0.24)
    /// High-speed vertical tracking curve when holding remote direction buttons or fast swiping.
    static let fastVerticalScrollAnimation = Animation.interactiveSpring(response: 0.28, dampingFraction: 0.96, blendDuration: 0.22)
}

enum TVLayout {
    static let contentLeading: CGFloat = 150
    static let rowLeading: CGFloat = 48
}

/// Settings → Layout → Home Layout → TV App: the Apple TV app's Home. A full-screen slideshow
/// hero above a light page with one row per catalog. Cards are larger, start at the safe area's
/// edge and grow on focus instead of drawing a ring. Sizes are the Apple TV app's, in points.
enum TVAppHome {
    /// The layout's stored value.
    static let layout = "TV App"

    static func isActive(_ layout: String) -> Bool { layout == Self.layout }

    /// TV App's rows move as the Apple TV app's do: focus crosses the cards on screen, and tvOS
    /// scrolls the row once focus reaches its edge. The other layouts keep the focused card
    /// under the row's title, which a row does by moving itself.
    static func usesSystemRowScroll(_ layout: String) -> Bool { isActive(layout) }

    /// TV App scrolls vertically with tvOS's native `UIScrollView` focus engine instead of
    /// overriding hero/row transitions with SwiftUI `withAnimation { proxy.scrollTo(...) }`
    /// and `settleGridPageScroll`. Returning to the top hero uses native UIKit
    /// `setContentOffset(..., animated: true)` so the full hero stays visible.
    static func usesSystemVerticalScroll(_ layout: String) -> Bool { isActive(layout) }

    /// TV App cards use tvOS's native `.buttonStyle(.card)` for real Liquid Glass + 3D parallax.
    static func usesNativeCardButtonStyle(tvAppPage: Bool) -> Bool {
        tvAppPage
    }

    /// Custom specular glass borders / frosted glass covers are skipped on TV App (where native
    /// `.buttonStyle(.card)` provides Liquid Glass) and whenever Liquid Glass Cards is off.
    static func usesCustomCardGlass(tvAppPage: Bool, liquidGlassCards: Bool) -> Bool {
        !tvAppPage && liquidGlassCards
    }

    /// Whether `TVCatalogRow` should programmatically scroll horizontally when
    /// `restrictedFocusIndex` changes. For system-scrolled TV App rows, only Back-to-beginning
    /// (`targetIndex == 0 && fromIndex > 0`) slides the row; overlay/Details restore leaves the
    /// native `UIScrollView` horizontal offset untouched.
    static func shouldProgrammaticallyScrollRowForRestrictedFocus(
        systemScroll: Bool,
        targetIndex: Int,
        fromIndex: Int
    ) -> Bool {
        guard systemScroll else { return true }
        return targetIndex == 0 && fromIndex > 0
    }

    /// Whether returning from an overlay should programmatically scroll the vertical scroll view.
    /// In TV App the scroll view stays mounted behind Details, so only scroll when the row is
    /// actually outside the visible viewport (with a small margin).
    static func shouldScrollVerticallyOnOverlayRestore(
        usesSystemVerticalScroll: Bool,
        rowMinY: CGFloat?,
        rowHeight: CGFloat?,
        viewportMinY: CGFloat,
        viewportHeight: CGFloat
    ) -> Bool {
        guard usesSystemVerticalScroll else { return true }
        guard let rowMinY, let rowHeight, viewportHeight > 0 else { return false }
        let margin: CGFloat = 16
        return rowMinY < viewportMinY - margin || (rowMinY + rowHeight) > viewportMinY + viewportHeight + margin
    }

    /// Row materialization window for TV App's native vertical `UIScrollView`, keeping a
    /// never-empty buffer above and below focus so held Up/Down does not hit empty placeholders.
    static func isRowMaterialized(
        index: Int,
        focusedRowIndex: Int,
        settledRowIndex: Int,
        rowBuildReach: Int,
        isStagingRowsAfterJump: Bool,
        wasBuiltDuringRun: Bool,
        systemScrollRowIndex: Int?
    ) -> Bool {
        let above = rowBuildReach <= 0 ? 2 : (rowBuildReach >= 3 ? 18 : rowBuildReach * 4 + 2)
        let below = rowBuildReach <= 0 ? 3 : (rowBuildReach >= 3 ? 18 : rowBuildReach * 4 + 2)
        let inBuildWindow = (index >= focusedRowIndex - above && index <= focusedRowIndex + below)
            || ((rowBuildReach >= 3 || isStagingRowsAfterJump) && abs(index - settledRowIndex) <= 18)
        return inBuildWindow
            || (abs(index - focusedRowIndex) <= 20 && wasBuiltDuringRun)
            || systemScrollRowIndex.map { abs(index - $0) <= 3 } == true
    }

    /// The room after a row's last card. A row tvOS scrolls ends at its own margin: with more
    /// room, tvOS took the row a card past its end. A row that moves itself leaves room for the
    /// last card to come under the title, and `buildRoom` to build cards past the screen.
    static func rowTrailingRoom(
        systemScroll: Bool,
        titleLeading: CGFloat,
        stripWidth: CGFloat,
        cardWidth: CGFloat,
        buildRoom: CGFloat
    ) -> CGFloat {
        guard !systemScroll else { return titleLeading }
        return max(titleLeading, stripWidth - titleLeading - cardWidth) + buildRoom
    }

    static let cardSpacing: CGFloat = 40
    /// A focused card grows by this much and casts a shadow.
    static let focusScale: CGFloat = 1.08
    static let focusShadowOpacity = 0.32
    static let focusShadowRadius: CGFloat = 12
    static let focusShadowY: CGFloat = 6
    static let focusAnimation = Animation.spring(response: 0.28, dampingFraction: 0.82)

    /// A card's size at the Standard card size. Unlike the other layouts, each shape has a
    /// height of its own: landscape cards are shorter than posters. A landscape card is the
    /// Apple TV app's large one (its MLS and Recently Watched rows), or in Continue Watching,
    /// Upcoming and Today (`continueRow`) its smaller Continue Watching card.
    static func cardSize(_ shape: CollectionTileShape, continueRow: Bool = false) -> CGSize {
        switch shape {
        case .poster: return CGSize(width: 260, height: 390)
        case .landscape:
            return continueRow ? CGSize(width: 320, height: 226) : CGSize(width: 410, height: 278)
        case .square: return CGSize(width: 300, height: 300)
        }
    }

    /// Continue Watching, Upcoming and Today, which TV App draws with the Continue Watching card.
    /// Not the card menu's `isContinueRow`, which leaves Today out.
    static func usesContinueCardSize(_ sectionID: String) -> Bool {
        sectionID == TVHomeSection.continueWatchingId
            || sectionID == TVHomeSection.upcomingId
            || sectionID == TVHomeSection.calendarTodayId
    }

    /// A collection folder editor's TV App card: which of the Apple TV app's cards the folder's
    /// card is on Home. A folder without one has its tile shape's size (`cardSize`). Kept per
    /// profile on this Apple TV (`CollectionTVAppCardStyles`), so other devices and Nuvio's
    /// other apps keep the synced tile shape.
    enum FolderCardStyle: String, CaseIterable, Identifiable, Hashable, Sendable {
        case poster
        case landscape
        case smallLandscape
        case featured

        var id: String { rawValue }

        var label: String {
            switch self {
            case .poster: return L10n.string("tvos_settings_tv_app_card_poster", fallback: "Poster")
            case .landscape: return L10n.string("tvos_settings_tv_app_card_landscape", fallback: "Landscape")
            case .smallLandscape: return L10n.string("tvos_settings_tv_app_card_small_landscape", fallback: "Small landscape")
            case .featured: return L10n.string("tvos_settings_tv_app_card_featured", fallback: "Featured")
            }
        }

        /// The size at the Standard card size, measured in the Apple TV app: its poster, its
        /// large landscape card, its Continue Watching card and its tall featured card.
        var size: CGSize {
            switch self {
            case .poster: return TVAppHome.cardSize(.poster)
            case .landscape: return TVAppHome.cardSize(.landscape)
            case .smallLandscape: return TVAppHome.cardSize(.landscape, continueRow: true)
            case .featured: return CGSize(width: 560, height: 700)
            }
        }
    }

    /// The page below the hero: a cool lavender grey, a little lighter at the top left.
    static let pageTop = Color(red: 188 / 255, green: 193 / 255, blue: 217 / 255)
    static let pageBottom = Color(red: 179 / 255, green: 185 / 255, blue: 198 / 255)
    /// Row titles and other text drawn on the page.
    static let text = Color(red: 42 / 255, green: 44 / 255, blue: 53 / 255)

    static var pageBackground: LinearGradient {
        LinearGradient(colors: [pageTop, pageBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Settings > Look > Layout > Home Layout > Page Appearance: the page under the rows. Light
    /// is the Apple TV app's light appearance, Dark leaves Nuvio's own dark background, and
    /// System follows tvOS's appearance.
    enum PageAppearance: String, CaseIterable {
        case light = "Light"
        case dark = "Dark"
        case system = "System"

        var label: String {
            switch self {
            case .light: return L10n.string("tvos_tv_app_page_light", fallback: "Light")
            case .dark: return L10n.string("tvos_tv_app_page_dark", fallback: "Dark")
            case .system: return L10n.string("tvos_tv_app_page_system", fallback: "System")
            }
        }
    }

    static func pageIsDark(_ appearance: String, systemIsDark: Bool) -> Bool {
        switch PageAppearance(rawValue: appearance) ?? .light {
        case .light: return false
        case .dark: return true
        case .system: return systemIsDark
        }
    }

    /// Whether TV App's page is dark for this Page Appearance. tvOS's appearance is read only
    /// for System, so a page set to Light or Dark doesn't redraw when tvOS switches.
    @MainActor static func pageIsDark(_ appearance: String) -> Bool {
        pageIsDark(
            appearance,
            systemIsDark: PageAppearance(rawValue: appearance) == .system && TVSystemAppearance.shared.isDark
        )
    }

    /// A row title's colour: dark on the page, white over the hero's artwork or in other layouts.
    static func rowTitleColor(lightPage: Bool, onArt: Bool) -> Color {
        lightPage && !onArt ? text : .white
    }

    static func rowTitleWeight(lightPage: Bool) -> Font.Weight {
        lightPage ? .semibold : .bold
    }
}

/// tvOS's own appearance (Settings > General > Appearance), for the TV App page's System option.
///
/// `NuvioTVApp` pins its window to dark, so every view's traits say dark. The window scene sits
/// above that override and keeps the tvOS setting, including the switches tvOS makes by itself
/// when Appearance is Automatic. Views that read `isDark` redraw when it changes.
@MainActor @Observable
final class TVSystemAppearance {
    static let shared = TVSystemAppearance()

    private(set) var isDark = false
    @ObservationIgnored private weak var observedScene: UIWindowScene?

    private init() {
        refresh()
    }

    /// Reads the window scene's appearance and, the first time it sees that scene, follows its
    /// changes.
    func refresh() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else { return }
        if scene !== observedScene {
            observedScene = scene
            scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (scene: UIWindowScene, _: UITraitCollection) in
                self?.apply(scene.traitCollection)
            }
        }
        apply(scene.traitCollection)
    }

    private func apply(_ traits: UITraitCollection) {
        let dark = traits.userInterfaceStyle == .dark
        if isDark != dark {
            isDark = dark
        }
    }
}

private struct TVAppLightPageKey: EnvironmentKey {
    static let defaultValue = false
}

private struct TVAppRowTitleOnArtKey: EnvironmentKey {
    static let defaultValue = false
}

private struct TVAppContinueRowKey: EnvironmentKey {
    static let defaultValue = false
}

private struct TVAppPageKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// TV App: Home's rows and cards are on TV App's page, light or dark. A focused card grows
    /// and casts a shadow instead of drawing a ring.
    var tvAppPage: Bool {
        get { self[TVAppPageKey.self] }
        set { self[TVAppPageKey.self] = newValue }
    }

    /// TV App: the card is in Continue Watching, Upcoming or Today, so a landscape card is the
    /// Apple TV app's Continue Watching size (`TVAppHome.cardSize(_:continueRow:)`).
    var tvAppContinueRow: Bool {
        get { self[TVAppContinueRowKey.self] }
        set { self[TVAppContinueRowKey.self] = newValue }
    }

    /// TV App: Home's rows and cards sit on the light page, so their text, placeholders and
    /// glass are drawn for a light background. Off on TV App's dark page (`tvAppPage`).
    var tvAppLightPage: Bool {
        get { self[TVAppLightPageKey.self] }
        set { self[TVAppLightPageKey.self] = newValue }
    }

    /// TV App: the first row's title is over the hero's artwork, so it stays white. Home
    /// changes it with the animation of the page scroll it goes with.
    var tvAppRowTitleOnArt: Bool {
        get { self[TVAppRowTitleOnArtKey.self] }
        set { self[TVAppRowTitleOnArtKey.self] = newValue }
    }
}

/// TV App's focus on the light page: the card grows 8% and casts a soft shadow. Only these two
/// modifiers take the spring, so the rest of the card keeps its own animations. In other layouts
/// the card is left exactly as it was.
struct TVAppFocusLift: ViewModifier {
    let isFocused: Bool
    let isActive: Bool
    var animates = true
    var drawsShadow = true

    func body(content: Content) -> some View {
        if isActive {
            content.animation(animates ? TVAppHome.focusAnimation : nil) { view in
                view
                    .shadow(
                        color: .black.opacity(drawsShadow && isFocused ? TVAppHome.focusShadowOpacity : 0),
                        radius: drawsShadow && isFocused ? TVAppHome.focusShadowRadius : 0,
                        y: drawsShadow && isFocused ? TVAppHome.focusShadowY : 0
                    )
                    .scaleEffect(isFocused ? TVAppHome.focusScale : 1)
            }
        } else {
            content
        }
    }
}

/// The add-on's name beside a Home row's title (Settings → Show Add-on Name). On TV App's light
/// page it is dark, since the accent colour can be white.
struct TVHomeRowAddonChip: View {
    let name: String
    let theme: String
    var lightPage = false

    var body: some View {
        let color = lightPage ? TVAppHome.text : SettingsAccent.color(for: theme)
        Text(name)
            .font(.appFont(size: 16, weight: .semibold))
            .foregroundColor(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(lightPage ? 0.08 : 0.18), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(color.opacity(lightPage ? 0.22 : 0.35), lineWidth: 1)
            )
    }
}

/// The UIKit scroll view under a SwiftUI ScrollView, found from a view in its content.
final class TVScrollViewBox {
    enum Axis {
        case horizontal
        case vertical
    }

    /// The offset `hold(_:axis:for:)` keeps.
    ///
    /// SwiftUI sets an offset of its own on the UIKit scroll view when it updates it
    /// (`HostingScrollView.updateContext`). While a backdrop resized a row, it did that a frame
    /// or two after the row moved, with the offset from before the move: the row went back a
    /// card, and the focused card was no longer under the row's title.
    private var heldOffset: CGFloat?
    private var heldAxis: Axis = .horizontal
    private var heldIsRTL = false
    private var heldUntil: TimeInterval = 0
    private var holdObservation: NSKeyValueObservation?
    private var pinnedRTLLeadingDistance: CGFloat?
    private var contentSizeObservation: NSKeyValueObservation?
    private var isRestoringHeldOffset = false

    var isHolding: Bool {
        heldOffset != nil && ProcessInfo.processInfo.systemUptime < heldUntil
    }

    /// Keeps the scroll view at `offset` along `axis` for `duration`. Anything else that
    /// moves it meanwhile is undone in the same update, so no frame shows the other offset.
    func hold(_ offset: CGFloat, axis: Axis = .horizontal, isRTL: Bool = false, for duration: TimeInterval) {
        heldOffset = offset
        heldAxis = axis
        heldIsRTL = isRTL
        heldUntil = ProcessInfo.processInfo.systemUptime + duration
        if holdObservation == nil, let scrollView { observeForHold(scrollView) }
    }

    func pinRTLLeadingDistance(_ distance: CGFloat?) {
        pinnedRTLLeadingDistance = distance
        if distance != nil {
            if contentSizeObservation == nil, let scrollView {
                observeForContentSize(scrollView)
            }
        } else {
            contentSizeObservation = nil
        }
    }

    func releaseHold() {
        heldOffset = nil
        heldIsRTL = false
        heldUntil = 0
    }

    /// Moves made through this box (`noteMove()`), so a move still waiting for the scroll view
    /// knows whether another one was made meanwhile.
    private(set) var moveCount = 0

    /// A move was made.
    func noteMove() {
        moveCount &+= 1
    }

    /// Runs `move` now, and while it finds no scroll view (it returns false), again every
    /// `interval` up to `retries` times: the scroll view is found once the content is in the
    /// window, which can be just after it appears. A move made meanwhile ends the wait.
    ///
    /// A group's row the lazy stack built again asks, as it appears, to go back where it was
    /// left. On the TV, a quick Up into it focused its first card before the scroll view was
    /// found, and the row moved to that card. The waiting move then ran with its older place:
    /// the focused card went off screen, tvOS dropped its focus, and nothing on the screen held
    /// it.
    @MainActor
    func moveOnceFound(
        retries: Int = 6,
        interval: Duration = .milliseconds(30),
        _ move: @escaping @MainActor () -> Bool
    ) {
        let askedAt = moveCount
        guard !move() else { return }
        Task { @MainActor in
            for _ in 0..<retries {
                try? await Task.sleep(for: interval)
                guard moveCount == askedAt else { return }
                if move() { return }
            }
        }
    }

    private func observeForHold(_ scrollView: UIScrollView) {
        holdObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, change in
            guard let self, !self.isRestoringHeldOffset, let held = self.heldOffset else { return }
            guard ProcessInfo.processInfo.systemUptime < self.heldUntil else {
                self.heldOffset = nil
                return
            }
            switch self.heldAxis {
            case .horizontal:
                // Clamped to the content as it is now, which a backdrop change resizes.
                let target = self.heldIsRTL
                    ? TVScrollMove.horizontalOffsetX(forLeadingDistance: held, in: scrollView, isRTL: true)
                    : TVScrollMove.clamped(CGPoint(x: held, y: scrollView.contentOffset.y), in: scrollView).x
                guard let x = change.newValue?.x, abs(x - target) > 0.5 else { return }
                self.isRestoringHeldOffset = true
                scrollView.contentOffset.x = target
                self.isRestoringHeldOffset = false
            case .vertical:
                let target = TVScrollMove.clamped(CGPoint(x: scrollView.contentOffset.x, y: held), in: scrollView).y
                guard let y = change.newValue?.y, abs(y - target) > 0.5 else { return }
                self.isRestoringHeldOffset = true
                scrollView.contentOffset.y = target
                self.isRestoringHeldOffset = false
            }
        }
    }

    private func observeForContentSize(_ scrollView: UIScrollView) {
        contentSizeObservation = scrollView.observe(\.contentSize, options: [.old, .new]) { [weak self] scrollView, change in
            guard let self,
                  !self.isRestoringHeldOffset,
                  let distance = self.pinnedRTLLeadingDistance,
                  let newWidth = change.newValue?.width,
                  let oldWidth = change.oldValue?.width,
                  abs(newWidth - oldWidth) > 0.5 else { return }
            let target = TVScrollMove.horizontalOffsetX(forLeadingDistance: distance, in: scrollView, isRTL: true)
            if scrollView.layer.animation(forKey: "bounds") != nil {
                let deltaW = newWidth - oldWidth
                let visOld = scrollView.layer.presentation()?.bounds.origin.x ?? scrollView.contentOffset.x
                let visNew = TVScrollMove.clamped(CGPoint(x: visOld + deltaW, y: scrollView.contentOffset.y), in: scrollView).x
                self.isRestoringHeldOffset = true
                scrollView.layer.removeAnimation(forKey: "bounds")
                scrollView.contentOffset.x = visNew
                self.isRestoringHeldOffset = false
                if abs(visNew - target) > 0.5 {
                    TVScrollMove.move(scrollView, to: CGPoint(x: target, y: scrollView.contentOffset.y), animated: true)
                }
            } else if abs(scrollView.contentOffset.x - target) > 0.5 {
                self.isRestoringHeldOffset = true
                scrollView.contentOffset.x = target
                self.isRestoringHeldOffset = false
            }
        }
    }

    weak var scrollView: UIScrollView? {
        didSet {
            if scrollView !== oldValue {
                holdObservation = nil
                heldOffset = nil
                heldIsRTL = false
                contentSizeObservation = nil
                if let scrollView, pinnedRTLLeadingDistance != nil {
                    observeForContentSize(scrollView)
                }
            }
            guard scrollView !== oldValue, let scrollView, oldValue != nil else { return }
            onReplaced?(scrollView)
        }
    }

    /// Called when SwiftUI put the content in another scroll view than the one found before.
    var onReplaced: ((UIScrollView) -> Void)?
}

struct TVScrollViewFinder: UIViewRepresentable {
    let box: TVScrollViewBox
    var disablesContentInsetAdjustment: Bool = false
    var onFound: ((UIScrollView) -> Void)? = nil

    func makeUIView(context: Context) -> FinderView {
        let view = FinderView()
        view.box = box
        view.disablesContentInsetAdjustment = disablesContentInsetAdjustment
        view.onFound = onFound
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: FinderView, context: Context) {
        uiView.box = box
        uiView.disablesContentInsetAdjustment = disablesContentInsetAdjustment
        uiView.onFound = onFound
        uiView.findScrollView()
    }

    final class FinderView: UIView {
        weak var box: TVScrollViewBox?
        var disablesContentInsetAdjustment = false
        var onFound: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            findScrollView()
        }

        /// Looked for again whenever this is on screen: SwiftUI may put the content in another
        /// scroll view (Details while its metadata loads), and the one found first, kept alive
        /// off screen, was moved instead of the one on screen.
        func findScrollView() {
            guard let box, window != nil else { return }
            var view = superview
            while let current = view {
                if let scrollView = current as? UIScrollView {
                    if disablesContentInsetAdjustment, scrollView.contentInsetAdjustmentBehavior != .never {
                        scrollView.contentInsetAdjustmentBehavior = .never
                    }
                    if box.scrollView !== scrollView { box.scrollView = scrollView }
                    onFound?(scrollView)
                    return
                }
                view = current.superview
            }
        }
    }
}

/// Pure UIKit visibility registry for TV App Home's horizontal row `UIScrollView`s.
/// Hiding far off-screen rows via `isHidden` removes their cards from `UIFocusSystem`'s
/// spatial search on every Up/Down press while keeping SwiftUI views mounted (`body` = 0).
@MainActor
final class TVAppRowVisibilityRegistry {
    private struct WeakScrollView {
        weak var scrollView: UIScrollView?
    }

    private var scrollViewsBySectionID: [String: WeakScrollView] = [:]
    private var hiddenSectionIDs: Set<String> = []

    nonisolated static func activeRowIndices(
        focusedRowIndex: Int,
        previousRowIndex: Int?,
        sectionIDs: [String],
        rowTops: [String: CGFloat],
        rowHeights: [String: CGFloat],
        viewportOffsetY: CGFloat?,
        viewportHeight: CGFloat,
        rowPadding: Int = 2,
        viewportMargin: CGFloat = 360
    ) -> Set<Int> {
        guard !sectionIDs.isEmpty else { return [] }
        let lowFocus = min(focusedRowIndex, previousRowIndex ?? focusedRowIndex) - rowPadding
        let highFocus = max(focusedRowIndex, previousRowIndex ?? focusedRowIndex) + rowPadding
        let minVisibleY = (viewportOffsetY ?? 0) - viewportMargin
        let maxVisibleY = (viewportOffsetY ?? 0) + viewportHeight + viewportMargin

        var active = Set<Int>()
        active.reserveCapacity(sectionIDs.count)
        for index in sectionIDs.indices {
            if index >= lowFocus && index <= highFocus {
                active.insert(index)
                continue
            }
            guard viewportOffsetY != nil else {
                active.insert(index)
                continue
            }
            let id = sectionIDs[index]
            guard let top = rowTops[id] else {
                active.insert(index)
                continue
            }
            let bottom = top + max(rowHeights[id] ?? 420, 1)
            if bottom >= minVisibleY && top <= maxVisibleY {
                active.insert(index)
            }
        }
        return active
    }

    func register(_ scrollView: UIScrollView, for sectionID: String) {
        scrollViewsBySectionID[sectionID] = WeakScrollView(scrollView: scrollView)
        let shouldHide = hiddenSectionIDs.contains(sectionID)
        if scrollView.isHidden != shouldHide {
            scrollView.isHidden = shouldHide
        }
    }

    @discardableResult
    func updateVisibility(
        focusedRowIndex: Int,
        previousRowIndex: Int?,
        sectionIDs: [String],
        rowTops: [String: CGFloat],
        rowHeights: [String: CGFloat],
        viewportOffsetY: CGFloat?,
        viewportHeight: CGFloat
    ) -> (active: Int, total: Int) {
        let activeIndices = Self.activeRowIndices(
            focusedRowIndex: focusedRowIndex,
            previousRowIndex: previousRowIndex,
            sectionIDs: sectionIDs,
            rowTops: rowTops,
            rowHeights: rowHeights,
            viewportOffsetY: viewportOffsetY,
            viewportHeight: viewportHeight
        )
        var newHidden = Set<String>()
        for (index, id) in sectionIDs.enumerated() where !activeIndices.contains(index) {
            newHidden.insert(id)
        }
        hiddenSectionIDs = newHidden

        var deadIDs: [String] = []
        var activeCount = 0
        var totalCount = 0
        for (id, entry) in scrollViewsBySectionID {
            guard let scrollView = entry.scrollView else {
                deadIDs.append(id)
                continue
            }
            totalCount += 1
            let shouldHide = newHidden.contains(id)
            if scrollView.isHidden != shouldHide {
                scrollView.isHidden = shouldHide
            }
            if !shouldHide {
                activeCount += 1
            }
        }
        for id in deadIDs {
            scrollViewsBySectionID.removeValue(forKey: id)
        }
        return (activeCount, totalCount)
    }

    func unhideAll() {
        hiddenSectionIDs.removeAll()
        for entry in scrollViewsBySectionID.values {
            guard let scrollView = entry.scrollView else { continue }
            if scrollView.isHidden {
                scrollView.isHidden = false
            }
        }
    }
}

private struct TVAppRowVisibilityRegistryKey: EnvironmentKey {
    static let defaultValue: TVAppRowVisibilityRegistry? = nil
}

extension EnvironmentValues {
    var tvAppRowVisibilityRegistry: TVAppRowVisibilityRegistry? {
        get { self[TVAppRowVisibilityRegistryKey.self] }
        set { self[TVAppRowVisibilityRegistryKey.self] = newValue }
    }
}

/// Home's vertical scroll view, which Home scrolls itself (its scrolling for focus is off).
enum TVHomeVerticalScroll {
    /// The rows' space in Home's scroll content.
    static let space = "tvHomeRowsContent"
    static weak var scrollView: UIScrollView?
}

/// Moves a scroll view the app scrolls itself (its scrolling for focus off): by Core Animation
/// when animated, which goes on in the render server, outside the main thread, once started.
/// tvOS's own scroll for focus and a SwiftUI scroll animation both move the scroll view frame by
/// frame on the main thread, and stall with whatever else a move costs there (the focused card,
/// the hero, rows being built).
enum TVScrollMove {
    static let duration: TimeInterval = 0.36

    static func move(
        _ scrollView: UIScrollView,
        to target: CGPoint,
        animated: Bool,
        duration: TimeInterval = TVScrollMove.duration
    ) {
        let offset = clamped(target, in: scrollView)
        guard animated else {
            scrollView.contentOffset = offset
            return
        }
        UIView.animate(
            withDuration: duration,
            delay: 0,
            usingSpringWithDamping: 1,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            scrollView.contentOffset = offset
        }
    }

    /// Converts a leading-edge scroll distance (`0` = first item under the title,
    /// increasing as focus advances along the row) to UIKit `UIScrollView.contentOffset.x`.
    /// In LTR, `0` sits at `-inset.left` and advancing increases `x`.
    /// In RTL, leading items sit at `maxX` and advancing decreases `x` toward `-inset.left`.
    static func horizontalOffsetX(
        forLeadingDistance distance: CGFloat,
        in scrollView: UIScrollView,
        isRTL: Bool
    ) -> CGFloat {
        let inset = scrollView.adjustedContentInset
        let minX = -inset.left
        let maxX = max(scrollView.contentSize.width + inset.right - scrollView.bounds.width, minX)
        let raw = isRTL ? (maxX - distance) : (minX + distance)
        return min(max(raw, minX), maxX)
    }

    /// `target` kept inside the scroll view's content.
    static func clamped(_ target: CGPoint, in scrollView: UIScrollView) -> CGPoint {
        let inset = scrollView.adjustedContentInset
        let maxX = max(scrollView.contentSize.width + inset.right - scrollView.bounds.width, -inset.left)
        let maxY = max(scrollView.contentSize.height + inset.bottom - scrollView.bounds.height, -inset.top)
        return CGPoint(
            x: min(max(target.x, -inset.left), maxX),
            y: min(max(target.y, -inset.top), maxY)
        )
    }
}

/// Materialized cards retain their array position for layout math while
/// exposing a content-derived SwiftUI identity. This prevents a card view from
/// being reused for another title when a catalog inserts or reorders items.
struct TVCatalogMaterializedCard: Identifiable {
    let id: String
    let index: Int
    let item: NuvioMeta
}

private struct TVFolderMaterializedCard: Identifiable {
    let id: String
    let index: Int
    let folder: TVCollectionFolderItem
}

/// A title is unique within a source row by its provider type and id. Provider
/// duplicates represent the same selectable title and are collapsed before
/// layout. Different types and different source rows remain distinct.
enum TVHomeCardIdentity {
    static func titleID(_ item: NuvioMeta) -> String {
        let type = item.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "title:\(type.utf8.count):\(type)\(item.id)"
    }

    static func key(rowID: String, item: NuvioMeta) -> String {
        "\(rowID)\u{1}\(titleID(item))"
    }

    static func folderKey(rowID: String, folder: TVCollectionFolderItem) -> String {
        "\(rowID)\u{1}folder:\(folder.id)"
    }

    static func placeholderKey(rowID: String, index: Int) -> String {
        "\(rowID)\u{1}placeholder:\(index)"
    }

    static func isPlaceholderKey(_ key: String) -> Bool {
        key.contains("\u{1}placeholder:")
    }

    static func uniqueTitles(_ items: [NuvioMeta]) -> [NuvioMeta] {
        var seen = Set<String>()
        return items.filter { seen.insert(titleID($0)).inserted }
    }

    static func uniqueFolders(_ folders: [TVCollectionFolderItem]) -> [TVCollectionFolderItem] {
        var seen = Set<String>()
        return folders.filter { seen.insert($0.id).inserted }
    }

    static func materializedTitles(rowID: String, items: [NuvioMeta], indices: [Int]) -> [TVCatalogMaterializedCard] {
        indices.filter { items.indices.contains($0) }.map {
            TVCatalogMaterializedCard(id: key(rowID: rowID, item: items[$0]), index: $0, item: items[$0])
        }
    }
}

extension NuvioMeta {
    var homeTitleIdentity: String { TVHomeCardIdentity.titleID(self) }
}

struct TVHomeFocusRow: Equatable {
    let id: String
    let keys: [String]
}

enum TVHomeFocusRestoration {
    static func target(saved: String, rows: [TVHomeFocusRow], preferredIndex: Int) -> String? {
        if rows.contains(where: { $0.keys.contains(saved) }) { return saved }
        // Match the complete row prefix instead of splitting IDs that may
        // themselves contain separators. Longest match handles nested prefixes.
        if let row = rows.filter({ saved.hasPrefix("\($0.id)\u{1}") })
            .max(by: { $0.id.count < $1.id.count }), !row.keys.isEmpty {
            return row.keys[min(max(preferredIndex, 0), row.keys.count - 1)]
        }
        return rows.lazy.compactMap { $0.keys.first }.first
    }
}

enum TVHomeFocusChangeDecision: Equatable {
    case accept(clearingPending: Bool)
    case deferPending(String)
    case ignorePending
}

enum TVHomeInitialFocusResolution {
    /// Resolves a focus key targeting an ephemeral loading placeholder to its
    /// row's current real card once that row has finished loading. Returns `nil`
    /// while the placeholder row itself is still active or no real card exists.
    static func resolvedVanishedPlaceholderTarget(
        from key: String,
        rows: [TVHomeFocusRow],
        preferredIndexForRow: (String) -> Int = { _ in 0 }
    ) -> String? {
        guard TVHomeCardIdentity.isPlaceholderKey(key) else { return nil }
        let row = rows.filter { key.hasPrefix("\($0.id)\u{1}") }
            .max { $0.id.count < $1.id.count }
        guard let target = TVHomeFocusRestoration.target(
            saved: key,
            rows: rows,
            preferredIndex: row.map { preferredIndexForRow($0.id) } ?? 0
        ),
        target != key,
        !TVHomeCardIdentity.isPlaceholderKey(target) else {
            return nil
        }
        return target
    }

    static func decideFocusChange(
        newValue: String,
        pendingInitialFocusCardKey: String?,
        didPrepareInitialFocusViewport: Bool,
        lastFocusedCardID: String?,
        rows: [TVHomeFocusRow],
        preferredIndexForRow: (String) -> Int = { _ in 0 }
    ) -> TVHomeFocusChangeDecision {
        if let pending = pendingInitialFocusCardKey {
            if pending == newValue {
                return .accept(clearingPending: true)
            }
            if resolvedVanishedPlaceholderTarget(
                from: pending,
                rows: rows,
                preferredIndexForRow: preferredIndexForRow
            ) == newValue {
                return .accept(clearingPending: true)
            }
            return .ignorePending
        }
        if !didPrepareInitialFocusViewport,
           let saved = lastFocusedCardID,
           saved != newValue {
            if resolvedVanishedPlaceholderTarget(
                from: saved,
                rows: rows,
                preferredIndexForRow: preferredIndexForRow
            ) == newValue {
                return .accept(clearingPending: false)
            }
            return .deferPending(saved)
        }
        return .accept(clearingPending: false)
    }
}

/// Which card may conclude an overlay return. While the one-card lock is
/// held, only the restored card is an eligible focus target, so a neighbouring
/// card that wins native focus during the return transition must never be
/// accepted as the restored card.
enum TVHomeOverlayFocusRestore {
    static func isTarget(
        _ cardKey: String,
        restoringCardID: String?,
        lockedCardID: String?
    ) -> Bool {
        restoringCardID == cardKey || lockedCardID == cardKey
    }

    static func canComplete(
        _ cardKey: String,
        restoringCardID: String?,
        lockedCardID: String?,
        acknowledgedNativeCardID: String? = nil
    ) -> Bool {
        restoringCardID == cardKey
            && acknowledgedNativeCardID == cardKey
            && isTarget(cardKey, restoringCardID: restoringCardID, lockedCardID: lockedCardID)
    }

    /// A visible (non-fullscreen) `isEnabled: false -> true` edge should only start
    /// an overlay focus lock if a visible overlay was actually presented while Home
    /// was active (or a restore target was explicitly captured), never on a tab switch.
    static func shouldRestoreVisibleOverlayDismissal(
        visiblePresentationID: Int,
        restoredPresentationID: Int?,
        hasCapturedRestoreCard: Bool
    ) -> Bool {
        if hasCapturedRestoreCard { return true }
        guard visiblePresentationID > 0 else { return false }
        return restoredPresentationID != visiblePresentationID
    }
}

/// Where focus goes on Home when Details or the player closes.
enum TVHomeOverlayReturn: Equatable {
    /// The hero's Play button, on the slide that was showing.
    case gridHero
    case card(String)
    /// Nothing saved: focus goes where tvOS puts it.
    case none

    /// The card to give focus back to when Details or the player closes: the card passed in,
    /// else the focused card, else the last card used. Nil when the grid hero opened it, since
    /// the hero has no card.
    static func savedCardID(
        openedFromGridHero: Bool,
        restoreCardID: String?,
        focusedCardID: String?,
        lastFocusedCardID: String?
    ) -> String? {
        guard !openedFromGridHero else { return nil }
        return restoreCardID ?? focusedCardID ?? lastFocusedCardID
    }

    static func target(
        openedFromGridHero: Bool,
        overlayRestoreCardID: String?,
        pendingCardID: String?,
        lastFocusedCardID: String?
    ) -> TVHomeOverlayReturn {
        if openedFromGridHero { return .gridHero }
        if let cardID = overlayRestoreCardID ?? pendingCardID ?? lastFocusedCardID {
            return .card(cardID)
        }
        return .none
    }

    static func hasGridHero(
        homeLayout: String,
        heroEnabled: Bool,
        hasHeroItems: Bool
    ) -> Bool {
        TVHomeLayout.isGrid(homeLayout) && heroEnabled && hasHeroItems
    }
}

/// What Home should do when returning from another tab.
enum TVHomeTabReturnAction: Equatable {
    case restoreCard(String)
    case focusHero
    case keepTopBarAtHero
    case none
}

enum TVHomeTabReturn {
    static func action(
        useTopNavigation: Bool,
        isGridLayout: Bool,
        heroEnabled: Bool,
        hasHeroItems: Bool,
        lastFocusedCardID: String?
    ) -> TVHomeTabReturnAction {
        if useTopNavigation {
            if lastFocusedCardID == nil, isGridLayout, heroEnabled, hasHeroItems {
                return .keepTopBarAtHero
            }
            return .none
        }
        if let lastFocusedCardID {
            return .restoreCard(lastFocusedCardID)
        }
        if isGridLayout, heroEnabled, hasHeroItems {
            return .focusHero
        }
        return .none
    }
}

/// Prevents upward focus from skipping unbuilt lazy rows in Home Grid / TV App
/// and jumping straight to the always-mounted hero slideshow.
enum TVGridHeroUpwardEntry {
    /// Index of the nearest row with content above `focusedSectionID`, or `nil`
    /// when focus is on the first content row, off the rows, or on a missing section.
    static func previousRowIndex(
        from focusedSectionID: String?,
        in sections: [TVHomeSection]
    ) -> Int? {
        guard let focusedSectionID,
              let rowIndex = sections.firstIndex(where: { $0.id == focusedSectionID })
        else { return nil }
        return sections[..<rowIndex].lastIndex(where: { $0.hasContent })
    }

    static func allowsUpwardEntry(
        focusedSectionID: String?,
        in sections: [TVHomeSection]
    ) -> Bool {
        previousRowIndex(from: focusedSectionID, in: sections) == nil
    }

    /// Reuses an in-flight upward step task when holding Up generates repeated
    /// blocked-entry callbacks for the same row/card instead of cancelling and starving it.
    static func shouldReuseInFlightTask(
        inFlightSectionID: String?,
        inFlightCardID: String?,
        currentSectionID: String,
        currentCardID: String?
    ) -> Bool {
        inFlightSectionID == currentSectionID && inFlightCardID == currentCardID
    }

    /// Computes a single native upward `UIScrollView` step to materialize the previous
    /// lazy row above the viewport without mixing in SwiftUI `withAnimation { proxy.scrollTo }`.
    static func upwardScrollOffsetY(
        currentOffsetY: CGFloat,
        minOffsetY: CGFloat,
        viewportHeight: CGFloat
    ) -> CGFloat {
        let step = max(360, viewportHeight * 0.44)
        return max(minOffsetY, currentOffsetY - step)
    }
}

/// The grid layouts: keeps the hero slideshow's logo on screen above the first row. tvOS
/// scrolls just enough to show the focused card, which cut the hero's logo at the top of the
/// screen, or left only the hero's bottom edge there after Back from a lower row. Every scroll
/// of the page passes here: tvOS's own for focus, and Home's `scrollTo`.
struct TVGridHeroScrollTarget: ScrollTargetBehavior {
    /// The hero's text, logo first, in the page's content. Nil without a hero.
    let heroText: () -> CGRect?
    /// Where the first row starts there: under the hero, or under a banner between the two.
    let rowsTop: () -> CGFloat?
    let heroHasFocus: Bool
    /// Height of the first row, or of a catalog's first row of cards.
    let firstRowHeight: CGFloat
    /// Desktop: Home scrolls to its rows itself, on top of tvOS's scroll for focus, and
    /// `firstRowHeight` is the row's as laid out.
    var homePlacesRows = false

    private static let topInset: CGFloat = 60
    /// About what a full logo, details, ratings and two lines of description take. The slides
    /// change by themselves: a short one leaves room for the next.
    private static let tallestText: CGFloat = 288
    /// From the description to the first row without a banner: the hero's buttons, then the page's spacing.
    static let textToRows = TVAppHeroButtonLook.side + 34 + 58 + TVHomeGridLayout.sectionSpacing

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard target.anchor != TVHomeLazyRows.jumpAnchor, let text = heroText(), let rowsTop = rowsTop() else { return }
        if homePlacesRows || target.anchor == nil, let rect = rowTarget(
            target.rect,
            isPlaced: target.anchor != nil,
            heroText: text,
            rowsTop: rowsTop,
            viewHeight: context.containerSize.height
        ) {
            target.rect = rect
        } else if target.anchor == nil {
            target.rect.origin.y = offset(
                target.rect.minY,
                from: context.originalTarget.rect.minY,
                heroText: text,
                rowsTop: rowsTop,
                viewHeight: context.containerSize.height
            )
        } else if target.anchor == .top, target.rect.minY > text.maxY + Self.textToRows + 1 {
            target.rect.origin.y -= Self.topInset
        }
    }

    func offset(_ asked: CGFloat, from current: CGFloat, heroText: CGRect, rowsTop: CGFloat, viewHeight: CGFloat) -> CGFloat {
        // Back to the hero: tvOS stops at its button, and ends Home's own scroll to the top.
        if heroHasFocus, asked <= current { return 0 }
        // A row keeps about this much room empty under its cards.
        let rowBottom = rowsTop + firstRowHeight - (homePlacesRows ? 0 : 60)
        guard let rest = firstRowOffset(rowBottom: rowBottom, heroText: heroText, rowsTop: rowsTop, viewHeight: viewHeight) else {
            return asked
        }
        guard asked > min(rest, heroText.minY), asked < rowsTop - Self.topInset else { return asked }
        // Going down, tvOS leaves about 170 pt under the card: more is a lower row of cards.
        guard asked < current || asked + viewHeight - rowBottom < 240 else { return asked }
        return rest
    }

    /// Where the page stops with the first row under the hero's text, or past the hero when a
    /// banner takes the room. Nil when that row is too tall to fit there: the card comes first.
    private func firstRowOffset(rowBottom: CGFloat, heroText: CGRect, rowsTop: CGFloat, viewHeight: CGFloat) -> CGFloat? {
        let logoTop = min(heroText.minY, heroText.maxY - Self.tallestText)
        // Desktop builds a row once it is on screen: Down needs the edge of the next one there.
        let lowest = rowBottom - viewHeight + (homePlacesRows ? TVHomeGridLayout.sectionSpacing + 10 : 0)
        guard lowest < logoTop + (homePlacesRows ? 0 : 40) else {
            let heroEnd = heroText.maxY + Self.textToRows
            return rowsTop > heroEnd + 1 ? heroEnd - Self.topInset : nil
        }
        return min(logoTop, max(logoTop - Self.topInset, lowest))
    }

    /// What to show for one of Home's own scrolls to a row, whose frame is `row`: Desktop's, placed
    /// by an anchor, and those that only bring it into view. Nil for other scrolls; tvOS's own
    /// have the screen's height.
    func rowTarget(_ row: CGRect, isPlaced: Bool, heroText: CGRect, rowsTop: CGFloat, viewHeight: CGFloat) -> CGRect? {
        guard row.height < viewHeight, row.minY > rowsTop - 1 else { return nil }
        var shown = row
        if row.minY <= rowsTop + 1 {
            guard let rest = firstRowOffset(rowBottom: row.maxY, heroText: heroText, rowsTop: rowsTop, viewHeight: viewHeight) else {
                return nil
            }
            // The whole screen, so that every anchor stops there.
            shown.origin.y = rest
            shown.size.height = viewHeight
        } else {
            guard !isPlaced else { return nil }
            // With the room over its title, the edge of the next row, which Down needs there, and
            // far enough down to leave nothing of the hero.
            shown.origin.y -= Self.topInset
            let heroEnd = heroText.maxY + Self.textToRows
            let bottom = max(row.maxY + TVHomeGridLayout.sectionSpacing + 10, heroEnd - Self.topInset + viewHeight)
            shown.size.height = bottom - shown.minY
        }
        return shown
    }
}

enum TVHomeBackAction: Equatable {
    case returnToRowBeginning(sectionID: String, cardKey: String)
    case moveToContinueWatchingOrTop(sectionID: String, cardKey: String)
    case focusGridHero
    case exitToSidebar
}

enum TVHomeBackNavigation {
    static func determineAction(
        focusedCardID: String?,
        currentSectionID: String?,
        currentRowFirstCardKey: String?,
        currentRowScrollIndex: Int,
        isGridHeroFocused: Bool,
        hasGridHero: Bool,
        continueWatchingOrTopSectionID: String?,
        continueWatchingOrTopTargetCardKey: String?
    ) -> TVHomeBackAction {
        if hasGridHero && isGridHeroFocused {
            return .exitToSidebar
        }

        // Determine if focus is at the beginning (index 0) of the currently active row
        let isAtBeginningOfCurrentRow: Bool
        if let focusedCardID, let currentRowFirstCardKey {
            isAtBeginningOfCurrentRow = (focusedCardID == currentRowFirstCardKey)
        } else if isGridHeroFocused {
            isAtBeginningOfCurrentRow = true
        } else {
            isAtBeginningOfCurrentRow = (currentRowScrollIndex == 0)
        }

        // Step 1: If not at the beginning of the current row, return to the first item of this row
        if !isAtBeginningOfCurrentRow,
           let currentSectionID,
           let currentRowFirstCardKey {
            return .returnToRowBeginning(sectionID: currentSectionID, cardKey: currentRowFirstCardKey)
        }

        // Step 2: User is already at the beginning of the current row.
        guard let topSectionID = continueWatchingOrTopSectionID,
              let topTargetCardKey = continueWatchingOrTopTargetCardKey else {
            if hasGridHero {
                return .focusGridHero
            }
            return .exitToSidebar
        }

        // If the current row is already Continue Watching / Top AND we are at the beginning:
        if currentSectionID == topSectionID {
            if hasGridHero {
                return .focusGridHero
            }
            return .exitToSidebar
        }

        return .moveToContinueWatchingOrTop(sectionID: topSectionID, cardKey: topTargetCardKey)
    }
}

/// Grid metrics matching Search / Library poster cards (Tabs view mode).
enum CollectionFolderGridMetrics: ScalablePosterMetrics {
    static let posterWidth: CGFloat = 210
    static let posterHeight: CGFloat = 315
    static let posterGap: CGFloat = 28
}

/// Whether a row is being built a few cards at a time (`TVCatalogRow.stagesCardBuild`), decided
/// by its first build. Not observed: the row redraws as its count of built cards changes.
final class TVRowCardStaging {
    var isDecided = false
    var isActive = false
}

/// Tracks the focused horizontal card index for system-scrolled rows without
/// triggering a SwiftUI `@State` body re-evaluation on row entry.
final class TVRowScrollIndexBox {
    var index: Int?
}

/// The rows a grid layout's lazy stack holds at the moment, or the cards one of its rows holds. It
/// takes down those far off the screen. Not observed: only a press of Back reads it, and the page
/// when it stops.
final class TVHomeLazyRows {
    fileprivate var built: Set<String> = []
    /// The row a page jumped to, until it stops. SwiftUI can set the jump's offset again after the
    /// first step of tvOS's scroll for focus; that scroll is relative, and ends 10 pt low.
    var jumpedTo: String?

    /// `.top` for a page, but known to `TVGridHeroScrollTarget`, which leaves the jump alone. SwiftUI
    /// sets the jump's offset again without that rule once the row is built, then with it, while
    /// tvOS scrolls for focus: the rule's correction counted twice and the page ended above its
    /// top. tvOS's scroll follows the rule, so it puts the row in its place.
    static let jumpAnchor = UnitPoint.topLeading

    /// Desktop: Back from far down the page puts row `id` at the top at once when the stack has
    /// taken it down; false when it is there to scroll to. SwiftUI's animated scroll goes by an
    /// estimate of where such a row is, and ended below it: the row was never built, the card
    /// Back asked focus for did not exist, and tvOS gave focus to a card of the second row.
    /// The same goes for a row's first card, on Desktop and Poster Grid's See All, once focus is far
    /// along the row. `scrollView`: that row's, which tvOS may still be scrolling for focus; its
    /// scroll would take the jump back.
    @MainActor
    func jump(to id: String, using proxy: ScrollViewProxy, stopping scrollView: UIScrollView? = nil) -> Bool {
        guard !built.contains(id) else { return false }
        if let scrollView { scrollView.setContentOffset(scrollView.contentOffset, animated: false) }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(id, anchor: Self.jumpAnchor)
        }
        jumpedTo = id
        return true
    }
}

/// Records row, or card, `id` in `rows` while the lazy stack holds it.
struct TVHomeLazyRowPresence: ViewModifier {
    let id: String
    let rows: TVHomeLazyRows

    func body(content: Content) -> some View {
        content
            .onAppear { rows.built.insert(id) }
            .onDisappear { rows.built.remove(id) }
    }
}

/// Home asking a row (which holds its cards' focus, `TVCatalogRow.ownsCardFocus`) to put focus
/// on one of its cards. A new request (another generation) is applied by the row it is for at
/// once; one that a row only now coming on screen finds is applied if it is under a second old,
/// so a row built later never takes focus for a request that has long been dealt with.
struct TVHomeRowFocusRequest: Equatable {
    var cardKey: String?
    var generation = 0
    var issuedAt = ProcessInfo.processInfo.systemUptime

    var isFresh: Bool { ProcessInfo.processInfo.systemUptime - issuedAt < 1 }

    /// The request as row `rowID` sees it: nil unless it is for one of its cards.
    func forRow(_ rowID: String) -> TVHomeRowFocusRequest? {
        guard let cardKey, cardKey.hasPrefix("\(rowID)\u{1}") else { return nil }
        return self
    }
}

/// A row whose catalog is still in flight: its real title over a lightweight
/// skeleton strip, sized exactly like `TVCatalogRow` so the row keeps its height
/// and the rows below it do not jump when the real cards arrive.
struct TVLoadingCatalogRow: View {
    let id: String
    let title: String
    var tileShape: CollectionTileShape = .poster
    var requestsFocus: Bool = false
    var addonName: String? = nil
    var showAddonName: Bool = true
    var showsSharedLoadingSpinner: Bool = false
    var horizontalEdgeInset: CGFloat = 0
    var initialScrollIndex: Int = 0
    var onScrollIndexChange: ((Int) -> Void)? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var onFocus: ((Int) -> Void)? = nil
    var onMove: ((MoveCommandDirection) -> Void)? = nil

    @FocusState private var focusedPlaceholderIndex: Int?
    @State private var scrollIndex: Int = 0
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = "Modern"
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.liquidGlassCards) private var liquidGlassCards = true
    @AppStorage(SettingsKey.theme) private var theme = SettingsAccent.white.rawValue
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.fastNavigation) private var fastNavigation = false

    init(
        id: String = "",
        title: String,
        tileShape: CollectionTileShape = .poster,
        requestsFocus: Bool = false,
        addonName: String? = nil,
        showAddonName: Bool = true,
        showsSharedLoadingSpinner: Bool = false,
        horizontalEdgeInset: CGFloat = 0,
        initialScrollIndex: Int = 0,
        onScrollIndexChange: ((Int) -> Void)? = nil,
        externalFocus: FocusState<String?>.Binding? = nil,
        onFocus: ((Int) -> Void)? = nil,
        onMove: ((MoveCommandDirection) -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.tileShape = tileShape
        self.requestsFocus = requestsFocus
        self.addonName = addonName
        self.showAddonName = showAddonName
        self.showsSharedLoadingSpinner = showsSharedLoadingSpinner
        self.horizontalEdgeInset = horizontalEdgeInset
        self.initialScrollIndex = initialScrollIndex
        self.onScrollIndexChange = onScrollIndexChange
        self.externalFocus = externalFocus
        self.onFocus = onFocus
        self.onMove = onMove
        _scrollIndex = State(initialValue: initialScrollIndex)
    }

    @Environment(\.cardAppearance) private var cardAppearance
    private var cardSizeScale: CGFloat { cardAppearance.sizeScale }

    private var cardWidth: CGFloat {
        TVCollectionFolderCardLayout.cardWidth(shape: tileShape, layoutMode: homeLayout, scale: cardSizeScale)
    }
    private var cardHeight: CGFloat { TVCollectionFolderCardLayout.cardHeight(layoutMode: homeLayout, scale: cardSizeScale) }
    private var cardSpacing: CGFloat { homeLayout == "Compact" ? 22 : 28 }

    /// Matches `TVCatalogRow.stripHeight`, so swapping a skeleton for the real
    /// row changes nothing about the rows below it.
    private var stripHeight: CGFloat {
        TVCollectionFolderCardLayout.stripHeight(layoutMode: homeLayout, scale: cardSizeScale, showsLabels: posterLabels)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                Text(title)
                    .font(.appFont(size: 30, weight: .bold))
                    .foregroundColor(.white)

                if showAddonName, let addonName = addonName, !addonName.isEmpty {
                    Text(addonName)
                        .font(.appFont(size: 16, weight: .semibold))
                        .foregroundColor(SettingsAccent.color(for: theme))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(SettingsAccent.color(for: theme).opacity(0.18), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(SettingsAccent.color(for: theme).opacity(0.35), lineWidth: 1)
                        )
                }
            }
            .padding(.leading, TVLayout.rowLeading)
            .offset(y: 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) {
                if showsSharedLoadingSpinner {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .tint(.white.opacity(0.65))
                        .frame(width: 22, height: 22)
                        .padding(.trailing, 10)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .zIndex(1)

            let stripWidth = max(1920, UIScreen.main.bounds.width + horizontalEdgeInset * 2)
            let step = cardWidth + cardSpacing
            let visibleCardCount = max(12, Int(ceil(stripWidth / step)) + 4)

            HStack(alignment: .top, spacing: cardSpacing) {
                // Keep real focus targets in the row while its catalog is
                // in flight. A plain skeleton has geometry but is absent
                // from tvOS's focus graph, so moving down from the row
                // above is rejected or snaps focus back to the top.
                ForEach(0..<visibleCardCount, id: \.self) { index in
                    let placeholderKey = TVHomeCardIdentity.placeholderKey(rowID: id, index: index)
                    Button(action: {}) {
                        LoadingPosterCard(
                            width: cardWidth,
                            height: cardHeight,
                            isFocused: focusedPlaceholderIndex == index,
                            isLiquidGlassEnabled: liquidGlassCards
                        )
                    }
                    .buttonStyle(PosterCardButtonStyle())
                    .focusable(true)
                    .focused($focusedPlaceholderIndex, equals: index)
                    .modifier(ExternalFocusBinding(binding: externalFocus, id: placeholderKey))
                    .accessibilityLabel("\(title), loading")
                    .modifier(OptionalMoveCommandHandler(handler: onMove))
                }
            }
            .padding(.vertical, TVHomeLayout.stripVerticalPadding)
            .offset(
                x: horizontalEdgeInset + TVLayout.rowLeading
                    - CGFloat(scrollIndex) * step
            )
            .frame(
                width: stripWidth,
                height: stripHeight,
                alignment: .topLeading
            )
            .clipped()
            .offset(x: -horizontalEdgeInset)
            .onChange(of: focusedPlaceholderIndex) { _, newIndex in
                guard let newIndex else { return }
                if smoothFocus && !fastNavigation {
                    withAnimation(TVHomeLayout.scrollAnimation) {
                        scrollIndex = newIndex
                    }
                } else {
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        scrollIndex = newIndex
                    }
                }
                onScrollIndexChange?(newIndex)
                onFocus?(newIndex)
            }
            .onChange(of: requestsFocus, initial: true) { _, requested in
                guard requested else { return }
                focusedPlaceholderIndex = min(max(scrollIndex, 0), visibleCardCount - 1)
            }
            .frame(height: stripHeight)
            .zIndex(0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .defaultFocusIfAvailable($focusedPlaceholderIndex, scrollIndex)
        .defaultFocusIfAvailable(externalFocus, TVHomeCardIdentity.placeholderKey(rowID: id, index: scrollIndex))
        .modifier(OptionalMoveCommandHandler(handler: onMove))
    }
}

extension TVLoadingCatalogRow: Equatable {
    static func == (lhs: TVLoadingCatalogRow, rhs: TVLoadingCatalogRow) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.tileShape == rhs.tileShape
            && lhs.requestsFocus == rhs.requestsFocus
            && lhs.addonName == rhs.addonName
            && lhs.showAddonName == rhs.showAddonName
            && lhs.showsSharedLoadingSpinner == rhs.showsSharedLoadingSpinner
            && lhs.horizontalEdgeInset == rhs.horizontalEdgeInset
        // `initialScrollIndex` is left out: it only seeds `scrollIndex` (see `TVCatalogRow`).
    }
}

struct TVCatalogRow: View {
    let id: String
    var customPosterScreen: CustomPosterScreen = .home
    let title: String
    var addonName: String? = nil
    var showAddonName: Bool = true
    var showsSectionTitle: Bool = true
    let horizontalEdgeInset: CGFloat
    /// Passed in (not read from the environment) so the `.equatable()` wrapper invalidates the
    /// cached row — and its strip height — when the card-size setting changes live.
    var cardSizeRaw: String = AppCardStyle.defaultCardSizeRaw
    /// Forces the row's layout mode (card size/spacing/strip height) regardless of the global
    /// `homeLayout` setting. Used by the Collection view, where a folder in Rows mode stays
    /// Modern/Compact even when Home's own preference is Grid View. `nil` follows the setting.
    var layoutModeOverride: String? = nil
    /// Leading inset of the first card inside the row, in the row's own coordinate space. Home
    /// sits inside the horizontal safe area and uses `TVLayout.rowLeading`; a full-bleed host
    /// (the Collection view) passes its own padding so the first card lands at the same physical
    /// x as Home.
    var cardLeading: CGFloat = TVLayout.rowLeading
    let items: [NuvioMeta]
    var progressByItemId: [String: ContinueWatchingItem] = [:]
    /// IDs whose actual next episode follows the furthest watched guide entry.
    /// Built by Home when progress/watch state changes, outside card rendering.
    var revealableNextEpisodeMetaIDs: Set<String> = []
    /// The Today row's episode, time and picture per card, shown
    /// like Up Next cards.
    var calendarLabelsByItemId: [String: CalendarHomeToday.CardLabel] = [:]
    /// Supplied only by the main Home's Continue Watching row.
    var collectionOriginsByItemId: [String: CollectionOriginPresentation] = [:]
    var watchedTitleKeys: Set<String> = []
    var initialScrollIndex: Int = 0
    var onScrollIndexChange: (Int) -> Void = { _ in }
    let initialFocusCardKey: String?
    let landscapeFocusedId: String?
    var explicitTileShape: CollectionTileShape? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    /// The row holds its cards' focus itself (`externalFocus` is nil), and puts it where Home
    /// asks (`focusRequest`): a move from card to card redraws only this row, not all of Home.
    var ownsCardFocus = false
    var focusRequest: TVHomeRowFocusRequest? = nil
    /// The row, as it is first built, gets its cards a few at a time, from where it is scrolled,
    /// instead of all in one frame: a row Home builds ahead, off screen (as focus settles, the
    /// row three away came in one go, the 60-160 ms frame half a second after a move down), and
    /// any row but the focused one in a fast run of moves (rows came faster than one frame could
    /// build them, a 340 ms stall). Read as the row first appears; it then finishes at its pace,
    /// or at once when focus comes into it.
    var stagesCardBuild = false
    var restrictFocusToCardKey: String? = nil
    var retainFocusAppearanceForCardKey: String? = nil
    var suppressFocusAnimations: Bool = false
    let onInitialFocusRequested: () -> Void
    let onFocus: (NuvioMeta) -> Void
    let onBlur: (NuvioMeta) -> Void
    let onApproachEnd: (NuvioMeta) -> Void
    let onSelect: (NuvioMeta) -> Void
    var onLongPress: ((NuvioMeta) -> Void)? = nil
    var onOpenDetails: ((NuvioMeta) -> Void)? = nil
    var onPlayContinueWatchingManually: ((ContinueWatchingItem) -> Void)? = nil
    var onStartContinueWatchingFromBeginning: ((ContinueWatchingItem) -> Void)? = nil
    var onRemoveFromContinueWatching: ((ContinueWatchingItem) -> Void)? = nil
    var onRefreshCatalog: (() -> Void)? = nil
    var onMove: ((MoveCommandDirection) -> Void)? = nil

    @State private var scrollIndex: Int?
    @State private var systemScrollIndexBox = TVRowScrollIndexBox()
    @FocusState private var ownCardFocus: String?
    @ObservedObject private var cardDisintegration = CardDisintegration.shared
    /// How much of a dissolving card shows under its dust: too little to see, enough to keep
    /// focus. tvOS takes focus off a fully transparent card.
    private static let dissolvingCardOpacity = 0.011
    @State private var stagedCardCount = 0
    @State private var cardStaging = TVRowCardStaging()
    @AppStorage(SettingsKey.homeLayout) private var homeLayoutSetting = "Modern"
    /// The layout mode the row actually draws with: the caller's override, else the setting.
    private var homeLayout: String { layoutModeOverride ?? homeLayoutSetting }
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.theme) private var theme = SettingsAccent.white.rawValue
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false
    @AppStorage(SettingsKey.fastNavigation) private var fastNavigation = false
    @AppStorage(SettingsKey.landscapePosters) private var landscapePosters = false
    @AppStorage(SettingsKey.continueWatchingLandscape) private var continueWatchingLandscape = false
    @Environment(\.cardAppearance) private var cardAppearance
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.tvAppLightPage) private var tvAppLightPage
    @Environment(\.tvAppRowTitleOnArt) private var titleOnArt
    @Environment(\.tvAppRowVisibilityRegistry) private var tvAppRowVisibilityRegistry
    private var isRTL: Bool { layoutDirection == .rightToLeft }
    private var cardSizeScale: CGFloat { cardAppearance.sizeScale }
    @AppStorage(SettingsKey.continueWatchingEpisodeThumbnails) private var continueWatchingEpisodeThumbnails = true
    /// The row's UIKit scroll view, which the row moves itself.
    @State private var scrollBox = TVScrollViewBox()

    /// TV App's cards start at the safe area's edge, as the Apple TV app's do.
    private var effectiveCardLeading: CGFloat {
        TVAppHome.isActive(homeLayout) ? 0 : cardLeading
    }

    var rowTileShape: CollectionTileShape {
        if let explicitTileShape {
            return explicitTileShape
        }
        if id == TVHomeSection.continueWatchingId || id == TVHomeSection.upcomingId
            || id == TVHomeSection.calendarTodayId {
            return continueWatchingLandscape ? .landscape : .poster
        }
        if landscapePosters {
            return .landscape
        }
        return items.first(where: { $0.tileShape != .poster })?.tileShape ?? .poster
    }

    /// TV App draws Continue Watching, Upcoming and Today with the Continue Watching card.
    private var usesContinueCardSize: Bool { TVAppHome.usesContinueCardSize(id) }

    private var rowPosterWidth: CGFloat {
        TVCollectionFolderCardLayout.cardWidth(
            shape: rowTileShape,
            layoutMode: homeLayout,
            scale: cardSizeScale,
            continueRow: usesContinueCardSize
        )
    }

    private var rowSpacing: CGFloat {
        TVCollectionFolderCardLayout.rowSpacing(layoutMode: homeLayout)
    }

    private var step: CGFloat { rowPosterWidth + rowSpacing }

    private var effectiveScrollIndex: Int {
        if let restrictedFocusIndex {
            return restrictedFocusIndex
        }
        let raw = scrollIndex ?? initialScrollIndex
        guard !items.isEmpty else { return 0 }
        return min(max(raw, 0), items.count - 1)
    }

    private var restrictedFocusIndex: Int? {
        guard let restrictFocusToCardKey,
              restrictFocusToCardKey.hasPrefix("\(id)\u{1}")
        else { return nil }
        return items.firstIndex {
            TVHomeCardIdentity.key(rowID: id, item: $0) == restrictFocusToCardKey
        }
    }

    /// How far along a row Back still slides back to its first card (further, it jumps).
    private static let backSlideLimit = 24
    private var stripHeight: CGFloat {
        TVCollectionFolderCardLayout.stripHeight(
            layoutMode: homeLayout,
            scale: cardSizeScale,
            showsLabels: posterLabels,
            shape: rowTileShape,
            continueRow: usesContinueCardSize
        )
    }

    private var defaultFocusCardKey: String? {
        if let initialFocusCardKey {
            if initialFocusCardKey.hasPrefix("\(id)\u{1}") {
                return initialFocusCardKey
            }
            return nil
        }
        guard !items.isEmpty else { return nil }
        let idx = effectiveScrollIndex
        return TVHomeCardIdentity.key(rowID: id, item: items[idx])
    }

    var body: some View {
        Group {
            if showsSectionTitle {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 14) {
                        Text(title)
                            .font(.appFont(size: 30, weight: TVAppHome.rowTitleWeight(lightPage: tvAppLightPage)))
                            .foregroundColor(TVAppHome.rowTitleColor(lightPage: tvAppLightPage, onArt: titleOnArt))

                        if showAddonName, let addonName = addonName, !addonName.isEmpty {
                            TVHomeRowAddonChip(
                                name: addonName,
                                theme: theme,
                                lightPage: tvAppLightPage && !titleOnArt
                            )
                        }
                    }
                    .padding(.leading, effectiveCardLeading)
                    .offset(y: 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .zIndex(1)

                    cardStrip
                        .zIndex(0)
                }
            } else {
                cardStrip
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .defaultFocusIfAvailable(cardFocusBinding, defaultFocusCardKey)
        .modifier(OptionalMoveCommandHandler(handler: onMove))
        .onChange(of: focusRequest) { _, request in
            applyFocusRequest(request)
        }
        .onChange(of: removableCardKeys) { before, after in
            followRemovedCard(from: before, to: after)
        }
        .onAppear {
            if let focusRequest, focusRequest.isFresh {
                applyFocusRequest(focusRequest)
            }
        }
        .task {
            decideCardStaging()
            guard cardStaging.isActive else { return }
            while stagedCardCount < Self.stagedCardTarget {
                try? await Task.sleep(nanoseconds: 40_000_000)
                guard !Task.isCancelled, cardStaging.isActive else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { stagedCardCount += Self.stagedCardStep }
            }
            finishCardStaging()
        }
    }

    /// Decided once, by the row's first build (its first body reads it), as `stagesCardBuild` said
    /// then.
    private func decideCardStaging() {
        guard !cardStaging.isDecided else { return }
        cardStaging.isDecided = true
        cardStaging.isActive = stagesCardBuild
    }

    /// The rest of the row's cards, now.
    private func finishCardStaging() {
        guard cardStaging.isActive else { return }
        cardStaging.isActive = false
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            stagedCardCount = Int.max / 2
        }
    }

    /// Cards an off-screen row adds every 40 ms, and how many it is done at (a screen's width).
    private static let stagedCardStep = 3
    private static let stagedCardTarget = 12

    static func isCardBuildDeferred(
        index: Int,
        isStagingActive: Bool,
        stagedCardCount: Int,
        effectiveScrollIndex: Int,
        systemScroll: Bool
    ) -> Bool {
        guard isStagingActive else { return false }
        let start = systemScroll ? 0 : max(0, effectiveScrollIndex - 1)
        return index < start || index >= start + max(2, stagedCardCount)
    }

    /// Whether card `index` waits its turn in an off-screen row built a few cards at a time:
    /// the cards from just before where the row is scrolled come first (index 0 for system-scrolled rows).
    private func isCardBuildDeferred(_ index: Int) -> Bool {
        let builtCount = stagedCardCount
        decideCardStaging()
        return Self.isCardBuildDeferred(
            index: index,
            isStagingActive: cardStaging.isActive,
            stagedCardCount: builtCount,
            effectiveScrollIndex: effectiveScrollIndex,
            systemScroll: TVAppHome.usesSystemRowScroll(homeLayout)
        )
    }

    /// What the cards bind their focus to: the row's own, or Home's (Grid View).
    private var cardFocusBinding: FocusState<String?>.Binding? {
        ownsCardFocus ? $ownCardFocus : externalFocus
    }

    private func applyFocusRequest(_ request: TVHomeRowFocusRequest?) {
        guard ownsCardFocus, let key = request?.cardKey else { return }
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        if ownCardFocus == key {
            withTransaction(transaction) { ownCardFocus = nil }
            DispatchQueue.main.async {
                if ownCardFocus == nil {
                    withTransaction(transaction) { ownCardFocus = key }
                }
            }
        } else {
            withTransaction(transaction) { ownCardFocus = key }
        }
    }

    /// True while a Continue Watching card is shown as dust instead of itself.
    private func isDissolving(_ item: NuvioMeta) -> Bool {
        cardDisintegration.hiddenContentIds.contains(dissolveKey(item))
    }

    /// The row and the title: a title in both Continue Watching and Upcoming
    /// only disappears from the row it was removed from.
    private func dissolveKey(_ item: NuvioMeta) -> String {
        "\(id)|\(item.id)"
    }

    /// The cards of a row they can be removed from, in order. Empty for every other row.
    private var removableCardKeys: [String] {
        guard id == TVHomeSection.continueWatchingId || id == TVHomeSection.upcomingId else { return [] }
        return items.map { TVHomeCardIdentity.key(rowID: id, item: $0) }
    }

    /// True once a dissolved card has left the row, until `CardDisintegration` forgets it.
    private var closesDissolvedCardGap: Bool {
        cardDisintegration.hiddenContentIds.contains { hidden in
            hidden.hasPrefix("\(id)|") && !items.contains { dissolveKey($0) == hidden }
        }
    }

    /// If the focused card has left the row, the card in its place gets focus, or the one before
    /// it when it was the last. A viewer who moved on while the card dissolved keeps their focus.
    /// After a dissolve the row also stays with the focused card, whose place may have changed,
    /// or, with focus elsewhere, with the card under its title.
    private func followRemovedCard(from before: [String], to after: [String]) {
        let focused = cardFocusBinding?.wrappedValue
        let focusedPlace = focused.flatMap { before.firstIndex(of: $0) }
        let focusedCardLeft = focusedPlace.map { !after.contains(before[$0]) } ?? false
        guard focusedCardLeft || closesDissolvedCardGap,
              let place = focusedPlace ?? scrollIndex, before.indices.contains(place),
              let key = before[place...].first(where: after.contains) ?? before[..<place].last(where: after.contains),
              let index = after.firstIndex(of: key) else { return }
        if focusedCardLeft { cardFocusBinding?.wrappedValue = key }
        if scrollIndex != index {
            scrollIndex = index
            onScrollIndexChange(index)
        }
    }

    /// One card of the row.
    @ViewBuilder
    private func catalogCard(_ card: TVCatalogMaterializedCard, mountedCount: Int) -> some View {
        let rowHomeLayout = homeLayout
        let rowPosterLabels = posterLabels
        let rowSmoothFocus = smoothFocus
        let rowFocusHighlighter = focusHighlighter
        let rowFastNavigation = fastNavigation
        let rowCardFocusAnimations = rowSmoothFocus && !suppressFocusAnimations && !rowFastNavigation
        let rowTileShape = rowTileShape
        let itemIndex = card.index
        let item = card.item
        let cardKey = card.id
        let shouldRequestInitialFocus = cardKey == initialFocusCardKey
        let progressItem = progressByItemId[item.id]
        let calendarLabel = calendarLabelsByItemId[item.id]
        // Worked out once a minute, not each time the row is built.
        let progressLabels: TVContinueWatchingCardLabels.Labels? = progressItem.map {
            TVContinueWatchingCardLabels.labels(for: $0)
        }
        // Explicit types keep the card's long initializer quick to type-check.
        let episodeText: String? = progressItem?.episodeLabel ?? calendarLabel?.episode
        let episodeTitleText: String? = progressItem?.episodeDisplayTitle ?? calendarLabel?.episodeTitle
        let upcomingArtworkURL: String? = id == TVHomeSection.upcomingId ? progressItem?.meta.backdropUrl : nil
        // Off in Settings → Continue Watching leaves the card on the title's own artwork.
        let progressArtworkURL: String? = continueWatchingEpisodeThumbnails ? progressItem?.episodeArtworkURL : nil
        let episodeArtworkURL: String? = progressArtworkURL ?? upcomingArtworkURL ?? calendarLabel?.artworkURL
        let isUpNext: Bool = progressItem?.isUpNextEntry == true || calendarLabel != nil
        let upNextBadgeText: String? = progressLabels?.badge ?? calendarLabel?.badge
        let handleFocus: (NuvioMeta) -> Void = { focused in
            // Focus came into a row still being built a few cards at a time: the rest now.
            finishCardStaging()
            let focusStarted = TVHomeDebugTrace.now()
            let targetIndex: Int
            if items.indices.contains(itemIndex), items[itemIndex].id == focused.id {
                targetIndex = itemIndex
            } else {
                targetIndex = items.firstIndex(where: {
                    TVHomeCardIdentity.key(rowID: id, item: $0) == cardKey
                }) ?? items.firstIndex(where: { $0.id == focused.id }) ?? itemIndex
            }

            TVHomeDebugTrace.log(
                "focus.begin row=\(id) index=\(targetIndex) items=\(items.count) "
                    + "mounted=\(mountedCount) meta=\(focused.id)"
            )
            // tvOS scrolls the row itself; only remember where it is.
            if let restrictFocusToCardKey, restrictFocusToCardKey != cardKey { return }
            if TVAppHome.usesSystemRowScroll(rowHomeLayout) {
                if systemScrollIndexBox.index != targetIndex {
                    systemScrollIndexBox.index = targetIndex
                    onScrollIndexChange(targetIndex)
                }
            } else if scrollIndex != targetIndex {
                scrollIndex = targetIndex
                onScrollIndexChange(targetIndex)
            }
            onFocus(focused)
            if !suppressFocusAnimations {
                onApproachEnd(focused)
            }
            let approachStarted = TVHomeDebugTrace.now()
            TVHomeDebugTrace.log(
                "focus.approach row=\(id) index=\(targetIndex) "
                    + "elapsedMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: approachStarted))"
            )
            TVHomeDebugTrace.log(
                "focus.end row=\(id) index=\(targetIndex) "
                    + "parentMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: focusStarted)) "
                    + "totalMs=\(TVHomeDebugTrace.elapsedMilliseconds(since: focusStarted))"
            )
        }

        PosterCard(
            meta: item,
            customPosterScreen: customPosterScreen,
            isLandscape: rowTileShape == .landscape || (rowHomeLayout == "Modern" && landscapeFocusedId == cardKey),
            isAlwaysLandscape: rowTileShape == .landscape || item.tileShape == .landscape,
            tileShape: item.tileShape != .poster ? item.tileShape : rowTileShape,
            continueProgress: progressItem?.progress,
            continueRemainingText: progressLabels?.remaining,
            continueEpisodeText: episodeText,
            continueEpisodeTitleText: episodeTitleText,
            continueEpisodeArtworkURL: episodeArtworkURL,
            continueIsUpNext: isUpNext,
            continueEpisodeSpoilerRevealable: (id == TVHomeSection.continueWatchingId || id == TVHomeSection.upcomingId)
                && progressItem?.isUpNextEntry == true
                && revealableNextEpisodeMetaIDs.contains(item.id),
            continueIsPremiere: progressItem?.isLibraryPremiere == true,
            continueUpNextBadgeText: upNextBadgeText,
            collectionOrigin: id == TVHomeSection.continueWatchingId && progressItem?.isUpNextEntry == false
                ? collectionOriginsByItemId[item.id] : nil,
            showsAniListOrigin: id == TVHomeSection.continueWatchingId,
            sourceBadge: AniListService.sourceBadge(rowID: id),
            showsWatchedBadge: id != TVHomeSection.continueWatchingId && id != TVHomeSection.upcomingId
                && id != TVHomeSection.calendarTodayId,
            shouldRequestInitialFocus: shouldRequestInitialFocus,
            onInitialFocusRequested: shouldRequestInitialFocus ? onInitialFocusRequested : nil,
            onFocus: handleFocus,
            onBlur: onBlur,
            externalFocus: cardFocusBinding,
            externalFocusValue: cardKey,
            onLongPress: onLongPress,
            // A card shown as dust is on its way out: its menu's actions do nothing either.
            onOpenDetails: onOpenDetails != nil ? {
                guard !isDissolving(item) else { return }
                onOpenDetails?(item)
            } : nil,
            onPlayManually: ((id == TVHomeSection.continueWatchingId || id == TVHomeSection.upcomingId) && progressItem != nil) ? {
                guard !isDissolving(item) else { return }
                if let p = progressItem { onPlayContinueWatchingManually?(p) }
            } : nil,
            onStartFromBeginning: ((id == TVHomeSection.continueWatchingId || id == TVHomeSection.upcomingId) && progressItem != nil) ? {
                guard !isDissolving(item) else { return }
                if let p = progressItem { onStartContinueWatchingFromBeginning?(p) }
            } : nil,
            onRemoveFromContinueWatching: ((id == TVHomeSection.continueWatchingId || id == TVHomeSection.upcomingId) && progressItem != nil) ? {
                guard let p = progressItem, !isDissolving(item) else { return }
                cardDisintegration.dissolveCard(contentId: dissolveKey(item)) {
                    onRemoveFromContinueWatching?(p)
                }
            } : nil,
            onRefreshCatalog: onRefreshCatalog,
            cardIndex: itemIndex,
            layoutMode: rowHomeLayout,
            showPosterLabels: rowPosterLabels,
            smoothFocusAnimations: rowCardFocusAnimations,
            expandsWithAnimation: rowSmoothFocus && !suppressFocusAnimations,
            focusHighlighterEnabled: rowFocusHighlighter,
            retainFocusAppearance: retainFocusAppearanceForCardKey == cardKey,
            allowsFocus: restrictFocusToCardKey == nil || restrictFocusToCardKey == cardKey,
            focusCallbackContext: TVCardFocusCallbackContext(
                restrictFocusToCardKey: restrictFocusToCardKey,
                suppressFocusAnimations: suppressFocusAnimations
            ),
            onMove: onMove,
            buildsLater: isCardBuildDeferred(itemIndex)
        ) {
            // A card shown as dust is on its way out: Select does nothing on it.
            guard !isDissolving(item) else { return }
            onSelect(item)
        }
    }

    /// The row as a system scroll view. tvOS scrolls it as focus moves (outside the main
    /// thread), instead of the row moving its cards by an animated offset on each move; only
    /// cards near the screen are built.
    private var cardStrip: some View {
        let stripWidth = max(1920, UIScreen.main.bounds.width + horizontalEdgeInset * 2)
        let rowHomeLayout = homeLayout
        let rowCardFocusAnimations = smoothFocus && !suppressFocusAnimations && !fastNavigation
        let usesContinueCardSize = self.usesContinueCardSize
        let rowPosterWidth: CGFloat = TVCollectionFolderCardLayout.cardWidth(
            shape: rowTileShape,
            layoutMode: rowHomeLayout,
            scale: cardSizeScale,
            continueRow: usesContinueCardSize
        )
        let rowCardSpacing: CGFloat = TVCollectionFolderCardLayout.rowSpacing(layoutMode: rowHomeLayout)
        let cards = TVHomeCardIdentity.materializedTitles(rowID: id, items: items, indices: Array(items.indices))
        // Cards are built this far past the strip's right edge too.
        let buildRoom = Self.cardBuildRoom(
            layoutMode: rowHomeLayout,
            tileShape: rowTileShape,
            scale: cardSizeScale,
            continueRow: usesContinueCardSize
        )
        // Where the cards start, under the row's title, in the strip's own coordinates.
        let titleLeading = horizontalEdgeInset + effectiveCardLeading
        // Room after the last card, so it too comes under the title, as in Nuvio's rows. The
        // scroll view is `buildRoom` wider than the strip, so the room is too: the row still
        // stops with its last card under the title.
        let systemScroll = TVAppHome.usesSystemRowScroll(rowHomeLayout)
        // A row tvOS scrolls is as wide as the safe area: tvOS keeps the focused card inside the
        // scroll view, so a wider one let that card touch the screen's edge. Its cards still
        // draw past it, since the row does not clip.
        let viewWidth = systemScroll ? UIScreen.main.bounds.width - horizontalEdgeInset * 2 : stripWidth
        let contentLeading = systemScroll ? effectiveCardLeading : titleLeading
        let trailingRoom = TVAppHome.rowTrailingRoom(
            systemScroll: systemScroll,
            titleLeading: contentLeading,
            stripWidth: stripWidth,
            cardWidth: rowPosterWidth,
            buildRoom: buildRoom
        )
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: rowCardSpacing) {
                ForEach(cards) { card in
                    catalogCard(card, mountedCount: cards.count)
                        .modifier(DissolveFrameReporter(
                            isEnabled: id == TVHomeSection.continueWatchingId || id == TVHomeSection.upcomingId,
                            key: dissolveKey(card.item)
                        ))
                        // A dissolving card keeps focus and its place, hidden under its
                        // dust: moving focus now would scroll the row and close the gap
                        // while the dust is still over it.
                        .opacity(isDissolving(card.item) ? Self.dissolvingCardOpacity : 1)
                        .id(card.id)
                }
            }
            .environment(\.tvAppContinueRow, usesContinueCardSize)
            .padding(.leading, contentLeading)
            .padding(.trailing, trailingRoom)
            .padding(.top, TVHomeLayout.stripVerticalPadding)
            .padding(.bottom, TVCollectionFolderCardLayout.stripBottomPadding(layoutMode: rowHomeLayout))
            .animation(
                restrictFocusToCardKey == nil
                    ? TVHomeLayout.backdropRowAnimation(
                        expanding: landscapeFocusedId != nil,
                        smooth: smoothFocus && !suppressFocusAnimations,
                        fast: fastNavigation
                    ) : nil,
                value: landscapeFocusedId
            )
            .animation(
                closesDissolvedCardGap && smoothFocus ? TVHomeLayout.backdropCollapseAnimation : nil,
                value: cards.count
            )
            .background {
                TVScrollViewFinder(
                    box: scrollBox,
                    disablesContentInsetAdjustment: !systemScroll,
                    onFound: systemScroll ? { [id, tvAppRowVisibilityRegistry] sv in
                        tvAppRowVisibilityRegistry?.register(sv, for: id)
                    } : nil
                )
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
            }
        }
        // The row moves itself (below), so the focused card is always under the title, as in
        // Nuvio's rows. tvOS's scroll for focus is off there: it moves a row only once focus
        // nears its edge. TV App wants exactly that, as the Apple TV app's rows move, so there
        // tvOS scrolls the row and the row does not move itself.
        .scrollDisabled(!systemScroll)
        .scrollClipDisabled()
        // The scroll view reaches `buildRoom` past the strip, so its lazy stack builds the
        // cards there as well. The row itself still takes the strip's width. A row tvOS scrolls
        // has no such room: tvOS would count a card in it as on screen and leave it there.
        .frame(width: viewWidth + (systemScroll ? 0 : buildRoom), height: stripHeight, alignment: .topLeading)
        .frame(width: viewWidth, height: stripHeight, alignment: .topLeading)
        .offset(x: systemScroll ? 0 : -horizontalEdgeInset)
        .onChange(of: scrollIndex) { _, index in
            guard !systemScroll else { return }
            guard restrictFocusToCardKey == nil, let index, cards.indices.contains(index) else { return }
            moveRow(
                to: rowOffset(of: index, in: cards, spacing: rowCardSpacing),
                animated: rowCardFocusAnimations
            )
        }
        .onAppear {
            // Where the row was left (or the card focus goes back to), without animation. A row
            // tvOS scrolls is left to it: this would put the focused card under the title, and
            // tvOS brings a card into view itself when focus goes back to it.
            let index = effectiveScrollIndex
            guard !systemScroll, (index > 0 || isRTL), cards.indices.contains(index) else { return }
            moveRowOnceFound(to: rowOffset(of: index, in: cards, spacing: rowCardSpacing))
        }
        .onChange(of: restrictedFocusIndex) { _, index in
            guard let index, cards.indices.contains(index) else { return }
            let from = (systemScroll ? systemScrollIndexBox.index : scrollIndex) ?? initialScrollIndex
            guard TVAppHome.shouldProgrammaticallyScrollRowForRestrictedFocus(
                systemScroll: systemScroll,
                targetIndex: index,
                fromIndex: from
            ) else { return }
            // Back to the row's first card (Home's Back) from a card further along: the row
            // slides back, so the cards between come on screen, and are built, a few at a
            // time. Jumped there at once, all of them were built in one frame (a 250 ms stall
            // after Back). Focus waits for the first card meanwhile (the restore lock).
            moveRowOnceFound(
                to: rowOffset(of: index, in: cards, spacing: rowCardSpacing),
                animated: index == 0 && (1...Self.backSlideLimit).contains(from),
                duration: 0.3
            )
        }
        .frame(height: stripHeight)
    }

    /// How far past the strip's right edge a row builds its cards (the lazy stack builds only
    /// those in its scroll view's bounds).
    ///
    /// In Modern, a focused poster opens into its backdrop and pushes the cards after it along.
    /// The cards it pushed past the strip were dropped. When it shrank back as focus moved on,
    /// they came back inside the shrink's animation, so they faded in where they ended while
    /// the cards that had stayed slid back across them. Built this far out, every card on
    /// screen after the shrink, and after the move that comes with it, was already there, and
    /// slides back with the others.
    static func cardBuildRoom(
        layoutMode: String,
        tileShape: CollectionTileShape,
        scale: CGFloat,
        continueRow: Bool = false
    ) -> CGFloat {
        let cardWidth = TVCollectionFolderCardLayout.cardWidth(
            shape: tileShape,
            layoutMode: layoutMode,
            scale: scale,
            continueRow: continueRow
        )
        let spacing = TVCollectionFolderCardLayout.rowSpacing(layoutMode: layoutMode)
        let backdropGrowth: CGFloat = layoutMode == "Modern" && tileShape != .landscape
            ? max(0, TVCollectionFolderCardLayout.cardWidth(shape: .landscape, layoutMode: layoutMode, scale: scale) - cardWidth)
            : 0
        return backdropGrowth + cardWidth + spacing
    }

    /// The offset that puts card `index` under the title: the cards before it, at rest.
    private func rowOffset(
        of index: Int,
        in cards: [TVCatalogMaterializedCard],
        spacing: CGFloat
    ) -> CGFloat {
        let end = Swift.min(Swift.max(index, 0), cards.count)
        return cards.prefix(end).reduce(CGFloat(0)) { $0 + restingCardWidth(for: $1) + spacing }
    }

    /// A card's width while it is not focused (a focused poster in Modern opens as landscape).
    private func restingCardWidth(for card: TVCatalogMaterializedCard) -> CGFloat {
        let shape: CollectionTileShape
        if rowTileShape == .landscape || card.item.tileShape == .landscape {
            shape = .landscape
        } else {
            shape = card.item.tileShape != .poster ? card.item.tileShape : rowTileShape
        }
        return TVCollectionFolderCardLayout.cardWidth(
            shape: shape,
            layoutMode: homeLayout,
            scale: cardSizeScale,
            continueRow: usesContinueCardSize
        )
    }

    @discardableResult
    private func moveRow(
        to distance: CGFloat,
        animated: Bool,
        duration: TimeInterval = TVScrollMove.duration
    ) -> Bool {
        guard let scrollView = scrollBox.scrollView else { return false }
        let targetX = TVScrollMove.horizontalOffsetX(forLeadingDistance: distance, in: scrollView, isRTL: isRTL)
        let target = CGPoint(x: targetX, y: scrollView.contentOffset.y)
        scrollBox.noteMove()
        // Held before the move, which would otherwise be put back to the last offset held. Not
        // where tvOS scrolls the row: the hold would put its next scroll back too.
        if !TVAppHome.usesSystemRowScroll(homeLayout) {
            scrollBox.pinRTLLeadingDistance(isRTL ? distance : nil)
            scrollBox.hold(isRTL ? distance : target.x, axis: .horizontal, isRTL: isRTL, for: Self.heldOffsetDuration)
        } else {
            scrollBox.pinRTLLeadingDistance(nil)
        }
        TVScrollMove.move(scrollView, to: target, animated: animated, duration: duration)
        return true
    }

    /// Longer than a backdrop change, which can be under way when the row moves.
    private static let heldOffsetDuration: TimeInterval = 1.0

    /// As `moveRow`, once the row's UIKit scroll view is there (it is found once the strip is in
    /// the window, which can be just after the row appears).
    private func moveRowOnceFound(
        to x: CGFloat,
        animated: Bool = false,
        duration: TimeInterval = TVScrollMove.duration
    ) {
        scrollBox.moveOnceFound { moveRow(to: x, animated: animated, duration: duration) }
    }

    private func traceRowLayout(
        enabled: Bool,
        rowID: String,
        itemCount: Int,
        mountedCount: Int,
        guideEntries: Int,
        index: Int
    ) {
        TVHomeDebugTrace.log("row.layout row=\(rowID) items=\(itemCount) mounted=\(mountedCount) index=\(index)")
    }
}

/// A Continue Watching card's badge and time left, worked out once a minute instead of each
/// time its row is built. The badge reads the episode's air date ("New
/// Episode", "Airs Fri"), which parses and formats dates for every card, every time.
/// (Main thread only: the rows' bodies.)
enum TVContinueWatchingCardLabels {
    struct Labels {
        let badge: String
        let remaining: String

        init(_ item: ContinueWatchingItem) {
            badge = item.upNextBadgeText
            remaining = item.remainingText
        }
    }

    nonisolated(unsafe) private static var cache: [String: (labels: Labels, at: TimeInterval)] = [:]
    private static let lifetime: TimeInterval = 60

    static func labels(for item: ContinueWatchingItem) -> Labels {
        let key = [
            item.id,
            item.season.map(String.init) ?? "",
            item.episode.map(String.init) ?? "",
            item.released ?? "",
            item.episodeVideo?.released ?? "",
            String(item.position),
            String(item.duration),
            String(item.lastWatchedAt.timeIntervalSinceReferenceDate),
            item.isUpNext == true ? "u" : "",
            item.premiereStatus?.rawValue ?? "",
            item.upNextSeedSeason.map(String.init) ?? "",
            String(AppLocaleManager.shared.revision),
        ].joined(separator: "\u{1f}")
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = cache[key], now - cached.at < lifetime {
            return cached.labels
        }
        if cache.count > 400 { cache.removeAll() }
        let labels = Labels(item)
        cache[key] = (labels, now)
        return labels
    }
}

extension TVCatalogRow: Equatable {
    static func == (lhs: TVCatalogRow, rhs: TVCatalogRow) -> Bool {
        guard lhs.id == rhs.id,
              // `initialScrollIndex` is left out. Home passes back the position this row
              // reported through `onScrollIndexChange`, so after each move along the row it came
              // back changed, and the row and its visible cards were rebuilt for a position the
              // row already holds in `scrollIndex`. A row built anew still starts from it.
              lhs.customPosterScreen == rhs.customPosterScreen,
              lhs.landscapeFocusedId == rhs.landscapeFocusedId,
              lhs.layoutModeOverride == rhs.layoutModeOverride,
              lhs.cardLeading == rhs.cardLeading,
              lhs.suppressFocusAnimations == rhs.suppressFocusAnimations,
              lhs.horizontalEdgeInset == rhs.horizontalEdgeInset,
              lhs.cardSizeRaw == rhs.cardSizeRaw,
              lhs.title == rhs.title,
              lhs.addonName == rhs.addonName,
              lhs.showAddonName == rhs.showAddonName,
              lhs.showsSectionTitle == rhs.showsSectionTitle,
              lhs.explicitTileShape == rhs.explicitTileShape,
              lhs.initialFocusCardKey == rhs.initialFocusCardKey,
              lhs.revealableNextEpisodeMetaIDs == rhs.revealableNextEpisodeMetaIDs,
              lhs.ownsCardFocus == rhs.ownsCardFocus,
              lhs.focusRequest == rhs.focusRequest,
              lhs.items.count == rhs.items.count,
              lhs.progressByItemId.count == rhs.progressByItemId.count,
              lhs.calendarLabelsByItemId == rhs.calendarLabelsByItemId
        else {
            return false
        }

        let lhsTargetInRow = lhs.restrictFocusToCardKey?.hasPrefix("\(lhs.id)\u{1}") == true
        let rhsTargetInRow = rhs.restrictFocusToCardKey?.hasPrefix("\(rhs.id)\u{1}") == true
        guard (lhs.restrictFocusToCardKey != nil) == (rhs.restrictFocusToCardKey != nil),
              lhsTargetInRow == rhsTargetInRow,
              !lhsTargetInRow || lhs.restrictFocusToCardKey == rhs.restrictFocusToCardKey
        else {
            return false
        }

        let lhsRetainInRow = lhs.retainFocusAppearanceForCardKey?.hasPrefix("\(lhs.id)\u{1}") == true
        let rhsRetainInRow = rhs.retainFocusAppearanceForCardKey?.hasPrefix("\(rhs.id)\u{1}") == true
        guard (lhsRetainInRow == rhsRetainInRow),
              !lhsRetainInRow || lhs.retainFocusAppearanceForCardKey == rhs.retainFocusAppearanceForCardKey
        else {
            return false
        }

        guard lhs.progressByItemId == rhs.progressByItemId,
              lhs.collectionOriginsByItemId == rhs.collectionOriginsByItemId
        else {
            return false
        }

        // Fast item comparison without deep recursion into large nested video arrays
        return lhs.items.elementsEqual(rhs.items, by: { a, b in
            a.id == b.id
                && a.name == b.name
                && a.posterUrl == b.posterUrl
                && a.backgroundUrl == b.backgroundUrl
                && a.landscapePosterUrl == b.landscapePosterUrl
                && a.type == b.type
                && a.posterShape == b.posterShape
        })
    }
}

enum TVHomeGridLayout: ScalablePosterMetrics {
    static let defaultItemsPerRow = 7
    static let columns = defaultItemsPerRow
    static let defaultRows = 3
    static let rows = defaultRows
    static let minRows = 1
    static let maxRows = 10
    static let minItemsPerRow = 4
    static let maxItemsPerRow = 20
    static let seeAllItemsPerRow = maxItemsPerRow + 1

    static func showsAllItems(itemsPerRow: Int) -> Bool {
        itemsPerRow == seeAllItemsPerRow
    }

    static func clampedItemsPerRow(_ itemsPerRow: Int) -> Int {
        max(minItemsPerRow, min(maxItemsPerRow, itemsPerRow))
    }

    static func clampedRows(_ rows: Int) -> Int {
        max(minRows, min(maxRows, rows))
    }

    static func previewItemCount(
        rows: Int = defaultRows,
        itemsPerRow: Int = defaultItemsPerRow
    ) -> Int {
        guard !showsAllItems(itemsPerRow: itemsPerRow) else { return .max }
        return clampedRows(rows) * clampedItemsPerRow(itemsPerRow) - 1
    }

    static var previewItemCount: Int {
        previewItemCount(rows: defaultRows)
    }

    static let posterWidth: CGFloat = 210
    static let posterHeight: CGFloat = 315
    static let itemSpacing: CGFloat = 28
    static let sectionSpacing: CGFloat = 54
    static let heroPageLimit = 7
    /// The desktop app's collection hero limits: sources read, titles per source.
    static let collectionHeroSourceLimit = 6
    static let collectionHeroSourceItemLimit = 8
    static let seeAllID = "__see_all__"
    /// Inset inside tvOS's 80pt safe area (80 + 61 = 141pt from screen edges) to center the 7-column grid symmetrically.
    static let horizontalPadding: CGFloat = 61

    /// Columns that actually fit at the current card size: the user's items-per-row
    /// is the count at standard (1.0) scale; larger cards reflow into fewer columns
    /// so the fixed-width grid block never overflows the standard content width
    /// (same helper the See All / Discover / Search grids use). Equals
    /// `clampedItemsPerRow` exactly at scale 1.0.
    static func effectiveItemsPerRow(_ itemsPerRow: Int, scale: CGFloat) -> Int {
        AppCardStyle.columnsFitting(
            standardCount: clampedItemsPerRow(itemsPerRow),
            baseWidth: posterWidth,
            gap: itemSpacing,
            scale: scale
        )
    }

    static func gridColumns(itemsPerRow: Int = defaultItemsPerRow, scale: CGFloat = 1.0) -> [GridItem] {
        Array(
            repeating: GridItem(.fixed(scaledWidth(scale)), spacing: itemSpacing, alignment: .top),
            count: effectiveItemsPerRow(itemsPerRow, scale: scale)
        )
    }

    static var gridColumns: [GridItem] {
        gridColumns()
    }

    static func horizontalGridRows(rowCount: Int = defaultRows, showsLabels: Bool = false, scale: CGFloat = 1.0) -> [GridItem] {
        let rowHeight = scaledHeight(scale) + (showsLabels ? 60 : 0)
        return Array(
            repeating: GridItem(.fixed(rowHeight), spacing: itemSpacing, alignment: .top),
            count: clampedRows(rowCount)
        )
    }

    static func gridContentWidth(itemsPerRow: Int = defaultItemsPerRow, scale: CGFloat = 1.0) -> CGFloat {
        let count = effectiveItemsPerRow(itemsPerRow, scale: scale)
        return CGFloat(count) * scaledWidth(scale) + CGFloat(count - 1) * itemSpacing
    }

}

struct TVHomeCatalogGridSection: View {
    /// What Home's closures below read of Home as it was when they were made. The row keeps the
    /// closures it was built with, so it is built again when one of these changes.
    struct HomeInputs: Equatable {
        let rowIndex: Int
        let isActive: Bool
        let isCovered: Bool
        let isProfileFocusPending: Bool
        let profileGateGeneration: UInt
        let contentIdentity: TVHomeContentIdentity
    }

    let section: TVHomeSection
    let homeInputs: HomeInputs
    var customPosterScreen: CustomPosterScreen = .home
    let watchedTitleKeys: Set<String>
    let initialFocusCardKey: String?
    var externalFocus: FocusState<String?>.Binding? = nil
    var restrictFocusToCardKey: String? = nil
    var retainFocusAppearanceForCardKey: String? = nil
    var suppressFocusAnimations = false
    var showAddonName: Bool = true
    let onInitialFocusRequested: () -> Void
    let onFocus: (NuvioMeta) -> Void
    var onBlur: ((NuvioMeta) -> Void)? = nil
    let onSelect: (NuvioMeta) -> Void
    var onLongPress: ((NuvioMeta) -> Void)? = nil
    var onRefreshCatalog: (() -> Void)? = nil
    let onSeeAllFocus: () -> Void
    let onSeeAll: () -> Void
    /// Told of each redraw of a card, so that a test can count them.
    var onCardRedraw: ((String) -> Void)? = nil

    /// A title was added to the library or marked watched. A remote library is written a moment
    /// after its notification.
    private static let titleStateChanges = Publishers.MergeMany([
        LibraryStore.changedNotification, WatchedStore.changedNotification,
        TraktSettingsStore.libraryChangedNotification, TraktLibraryService.mutationNotification,
        MdbListLibraryService.mutationNotification, WeTrakrLibraryService.mutationNotification
    ].map { NotificationCenter.default.publisher(for: $0) })
        .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
    /// Raised by those changes: a card's long-press menu is built with the card, and goes on
    /// showing what was true then.
    @State private var titleStatesVersion = 0
    @AppStorage(SettingsKey.theme) private var theme = SettingsAccent.white.rawValue
    @AppStorage(SettingsKey.gridRows) private var storedGridRows = TVHomeGridLayout.defaultRows
    @AppStorage(SettingsKey.gridItemsPerRow) private var storedGridItemsPerRow = TVHomeGridLayout.defaultItemsPerRow
    @AppStorage(SettingsKey.homeLayout) private var gridHomeLayout = "Modern"
    private var gridRows: Int { TVHomeLayout.effectiveGridRows(storedGridRows, layout: gridHomeLayout) }
    private var gridItemsPerRow: Int { TVHomeLayout.effectiveGridItemsPerRow(storedGridItemsPerRow, layout: gridHomeLayout) }
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    /// The cards the row's lazy grid holds.
    @State private var lazyCards = TVHomeLazyRows()
    @State private var scrollBox = TVScrollViewBox()
    @Environment(\.cardAppearance) private var cardAppearance
    @Environment(\.tvAppLightPage) private var tvAppLightPage
    @Environment(\.tvAppRowTitleOnArt) private var titleOnArt
    private var isTVApp: Bool { TVAppHome.isActive(gridHomeLayout) }
    /// TV App's posters are the Apple TV app's 260 × 390 at the Standard card size.
    private var cardSizeScale: CGFloat {
        cardAppearance.sizeScale
            * (isTVApp ? TVAppHome.cardSize(.poster).width / TVHomeGridLayout.posterWidth : 1)
    }
    private var itemSpacing: CGFloat { isTVApp ? TVAppHome.cardSpacing : TVHomeGridLayout.itemSpacing }

    private var previewItems: [NuvioMeta] {
        Array(section.items.prefix(
            TVHomeGridLayout.previewItemCount(rows: gridRows, itemsPerRow: gridItemsPerRow)
        ))
    }

    private var showsAllItems: Bool {
        TVHomeGridLayout.showsAllItems(itemsPerRow: gridItemsPerRow)
    }

    private var focusTargetCardKey: String? {
        guard let first = previewItems.first else { return nil }
        if let initialFocusCardKey,
           previewItems.contains(where: { TVHomeCardIdentity.key(rowID: section.id, item: $0) == initialFocusCardKey }) {
            return initialFocusCardKey
        }
        return TVHomeCardIdentity.key(rowID: section.id, item: first)
    }

    private var seeAllKey: String {
        "\(section.id)\u{1}\(TVHomeGridLayout.seeAllID)"
    }

    private var defaultFocusCardKey: String? {
        focusTargetCardKey
    }

    @ViewBuilder
    private func posterCard(for item: NuvioMeta) -> some View {
        let cardKey = TVHomeCardIdentity.key(rowID: section.id, item: item)
        let shouldRequestInitialFocus = cardKey == initialFocusCardKey
        PosterGridCard(
            meta: item,
            customPosterScreen: customPosterScreen,
            sourceBadge: AniListService.sourceBadge(rowID: section.id),
            width: TVHomeGridLayout.scaledWidth(cardSizeScale),
            height: TVHomeGridLayout.scaledHeight(cardSizeScale),
            externalFocus: externalFocus,
            focusValue: cardKey,
            retainFocusAppearance: (retainFocusAppearanceForCardKey ?? restrictFocusToCardKey) == cardKey,
            shouldRequestInitialFocus: shouldRequestInitialFocus,
            onInitialFocusRequested: shouldRequestInitialFocus ? onInitialFocusRequested : nil,
            onFocus: { onFocus($0) },
            onBlur: onBlur,
            onLongPress: onLongPress.map { cb in { cb(item) } },
            onRefreshCatalog: onRefreshCatalog,
            onRedraw: onCardRedraw
        ) {
            onSelect(item)
        }
        .disabled(restrictFocusToCardKey != nil && restrictFocusToCardKey != cardKey)
        .modifier(TVHomeLazyRowPresence(id: cardKey, rows: lazyCards))
        .id(cardKey)
    }

    private func restoreHorizontalFocus(using proxy: ScrollViewProxy) {
        guard showsAllItems,
              let focusTargetCardKey,
              previewItems.contains(where: {
                  TVHomeCardIdentity.key(rowID: section.id, item: $0) == focusTargetCardKey
              }) else { return }
        // TV App scrolls only as far as it takes to show the card. Centring one of the first
        // cards scrolled the row 80 pt past its start, so its posters began right of the title.
        let anchor: UnitPoint? = isTVApp ? nil : .center
        DispatchQueue.main.async {
            proxy.scrollTo(focusTargetCardKey, anchor: anchor)
        }
    }

    var body: some View {
        let _ = titleStatesVersion
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 14) {
                Text(section.title)
                    .font(.appFont(size: 30, weight: TVAppHome.rowTitleWeight(lightPage: tvAppLightPage)))
                    .foregroundColor(TVAppHome.rowTitleColor(lightPage: tvAppLightPage, onArt: titleOnArt))

                if showAddonName, let addonName = section.addonName, !addonName.isEmpty {
                    TVHomeRowAddonChip(name: addonName, theme: theme, lightPage: tvAppLightPage && !titleOnArt)
                }
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    if showsAllItems {
                        LazyHGrid(
                            rows: TVHomeGridLayout.horizontalGridRows(rowCount: gridRows, showsLabels: posterLabels, scale: cardSizeScale),
                            alignment: .top,
                            spacing: itemSpacing
                        ) {
                            ForEach(previewItems, id: \.homeTitleIdentity) { posterCard(for: $0) }
                        }
                        .background {
                            TVScrollViewFinder(box: scrollBox)
                                .frame(width: 1, height: 1)
                                .allowsHitTesting(false)
                        }
                    } else {
                        LazyVGrid(
                            columns: TVHomeGridLayout.gridColumns(itemsPerRow: gridItemsPerRow, scale: cardSizeScale),
                            alignment: .leading,
                            spacing: TVHomeGridLayout.itemSpacing
                        ) {
                            ForEach(previewItems, id: \.homeTitleIdentity) { posterCard(for: $0) }

                            TVHomeSeeAllCard(
                                title: section.title,
                                externalFocus: externalFocus,
                                externalFocusValue: seeAllKey,
                                retainFocusAppearance: (retainFocusAppearanceForCardKey ?? restrictFocusToCardKey) == seeAllKey,
                                shouldRequestInitialFocus: seeAllKey == initialFocusCardKey,
                                onInitialFocusRequested: seeAllKey == initialFocusCardKey
                                    ? onInitialFocusRequested
                                    : nil,
                                onFocus: onSeeAllFocus,
                                action: onSeeAll
                            )
                            .disabled(restrictFocusToCardKey != nil && restrictFocusToCardKey != seeAllKey)
                        }
                        .frame(width: TVHomeGridLayout.gridContentWidth(itemsPerRow: gridItemsPerRow, scale: cardSizeScale), alignment: .leading)
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabledIfAvailable()
                .onAppear { restoreHorizontalFocus(using: proxy) }
                .onChange(of: initialFocusCardKey) { _, _ in restoreHorizontalFocus(using: proxy) }
                // Back from far along the row: the lazy grid has taken the first card down, and
                // Home asks for focus on it. A card still there is left to tvOS's own scroll.
                .onChange(of: restrictFocusToCardKey) { _, key in
                    guard showsAllItems, let key, key.hasPrefix("\(section.id)\u{1}") else { return }
                    _ = lazyCards.jump(to: key, using: proxy, stopping: scrollBox.scrollView)
                }
            }
        }
        // TV App's row starts at the safe area's edge, as the Apple TV app's does.
        .padding(.horizontal, isTVApp ? 0 : TVHomeGridLayout.horizontalPadding)
        // Desktop and TV App: a row is a focus section, so Up finds the row above.
        .modifier(OptionalFocusSection(enabled: TVHomeLayout.showsOneRowPerCatalog(gridHomeLayout)))
        .defaultFocusIfAvailable(externalFocus, defaultFocusCardKey)
        .onReceive(Self.titleStateChanges) { _ in
            // Under Details or the player nothing shows, and the row is built again on the way back.
            guard homeInputs.isActive, !homeInputs.isCovered else { return }
            titleStatesVersion &+= 1
        }
    }
}

/// Every move redraws Home, whose focus state the cards share: without this, each move built
/// every card on screen again, with its long-press menu.
extension TVHomeCatalogGridSection: Equatable {
    static func == (lhs: TVHomeCatalogGridSection, rhs: TVHomeCatalogGridSection) -> Bool {
        lhs.homeInputs == rhs.homeInputs
            && lhs.customPosterScreen == rhs.customPosterScreen
            && lhs.initialFocusCardKey == rhs.initialFocusCardKey
            && lhs.restrictFocusToCardKey == rhs.restrictFocusToCardKey
            && lhs.retainFocusAppearanceForCardKey == rhs.retainFocusAppearanceForCardKey
            && lhs.showAddonName == rhs.showAddonName
            && lhs.section.id == rhs.section.id
            && lhs.section.title == rhs.section.title
            && lhs.section.addonName == rhs.section.addonName
            // Where See All goes on from.
            && lhs.section.nextSkip == rhs.section.nextSkip
            && lhs.section.hasMore == rhs.section.hasMore
            && lhs.section.pendingItems.count == rhs.section.pendingItems.count
            // On a move both share one array, which compares at once.
            && lhs.section.items == rhs.section.items
    }
}

private struct OptionalFocusSection: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.focusSection()
        } else {
            content
        }
    }
}

struct TVHomeSeeAllCard: View {
    let title: String
    var externalFocus: FocusState<String?>.Binding? = nil
    let externalFocusValue: String
    var retainFocusAppearance = false
    var shouldRequestInitialFocus = false
    var onInitialFocusRequested: (() -> Void)? = nil
    let onFocus: () -> Void
    var onBlur: (() -> Void)? = nil
    let action: () -> Void

    @FocusState private var isFocused: Bool
    @State private var didRequestInitialFocus = false
    @Environment(\.cardAppearance) private var cardAppearance
    private var smoothFocus: Bool { cardAppearance.smoothFocus }
    private var focusHighlighter: Bool { cardAppearance.focusHighlighter }
    private var cardCornerRadiusSetting: String { cardAppearance.cardCornerRadius }
    private var cardSizeScale: CGFloat { cardAppearance.sizeScale }

    private var showsFocusedAppearance: Bool { isFocused || retainFocusAppearance }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 18) {
                Image(systemName: "rectangle.grid.3x2.fill")
                    .font(.system(size: 48, weight: .medium))
                Text(L10n.string("action_see_all", fallback: "See All"))
                    .font(.system(size: 24, weight: .bold))
                Text(title)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(.white.opacity(0.58))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .foregroundColor(.white)
            .frame(width: TVHomeGridLayout.scaledWidth(cardSizeScale), height: TVHomeGridLayout.scaledHeight(cardSizeScale))
            .modifier(LiquidGlassSurface(cornerRadius: cardCornerRadius, prominent: showsFocusedAppearance, isEnabled: cardAppearance.liquidGlassCards))
            .overlay(
                shape.stroke(
                    showsFocusedAppearance ? AppFocusOutline.color : .clear,
                    lineWidth: focusHighlighter ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width
                )
            )
            // Only the focused card casts a shadow (see PosterCard).
            .shadow(
                color: .black.opacity(showsFocusedAppearance ? 0.5 : 0),
                radius: showsFocusedAppearance ? 16 : 0
            )
            .scaleEffect(showsFocusedAppearance ? 1.06 : 1)
        }
        .buttonStyle(PosterCardButtonStyle(onNativeFocusChange: { focused in
            if focused { onFocus() } else { onBlur?() }
        }))
        .focused($isFocused)
        .modifier(ExternalFocusBinding(binding: externalFocus, id: externalFocusValue))
        .focusEffectDisabledIfAvailable()
        .onAppear {
            guard shouldRequestInitialFocus, !didRequestInitialFocus else { return }
            didRequestInitialFocus = true
            onInitialFocusRequested?()
            DispatchQueue.main.async { isFocused = true }
        }
        .onChange(of: shouldRequestInitialFocus) { _, shouldRequest in
            if shouldRequest {
                guard !didRequestInitialFocus else { return }
                didRequestInitialFocus = true
                onInitialFocusRequested?()
                DispatchQueue.main.async { isFocused = true }
            } else {
                didRequestInitialFocus = false
            }
        }
        .animation(smoothFocus ? .spring(response: 0.28, dampingFraction: 0.75) : nil, value: showsFocusedAppearance)
    }
}

struct TVHomeCatalogBrowseView: View {
    let section: TVHomeSection
    let repository: CatalogRepository
    let watchedTitleKeys: Set<String>
    let collectionSource: NuvioCollectionSource?
    let collectionProfileID: String?
    let onDismiss: () -> Void
    let onSelect: (NuvioMeta) -> Void
    var onLongPress: ((NuvioMeta) -> Void)? = nil
    @Environment(\.cardAppearance) private var cardAppearance
    private var cardSizeScale: CGFloat { cardAppearance.sizeScale }

    @State private var items: [NuvioMeta]
    @State private var pendingItems: [NuvioMeta]
    @State private var nextSkip: Int
    @State private var hasMore: Bool
    @State private var isLoadingMore = false
    @State private var collectionPageFailed = false
    /// The last add-on page failed (a timeout, a server error). Loading stops
    /// there, with a Retry card, instead of giving up on the catalog for good.
    @State private var catalogPageFailed = false
    @State private var collectionPageTask: Task<Void, Never>?
    @State private var collectionPageGeneration: UInt = 0
    @FocusState private var focusedItemID: String?
    @AppStorage(SettingsKey.amoled) private var amoled = false
    @AppStorage(SettingsKey.bodyColor) private var bodyColor = SettingsBackground.charcoal.rawValue
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false

    init(
        section: TVHomeSection,
        repository: CatalogRepository,
        watchedTitleKeys: Set<String>,
        collectionSource: NuvioCollectionSource? = nil,
        collectionProfileID: String? = nil,
        onDismiss: @escaping () -> Void,
        onSelect: @escaping (NuvioMeta) -> Void,
        onLongPress: ((NuvioMeta) -> Void)?
    ) {
        self.section = section
        self.repository = repository
        self.watchedTitleKeys = watchedTitleKeys
        self.collectionSource = collectionSource
        self.collectionProfileID = collectionProfileID
        self.onDismiss = onDismiss
        self.onSelect = onSelect
        self.onLongPress = onLongPress
        _items = State(initialValue: section.items)
        _pendingItems = State(initialValue: section.pendingItems)
        _nextSkip = State(initialValue: section.nextSkip ?? section.items.count)
        _hasMore = State(initialValue: section.hasMore || !section.pendingItems.isEmpty)
    }

    var body: some View {
        ZStack {
            Color.nuvioBackground(amoled: amoled, body: bodyColor).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(section.title)
                        .font(.system(size: 42, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(L10n.string("collection_catalog_count_one", fallback: "1 catalog"))
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                }
                .padding(.horizontal, 128)
                .padding(.top, 48)

                ScrollView(.vertical) {
                    LazyVGrid(
                        columns: [GridItem(
                            .adaptive(
                                minimum: CollectionFolderGridMetrics.scaledWidth(cardSizeScale),
                                maximum: CollectionFolderGridMetrics.scaledWidth(cardSizeScale)
                            ),
                            spacing: CollectionFolderGridMetrics.posterGap,
                            alignment: .top
                        )],
                        alignment: .leading,
                        spacing: CollectionFolderGridMetrics.posterGap
                    ) {
                        ForEach(items) { item in
                            CollectionFolderResultCard(
                                meta: item,
                                externalFocus: $focusedItemID
                            ) {
                                onSelect(item)
                            }
                            .onAppear {
                                loadMoreIfNeeded(currentItem: item)
                            }
                        }

                        if collectionPageFailed || catalogPageFailed {
                            Button {
                                if let collectionSource, let collectionProfileID {
                                    loadMoreCollection(source: collectionSource, profileID: collectionProfileID)
                                } else if catalogPageFailed {
                                    catalogPageFailed = false
                                    if let last = items.last { loadMoreIfNeeded(currentItem: last) }
                                }
                            } label: {
                                Label(L10n.string("action_retry", fallback: "Retry"), systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(PosterCardButtonStyle())
                        }

                        if isLoadingMore {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(1.25)
                                .frame(
                                    width: CollectionFolderGridMetrics.scaledWidth(cardSizeScale),
                                    height: CollectionFolderGridMetrics.scaledHeight(cardSizeScale)
                                )
                        }
                    }
                    .padding(.top, 16)
                    .padding(.horizontal, 128)

                    Color.clear.frame(height: 60)
                }
                .scrollIndicators(.hidden)
                .focusSection()
                .defaultFocusIfAvailable($focusedItemID, items.first?.id)
            }
        }
        .onExitCommand(perform: onDismiss)
        .onDisappear {
            guard collectionSource != nil else { return }
            collectionPageGeneration &+= 1
            collectionPageTask?.cancel()
            collectionPageTask = nil
            isLoadingMore = false
        }
    }

    @MainActor
    private func loadMoreIfNeeded(currentItem: NuvioMeta) {
        guard hasMore,
              !isLoadingMore,
              !catalogPageFailed,
              let index = items.firstIndex(where: { $0.id == currentItem.id }),
              index >= max(items.count - TVHomeRowPrefetchThreshold, 0) else { return }

        if let collectionSource {
            guard !collectionPageFailed, let collectionProfileID else { return }
            loadMoreCollection(source: collectionSource, profileID: collectionProfileID)
            return
        }

        if !pendingItems.isEmpty {
            let batchCount = min(50, pendingItems.count)
            let batch = Array(pendingItems.prefix(batchCount))
            pendingItems.removeFirst(batchCount)
            let currentIDs = Set(items.map(\.id))
            items.append(contentsOf: batch.filter { !currentIDs.contains($0.id) })
            hasMore = !pendingItems.isEmpty || (section.contentType != nil && section.catalogId != nil)
            isLoadingMore = true
            Task { @MainActor in
                defer { isLoadingMore = false }
                let enrichedBatch = await TmdbDetailsService.localizedMetadata(for: batch)
                let enrichedById = Dictionary(uniqueKeysWithValues: enrichedBatch.map { ($0.id, $0) })
                items = items.map { enrichedById[$0.id] ?? $0 }
            }
            return
        }

        guard let contentType = section.contentType,
              let catalogId = section.catalogId else {
            hasMore = false
            return
        }

        isLoadingMore = true
        let requestedSkip = nextSkip
        Task { @MainActor in
            defer { isLoadingMore = false }
            do {
                let page = try await repository.browseCatalog(
                    addonId: section.addonId,
                    manifestURL: section.manifestURL,
                    contentType: contentType,
                    catalogId: catalogId,
                    skip: requestedSkip,
                    genre: section.catalogGenre
                )
                let existingIDs = Set(items.map(\.id))
                let newItems = page.items.filter { !existingIDs.contains($0.id) }
                items.append(contentsOf: newItems)
                nextSkip = page.nextSkip ?? (requestedSkip + page.items.count)
                hasMore = page.hasMore && !newItems.isEmpty
            } catch {
                catalogPageFailed = true
            }
        }
    }

    /// Collection rows may be TMDB, Trakt or custom add-on sources. Their
    /// provider cursor cannot be reconstructed from Home catalog identifiers.
    @MainActor
    private func loadMoreCollection(source: NuvioCollectionSource, profileID: String) {
        guard !isLoadingMore, hasMore,
              CollectionsStore.activeProfileId == profileID else { return }
        isLoadingMore = true
        let cursor = nextSkip
        collectionPageGeneration &+= 1
        let generation = collectionPageGeneration
        collectionPageTask = Task { @MainActor in
            defer {
                if collectionPageGeneration == generation { isLoadingMore = false }
            }
            do {
                let page = try await CollectionSourceResolver(
                    repository: repository,
                    settings: ProfileSettings.store(for: profileID)
                ).browse(source, cursor: cursor)
                guard !Task.isCancelled, collectionPageGeneration == generation,
                      CollectionsStore.activeProfileId == profileID else { return }
                let pagination = CollectionHomeModel.calculatePagination(
                    page: page, source: source, requestedCursor: cursor
                )
                var seen = Set(items.map(\.homeTitleIdentity))
                items.append(contentsOf: pagination.displayItems.filter {
                    seen.insert($0.homeTitleIdentity).inserted
                })
                nextSkip = pagination.nextCursor
                hasMore = pagination.hasMore && pagination.nextCursor > cursor
                collectionPageFailed = false
            } catch {
                guard !Task.isCancelled, collectionPageGeneration == generation,
                      CollectionsStore.activeProfileId == profileID else { return }
                // Keep the cursor and existing posters so Retry fetches only
                // the failed page. Its focus target remains mounted in flight.
                collectionPageFailed = true
            }
        }
    }

}

enum TVCollectionFolderCardLayout {
    /// `shape` matters only in TV App, where each shape has a height of its own. In the other
    /// layouts every card in a row is as tall as a poster.
    static func cardHeight(
        layoutMode: String,
        scale: CGFloat = 1.0,
        shape: CollectionTileShape = .poster,
        continueRow: Bool = false
    ) -> CGFloat {
        if TVAppHome.isActive(layoutMode) {
            return round(TVAppHome.cardSize(shape, continueRow: continueRow).height * scale)
        }
        return round((layoutMode == "Compact" ? 255 : 315) * scale)
    }

    /// The full height a poster strip occupies: the (scaled) card, its optional label block, and
    /// the strip's vertical padding. One definition shared by every home strip and the
    /// off-screen row-height estimates, so a card's box and its placeholder can't drift apart.
    static func stripHeight(
        layoutMode: String,
        scale: CGFloat = 1.0,
        showsLabels: Bool,
        shape: CollectionTileShape = .poster,
        continueRow: Bool = false
    ) -> CGFloat {
        stripHeight(
            cardHeight: cardHeight(layoutMode: layoutMode, scale: scale, shape: shape, continueRow: continueRow),
            layoutMode: layoutMode,
            showsLabels: showsLabels
        )
    }

    /// A folder row's strip: its tallest card (cards differ in height only in TV App), the
    /// optional labels, and the room that card needs above and below when it has focus.
    static func stripHeight(
        layoutMode: String,
        scale: CGFloat = 1.0,
        showsLabels: Bool,
        folders: [TVCollectionFolderItem]
    ) -> CGFloat {
        let tallest = tallestCardHeight(folders: folders, layoutMode: layoutMode, scale: scale)
        let padding = folderStripPadding(layoutMode: layoutMode, tallestCardHeight: tallest)
        return tallest + (showsLabels ? 48 : 0) + padding.top + padding.bottom
    }

    static func tallestCardHeight(
        folders: [TVCollectionFolderItem],
        layoutMode: String,
        scale: CGFloat = 1.0
    ) -> CGFloat {
        folders.map { cardHeight(folder: $0, layoutMode: layoutMode, scale: scale) }.max()
            ?? cardHeight(layoutMode: layoutMode, scale: scale)
    }

    /// The room above and below a folder row's cards. TV App's focused card grows by
    /// `TVAppHome.focusScale` about its centre and casts a shadow, so a card taller than a poster
    /// needs more than the usual padding: a 700 pt featured card grows 28 pt each way. Rounded to
    /// whole points, which leaves every tile shape at every card size the usual 24 and 36 pt.
    static func folderStripPadding(
        layoutMode: String,
        tallestCardHeight: CGFloat
    ) -> (top: CGFloat, bottom: CGFloat) {
        let top = TVHomeLayout.stripVerticalPadding
        let bottom = stripBottomPadding(layoutMode: layoutMode)
        guard TVAppHome.isActive(layoutMode) else { return (top, bottom) }
        let growth = (tallestCardHeight * (TVAppHome.focusScale - 1) / 2).rounded()
        return (
            max(top, growth + TVAppHome.focusShadowRadius - TVAppHome.focusShadowY),
            max(bottom, growth + TVAppHome.focusShadowRadius + TVAppHome.focusShadowY)
        )
    }

    private static func stripHeight(cardHeight: CGFloat, layoutMode: String, showsLabels: Bool) -> CGFloat {
        cardHeight
            + (showsLabels ? 48 : 0)
            + TVHomeLayout.stripVerticalPadding
            + stripBottomPadding(layoutMode: layoutMode)
    }

    /// A folder card's size in TV App: its TV App card style on this Apple TV, or else its
    /// tile shape's size.
    static func tvAppCardSize(_ folder: TVCollectionFolderItem) -> CGSize {
        folder.tvAppCardStyle?.size ?? TVAppHome.cardSize(folder.tileShape)
    }

    /// A folder card's width. The other layouts leave out the TV App card style.
    static func cardWidth(folder: TVCollectionFolderItem, layoutMode: String, scale: CGFloat = 1.0) -> CGFloat {
        guard TVAppHome.isActive(layoutMode) else {
            return cardWidth(shape: folder.tileShape, layoutMode: layoutMode, scale: scale)
        }
        return round(tvAppCardSize(folder).width * scale)
    }

    /// A folder card's height. The other layouts leave out the TV App card style.
    static func cardHeight(folder: TVCollectionFolderItem, layoutMode: String, scale: CGFloat = 1.0) -> CGFloat {
        guard TVAppHome.isActive(layoutMode) else {
            return cardHeight(layoutMode: layoutMode, scale: scale, shape: folder.tileShape)
        }
        return round(tvAppCardSize(folder).height * scale)
    }

    /// The room under a strip's cards. TV App's focused card grows about 8 pt at the bottom and
    /// casts a shadow about 19 pt further, which a folder row's clip would cut in a straight line.
    static func stripBottomPadding(layoutMode: String) -> CGFloat {
        TVAppHome.isActive(layoutMode) ? 36 : TVHomeLayout.stripVerticalPadding
    }

    static func cardWidth(
        shape: CollectionTileShape,
        layoutMode: String,
        scale: CGFloat = 1.0,
        continueRow: Bool = false
    ) -> CGFloat {
        if TVAppHome.isActive(layoutMode) {
            return round(TVAppHome.cardSize(shape, continueRow: continueRow).width * scale)
        }
        let height = cardHeight(layoutMode: layoutMode, scale: scale)
        switch shape {
        case .poster:
            return round((layoutMode == "Compact" ? 170 : 210) * scale)
        case .landscape:
            return layoutMode == "Compact" ? (height * CGFloat(shape.aspectRatio)).rounded() : round(560 * scale)
        case .square:
            return (height * CGFloat(shape.aspectRatio)).rounded()
        }
    }

    static func rowSpacing(layoutMode: String) -> CGFloat {
        if TVAppHome.isActive(layoutMode) { return TVAppHome.cardSpacing }
        return layoutMode == "Compact" ? 22 : 28
    }

    static func scrollOffset(
        to index: Int,
        folders: [TVCollectionFolderItem],
        layoutMode: String,
        scale: CGFloat = 1.0
    ) -> CGFloat {
        guard index > 0 else { return 0 }
        let spacing = rowSpacing(layoutMode: layoutMode)
        var offset: CGFloat = 0
        let end = min(index, folders.count)
        for i in 0..<end {
            offset += cardWidth(folder: folders[i], layoutMode: layoutMode, scale: scale) + spacing
        }
        return offset
    }
}

struct TVCollectionFolderRow: View {
    let id: String
    let title: String
    var showsSectionTitle: Bool = true
    let horizontalEdgeInset: CGFloat
    /// Passed in (not read from the environment) so the `.equatable()` wrapper invalidates the
    /// cached row — and its strip height — when the card-size setting changes live.
    var cardSizeRaw: String = AppCardStyle.defaultCardSizeRaw
    let folders: [TVCollectionFolderItem]
    let initialScrollIndex: Int
    let onScrollIndexChange: (Int) -> Void
    let initialFocusCardKey: String?
    var externalFocus: FocusState<String?>.Binding? = nil
    /// As in `TVCatalogRow`.
    var ownsCardFocus = false
    var focusRequest: TVHomeRowFocusRequest? = nil
    var restrictFocusToCardKey: String? = nil
    var retainFocusAppearanceForCardKey: String? = nil
    var suppressFocusAnimations = false
    let onInitialFocusRequested: () -> Void
    let onFocus: (TVCollectionFolderItem) -> Void
    var onBlur: ((TVCollectionFolderItem) -> Void)? = nil
    let onSelect: (TVCollectionFolderItem) -> Void
    var onMove: ((MoveCommandDirection) -> Void)? = nil

    @State private var scrollIndex: Int?
    @State private var scrollBox = TVScrollViewBox()
    @State private var systemScrollIndexBox = TVRowScrollIndexBox()
    @FocusState private var ownCardFocus: String?
    @AppStorage(SettingsKey.homeLayout) private var homeLayout = "Modern"
    @AppStorage(SettingsKey.posterLabels) private var posterLabels = false
    @AppStorage(SettingsKey.smoothFocus) private var smoothFocus = true
    @AppStorage(SettingsKey.focusHighlighter) private var focusHighlighter = false
    @AppStorage(SettingsKey.fastNavigation) private var fastNavigation = false
    @Environment(\.tvAppLightPage) private var tvAppLightPage
    @Environment(\.tvAppRowTitleOnArt) private var titleOnArt
    @Environment(\.tvAppRowVisibilityRegistry) private var tvAppRowVisibilityRegistry

    /// TV App's cards start at the safe area's edge, as the Apple TV app's do.
    private var rowLeading: CGFloat {
        TVAppHome.isActive(homeLayout) ? 0 : TVLayout.rowLeading
    }

    private var cardFocusBinding: FocusState<String?>.Binding? {
        ownsCardFocus ? $ownCardFocus : externalFocus
    }

    private func applyFocusRequest(_ request: TVHomeRowFocusRequest?) {
        guard ownsCardFocus, let key = request?.cardKey else { return }
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        if ownCardFocus == key {
            withTransaction(transaction) { ownCardFocus = nil }
            DispatchQueue.main.async {
                if ownCardFocus == nil {
                    withTransaction(transaction) { ownCardFocus = key }
                }
            }
        } else {
            withTransaction(transaction) { ownCardFocus = key }
        }
    }

    private var effectiveScrollIndex: Int {
        if let restrictedFocusIndex {
            return restrictedFocusIndex
        }
        let raw = scrollIndex ?? initialScrollIndex
        guard !folders.isEmpty else { return 0 }
        return min(max(raw, 0), folders.count - 1)
    }

    private var restrictedFocusIndex: Int? {
        guard let restrictFocusToCardKey,
              restrictFocusToCardKey.hasPrefix("\(id)\u{1}")
        else { return nil }
        return folders.firstIndex {
            TVHomeCardIdentity.folderKey(rowID: id, folder: $0) == restrictFocusToCardKey
        }
    }

    private func alignScrollIndexToRestrictedFocus() {
        guard let restrictedFocusIndex else { return }
        withTransaction(Transaction(animation: nil)) {
            scrollIndex = restrictedFocusIndex
            onScrollIndexChange(restrictedFocusIndex)
        }
    }

    private var rowSpacing: CGFloat {
        TVCollectionFolderCardLayout.rowSpacing(layoutMode: homeLayout)
    }

    private var cardSizeScale: CGFloat { AppCardStyle.cardSizeScale(for: cardSizeRaw) }

    /// As tall as the row's tallest card, which matters only in TV App, where cards differ in
    /// height.
    private var stripHeight: CGFloat {
        TVCollectionFolderCardLayout.stripHeight(
            layoutMode: homeLayout,
            scale: cardSizeScale,
            showsLabels: showsAnyLabels,
            folders: folders
        )
    }

    private var showsAnyLabels: Bool {
        posterLabels && folders.contains { !$0.hideTitle }
    }

    private func materializedCardIndices(
        stripWidth: CGFloat,
        layoutMode: String
    ) -> [Int] {
        guard !folders.isEmpty else { return [] }

        let focusIndex = effectiveScrollIndex
        var lowerBound = max(0, focusIndex - 4)
        var upperBound = focusIndex
        let spacing = TVCollectionFolderCardLayout.rowSpacing(layoutMode: layoutMode)
        var coveredWidth: CGFloat = 0

        for index in focusIndex..<folders.count {
            coveredWidth += TVCollectionFolderCardLayout.cardWidth(
                folder: folders[index],
                layoutMode: layoutMode,
                scale: cardSizeScale
            ) + spacing
            upperBound = index
            if coveredWidth >= stripWidth { break }
        }

        let rowPrefix = "\(id)\u{1}"
        for key in [initialFocusCardKey, restrictFocusToCardKey] {
            guard let key, key.hasPrefix(rowPrefix) else { continue }
            if let targetIndex = folders.firstIndex(where: { TVHomeCardIdentity.folderKey(rowID: id, folder: $0) == key }) {
                lowerBound = min(lowerBound, targetIndex)
                upperBound = max(upperBound, targetIndex)
            }
        }

        return Array(lowerBound...upperBound)
    }

    private func materializedCardItems(
        stripWidth: CGFloat,
        layoutMode: String
    ) -> [TVFolderMaterializedCard] {
        return materializedCardIndices(stripWidth: stripWidth, layoutMode: layoutMode).map { index in
            let folder = folders[index]
            return TVFolderMaterializedCard(id: TVHomeCardIdentity.folderKey(rowID: id, folder: folder), index: index, folder: folder)
        }
    }

    private var defaultFocusFolderKey: String? {
        if let initialFocusCardKey {
            if initialFocusCardKey.hasPrefix("\(id)\u{1}") {
                return initialFocusCardKey
            }
            return nil
        }
        guard !folders.isEmpty else { return nil }
        let idx = effectiveScrollIndex
        return TVHomeCardIdentity.folderKey(rowID: id, folder: folders[idx])
    }

    var body: some View {
        Group {
            if showsSectionTitle {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title)
                        .font(.appFont(size: 30, weight: TVAppHome.rowTitleWeight(lightPage: tvAppLightPage)))
                        .foregroundColor(TVAppHome.rowTitleColor(lightPage: tvAppLightPage, onArt: titleOnArt))
                        .padding(.leading, rowLeading)
                        .offset(y: 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .zIndex(2)

                    cardStrip
                        .zIndex(0)
                }
            } else {
                cardStrip
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .defaultFocusIfAvailable(cardFocusBinding, defaultFocusFolderKey)
        .modifier(OptionalMoveCommandHandler(handler: onMove))
        .onChange(of: focusRequest) { _, request in
            applyFocusRequest(request)
        }
        .onAppear {
            if let focusRequest, focusRequest.isFresh {
                applyFocusRequest(focusRequest)
            }
        }
    }

    /// Every folder card, for the row tvOS scrolls: its lazy stack builds the ones near the screen.
    private var allCardItems: [TVFolderMaterializedCard] {
        folders.indices.map { index in
            let folder = folders[index]
            return TVFolderMaterializedCard(id: TVHomeCardIdentity.folderKey(rowID: id, folder: folder), index: index, folder: folder)
        }
    }

    private func folderCard(_ card: TVFolderMaterializedCard) -> some View {
        let rowHomeLayout = homeLayout
        let rowPosterLabels = posterLabels
        let rowSmoothFocus = smoothFocus
        let rowFocusHighlighter = focusHighlighter
        let index = card.index
        let folder = card.folder
        let cardKey = card.id
        let shouldRequestInitialFocus = cardKey == initialFocusCardKey
        return TVCollectionFolderCard(
            folder: folder,
            cardIndex: index,
            shouldRequestInitialFocus: shouldRequestInitialFocus,
            onInitialFocusRequested: shouldRequestInitialFocus ? onInitialFocusRequested : nil,
            externalFocus: cardFocusBinding,
            externalFocusValue: cardKey,
            onFocus: {
                let targetIndex = folders.firstIndex(where: {
                    TVHomeCardIdentity.folderKey(rowID: id, folder: $0) == cardKey
                }) ?? folders.firstIndex(where: { $0.id == folder.id }) ?? index

                if let restrictFocusToCardKey {
                    guard restrictFocusToCardKey == cardKey else { return }
                    alignScrollIndexToRestrictedFocus()
                } else if TVAppHome.usesSystemRowScroll(rowHomeLayout) {
                    if systemScrollIndexBox.index != targetIndex {
                        systemScrollIndexBox.index = targetIndex
                        onScrollIndexChange(targetIndex)
                    }
                } else if effectiveScrollIndex != targetIndex {
                    scrollIndex = targetIndex
                    onScrollIndexChange(targetIndex)
                } else if scrollIndex != targetIndex {
                    scrollIndex = targetIndex
                    onScrollIndexChange(targetIndex)
                }
                onFocus(folder)
            },
            onBlur: { onBlur?(folder) },
            layoutMode: rowHomeLayout,
            showPosterLabels: rowPosterLabels,
            smoothFocusAnimations: rowSmoothFocus && !fastNavigation,
            focusHighlighterEnabled: rowFocusHighlighter,
            retainFocusAppearance: retainFocusAppearanceForCardKey == cardKey,
            allowsFocus: restrictFocusToCardKey == nil || restrictFocusToCardKey == cardKey,
            focusCallbackContext: TVCardFocusCallbackContext(
                restrictFocusToCardKey: restrictFocusToCardKey,
                suppressFocusAnimations: suppressFocusAnimations
            ),
            onMove: onMove,
            onSelect: { onSelect(folder) }
        )
        .equatable()
    }

    private var cardStrip: some View {
        let stripWidth = max(1920, UIScreen.main.bounds.width + horizontalEdgeInset * 2)
        let rowHomeLayout = homeLayout
        let rowPosterLabels = posterLabels
        let rowSmoothFocus = smoothFocus
        let rowFocusHighlighter = focusHighlighter
        let rowSpacing = TVCollectionFolderCardLayout.rowSpacing(layoutMode: rowHomeLayout)
        let scrollX = TVCollectionFolderCardLayout.scrollOffset(
            to: effectiveScrollIndex,
            folders: folders,
            layoutMode: rowHomeLayout,
            scale: cardSizeScale
        )
        let materializedCards = materializedCardItems(
            stripWidth: stripWidth,
            layoutMode: rowHomeLayout
        )
        let stripPadding = TVCollectionFolderCardLayout.folderStripPadding(
            layoutMode: rowHomeLayout,
            tallestCardHeight: TVCollectionFolderCardLayout.tallestCardHeight(
                folders: folders,
                layoutMode: rowHomeLayout,
                scale: cardSizeScale
            )
        )

        let systemScroll = TVAppHome.usesSystemRowScroll(rowHomeLayout)
        return Group {
            if systemScroll {
                // TV App: a scroll view tvOS scrolls for focus, as the Apple TV app's rows move.
                // It is as wide as the safe area, so the focused card stays inside it.
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: rowSpacing) {
                        ForEach(allCardItems) { card in
                            folderCard(card)
                        }
                    }
                    .padding(.horizontal, rowLeading)
                    .padding(.top, stripPadding.top)
                    .padding(.bottom, stripPadding.bottom)
                    .background {
                        TVScrollViewFinder(
                            box: scrollBox,
                            disablesContentInsetAdjustment: false,
                            onFound: { [id, tvAppRowVisibilityRegistry] sv in
                                tvAppRowVisibilityRegistry?.register(sv, for: id)
                            }
                        )
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                    }
                }
                .scrollClipDisabled()
                .frame(
                    width: UIScreen.main.bounds.width - horizontalEdgeInset * 2,
                    height: stripHeight,
                    alignment: .topLeading
                )
            } else {
                HStack(alignment: .top, spacing: rowSpacing) {
                    ForEach(materializedCards) { card in
                        folderCard(card)
                    }
                }
                .padding(
                    .leading,
                    TVCollectionFolderCardLayout.scrollOffset(
                        to: materializedCards.first?.index ?? 0,
                        folders: folders,
                        layoutMode: rowHomeLayout,
                        scale: cardSizeScale
                    )
                )
                .padding(.top, stripPadding.top)
                .padding(.bottom, stripPadding.bottom)
                .offset(x: horizontalEdgeInset + rowLeading - scrollX)
                .frame(
                    width: stripWidth,
                    height: stripHeight,
                    alignment: .topLeading
                )
                .offset(x: -horizontalEdgeInset)
                .animation(
                    rowSmoothFocus && !suppressFocusAnimations && !fastNavigation ? TVHomeLayout.horizontalGlideAnimation : nil,
                    value: effectiveScrollIndex
                )
            }
        }
        .onAppear {
            alignScrollIndexToRestrictedFocus()
        }
        .onChange(of: restrictedFocusIndex) { _, _ in
            alignScrollIndexToRestrictedFocus()
        }
        .frame(height: stripHeight)
    }
}

extension TVCollectionFolderRow: Equatable {
    static func == (lhs: TVCollectionFolderRow, rhs: TVCollectionFolderRow) -> Bool {
        guard lhs.id == rhs.id,
              // `initialScrollIndex` is left out, as in `TVCatalogRow`.
              lhs.suppressFocusAnimations == rhs.suppressFocusAnimations,
              lhs.horizontalEdgeInset == rhs.horizontalEdgeInset,
              lhs.title == rhs.title,
              lhs.showsSectionTitle == rhs.showsSectionTitle,
              lhs.cardSizeRaw == rhs.cardSizeRaw,
              lhs.initialFocusCardKey == rhs.initialFocusCardKey,
              lhs.ownsCardFocus == rhs.ownsCardFocus,
              lhs.focusRequest == rhs.focusRequest,
              lhs.folders.count == rhs.folders.count
        else {
            return false
        }

        let lhsRestrictInRow = lhs.restrictFocusToCardKey?.hasPrefix("\(lhs.id)\u{1}") == true
        let rhsRestrictInRow = rhs.restrictFocusToCardKey?.hasPrefix("\(rhs.id)\u{1}") == true
        guard (lhs.restrictFocusToCardKey != nil) == (rhs.restrictFocusToCardKey != nil),
              (lhsRestrictInRow == rhsRestrictInRow),
              !lhsRestrictInRow || lhs.restrictFocusToCardKey == rhs.restrictFocusToCardKey
        else {
            return false
        }

        let lhsRetainInRow = lhs.retainFocusAppearanceForCardKey?.hasPrefix("\(lhs.id)\u{1}") == true
        let rhsRetainInRow = rhs.retainFocusAppearanceForCardKey?.hasPrefix("\(rhs.id)\u{1}") == true
        guard (lhsRetainInRow == rhsRetainInRow),
              !lhsRetainInRow || lhs.retainFocusAppearanceForCardKey == rhs.retainFocusAppearanceForCardKey
        else {
            return false
        }

        return lhs.folders == rhs.folders
    }
}

struct TVCollectionFolderCard: View {
    let folder: TVCollectionFolderItem
    var cardIndex: Int? = nil
    var shouldRequestInitialFocus: Bool = false
    var onInitialFocusRequested: (() -> Void)? = nil
    var externalFocus: FocusState<String?>.Binding? = nil
    var externalFocusValue: String? = nil
    var onFocus: (() -> Void)? = nil
    var onBlur: (() -> Void)? = nil
    var layoutMode: String = "Modern"
    var showPosterLabels: Bool = false
    var smoothFocusAnimations: Bool = true
    var focusHighlighterEnabled: Bool = false
    var retainFocusAppearance: Bool = false
    var allowsFocus = true
    var focusCallbackContext: TVCardFocusCallbackContext = TVCardFocusCallbackContext()
    var onMove: ((MoveCommandDirection) -> Void)? = nil
    let onSelect: () -> Void

    @FocusState private var isFocused: Bool
    @State private var didRequestInitialFocus = false
    @Environment(\.cardAppearance) private var cardAppearance
    @Environment(\.tvAppLightPage) private var tvAppLightPage
    @Environment(\.tvAppPage) private var tvAppPage
    private var cardCornerRadiusSetting: String { cardAppearance.cardCornerRadius }
    private var cardSizeScale: CGFloat { cardAppearance.sizeScale }

    private var showFocus: Bool { isFocused || retainFocusAppearance }

    private var cardWidth: CGFloat {
        TVCollectionFolderCardLayout.cardWidth(folder: folder, layoutMode: layoutMode, scale: cardSizeScale)
    }

    private var cardHeight: CGFloat {
        TVCollectionFolderCardLayout.cardHeight(folder: folder, layoutMode: layoutMode, scale: cardSizeScale)
    }

    /// Keep the focusable surface aligned with the standard portrait column
    /// when a landscape folder is displayed. The artwork remains landscape,
    /// but tvOS should use the leading edge for vertical row matching.
    private var layoutWidth: CGFloat {
        guard drawsLandscape else { return cardWidth }
        return TVCollectionFolderCardLayout.cardWidth(shape: .poster, layoutMode: layoutMode, scale: cardSizeScale)
    }

    /// In TV App the drawn size decides, since a TV App card style can make a landscape folder
    /// a poster or a featured card, or a poster folder a landscape card.
    private var drawsLandscape: Bool {
        TVAppHome.isActive(layoutMode) ? cardWidth > cardHeight : folder.tileShape == .landscape
    }

    private var totalCardHeight: CGFloat {
        cardHeight + (showPosterLabels && !folder.hideTitle ? 48 : 0)
    }

    private var displayTitle: String {
        let t = folder.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? L10n.string("tvos_collection_folder_fallback", fallback: "Folder") : t
    }

    private var subtitle: String {
        let count = folder.sources.count
        return count == 1
            ? L10n.string("collection_catalog_count_one", fallback: "1 catalog")
            : L10n.format("collection_catalog_count_other", fallback: "%d catalogs", count)
    }

    private var cardCornerRadius: CGFloat {
        AppCardStyle.cornerRadius(for: cardCornerRadiusSetting, fallback: 16)
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }

    private var coverImageURL: URL? {
        let candidate: String?
        if !folder.focusGifEnabled,
           let gifUrl = folder.focusGifUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !gifUrl.isEmpty {
            candidate = gifUrl
        } else {
            candidate = folder.coverImageUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let raw = candidate, !raw.isEmpty, let url = URL(string: raw) else { return nil }
        return url
    }

    private func isCoverGifURL(_ url: URL) -> Bool {
        let lower = url.absoluteString.lowercased()
        return lower.hasSuffix(".gif") || lower.contains(".gif?") || lower.contains("/gif")
    }

    private var usesEmojiCover: Bool {
        coverImageURL == nil && folder.coverEmoji != nil
    }

    private var usesLogoCoverPresentation: Bool {
        let style = folder.presentationStyle?.uppercased()
        return style == "STREAMING_SERVICE"
            || style == "STUDIO_FRANCHISE"
            || style == "BRAND_COLLECTION"
    }

    private var emojiText: String? {
        let t = folder.coverEmoji?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }

    private var emojiFontSize: CGFloat {
        min(cardWidth, cardHeight) * 0.28
    }

    private var usesNativeTVAppCardStyle: Bool {
        TVAppHome.usesNativeCardButtonStyle(tvAppPage: tvAppPage)
    }

    private var focusedBorderColor: Color {
        guard !tvAppPage, showFocus else { return .clear }
        return AppFocusOutline.color
    }

    /// TV App draws no ring: the focused card grows instead.
    private var focusedBorderWidth: CGFloat {
        guard !tvAppPage, showFocus else { return 0 }
        return focusHighlighterEnabled ? AppFocusOutline.emphasizedWidth : AppFocusOutline.width
    }

    // Only the focused card casts a shadow (see PosterCard). On TV App's page
    // native `.buttonStyle(.card)` owns the shadow, and native `.glassEffect()` covers
    // already cast their own surface shadow across other layouts.
    private var shadowOpacity: Double { !tvAppPage && !usesNativeGlassCover && showFocus ? 0.5 : 0 }
    private var shadowRadius: CGFloat { !tvAppPage && !usesNativeGlassCover && showFocus ? 16 : 0 }

    private var focusGifURLString: String? {
        folder.activeFocusGifURLString
    }

    #if os(tvOS)
    private var usesStatelessTVAppFocus: Bool {
        usesNativeTVAppCardStyle
            && !(showPosterLabels && !folder.hideTitle)
            && focusGifURLString == nil
            && !(coverImageURL.map(isCoverGifURL) ?? false)
    }
    #endif

    var body: some View {
        #if os(tvOS)
        if usesStatelessTVAppFocus {
            Button(action: onSelect) {
                artTile
                    .frame(width: cardWidth, height: cardHeight)
                    .background {
                        TVNativeFocusObserver(onFocusChange: { focused in
                            if focused { onFocus?() } else { onBlur?() }
                        })
                    }
            }
            .buttonStyle(.card)
            .buttonBorderShape(.roundedRectangle(radius: cardCornerRadius))
            .disabled(!allowsFocus)
            .modifier(TVAppInitialFocusModifier(
                shouldRequestInitialFocus: shouldRequestInitialFocus,
                onInitialFocusRequested: onInitialFocusRequested
            ))
            .modifier(ExternalFocusBinding(binding: externalFocus, id: externalFocusValue ?? folder.id))
            .modifier(OptionalMoveCommandHandler(handler: onMove))
            .frame(width: cardWidth, height: totalCardHeight, alignment: .topLeading)
        } else if usesNativeTVAppCardStyle {
            VStack(alignment: .leading, spacing: 12) {
                Button(action: onSelect) {
                    artTile
                        .frame(width: cardWidth, height: cardHeight)
                        .background {
                            TVNativeFocusObserver(onFocusChange: { focused in
                                if focused { onFocus?() } else { onBlur?() }
                            })
                        }
                }
                .buttonStyle(.card)
                .buttonBorderShape(.roundedRectangle(radius: cardCornerRadius))
                .disabled(!allowsFocus)
                .focused($isFocused)
                .modifier(ExternalFocusBinding(binding: externalFocus, id: externalFocusValue ?? folder.id))
                .modifier(OptionalMoveCommandHandler(handler: onMove))
                .onAppear {
                    if let raw = focusGifURLString, let url = URL(string: raw) {
                        AnimatedGIFCache.shared.preload(url: url)
                    }
                    guard shouldRequestInitialFocus, !didRequestInitialFocus else { return }
                    didRequestInitialFocus = true
                    onInitialFocusRequested?()
                    DispatchQueue.main.async {
                        isFocused = true
                    }
                }
                .frame(width: cardWidth, height: cardHeight, alignment: .topLeading)

                if showPosterLabels && !folder.hideTitle {
                    folderLabelView
                        .offset(y: showFocus ? 8 : 0)
                        .animation(smoothFocusAnimations ? TVAppHome.focusAnimation : nil, value: showFocus)
                }
            }
            .frame(width: cardWidth, height: totalCardHeight, alignment: .topLeading)
            .zIndex(showFocus ? 1 : 0)
        } else {
            legacyFolderCardBody
        }
        #else
        legacyFolderCardBody
        #endif
    }

    private var legacyFolderCardBody: some View {
        ZStack(alignment: .topLeading) {
            Button(action: onSelect) {
                cardContent
            }
            .buttonStyle(PosterCardButtonStyle(onNativeFocusChange: { focused in
                if focused { onFocus?() } else { onBlur?() }
            }))
            .disabled(!allowsFocus)
            .focused($isFocused)
            .modifier(ExternalFocusBinding(binding: externalFocus, id: externalFocusValue ?? folder.id))
            .focusEffectDisabledIfAvailable()
            .modifier(OptionalMoveCommandHandler(handler: onMove))
            .onAppear {
                if let raw = focusGifURLString, let url = URL(string: raw) {
                    AnimatedGIFCache.shared.preload(url: url)
                }
                guard shouldRequestInitialFocus, !didRequestInitialFocus else { return }
                didRequestInitialFocus = true
                onInitialFocusRequested?()
                DispatchQueue.main.async {
                    isFocused = true
                }
            }
            .frame(width: layoutWidth, height: totalCardHeight, alignment: .topLeading)
        }
        .frame(width: cardWidth, height: totalCardHeight, alignment: .topLeading)
        .zIndex(showFocus ? 1 : 0)
    }

    private var usesNativeGlassCover: Bool {
        guard !usesNativeTVAppCardStyle,
              cardAppearance.liquidGlassCards,
              usesLogoCoverPresentation || (coverImageURL == nil && usesEmojiCover),
              !(cardAppearance.amoled && cardAppearance.amoledSurfaces) else {
            return false
        }
        #if os(tvOS)
        if #available(tvOS 26.0, *), AppleTVCapability.current.supportsLiquidGlass {
            return true
        }
        #endif
        return false
    }

    private var nativeTVAppCoverBackingColor: Color {
        if cardAppearance.amoled && cardAppearance.amoledSurfaces {
            return .black
        }
        return tvAppLightPage ? Color.white.opacity(0.48) : Color.white.opacity(0.08)
    }

    private var folderLabelView: some View {
        let labelColor: Color = tvAppLightPage ? TVAppHome.text : .white
        return VStack(alignment: .leading, spacing: 3) {
            Text(displayTitle)
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(labelColor.opacity(0.86))
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(labelColor.opacity(tvAppLightPage ? 0.6 : 0.45))
                .lineLimit(1)
        }
        .frame(width: cardWidth, alignment: .leading)
        .animation(nil, value: showFocus)
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            artTile
                .modifier(TVAppFocusLift(
                    isFocused: showFocus,
                    isActive: tvAppPage && !usesNativeTVAppCardStyle,
                    animates: smoothFocusAnimations,
                    drawsShadow: !usesNativeGlassCover
                ))

            if showPosterLabels && !folder.hideTitle {
                folderLabelView
            }
        }
        .frame(width: layoutWidth, height: totalCardHeight, alignment: .topLeading)
    }

    @ViewBuilder
    private var artTile: some View {
        if let url = coverImageURL {
            imageCover(url: url)
        } else if usesEmojiCover {
            emojiGlassCover
        } else {
            emptyCover
        }
    }

    @ViewBuilder
    private var focusGifOverlay: some View {
        if let gifURL = focusGifURLString {
            AnimatedRemoteGIFView(urlString: gifURL, isActive: showFocus)
                .frame(width: cardWidth, height: cardHeight)
                .clipped()
                .opacity(1)
                .allowsHitTesting(false)
        }
    }

    /// TV App draws a landscape card's artwork whole (`imageCover`).
    private var showsWholeLandscapeArt: Bool {
        TVAppHome.isActive(layoutMode) && drawsLandscape
    }

    private func imageCover(url: URL) -> some View {
        ZStack {
            if usesNativeTVAppCardStyle && !isCoverGifURL(url) && focusGifURLString == nil {
                StaticTVAppFolderImageCover(
                    url: url,
                    usesLogoCoverPresentation: usesLogoCoverPresentation,
                    showsWholeLandscapeArt: showsWholeLandscapeArt,
                    cardWidth: cardWidth,
                    cardHeight: cardHeight,
                    cardCornerRadius: cardCornerRadius,
                    backingColor: nativeTVAppCoverBackingColor,
                    emptyCoverColor: tvAppLightPage ? TVAppHome.text.opacity(0.1) : Color.white.opacity(0.07)
                )
                .equatable()
            } else {
                if usesLogoCoverPresentation {
                    if usesNativeTVAppCardStyle {
                        cardShape
                            .fill(nativeTVAppCoverBackingColor)
                            .frame(width: cardWidth, height: cardHeight)
                    } else {
                        Color.clear
                            .frame(width: cardWidth, height: cardHeight)
                            .modifier(
                                LiquidGlassSurface(
                                    cornerRadius: cardCornerRadius,
                                    prominent: showFocus,
                                    isEnabled: cardAppearance.liquidGlassCards
                                )
                            )
                    }
                }
                ZStack {
                    if isCoverGifURL(url) {
                        AnimatedRemoteGIFView(urlString: url.absoluteString, isActive: showFocus)
                            .frame(width: cardWidth, height: cardHeight)
                            .clipped()
                    } else {
                        CachedRemoteImage(url: url, displayLength: max(cardWidth, cardHeight)) { image in
                            if usesLogoCoverPresentation {
                                image
                                    .resizable()
                                    .scaledToFit()
                                    .padding(.horizontal, cardWidth * 0.10)
                                    .padding(.vertical, cardHeight * 0.10)
                            } else if showsWholeLandscapeArt {
                                // TV App's landscape card is less wide for its height than 16:9
                                // artwork, and filling it cut the sides off, with any words drawn
                                // there. The whole picture is shown, over a blurred copy of itself
                                // that fills the rest of the card.
                                ZStack {
                                    image
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: cardWidth, height: cardHeight)
                                        .blur(radius: 28, opaque: true)
                                        .clipped()
                                    image
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                }
                                .frame(width: cardWidth, height: cardHeight)
                                .clipped()
                                .drawingGroup(opaque: true)
                            } else {
                                image
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            }
                        } placeholder: {
                            emptyCoverFill
                        }
                    }
                    focusGifOverlay
                }
                .frame(width: cardWidth, height: cardHeight)
                .clipped()
                .clipShape(cardShape)
            }
        }
        .frame(width: cardWidth, height: cardHeight)
        .overlay(cardShape.stroke(focusedBorderColor, lineWidth: focusedBorderWidth))
        .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius)
    }

    private var emojiGlassCover: some View {
        ZStack {
            if usesNativeTVAppCardStyle {
                ZStack {
                    cardShape.fill(nativeTVAppCoverBackingColor)
                    coverGlyph
                }
                .frame(width: cardWidth, height: cardHeight)
            } else {
                ZStack {
                    coverGlyph
                }
                .frame(width: cardWidth, height: cardHeight)
                .modifier(
                    LiquidGlassSurface(
                        cornerRadius: cardCornerRadius,
                        prominent: showFocus,
                        isEnabled: cardAppearance.liquidGlassCards
                    )
                )
            }

            focusGifOverlay
                .clipShape(cardShape)
        }
        .frame(width: cardWidth, height: cardHeight)
        .overlay(cardShape.stroke(focusedBorderColor, lineWidth: focusedBorderWidth))
        .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius)
    }

    private var emptyCover: some View {
        ZStack {
            emptyCoverFill
            coverGlyph
            focusGifOverlay
        }
        .frame(width: cardWidth, height: cardHeight)
        .clipShape(cardShape)
        .overlay(cardShape.stroke(focusedBorderColor, lineWidth: focusedBorderWidth))
        .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius)
    }

    /// Dark on TV App's light page, where a faint white cover would not show.
    private var emptyCoverFill: some View {
        Rectangle()
            .fill(tvAppLightPage ? TVAppHome.text.opacity(0.1) : Color.white.opacity(0.07))
    }

    @ViewBuilder
    private var coverGlyph: some View {
        if let emojiText {
            Text(emojiText)
                .font(.system(size: emojiFontSize))
        } else {
            Image(systemName: "folder")
                .font(.system(size: 40))
                .foregroundColor(tvAppLightPage ? TVAppHome.text.opacity(0.35) : .white.opacity(0.25))
        }
    }
}

extension TVCollectionFolderCard: Equatable {
    static func == (lhs: TVCollectionFolderCard, rhs: TVCollectionFolderCard) -> Bool {
        lhs.folder == rhs.folder &&
        lhs.cardIndex == rhs.cardIndex &&
        lhs.shouldRequestInitialFocus == rhs.shouldRequestInitialFocus &&
        lhs.externalFocusValue == rhs.externalFocusValue &&
        lhs.layoutMode == rhs.layoutMode &&
        lhs.showPosterLabels == rhs.showPosterLabels &&
        lhs.smoothFocusAnimations == rhs.smoothFocusAnimations &&
        lhs.focusHighlighterEnabled == rhs.focusHighlighterEnabled &&
        lhs.retainFocusAppearance == rhs.retainFocusAppearance &&
        lhs.allowsFocus == rhs.allowsFocus &&
        lhs.focusCallbackContext == rhs.focusCallbackContext
    }
}

private struct StaticTVAppFolderImageCover: View, Equatable {
    let url: URL
    let usesLogoCoverPresentation: Bool
    let showsWholeLandscapeArt: Bool
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    let cardCornerRadius: CGFloat
    let backingColor: Color
    let emptyCoverColor: Color

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }

    var body: some View {
        ZStack {
            if usesLogoCoverPresentation {
                cardShape
                    .fill(backingColor)
                    .frame(width: cardWidth, height: cardHeight)
            }
            CachedRemoteImage(url: url, displayLength: max(cardWidth, cardHeight)) { image in
                if usesLogoCoverPresentation {
                    image
                        .resizable()
                        .scaledToFit()
                        .padding(.horizontal, cardWidth * 0.10)
                        .padding(.vertical, cardHeight * 0.10)
                } else if showsWholeLandscapeArt {
                    ZStack {
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: cardWidth, height: cardHeight)
                            .blur(radius: 28, opaque: true)
                            .clipped()
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    }
                    .frame(width: cardWidth, height: cardHeight)
                    .clipped()
                    .drawingGroup(opaque: true)
                } else {
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
            } placeholder: {
                Rectangle().fill(emptyCoverColor)
            }
            .frame(width: cardWidth, height: cardHeight)
            .clipped()
            .clipShape(cardShape)
        }
        .frame(width: cardWidth, height: cardHeight)
    }
}

/// Tells `CardDisintegration` where a removable card is, so the dissolve can
/// capture it. Only Continue Watching and Upcoming cards report.
private struct DissolveFrameReporter: ViewModifier {
    let isEnabled: Bool
    let key: String
    @AppStorage(SettingsKey.continueWatchingPerishAnimation) private var perishAnimationEnabled = false

    func body(content: Content) -> some View {
        if isEnabled && perishAnimationEnabled {
            content
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { frame in
                    CardDisintegration.shared.setFrame(frame, for: key)
                }
                .onDisappear { CardDisintegration.shared.setFrame(nil, for: key) }
        } else {
            content
        }
    }
}

/// A repeatable random order: the same seed gives the same shuffle.
struct TVHomeSeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

extension String {
    /// FNV-1a: stable across launches, unlike `hashValue`.
    var hashValueStable: UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return hash
    }
}

/// Schedules the "focused poster → backdrop" expansion shared by the Modern Home rows and the
/// Collection view. After `delaySeconds` on a settled card it publishes that card's key; any
/// focus change cancels the pending expansion. Defined once so both surfaces behave identically
/// (Home is the reference implementation this was lifted from).
final class LandscapeFocusScheduler {
    private var pendingKey: String?
    private var task: Task<Void, Never>?

    /// The card whose expansion is currently pending (not yet published).
    var pending: String? { pendingKey }

    /// Arm the expansion for `cardKey`.
    /// - Parameters:
    ///   - enabled: whether the backdrop expansion is allowed right now (settings / layout mode).
    ///   - current: the key already published to the host's `landscapeFocusedId` (nil if none).
    ///   - publish: sets the host's `landscapeFocusedId`.
    func schedule(
        cardKey: String,
        enabled: Bool,
        delaySeconds: Int,
        current: String?,
        publish: @escaping (String?) -> Void
    ) {
        guard enabled else {
            cancel()
            publish(nil)
            return
        }
        if pendingKey == cardKey && current == nil { return }
        if current == cardKey { return }

        pendingKey = cardKey
        if current != nil { publish(nil) }
        task?.cancel()

        let target = cardKey
        let delay = min(10, max(0, delaySeconds))
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            guard !Task.isCancelled, self?.pendingKey == target else { return }
            publish(target)
        }
    }

    /// Cancel any pending expansion. Does not clear an already-published key — callers set their
    /// own `landscapeFocusedId = nil` where they need the published card to collapse.
    func cancel() {
        task?.cancel()
        task = nil
        pendingKey = nil
    }

    /// Cancel only when the pending card is `cardKey` (used on blur of a specific card).
    func cancelIfPending(_ cardKey: String) {
        if pendingKey == cardKey { cancel() }
    }
}
