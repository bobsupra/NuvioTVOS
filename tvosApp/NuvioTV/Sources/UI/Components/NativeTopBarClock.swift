import SwiftUI
import UIKit

/// A static clock in the system tab bar's trailing accessory area. The system
/// owns the bar and decides how much space is available for its accessories.
struct NativeTopBarClock: View {
    let enabled: Bool
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(SettingsKey.sidebarClockFormat) private var format = SidebarClockFormat.automatic.rawValue

    var body: some View {
        // Ticks on each minute boundary, like the sidebar clock, instead of up to 30 s late.
        TimelineView(.everyMinute) { context in
            let text = SidebarClockFormat.fromStored(format).formatter().string(from: context.date)
            NativeTopBarClockMarker(text: text, enabled: enabled && scenePhase == .active)
        }
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A non-selectable profile placeholder in the system tab bar's leading accessory area.
struct NativeTopBarProfilePlaceholder: View {
    let enabled: Bool
    let title: String
    let avatar: UIImage?
    let avatarSymbol: String
    let needsReauth: Bool
    var tabItemsSignature: String = ""

    var body: some View {
        NativeTopBarProfileMarker(
            enabled: enabled,
            title: title,
            avatar: avatar,
            avatarSymbol: avatarSymbol,
            needsReauth: needsReauth,
            tabItemsSignature: tabItemsSignature
        )
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum TVTabBarAppearanceConfigurator {
    static func configure(tabBar: UITabBar) {
        let appearance = UITabBarAppearance(barAppearance: tabBar.standardAppearance)
        appearance.configureWithTransparentBackground()

        appearance.inlineLayoutAppearance.focused.iconColor = .black
        appearance.inlineLayoutAppearance.focused.titleTextAttributes = [.foregroundColor: UIColor.black]
        appearance.stackedLayoutAppearance.focused.iconColor = .black
        appearance.stackedLayoutAppearance.focused.titleTextAttributes = [.foregroundColor: UIColor.black]
        appearance.compactInlineLayoutAppearance.focused.iconColor = .black
        appearance.compactInlineLayoutAppearance.focused.titleTextAttributes = [.foregroundColor: UIColor.black]

        // Avoid reassigning an identical appearance on every tab switch/attach, which
        // causes UIKit's tvOS tab bar to refresh and blink.
        if tabBar.standardAppearance != appearance {
            tabBar.standardAppearance = appearance
        }
        if tabBar.scrollEdgeAppearance != appearance {
            tabBar.scrollEdgeAppearance = appearance
        }

        if let items = tabBar.items {
            for item in items {
                if let current = item.standardAppearance, current != appearance {
                    item.standardAppearance = appearance
                }
                if let current = item.scrollEdgeAppearance, current != appearance {
                    item.scrollEdgeAppearance = appearance
                }
                // Normalize SF Symbols to monochrome templates so focused tabs tint black,
                // while keeping bitmap artwork (e.g. circular collection/studio logos) in
                // .alwaysOriginal so UITabBar does not tint them into solid circles.
                if let image = item.image {
                    let normalized = templateImage(from: image)
                    if normalized != image {
                        item.image = normalized
                    }
                }
                if let selected = item.selectedImage {
                    let normalized = templateImage(from: selected)
                    if normalized != selected {
                        item.selectedImage = normalized
                    }
                }
            }
        }
    }

    static func templateImage(from image: UIImage) -> UIImage {
        guard image.isSymbolImage else {
            return image.withRenderingMode(.alwaysOriginal)
        }
        let base = image.applyingSymbolConfiguration(.preferringMonochrome()) ?? image
        return base.withRenderingMode(.alwaysTemplate)
    }
}

private struct NativeTopBarProfileMarker: UIViewRepresentable {
    let enabled: Bool
    let title: String
    let avatar: UIImage?
    let avatarSymbol: String
    let needsReauth: Bool
    let tabItemsSignature: String

    func makeUIView(context: Context) -> Marker { Marker() }

    func updateUIView(_ view: Marker, context: Context) {
        view.configure(
            enabled: enabled,
            title: title,
            avatar: avatar,
            avatarSymbol: avatarSymbol,
            needsReauth: needsReauth,
            tabItemsSignature: tabItemsSignature
        )
    }

    static func dismantleUIView(_ view: Marker, coordinator: ()) {
        view.dismantle()
    }

    final class PlaceholderContainer: UIView {
        var onWindowChange: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?()
        }

        override var canBecomeFocused: Bool { false }
    }

    final class Marker: UIView {
        private let container = PlaceholderContainer()
        private let avatarImageView = UIImageView()
        private let nameLabel = UILabel()
        private weak var hostView: UIView?
        private weak var accessory: UIView?
        private var attachedConstraints: [NSLayoutConstraint] = []
        private weak var observedTabBar: UITabBar?
        private var tabItemsObservation: NSKeyValueObservation?
        private var lastTabItemsSignature = ""
        private var lastAvatarKey = ""
        private var wantsPlaceholder = false
        private var retryGeneration = 0
        private var isRetrying = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear

            container.isUserInteractionEnabled = false
            container.backgroundColor = .clear

            avatarImageView.contentMode = .scaleAspectFill
            avatarImageView.clipsToBounds = true
            avatarImageView.layer.cornerRadius = 14
            avatarImageView.translatesAutoresizingMaskIntoConstraints = false
            avatarImageView.tintColor = UIColor.white.withAlphaComponent(0.85)

            nameLabel.font = .systemFont(ofSize: 20, weight: .semibold)
            nameLabel.textColor = UIColor.white.withAlphaComponent(0.85)
            nameLabel.translatesAutoresizingMaskIntoConstraints = false

            container.addSubview(avatarImageView)
            container.addSubview(nameLabel)

            NSLayoutConstraint.activate([
                avatarImageView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                avatarImageView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                avatarImageView.widthAnchor.constraint(equalToConstant: 28),
                avatarImageView.heightAnchor.constraint(equalToConstant: 28),

                nameLabel.leadingAnchor.constraint(equalTo: avatarImageView.trailingAnchor, constant: 10),
                nameLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                nameLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])

            container.onWindowChange = { [weak self] in self?.containerWindowChanged() }
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { removePlaceholder(); return }
            scheduleAttach()
        }

        func configure(
            enabled: Bool,
            title: String,
            avatar: UIImage?,
            avatarSymbol: String,
            needsReauth: Bool,
            tabItemsSignature: String
        ) {
            if nameLabel.text != title {
                nameLabel.text = title
            }
            let avatarKey = "\(needsReauth)|\(avatar.map { ObjectIdentifier($0).hashValue } ?? 0)|\(avatarSymbol)"
            if lastAvatarKey != avatarKey {
                lastAvatarKey = avatarKey
                if needsReauth {
                    avatarImageView.image = UIImage(systemName: "person.crop.circle.badge.exclamationmark")
                } else if let avatar {
                    avatarImageView.image = avatar
                } else {
                    avatarImageView.image = UIImage(systemName: avatarSymbol)
                }
            }

            if wantsPlaceholder != enabled {
                wantsPlaceholder = enabled
                if !enabled { removePlaceholder(); return }
            }
            let signatureChanged = lastTabItemsSignature != tabItemsSignature
            lastTabItemsSignature = tabItemsSignature
            if enabled && !isAttached {
                scheduleAttach()
            } else if enabled && signatureChanged {
                refreshTabBarAppearanceDeferred()
            }
        }

        private var isAttached: Bool {
            guard let hostView, let accessory else { return false }
            return container.superview === hostView
                && container.window != nil
                && (hostView === accessory || accessory.isDescendant(of: hostView))
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if wantsPlaceholder, !isAttached, !isRetrying { scheduleAttach() }
        }

        private func containerWindowChanged() {
            guard wantsPlaceholder, window != nil, container.window == nil, !isRetrying else { return }
            scheduleAttach()
        }

        func dismantle() {
            wantsPlaceholder = false
            removePlaceholder()
        }

        func removePlaceholder() {
            retryGeneration += 1
            tabItemsObservation = nil
            observedTabBar = nil
            NSLayoutConstraint.deactivate(attachedConstraints)
            attachedConstraints = []
            container.removeFromSuperview()
            hostView = nil
            accessory = nil
        }

        private func observeTabBarItemsIfNeeded(for bar: UITabBar) {
            guard observedTabBar !== bar else { return }
            observedTabBar = bar
            tabItemsObservation = bar.observe(\.items, options: [.new]) { [weak bar] _, _ in
                guard let bar else { return }
                DispatchQueue.main.async {
                    TVTabBarAppearanceConfigurator.configure(tabBar: bar)
                }
            }
        }

        private func refreshTabBarAppearanceDeferred() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.wantsPlaceholder, let window = self.window, let root = window.rootViewController else { return }
                let bars = NativeTopBarClockMarker.Marker.visibleTabBars(in: root, window: window)
                if bars.count == 1, let bar = bars.first {
                    TVTabBarAppearanceConfigurator.configure(tabBar: bar)
                    self.observeTabBarItemsIfNeeded(for: bar)
                }
            }
        }

        private func scheduleAttach() {
            guard wantsPlaceholder else { return }
            retryGeneration += 1
            let generation = retryGeneration
            isRetrying = true
            attemptAttach(generation: generation, attemptsRemaining: Self.fastAttempts + Self.slowAttempts)
        }

        private func attemptAttach(generation: Int, attemptsRemaining: Int) {
            guard wantsPlaceholder, generation == retryGeneration else { isRetrying = false; return }
            guard let window, let root = window.rootViewController else { isRetrying = false; return }
            let bars = NativeTopBarClockMarker.Marker.visibleTabBars(in: root, window: window)
            if bars.count == 1, let bar = bars.first {
                TVTabBarAppearanceConfigurator.configure(tabBar: bar)
                observeTabBarItemsIfNeeded(for: bar)
                let target = bar.leadingAccessoryView
                // SwiftUI empties bar.leadingAccessoryView's subviews on every tab switch,
                // which made the profile blink out and reattach. Pinning directly to the
                // UITabBar anchored to leadingAccessoryView keeps it stable across tabs.
                let host: UIView = target.isDescendant(of: bar) ? bar : target
                if container.superview !== host || accessory !== target || container.window == nil {
                    NSLayoutConstraint.deactivate(attachedConstraints)
                    attachedConstraints = []
                    container.removeFromSuperview()
                    host.addSubview(container)
                    container.translatesAutoresizingMaskIntoConstraints = false
                    let constraints = [
                        container.leadingAnchor.constraint(equalTo: target.leadingAnchor, constant: 14),
                        container.centerYAnchor.constraint(equalTo: target.centerYAnchor),
                        container.trailingAnchor.constraint(lessThanOrEqualTo: target.trailingAnchor)
                    ]
                    NSLayoutConstraint.activate(constraints)
                    attachedConstraints = constraints
                    hostView = host
                    accessory = target
                }
                isRetrying = false
                return
            }
            guard attemptsRemaining > 0 else { isRetrying = false; return }
            let delay = attemptsRemaining > Self.slowAttempts ? 0.2 : 1.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.attemptAttach(generation: generation, attemptsRemaining: attemptsRemaining - 1)
            }
        }

        private static let fastAttempts = 10
        private static let slowAttempts = 30
    }
}

private struct NativeTopBarClockMarker: UIViewRepresentable {
    let text: String
    let enabled: Bool

    func makeUIView(context: Context) -> Marker { Marker() }

    func updateUIView(_ view: Marker, context: Context) {
        view.configure(text: text, enabled: enabled)
    }

    static func dismantleUIView(_ view: Marker, coordinator: ()) {
        view.dismantle()
    }

    /// Reports when the system moves the label in or out of the window, so the marker can
    /// put it back after a tab change, a profile switch or a rebuilt accessory area.
    final class ClockLabel: UILabel {
        var onWindowChange: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?()
        }
    }

    final class Marker: UIView {
        private let clockLabel = ClockLabel()
        private weak var hostView: UIView?
        private weak var accessory: UIView?
        private var attachedConstraints: [NSLayoutConstraint] = []
        private var wantsClock = false
        private var retryGeneration = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            clockLabel.font = .monospacedDigitSystemFont(ofSize: 22, weight: .medium)
            clockLabel.textColor = UIColor.white.withAlphaComponent(0.8)
            clockLabel.textAlignment = .center
            clockLabel.adjustsFontSizeToFitWidth = true
            clockLabel.minimumScaleFactor = 0.75
            clockLabel.isUserInteractionEnabled = false
            clockLabel.isAccessibilityElement = true
            clockLabel.accessibilityTraits = .staticText
            clockLabel.onWindowChange = { [weak self] in self?.clockLabelWindowChanged() }
        }

        required init?(coder: NSCoder) { return nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { removeClock(); return }
            scheduleAttach()
        }

        func configure(text: String, enabled: Bool) {
            if clockLabel.text != text {
                clockLabel.text = text
                clockLabel.accessibilityLabel = text
            }
            if wantsClock != enabled {
                wantsClock = enabled
                if !enabled { removeClock(); return }
            }
            if enabled && !isAttached { scheduleAttach() }
        }

        /// The system can rebuild the bar across profile switches, which takes the label
        /// out of the window while weak references may still be set. Attached means on screen.
        private var isAttached: Bool {
            guard let hostView, let accessory else { return false }
            return clockLabel.superview === hostView
                && clockLabel.window != nil
                && (hostView === accessory || accessory.isDescendant(of: hostView))
        }

        private var isRetrying = false

        override func layoutSubviews() {
            super.layoutSubviews()
            // Layout passes come with tab and bar changes: reattach then, not only on the next minute.
            if wantsClock, !isAttached, !isRetrying { scheduleAttach() }
        }

        /// The label left the window while the marker is still on screen: the system took it
        /// out with the bar's old accessory area. Put it back in the current one.
        private func clockLabelWindowChanged() {
            guard wantsClock, window != nil, clockLabel.window == nil, !isRetrying else { return }
            scheduleAttach()
        }

        func dismantle() {
            wantsClock = false
            removeClock()
        }

        func removeClock() {
            retryGeneration += 1
            NSLayoutConstraint.deactivate(attachedConstraints)
            attachedConstraints = []
            clockLabel.removeFromSuperview()
            hostView = nil
            accessory = nil
        }

        private func scheduleAttach() {
            guard wantsClock else { return }
            retryGeneration += 1
            let generation = retryGeneration
            isRetrying = true
            attemptAttach(generation: generation, attemptsRemaining: Self.fastAttempts + Self.slowAttempts)
        }

        private func attemptAttach(generation: Int, attemptsRemaining: Int) {
            guard wantsClock, generation == retryGeneration else { isRetrying = false; return }
            guard let window, let root = window.rootViewController else { isRetrying = false; return }
            let bars = Self.visibleTabBars(in: root, window: window)
            if bars.count == 1, let bar = bars.first {
                TVTabBarAppearanceConfigurator.configure(tabBar: bar)
                let target = bar.trailingAccessoryView
                // SwiftUI empties bar.trailingAccessoryView's subviews on every tab switch,
                // which made the clock blink out and reattach. Pinning directly to the
                // UITabBar anchored to trailingAccessoryView keeps it stable across tabs.
                let host: UIView = target.isDescendant(of: bar) ? bar : target
                if clockLabel.superview !== host || accessory !== target || clockLabel.window == nil {
                    NSLayoutConstraint.deactivate(attachedConstraints)
                    attachedConstraints = []
                    clockLabel.removeFromSuperview()
                    host.addSubview(clockLabel)
                    clockLabel.translatesAutoresizingMaskIntoConstraints = false
                    let constraints = [
                        clockLabel.centerXAnchor.constraint(equalTo: target.centerXAnchor),
                        clockLabel.centerYAnchor.constraint(equalTo: target.centerYAnchor),
                        clockLabel.leadingAnchor.constraint(greaterThanOrEqualTo: target.leadingAnchor),
                        clockLabel.trailingAnchor.constraint(lessThanOrEqualTo: target.trailingAnchor)
                    ]
                    NSLayoutConstraint.activate(constraints)
                    attachedConstraints = constraints
                    hostView = host
                    accessory = target
                }
                isRetrying = false
                return
            }
            guard attemptsRemaining > 0 else { isRetrying = false; return }
            // Retry quickly at first, then slowly: after a profile switch the bar can take a
            // few seconds to come back, longer than the fast retries alone cover.
            let delay = attemptsRemaining > Self.slowAttempts ? 0.2 : 1.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.attemptAttach(generation: generation, attemptsRemaining: attemptsRemaining - 1)
            }
        }

        private static let fastAttempts = 10
        private static let slowAttempts = 30

        static func visibleTabBars(in root: UIViewController, window: UIWindow) -> [UITabBar] {
            var result: [UITabBar] = []
            var visited = Set<ObjectIdentifier>()
            func visit(_ controller: UIViewController) {
                guard visited.insert(ObjectIdentifier(controller)).inserted else { return }
                if let tab = controller as? UITabBarController,
                   tab.tabBar.window === window, !tab.tabBar.isHidden {
                    result.append(tab.tabBar)
                }
                for child in controller.children { visit(child) }
                if let presented = controller.presentedViewController { visit(presented) }
            }
            visit(root)
            return result
        }
    }
}

/// Observes `UIFocusSystem` transitions from the native tvOS top `UITabBar`
/// downward into a tab's content so split sidebar views can redirect focus
/// into their left rail instead of dropping into the right-hand content pane.
struct TopBarEntryFocusObserver: UIViewRepresentable {
    let isEnabled: Bool
    let onEnterFromTopBar: () -> Void

    static func shouldRedirect(
        previousIsTabBar: Bool,
        nextIsTabBar: Bool,
        hasNextFocusItem: Bool,
        focusHeading: UIFocusHeading,
        isEnabled: Bool
    ) -> Bool {
        isEnabled
            && previousIsTabBar
            && !nextIsTabBar
            && hasNextFocusItem
            && focusHeading.contains(.down)
    }

    func makeUIView(context: Context) -> TopBarEntryFocusObserverView {
        let view = TopBarEntryFocusObserverView()
        view.isUserInteractionEnabled = false
        view.isEnabled = isEnabled
        view.onEnterFromTopBar = onEnterFromTopBar
        return view
    }

    func updateUIView(_ uiView: TopBarEntryFocusObserverView, context: Context) {
        uiView.isEnabled = isEnabled
        uiView.onEnterFromTopBar = onEnterFromTopBar
        uiView.syncObserver()
    }
}

final class TopBarEntryFocusObserverView: UIView {
    var isEnabled = false
    var onEnterFromTopBar: (() -> Void)?
    private var focusObserver: NSObjectProtocol?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncObserver()
    }

    deinit {
        stopObserving()
    }

    func syncObserver() {
        if isEnabled, window != nil {
            guard focusObserver == nil else { return }
            focusObserver = NotificationCenter.default.addObserver(
                forName: UIFocusSystem.didUpdateNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
                MainActor.assumeIsolated {
                    self?.handleFocusUpdate(context)
                }
            }
        } else {
            stopObserving()
        }
    }

    private func stopObserving() {
        if let focusObserver {
            NotificationCenter.default.removeObserver(focusObserver)
            self.focusObserver = nil
        }
    }

    private func handleFocusUpdate(_ context: UIFocusUpdateContext?) {
        guard isEnabled,
              window?.isKeyWindow == true,
              let context,
              TopBarEntryFocusObserver.shouldRedirect(
                  previousIsTabBar: Self.isInsideTabBar(context.previouslyFocusedItem),
                  nextIsTabBar: Self.isInsideTabBar(context.nextFocusedItem),
                  hasNextFocusItem: context.nextFocusedItem != nil,
                  focusHeading: context.focusHeading,
                  isEnabled: isEnabled
              ) else { return }
        onEnterFromTopBar?()
    }

    private static func isInsideTabBar(_ item: UIFocusItem?) -> Bool {
        var env: UIFocusEnvironment? = item
        while let current = env {
            if current is UITabBar { return true }
            env = current.parentFocusEnvironment
        }
        return false
    }
}

/// Pure policy deciding whether an upward focus transition out of a vertical
/// scroll view should be blocked until focus reaches the top row and scroll offset.
enum TopBarUpwardScrollPolicy {
    static let defaultTopOffsetTolerance: CGFloat = 8
    static let defaultTopRowMaxY: CGFloat = 48

    static func shouldBlockUpwardExit(
        isEnabled: Bool,
        isUpwardHeading: Bool,
        previousInScrollView: Bool,
        nextOutsideScrollView: Bool,
        isScrollViewVerticallyScrollable: Bool,
        scrollOffsetFromTop: CGFloat,
        previousMinYInContent: CGFloat?,
        topOffsetTolerance: CGFloat = defaultTopOffsetTolerance,
        topRowMaxY: CGFloat = defaultTopRowMaxY
    ) -> Bool {
        guard isEnabled,
              isUpwardHeading,
              previousInScrollView,
              nextOutsideScrollView,
              isScrollViewVerticallyScrollable else {
            return false
        }
        if scrollOffsetFromTop > topOffsetTolerance {
            return true
        }
        if let previousMinYInContent, previousMinYInContent > topRowMaxY {
            return true
        }
        return false
    }
}

/// Wraps a top-bar tab's SwiftUI content in a `UIHostingController` so fast Up
/// holds and double-taps cannot leap past unbuilt `LazyVGrid`/`LazyVStack` rows
/// straight to filters or the native top `UITabBar` before reaching the top row.
struct TopBarUpwardScrollGuard<Content: View>: View {
    let isEnabled: Bool
    let profileID: String?
    @ViewBuilder let content: () -> Content

    @Environment(\.cardAppearance) private var cardAppearance
    @Environment(\.isEnabled) private var viewIsEnabled
    @Environment(\.tvTopBarScrollEnabled) private var tvTopBarScrollEnabled
    @Environment(\.onGlassPanel) private var onGlassPanel

    var body: some View {
        TopBarUpwardScrollGuardHost(
            isGuardEnabled: isEnabled,
            content: content()
                .environment(\.cardAppearance, cardAppearance)
                .environment(\.isEnabled, viewIsEnabled)
                .environment(\.tvTopBarScrollEnabled, tvTopBarScrollEnabled)
                .environment(\.onGlassPanel, onGlassPanel)
                .defaultAppStorage(ProfileSettings.store(for: profileID))
                .appliesAppLocale()
        )
        .ignoresSafeArea()
    }
}

private struct TopBarUpwardScrollGuardHost<Content: View>: UIViewControllerRepresentable {
    let isGuardEnabled: Bool
    let content: Content

    func makeUIViewController(context: Context) -> TopBarUpwardScrollGuardController<Content> {
        TopBarUpwardScrollGuardController(rootView: content, isGuardEnabled: isGuardEnabled)
    }

    func updateUIViewController(
        _ controller: TopBarUpwardScrollGuardController<Content>,
        context: Context
    ) {
        controller.update(rootView: content, isGuardEnabled: isGuardEnabled)
    }
}

private final class TopBarUpwardScrollGuardController<Content: View>: UIHostingController<Content> {
    private var isGuardEnabled: Bool
    private var lastBlockedScrollTime: CFTimeInterval = 0

    init(rootView: Content, isGuardEnabled: Bool) {
        self.isGuardEnabled = isGuardEnabled
        super.init(rootView: rootView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    func update(rootView: Content, isGuardEnabled: Bool) {
        self.isGuardEnabled = isGuardEnabled
        self.rootView = rootView
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        if isGuardEnabled,
           context.focusHeading.contains(.up),
           let previous = context.previouslyFocusedItem,
           let next = context.nextFocusedItem,
           let scrollView = Self.enclosingScrollView(of: previous),
           scrollView.isDescendant(of: view),
           scrollView.contentSize.height > scrollView.bounds.height + 1 {
            let nextOutsideScrollView = !Self.isDescendantFocusItem(next, of: scrollView)
            let scrollOffsetFromTop = max(0, scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
            let previousMinY = Self.minYInContent(of: previous, in: scrollView)
            if TopBarUpwardScrollPolicy.shouldBlockUpwardExit(
                isEnabled: isGuardEnabled,
                isUpwardHeading: true,
                previousInScrollView: true,
                nextOutsideScrollView: nextOutsideScrollView,
                isScrollViewVerticallyScrollable: true,
                scrollOffsetFromTop: scrollOffsetFromTop,
                previousMinYInContent: previousMinY
            ) {
                nudgeScrollUpIfNeeded(scrollView, scrollOffsetFromTop: scrollOffsetFromTop)
                return false
            }
        }
        return super.shouldUpdateFocus(in: context)
    }

    private func nudgeScrollUpIfNeeded(_ scrollView: UIScrollView, scrollOffsetFromTop: CGFloat) {
        guard scrollOffsetFromTop > TopBarUpwardScrollPolicy.defaultTopOffsetTolerance,
              !scrollView.isDragging else { return }
        let now = CACurrentMediaTime()
        guard now - lastBlockedScrollTime >= 0.10 else { return }
        lastBlockedScrollTime = now
        let minOffsetY = -scrollView.adjustedContentInset.top
        let step = min(max(140, scrollView.bounds.height * 0.28), scrollOffsetFromTop)
        let targetY = max(minOffsetY, scrollView.contentOffset.y - step)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: true)
    }

    private static func enclosingScrollView(of item: UIFocusItem?) -> UIScrollView? {
        var env: UIFocusEnvironment? = item
        while let current = env {
            if let scrollView = current as? UIScrollView {
                return scrollView
            }
            env = current.parentFocusEnvironment
        }
        return nil
    }

    private static func isDescendantFocusItem(_ item: UIFocusItem, of container: UIFocusEnvironment) -> Bool {
        var env: UIFocusEnvironment? = item
        while let current = env {
            if current === container { return true }
            env = current.parentFocusEnvironment
        }
        return false
    }

    private static func minYInContent(of item: UIFocusItem, in scrollView: UIScrollView) -> CGFloat? {
        if let view = item as? UIView, let superview = view.superview {
            let y = scrollView.convert(view.frame, from: superview).minY
            return y.isFinite ? y : nil
        }
        guard let coordSpace = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else {
            return nil
        }
        let y = scrollView.convert(item.frame, from: coordSpace).minY
        return y.isFinite ? y : nil
    }
}

/// Repairs a `UITabBarController` whose selected view or wrapper container was left
/// hidden, transparent, or detached after an interrupted or dynamic tab removal.
enum TVTopBarContentVisibilityRepair {
    @MainActor
    static func repairIfNeeded(tabBarController: UITabBarController) -> Bool {
        guard tabBarController.view.window != nil,
              tabBarController.transitionCoordinator == nil,
              let selectedVC = tabBarController.selectedViewController,
              let selectedView = selectedVC.view else {
            return false
        }

        var repaired = false
        if selectedView.isHidden {
            selectedView.isHidden = false
            repaired = true
        }
        if selectedView.alpha < 0.99 {
            selectedView.alpha = 1
            repaired = true
        }
        if selectedView.layer.opacity < 0.99 {
            selectedView.layer.opacity = 1
            repaired = true
        }

        var current = selectedView.superview
        while let view = current, view !== tabBarController.view, view !== tabBarController.tabBar {
            if view.isHidden {
                view.isHidden = false
                repaired = true
            }
            if view.alpha < 0.99 {
                view.alpha = 1
                repaired = true
            }
            if view.layer.opacity < 0.99 {
                view.layer.opacity = 1
                repaired = true
            }
            current = view.superview
        }

        if selectedView.window == nil,
           let idx = tabBarController.viewControllers?.firstIndex(where: { $0 === selectedVC }) {
            tabBarController.selectedIndex = idx
            tabBarController.view.setNeedsLayout()
            tabBarController.view.layoutIfNeeded()
            repaired = true
        }
        return repaired
    }
}

struct NativeTopBarSelectedContentGuard: UIViewRepresentable {
    let enabled: Bool
    let selectionSignature: String

    func makeUIView(context: Context) -> GuardView { GuardView() }

    func updateUIView(_ view: GuardView, context: Context) {
        view.configure(enabled: enabled, selectionSignature: selectionSignature)
    }

    static func dismantleUIView(_ view: GuardView, coordinator: ()) {
        view.dismantle()
    }

    final class GuardView: UIView {
        private var isGuardEnabled = false
        private var lastSelectionSignature = ""
        private var generation: UInt = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                generation &+= 1
                return
            }
            if isGuardEnabled {
                scheduleRepair()
            }
        }

        func configure(enabled: Bool, selectionSignature: String) {
            let enabledChanged = isGuardEnabled != enabled
            let signatureChanged = lastSelectionSignature != selectionSignature
            isGuardEnabled = enabled
            lastSelectionSignature = selectionSignature
            if !enabled {
                generation &+= 1
                return
            }
            if enabledChanged || signatureChanged {
                scheduleRepair()
            }
        }

        func dismantle() {
            isGuardEnabled = false
            generation &+= 1
        }

        private func scheduleRepair() {
            generation &+= 1
            let currentGeneration = generation
            DispatchQueue.main.async { [weak self] in
                self?.runRepair(generation: currentGeneration)
            }
            for delay in [0.15, 0.45] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.runRepair(generation: currentGeneration)
                }
            }
        }

        private func runRepair(generation: UInt) {
            guard self.generation == generation,
                  isGuardEnabled,
                  let window,
                  let root = window.rootViewController else { return }
            var visited = Set<ObjectIdentifier>()
            func visit(_ controller: UIViewController) {
                guard visited.insert(ObjectIdentifier(controller)).inserted else { return }
                if let tab = controller as? UITabBarController,
                   tab.view.window === window,
                   !tab.tabBar.isHidden {
                    _ = TVTopBarContentVisibilityRepair.repairIfNeeded(tabBarController: tab)
                }
                for child in controller.children { visit(child) }
                if let presented = controller.presentedViewController { visit(presented) }
            }
            visit(root)
        }
    }
}
