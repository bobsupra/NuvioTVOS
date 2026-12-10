import SwiftUI
import UIKit
import Combine
import AetherEngine

// MARK: - SwiftUI Representable Bridge

struct IPTVMultiviewScreen: UIViewControllerRepresentable {
    let context: IPTVMultiviewLaunchContext
    let onWatchFullScreen: (IPTVMultiviewHandoffSession) -> Void
    let onExit: (IPTVMultiviewHandoffSession?) -> Void

    final class Coordinator {
        weak var viewController: IPTVMultiviewViewController?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context uiContext: Context) -> IPTVMultiviewViewController {
        let vc = IPTVMultiviewViewController(
            launchContext: self.context,
            onWatchFullScreen: onWatchFullScreen,
            onExit: onExit
        )
        uiContext.coordinator.viewController = vc
        return vc
    }

    func updateUIViewController(_ uiViewController: IPTVMultiviewViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: IPTVMultiviewViewController, coordinator: Coordinator) {
        uiViewController.ensureStoppedOnDismantle()
        coordinator.viewController = nil
    }
}

// MARK: - Rivulet-Style UIKit Multiview ViewController

@MainActor
final class IPTVMultiviewViewController: UIViewController {
    enum Mode: Equatable {
        case edit
        case watch
    }

    private struct AddMoreItemID: Hashable, Sendable {
        let shelfID: String
        let channelID: String
    }

    private struct LayoutKey: Equatable {
        let ids: [UUID]
        let mainId: UUID?
        let mode: Mode
        let placeholder: Bool
        let size: CGSize
        let fullScreen: Bool
    }

    private enum Metrics {
        static let side: CGFloat = 90
        static let gap: CGFloat = 42
        static let watchInset = UIEdgeInsets(top: 40, left: 45, bottom: 44, right: 45)
        static let watchGap: CGFloat = 34
        static let editHintHeight: CGFloat = 20
        static let editTilesTop: CGFloat = 120
        static let editTilesHeight: CGFloat = 472
        static var editTilesBottom: CGFloat { editTilesTop + editTilesHeight }
        static let cardWidth: CGFloat = 340
        static let cardHeight: CGFloat = 191
        static let rowVerticalPadding: CGFloat = 34
        static let nextRowPeek: CGFloat = 34
        static var addMoreHeight: CGFloat { cardHeight + rowVerticalPadding + nextRowPeek }
    }

    private let launchContext: IPTVMultiviewLaunchContext
    private let controller = IPTVMultiviewController()
    private let onWatchFullScreenCallback: (IPTVMultiviewHandoffSession) -> Void
    private let onExitCallback: (IPTVMultiviewHandoffSession?) -> Void

    private var mode: Mode = .edit
    private var entersFromFullScreen: Bool
    private var tiles: [UUID: IPTVMultiviewTileView] = [:]
    private var placeholderViews: [UIView] = []

    private let watchHint = IPTVMultiviewDirectionHintView(
        pointsUp: true,
        text: L10n.string("iptv_multiview_swipe_watch", fallback: "Swipe up to watch")
    )
    private let editHint = IPTVMultiviewDirectionHintView(pointsUp: false, text: nil)

    private let layoutButtons = UIStackView()
    private let focusLayoutButton = IPTVMultiviewLayoutButton(
        accessibilityLabel: L10n.string("iptv_multiview_focus_layout", fallback: "Focus Layout")
    )
    private let gridLayoutButton = IPTVMultiviewLayoutButton(
        accessibilityLabel: L10n.string("iptv_multiview_grid_layout", fallback: "Grid Layout")
    )

    private let addMoreLabel = UILabel()
    private var addMoreCollection: UICollectionView!
    private var addMoreDataSource: UICollectionViewDiffableDataSource<String, AddMoreItemID>!
    private var addMoreShelves: [IPTVMultiviewAddMoreShelf] = []
    private var addMoreChannelsByKey: [AddMoreItemID: IPTVBaseChannel] = [:]
    private var activeAddMoreSection = 0
    private var addMoreNeedsReload = false

    private let belowTilesGuide = UIFocusGuide()
    private let belowButtonsGuide = UIFocusGuide()
    private weak var lastFocusedTile: IPTVMultiviewTileView?
    private weak var pendingFocus: UIView?
    private var focusOnAddedChannelID: String?

    private var cancellables = Set<AnyCancellable>()
    private var lastLayoutKey: LayoutKey?
    private var isExiting = false
    private var editHintFadeWork: DispatchWorkItem?

    private var blockNextDismiss = false
    private var blockResetWork: DispatchWorkItem?

    init(
        launchContext: IPTVMultiviewLaunchContext,
        onWatchFullScreen: @escaping (IPTVMultiviewHandoffSession) -> Void,
        onExit: @escaping (IPTVMultiviewHandoffSession?) -> Void
    ) {
        self.launchContext = launchContext
        self.entersFromFullScreen = launchContext.entersFromFullScreen
        self.onWatchFullScreenCallback = onWatchFullScreen
        self.onExitCallback = onExit
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.05, alpha: 1)
        UIApplication.shared.isIdleTimerDisabled = true

        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.exitMultiview(handingOff: nil, animated: false)
            }
            .store(in: &cancellables)

        watchHint.isHidden = true
        view.addSubview(watchHint)
        editHint.isHidden = true
        view.addSubview(editHint)

        layoutButtons.axis = .horizontal
        layoutButtons.spacing = 24
        layoutButtons.alignment = .center
        layoutButtons.translatesAutoresizingMaskIntoConstraints = false
        layoutButtons.addArrangedSubview(focusLayoutButton)
        layoutButtons.addArrangedSubview(gridLayoutButton)
        layoutButtons.isHidden = true
        view.addSubview(layoutButtons)

        focusLayoutButton.onPress = { [weak self] in
            self?.useFocusLayout()
        }
        gridLayoutButton.onPress = { [weak self] in
            self?.controller.resetLayout()
        }

        addMoreLabel.text = L10n.string("iptv_multiview_add_more", fallback: "Add More")
        addMoreLabel.font = .systemFont(ofSize: 32, weight: .semibold)
        addMoreLabel.textColor = UIColor.white.withAlphaComponent(0.86)
        addMoreLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(addMoreLabel)

        setUpAddMoreCollection()

        view.addLayoutGuide(belowTilesGuide)
        view.addLayoutGuide(belowButtonsGuide)

        NSLayoutConstraint.activate([
            layoutButtons.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            layoutButtons.topAnchor.constraint(equalTo: view.topAnchor, constant: Metrics.editTilesBottom + 24),

            belowTilesGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            belowTilesGuide.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            belowTilesGuide.topAnchor.constraint(equalTo: view.topAnchor, constant: Metrics.editTilesBottom + 4),
            belowTilesGuide.bottomAnchor.constraint(equalTo: layoutButtons.topAnchor),

            belowButtonsGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            belowButtonsGuide.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            belowButtonsGuide.topAnchor.constraint(equalTo: layoutButtons.bottomAnchor),
            belowButtonsGuide.bottomAnchor.constraint(equalTo: addMoreLabel.topAnchor),

            addMoreLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.side),
            addMoreLabel.bottomAnchor.constraint(equalTo: addMoreCollection.topAnchor, constant: -6),

            addMoreCollection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            addMoreCollection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            addMoreCollection.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            addMoreCollection.heightAnchor.constraint(equalToConstant: Metrics.addMoreHeight)
        ])

        routeVerticalFocus(from: nil)

        controller.$streams
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.streamsChanged()
            }
            .store(in: &cancellables)

        controller.$layoutMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.relayout(animated: true)
            }
            .store(in: &cancellables)

        IPTVLivePlaybackBridge.shared.$channels
            .combineLatest(IPTVLivePlaybackBridge.shared.$favoriteChannelIDs, IPTVLivePlaybackBridge.shared.$recentChannelIDs)
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] _, _, _ in
                self?.reloadAddMoreShelves()
            }
            .store(in: &cancellables)

        if let session = launchContext.adoptedSession {
            launchContext.adoptedSession = nil
            controller.adoptSession(session)
            streamsChanged()
        } else if let initialChannel = launchContext.initialChannel {
            focusOnAddedChannelID = initialChannel.id
            Task { [weak self] in
                await self?.addChannelFromMultiview(initialChannel)
            }
        } else {
            reloadAddMoreShelves()
        }

        if entersFromFullScreen {
            enteringChrome.forEach { $0.alpha = 0 }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reloadAddMoreShelves()
        guard entersFromFullScreen else {
            pendingFocus = audibleTile ?? orderedTiles.first ?? addMoreCollection
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
            return
        }
        entersFromFullScreen = false
        relayout(animated: true)
        UIView.animate(withDuration: 0.4, delay: 0.1, options: [.curveEaseOut]) {
            self.enteringChrome.forEach { $0.alpha = 1 }
        }
        pendingFocus = audibleTile ?? orderedTiles.first
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        watchHint.frame = CGRect(x: Metrics.side, y: 16, width: bounds.width - Metrics.side * 2, height: 80)
        editHint.frame = CGRect(
            x: Metrics.side,
            y: bounds.height - Metrics.editHintHeight - 4,
            width: bounds.width - Metrics.side * 2,
            height: Metrics.editHintHeight
        )
        relayout(animated: false)
    }

    func ensureStoppedOnDismantle() {
        guard !isExiting else { return }
        isExiting = true
        UIApplication.shared.isIdleTimerDisabled = false
        editHintFadeWork?.cancel()
        blockResetWork?.cancel()
        for tile in tiles.values {
            tile.release()
        }
        controller.stopAll()
    }

    // MARK: - Focus Engine

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let pendingFocus { return [pendingFocus] }
        if let tile = audibleTile ?? orderedTiles.first { return [tile] }
        if let addMoreCollection { return [addMoreCollection] }
        return super.preferredFocusEnvironments
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        if context.nextFocusedView === watchHint {
            guard mode == .edit, context.focusHeading == .up, !controller.streams.isEmpty else {
                return false
            }
        }
        if context.nextFocusedView === editHint {
            guard mode == .watch, context.focusHeading == .down else {
                return false
            }
        }
        if mode == .edit,
           context.focusHeading == .up,
           let previous = context.previouslyFocusedView,
           previous.isDescendant(of: layoutButtons),
           let next = context.nextFocusedView,
           !next.isDescendant(of: layoutButtons),
           let target = returnTile,
           next !== target,
           !next.isDescendant(of: target) {
            pendingFocus = target
            DispatchQueue.main.async { [weak self] in
                self?.setNeedsFocusUpdate()
                self?.updateFocusIfNeeded()
            }
            return false
        }
        return super.shouldUpdateFocus(in: context)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        showEditHintBriefly()
        guard let next = context.nextFocusedView else { return }

        if let pendingFocus, next.isDescendant(of: pendingFocus) {
            self.pendingFocus = nil
        }
        if let tile = orderedTiles.first(where: { next.isDescendant(of: $0) }) {
            lastFocusedTile = tile
        }
        routeVerticalFocus(from: next)

        if addMoreNeedsReload, !next.isDescendant(of: addMoreCollection) {
            DispatchQueue.main.async { [weak self] in
                self?.reloadAddMoreShelves()
            }
        }

        if next === watchHint {
            DispatchQueue.main.async { [weak self] in
                self?.setMode(.watch)
            }
        } else if next === editHint {
            DispatchQueue.main.async { [weak self] in
                self?.setMode(.edit)
            }
        } else if let tile = next as? IPTVMultiviewTileView,
                  let idx = controller.streams.firstIndex(where: { $0.id == tile.slotId }) {
            controller.setFocus(to: idx)
        } else if let cell = next as? IPTVMultiviewAddMoreCell,
                  let indexPath = addMoreCollection.indexPath(for: cell) {
            addMoreRowFocused(sectionIndex: indexPath.section)
        }
    }

    // MARK: - Remote Keys & Menu Handling

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            switch press.type {
            case .menu:
                handleMenuCommand()
                return
            case .playPause:
                controller.togglePlayPauseOnFocused()
                return
            default:
                break
            }
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .menu || $0.type == .playPause }) {
            return
        }
        super.pressesEnded(presses, with: event)
    }

    func handleMenuCommand() {
        guard !isExiting else { return }
        if blockNextDismiss {
            blockNextDismiss = false
            return
        }
        if let presented = presentedViewController {
            presented.dismiss(animated: true)
            armDismissEchoBlock()
            return
        }
        if mode == .watch {
            setMode(.edit)
            armDismissEchoBlock()
            return
        }
        if controller.streams.count > 1 {
            confirmExit()
            armDismissEchoBlock()
            return
        }
        if controller.streams.count == 1,
           controller.streams[0].canTakeFullScreen,
           let singleHandoff = controller.detachStream(at: 0) {
            exitMultiview(handingOff: singleHandoff, animated: false)
        } else {
            exitMultiview(handingOff: nil, animated: true)
        }
    }

    private func armDismissEchoBlock() {
        blockNextDismiss = true
        blockResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.blockNextDismiss = false
        }
        blockResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func confirmExit() {
        let alert = UIAlertController(
            title: L10n.string("iptv_multiview_exit_confirm_title", fallback: "Do you want to exit Multiview?"),
            message: nil,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.string("cancel", fallback: "Cancel"), style: .cancel))
        let exitAction = UIAlertAction(title: L10n.string("iptv_multiview_exit", fallback: "Exit"), style: .default) { [weak self] _ in
            self?.exitMultiview(handingOff: nil, animated: true)
        }
        alert.addAction(exitAction)
        alert.preferredAction = exitAction
        present(alert, animated: true)
    }

    private func exitMultiview(handingOff previewHandoff: IPTVMultiviewHandoffSession?, animated: Bool) {
        guard !isExiting else { return }
        isExiting = true
        UIApplication.shared.isIdleTimerDisabled = false
        editHintFadeWork?.cancel()
        blockResetWork?.cancel()
        for tile in tiles.values {
            tile.release()
        }
        controller.stopAll()
        if let presented = presentedViewController {
            presented.dismiss(animated: false)
        }
        onExitCallback(previewHandoff)
    }

    // MARK: - Modes

    private var enteringChrome: [UIView] {
        [addMoreLabel, addMoreCollection, layoutButtons, watchHint]
    }

    private func setMode(_ newMode: Mode) {
        guard mode != newMode, !isExiting else { return }
        if newMode == .watch && controller.streams.isEmpty { return }
        mode = newMode
        let editing = (newMode == .edit)

        for tile in tiles.values {
            tile.focusScale = editing ? 1.05 : 1.04
        }

        if editing {
            watchHint.isHidden = controller.streams.isEmpty
            addMoreLabel.isHidden = false
            addMoreCollection.isHidden = false
            layoutButtons.isHidden = controller.streams.count < 2
        } else {
            editHint.isHidden = false
        }

        pendingFocus = audibleTile ?? orderedTiles.first
        routeVerticalFocus(from: pendingFocus)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()

        relayout(animated: true)
        showEditHintBriefly()

        UIView.animate(withDuration: 0.3, animations: {
            self.addMoreLabel.alpha = editing ? 1 : 0
            self.addMoreCollection.alpha = editing ? 1 : 0
            self.layoutButtons.alpha = editing ? 1 : 0
            self.watchHint.alpha = editing ? 1 : 0
            self.editHint.alpha = editing ? 0 : 1
            for tile in self.tiles.values {
                tile.setShowsCaption(editing)
            }
        }, completion: { _ in
            guard self.mode == newMode else { return }
            if editing {
                self.editHint.isHidden = true
            } else {
                self.watchHint.isHidden = true
                self.addMoreLabel.isHidden = true
                self.addMoreCollection.isHidden = true
                self.layoutButtons.isHidden = true
            }
        })
    }

    private func showEditHintBriefly() {
        editHintFadeWork?.cancel()
        editHint.setGlyphVisible(true)
        guard mode == .watch else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.editHint.setGlyphVisible(false)
        }
        editHintFadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    // MARK: - Tiles & Relayout

    private var orderedTiles: [IPTVMultiviewTileView] {
        controller.streams.compactMap { tiles[$0.id] }
    }

    private var audibleTile: IPTVMultiviewTileView? {
        controller.streams.first(where: { !$0.isMuted }).flatMap { tiles[$0.id] }
    }

    private var returnTile: IPTVMultiviewTileView? {
        if let last = lastFocusedTile, last.superview != nil {
            return last
        }
        return audibleTile ?? orderedTiles.first
    }

    private func routeVerticalFocus(from focused: UIView?) {
        let editing = (mode == .edit)
        belowTilesGuide.isEnabled = editing
        belowButtonsGuide.isEnabled = editing
        guard editing else { return }

        let buttons: UIView? = layoutButtons.isHidden ? nil : layoutButtons
        let tile = returnTile
        let inAddMore = focused?.isDescendant(of: addMoreCollection) ?? false
        let onButtons = focused?.isDescendant(of: layoutButtons) ?? false

        if inAddMore {
            belowButtonsGuide.preferredFocusEnvironments = [buttons ?? tile].compactMap { $0 }
            belowTilesGuide.preferredFocusEnvironments = [tile].compactMap { $0 }
        } else if onButtons {
            belowTilesGuide.preferredFocusEnvironments = [tile].compactMap { $0 }
            belowButtonsGuide.preferredFocusEnvironments = [addMoreCollection].compactMap { $0 }
        } else {
            belowTilesGuide.preferredFocusEnvironments = [buttons ?? addMoreCollection].compactMap { $0 }
            belowButtonsGuide.preferredFocusEnvironments = [addMoreCollection].compactMap { $0 }
        }
    }

    private func streamsChanged() {
        let streams = controller.streams
        let activeIDs = Set(streams.map(\.id))

        for (id, tile) in tiles where !activeIDs.contains(id) {
            tile.release()
            tile.removeFromSuperview()
            tiles[id] = nil
        }

        for slot in streams {
            let tile: IPTVMultiviewTileView
            if let existing = tiles[slot.id] {
                tile = existing
            } else {
                tile = IPTVMultiviewTileView(slotId: slot.id)
                tile.alpha = 0
                tile.focusScale = (mode == .edit) ? 1.05 : 1.04
                tile.setShowsCaption(mode == .edit)
                tile.onSelect = { [weak self, weak tile] in
                    guard let self, let tile else { return }
                    self.tileSelected(tile)
                }
                tile.onLongPress = { [weak self, weak tile] in
                    guard let self, let tile else { return }
                    self.presentTileMenu(for: tile)
                }
                view.insertSubview(tile, belowSubview: watchHint)
                tiles[slot.id] = tile
            }
            let player = controller.panePlayer(for: slot.id)
            let programme = IPTVChannelGuideLookup.currentProgramme(
                in: IPTVLivePlaybackBridge.shared.programmes(for: slot.channel),
                at: Date()
            )
            tile.configure(slot: slot, player: player, currentProgramme: programme)
        }

        if mode == .edit {
            layoutButtons.alpha = 1
            watchHint.isHidden = streams.isEmpty
        }
        updateLayoutButtons()
        reloadAddMoreShelves()
        relayout(animated: true)

        if let id = focusOnAddedChannelID,
           let slot = streams.first(where: { $0.channel.id == id }),
           let tile = tiles[slot.id] {
            focusOnAddedChannelID = nil
            pendingFocus = tile
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }

        if streams.isEmpty && mode == .watch {
            setMode(.edit)
        }
    }

    private func updateLayoutButtons() {
        let many = controller.streams.count > 2
        let isFocus = controller.isFocusLayout
        let gridIcon = many ? "rectangle.split.2x2" : "rectangle.split.2x1"
        focusLayoutButton.setIcon(
            UIImage(systemName: isFocus ? "rectangle.righthalf.inset.filled" : "sidebar.right"),
            isActive: isFocus
        )
        gridLayoutButton.setIcon(
            UIImage(systemName: isFocus ? gridIcon : gridIcon + ".fill"),
            isActive: !isFocus
        )
        let shouldShow = controller.streams.count > 1
        layoutButtons.isHidden = (mode != .edit) || !shouldShow
    }

    private func useFocusLayout() {
        let target = controller.streams.first(where: { !$0.isMuted }) ?? controller.streams.first
        if let target {
            controller.setFocusedLayout(on: target.id)
        }
    }

    private func relayout(animated: Bool) {
        guard isViewLoaded, view.bounds.width > 0 else { return }
        updateLayoutButtons()

        let streams = controller.streams
        let bounds = view.bounds
        let editing = (mode == .edit)
        let fullScreen = entersFromFullScreen && streams.count == 1
        let rect = fullScreen
            ? bounds
            : (editing
                ? CGRect(
                    x: Metrics.side,
                    y: Metrics.editTilesTop,
                    width: bounds.width - Metrics.side * 2,
                    height: Metrics.editTilesHeight
                )
                : bounds.inset(by: Metrics.watchInset))
        let gap = editing ? Metrics.gap : Metrics.watchGap

        var mainId: UUID?
        if case .focus(let id) = controller.layoutMode, streams.count > 1 {
            mainId = id
        }
        let wantsPlaceholder = !fullScreen && editing && controller.canAddStream && (mainId != nil || streams.count == 1)
        if editing, streams.count == 1 {
            mainId = streams[0].id
        }

        let key = LayoutKey(
            ids: streams.map(\.id),
            mainId: mainId,
            mode: mode,
            placeholder: wantsPlaceholder,
            size: bounds.size,
            fullScreen: fullScreen
        )
        guard key != lastLayoutKey else { return }
        lastLayoutKey = key

        let mainIndex = mainId.flatMap { id in streams.firstIndex(where: { $0.id == id }) }
        let plan = IPTVMultiviewLayoutPlanner.plan(
            count: streams.count,
            mainIndex: mainIndex,
            placeholder: wantsPlaceholder,
            in: rect,
            gap: gap
        )

        placeholderViews.forEach { $0.removeFromSuperview() }
        placeholderViews = plan.placeholders.map { frame in
            let slot = UIView(frame: frame)
            slot.backgroundColor = UIColor.white.withAlphaComponent(0.11)
            slot.layer.cornerRadius = 18
            slot.layer.cornerCurve = .continuous
            slot.isUserInteractionEnabled = false
            slot.alpha = 0

            let plus = UIImageView(image: UIImage(systemName: "plus"))
            plus.tintColor = UIColor.white.withAlphaComponent(0.35)
            plus.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 38, weight: .medium)
            plus.translatesAutoresizingMaskIntoConstraints = false
            slot.addSubview(plus)
            NSLayoutConstraint.activate([
                plus.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
                plus.centerYAnchor.constraint(equalTo: slot.centerYAnchor)
            ])

            view.insertSubview(slot, belowSubview: watchHint)
            return slot
        }

        UIView.performWithoutAnimation {
            for (index, slot) in streams.enumerated() {
                guard let tile = self.tiles[slot.id],
                      tile.bounds.isEmpty,
                      index < plan.tiles.count else { continue }
                let frame = plan.tiles[index]
                tile.bounds = CGRect(origin: .zero, size: frame.size)
                tile.center = CGPoint(x: frame.midX, y: frame.midY)
            }
        }

        let apply = {
            for (index, slot) in streams.enumerated() {
                guard let tile = self.tiles[slot.id], index < plan.tiles.count else { continue }
                let frame = plan.tiles[index]
                tile.bounds = CGRect(origin: .zero, size: frame.size)
                tile.center = CGPoint(x: frame.midX, y: frame.midY)
                tile.alpha = 1
            }
            self.placeholderViews.forEach { $0.alpha = 1 }
        }

        if animated {
            UIView.animate(
                withDuration: 0.4,
                delay: 0,
                usingSpringWithDamping: 0.9,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState],
                animations: apply
            )
        } else {
            apply()
        }
    }

    // MARK: - Tile Selection & Action Menu

    private func tileSelected(_ tile: IPTVMultiviewTileView) {
        if mode == .watch, controller.streams.count > 1 {
            controller.setFocusedLayout(on: tile.slotId)
        } else {
            presentTileMenu(for: tile)
        }
    }

    private func presentTileMenu(for tile: IPTVMultiviewTileView) {
        guard !isExiting,
              presentedViewController == nil,
              let index = controller.streams.firstIndex(where: { $0.id == tile.slotId }) else { return }

        let slot = controller.streams[index]
        let programme = IPTVChannelGuideLookup.currentProgramme(
            in: IPTVLivePlaybackBridge.shared.programmes(for: slot.channel),
            at: Date()
        )
        let title = programme?.title ?? slot.channel.name
        let detail = programme != nil ? slot.channel.name : nil

        let sheet = UIAlertController(title: title, message: detail, preferredStyle: .actionSheet)

        if slot.canTakeFullScreen {
            sheet.addAction(UIAlertAction(
                title: L10n.string("iptv_multiview_fullscreen", fallback: "Full Screen"),
                style: .default
            ) { [weak self] _ in
                self?.takeFullScreen(slotId: slot.id)
            })
        }

        if controller.streams.count > 1 {
            let isMain: Bool
            if case .focus(let mainId) = controller.layoutMode {
                isMain = (mainId == slot.id)
            } else {
                isMain = false
            }

            if !isMain {
                sheet.addAction(UIAlertAction(
                    title: L10n.string("iptv_multiview_make_main", fallback: "Make Main"),
                    style: .default
                ) { [weak self] _ in
                    self?.controller.setFocusedLayout(on: slot.id)
                })
            }

            if controller.isFocusLayout {
                sheet.addAction(UIAlertAction(
                    title: L10n.string("iptv_multiview_grid_layout", fallback: "Grid Layout"),
                    style: .default
                ) { [weak self] _ in
                    self?.controller.resetLayout()
                })
            }
        }

        if !slot.channel.backups.isEmpty {
            sheet.addAction(UIAlertAction(
                title: L10n.string("iptv_switch_backup", fallback: "Switch Source"),
                style: .default
            ) { [weak self] _ in
                self?.presentBackupMenu(for: slot.id)
            })
        }

        sheet.addAction(UIAlertAction(
            title: L10n.string("remove", fallback: "Remove"),
            style: .destructive
        ) { [weak self] _ in
            guard let self,
                  let idx = self.controller.streams.firstIndex(where: { $0.id == slot.id }) else { return }
            if self.controller.streams.count <= 1 {
                self.exitMultiview(handingOff: nil, animated: true)
            } else {
                self.controller.removeStream(at: idx)
            }
        })

        sheet.addAction(UIAlertAction(title: L10n.string("cancel", fallback: "Cancel"), style: .cancel))
        present(sheet, animated: true)
    }

    private func presentBackupMenu(for slotId: UUID) {
        guard !isExiting,
              presentedViewController == nil,
              let index = controller.streams.firstIndex(where: { $0.id == slotId }) else { return }
        let slot = controller.streams[index]
        let channel = slot.channel
        let sheet = UIAlertController(
            title: channel.name,
            message: L10n.string("iptv_choose_source", fallback: "Select Stream Source"),
            preferredStyle: .actionSheet
        )

        let primaryPrefix = (slot.backupIndex == 0) ? "✓ " : ""
        sheet.addAction(UIAlertAction(
            title: "\(primaryPrefix)\(channel.sourceName) (\(L10n.string("iptv_primary_source", fallback: "Primary")))",
            style: .default
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.replaceSlot(slotId: slotId, with: channel, backupIndex: 0)
            }
        })

        for (bIdx, backup) in channel.backups.enumerated() {
            let optionIndex = bIdx + 1
            let mark = (slot.backupIndex == optionIndex) ? "✓ " : ""
            sheet.addAction(UIAlertAction(
                title: "\(mark)\(backup.sourceName) — \(backup.name)",
                style: .default
            ) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    await self.replaceSlot(slotId: slotId, with: channel, backupIndex: optionIndex)
                }
            })
        }

        sheet.addAction(UIAlertAction(title: L10n.string("cancel", fallback: "Cancel"), style: .cancel))
        present(sheet, animated: true)
    }

    private func takeFullScreen(slotId: UUID) {
        guard !isExiting,
              let tile = tiles[slotId],
              let slot = controller.streams.first(where: { $0.id == slotId }),
              slot.canTakeFullScreen else { return }

        let others: [UIView] = tiles.values.filter { $0 !== tile } + placeholderViews + enteringChrome + [editHint]
        let previousAlphas = others.map { ($0, $0.alpha) }
        view.bringSubviewToFront(tile)

        UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut], animations: {
            tile.transform = .identity
            tile.bounds = CGRect(origin: .zero, size: self.view.bounds.size)
            tile.center = CGPoint(x: self.view.bounds.midX, y: self.view.bounds.midY)
            tile.setShowsCaption(false)
            others.forEach { $0.alpha = 0 }
        }, completion: { _ in
            guard let index = self.controller.streams.firstIndex(where: { $0.id == slotId }),
                  let handoff = self.controller.detachStream(at: index) else {
                self.lastLayoutKey = nil
                self.relayout(animated: true)
                UIView.animate(withDuration: 0.25) {
                    previousAlphas.forEach { $0.0.alpha = $0.1 }
                }
                return
            }
            tile.release()
            self.isExiting = true
            UIApplication.shared.isIdleTimerDisabled = false
            self.editHintFadeWork?.cancel()
            self.blockResetWork?.cancel()
            for remainingTile in self.tiles.values {
                remainingTile.release()
            }
            self.controller.stopAll()
            self.onWatchFullScreenCallback(handoff)
        })
    }

    // MARK: - Add More Shelves

    private func setUpAddMoreCollection() {
        let layout = UICollectionViewCompositionalLayout { _, _ in
            let itemSize = NSCollectionLayoutSize(
                widthDimension: .absolute(Metrics.cardWidth),
                heightDimension: .absolute(Metrics.cardHeight)
            )
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let groupSize = NSCollectionLayoutSize(
                widthDimension: .absolute(Metrics.cardWidth),
                heightDimension: .absolute(Metrics.cardHeight)
            )
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.orthogonalScrollingBehavior = .continuous
            section.interGroupSpacing = 32
            section.contentInsets = NSDirectionalEdgeInsets(
                top: 16,
                leading: Metrics.side,
                bottom: 18,
                trailing: Metrics.side
            )
            return section
        }

        addMoreCollection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        addMoreCollection.backgroundColor = .clear
        addMoreCollection.clipsToBounds = true
        addMoreCollection.showsVerticalScrollIndicator = false
        addMoreCollection.contentInsetAdjustmentBehavior = .never
        addMoreCollection.remembersLastFocusedIndexPath = true
        addMoreCollection.delegate = self
        addMoreCollection.register(
            IPTVMultiviewAddMoreCell.self,
            forCellWithReuseIdentifier: IPTVMultiviewAddMoreCell.reuseID
        )
        addMoreCollection.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(addMoreCollection)

        addMoreDataSource = UICollectionViewDiffableDataSource<String, AddMoreItemID>(
            collectionView: addMoreCollection
        ) { [weak self] collectionView, indexPath, itemID in
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: IPTVMultiviewAddMoreCell.reuseID,
                for: indexPath
            ) as! IPTVMultiviewAddMoreCell
            if let self, let channel = self.addMoreChannelsByKey[itemID] {
                let isFav = IPTVLivePlaybackBridge.shared.favoriteChannelIDs.contains(channel.id)
                let progs = IPTVLivePlaybackBridge.shared.programmes(for: channel)
                let current = IPTVChannelGuideLookup.currentProgramme(in: progs, at: Date())
                cell.configure(channel: channel, currentProgramme: current, isFavorite: isFav)
            }
            return cell
        }
    }

    private func reloadAddMoreShelves() {
        guard addMoreDataSource != nil else { return }
        let activeIDs = controller.activeChannelIDs

        if let focusedView = UIFocusSystem.focusSystem(for: addMoreCollection)?.focusedItem as? UIView,
           focusedView.isDescendant(of: addMoreCollection) {
            addMoreNeedsReload = true
            var snapshot = addMoreDataSource.snapshot()
            let toDelete = snapshot.itemIdentifiers.filter { activeIDs.contains($0.channelID) }
            if !toDelete.isEmpty {
                snapshot.deleteItems(toDelete)
                for key in toDelete {
                    addMoreChannelsByKey.removeValue(forKey: key)
                }
                addMoreDataSource.apply(snapshot, animatingDifferences: false)
            }
            return
        }

        addMoreNeedsReload = false
        let bridge = IPTVLivePlaybackBridge.shared
        let shelves = IPTVMultiviewAddMoreRanker.shelves(
            playing: controller.streams.map(\.channel),
            allChannels: bridge.channels,
            favoriteIDs: bridge.favoriteChannelIDs,
            recentIDs: bridge.recentChannelIDs
        )
        addMoreShelves = shelves

        var channelsMap: [AddMoreItemID: IPTVBaseChannel] = [:]
        var snapshot = NSDiffableDataSourceSnapshot<String, AddMoreItemID>()
        for shelf in shelves {
            snapshot.appendSections([shelf.id])
            let items = shelf.channels.map { channel -> AddMoreItemID in
                let key = AddMoreItemID(shelfID: shelf.id, channelID: channel.id)
                channelsMap[key] = channel
                return key
            }
            snapshot.appendItems(items, toSection: shelf.id)
        }
        addMoreChannelsByKey = channelsMap
        addMoreDataSource.apply(snapshot, animatingDifferences: false)

        activeAddMoreSection = min(activeAddMoreSection, max(shelves.count - 1, 0))
        let fallbackTitle = L10n.string("iptv_multiview_add_more", fallback: "Add More")
        addMoreLabel.text = shelves.indices.contains(activeAddMoreSection)
            ? shelves[activeAddMoreSection].title
            : fallbackTitle
    }

    private func addMoreRowFocused(sectionIndex: Int) {
        guard sectionIndex != activeAddMoreSection,
              addMoreShelves.indices.contains(sectionIndex) else { return }
        let shelf = addMoreShelves[sectionIndex]
        activeAddMoreSection = sectionIndex
        UIView.transition(with: addMoreLabel, duration: 0.2, options: .transitionCrossDissolve) {
            self.addMoreLabel.text = shelf.title
        }
    }

    private func addChannelFromMultiview(_ channel: IPTVBaseChannel) async {
        focusOnAddedChannelID = channel.id
        await controller.addChannel(channel, backupIndex: 0) { targetChannel, backupIdx in
            guard let resolved = await IPTVLivePlaybackBridge.shared.resolve(
                channel: targetChannel,
                backupIndex: backupIdx,
                addonAttempt: 0
            ) else {
                throw IPTVSourceStoreError.invalidSource
            }
            return (resolved.url, resolved.headers)
        }
    }

    private func replaceSlot(slotId: UUID, with channel: IPTVBaseChannel, backupIndex: Int) async {
        guard let index = controller.streams.firstIndex(where: { $0.id == slotId }) else { return }
        await controller.replaceStream(at: index, with: channel, backupIndex: backupIndex) { targetChannel, backupIdx in
            guard let resolved = await IPTVLivePlaybackBridge.shared.resolve(
                channel: targetChannel,
                backupIndex: backupIdx,
                addonAttempt: 0
            ) else {
                throw IPTVSourceStoreError.invalidSource
            }
            return (resolved.url, resolved.headers)
        }
    }
}

extension IPTVMultiviewViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let itemID = addMoreDataSource.itemIdentifier(for: indexPath),
              let channel = addMoreChannelsByKey[itemID] else { return }
        Task { @MainActor [weak self] in
            await self?.addChannelFromMultiview(channel)
        }
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        guard scrollView === addMoreCollection,
              let attrs = addMoreCollection.layoutAttributesForItem(
                  at: IndexPath(item: 0, section: activeAddMoreSection)
              ) else { return }
        targetContentOffset.pointee.y = max(0, attrs.frame.minY - 16)
    }
}

// MARK: - Direction Hint View

private final class IPTVMultiviewDirectionHintView: UIView {
    private let stack = UIStackView()

    override var canBecomeFocused: Bool { true }

    init(pointsUp: Bool, text: String?) {
        super.init(frame: .zero)
        let chevron = UIImageView(image: UIImage(systemName: pointsUp ? "chevron.compact.up" : "chevron.compact.down"))
        chevron.tintColor = UIColor.white.withAlphaComponent(0.8)
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 34, weight: .semibold)

        stack.addArrangedSubview(chevron)
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 2
        if let text {
            let label = UILabel()
            label.text = text
            label.font = .systemFont(ofSize: 24, weight: .medium)
            label.textColor = UIColor.white.withAlphaComponent(0.8)
            stack.insertArrangedSubview(label, at: pointsUp ? 1 : 0)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setGlyphVisible(_ visible: Bool) {
        UIView.animate(withDuration: visible ? 0.2 : 0.6) {
            self.stack.alpha = visible ? 1 : 0
        }
    }
}

// MARK: - Circular Layout Button

private final class IPTVMultiviewLayoutButton: UIView {
    var onPress: (() -> Void)?

    private let backgroundCircle = UIView()
    private let iconView = UIImageView()
    private var isButtonActive = false

    override var canBecomeFocused: Bool { true }

    init(accessibilityLabel: String) {
        super.init(frame: .zero)
        self.accessibilityLabel = accessibilityLabel
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 55),
            heightAnchor.constraint(equalToConstant: 55)
        ])

        backgroundCircle.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        backgroundCircle.layer.cornerRadius = 27.5
        backgroundCircle.layer.cornerCurve = .continuous
        backgroundCircle.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backgroundCircle)

        iconView.tintColor = .white
        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        NSLayoutConstraint.activate([
            backgroundCircle.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundCircle.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundCircle.topAnchor.constraint(equalTo: topAnchor),
            backgroundCircle.bottomAnchor.constraint(equalTo: bottomAnchor),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(pressed))
        tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setIcon(_ image: UIImage?, isActive: Bool) {
        iconView.image = image
        isButtonActive = isActive
        updateAppearance()
    }

    @objc private func pressed() {
        onPress?()
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.updateAppearance()
            self.transform = self.isFocused ? CGAffineTransform(scaleX: 1.15, y: 1.15) : .identity
        }
    }

    private func updateAppearance() {
        if isFocused {
            backgroundCircle.backgroundColor = .white
            iconView.tintColor = .black
        } else if isButtonActive {
            backgroundCircle.backgroundColor = UIColor.white.withAlphaComponent(0.28)
            iconView.tintColor = .white
        } else {
            backgroundCircle.backgroundColor = UIColor.white.withAlphaComponent(0.12)
            iconView.tintColor = UIColor.white.withAlphaComponent(0.85)
        }
    }
}

// MARK: - Live Video Tile View

private final class IPTVMultiviewTileView: UIView {
    let slotId: UUID
    var onSelect: (() -> Void)?
    var onLongPress: (() -> Void)?
    var focusScale: CGFloat = 1.05

    private let surface = AetherPlayerView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let pausedIcon = UIImageView(image: UIImage(systemName: "pause.fill"))
    private let unavailableLabel = UILabel()
    private let speakerIcon = UIImageView(image: UIImage(systemName: "speaker.wave.2.fill"))
    private let captionScrim = CAGradientLayer()
    private let captionLabel = UILabel()
    private weak var boundPlayer: IPTVMultiviewPanePlayer?
    private var releaseBelongsToLongPress = false

    override var canBecomeFocused: Bool { true }

    init(slotId: UUID) {
        self.slotId = slotId
        super.init(frame: .zero)
        backgroundColor = .black
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        layer.masksToBounds = true

        surface.backgroundColor = .clear
        surface.clipsToBounds = true
        surface.frame = bounds
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(surface)

        captionScrim.colors = [
            UIColor.black.withAlphaComponent(0).cgColor,
            UIColor.black.withAlphaComponent(0.75).cgColor
        ]
        layer.addSublayer(captionScrim)

        captionLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        captionLabel.textColor = .white
        captionLabel.lineBreakMode = .byTruncatingTail

        spinner.color = .white
        spinner.hidesWhenStopped = true

        pausedIcon.tintColor = .white
        pausedIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 48, weight: .semibold)
        pausedIcon.isHidden = true

        unavailableLabel.text = L10n.string("iptv_preview_error", fallback: "Channel Unavailable")
        unavailableLabel.font = .systemFont(ofSize: 24, weight: .semibold)
        unavailableLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        unavailableLabel.isHidden = true

        speakerIcon.tintColor = .white
        speakerIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        speakerIcon.layer.shadowColor = UIColor.black.cgColor
        speakerIcon.layer.shadowOpacity = 0.6
        speakerIcon.layer.shadowRadius = 6
        speakerIcon.layer.shadowOffset = .zero
        speakerIcon.isHidden = true

        [captionLabel, spinner, pausedIcon, unavailableLabel, speakerIcon].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }

        NSLayoutConstraint.activate([
            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            captionLabel.trailingAnchor.constraint(lessThanOrEqualTo: speakerIcon.leadingAnchor, constant: -12),
            captionLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            speakerIcon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            speakerIcon.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            pausedIcon.centerXAnchor.constraint(equalTo: centerXAnchor),
            pausedIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            unavailableLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            unavailableLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(selected))
        tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
        longPress.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        longPress.minimumPressDuration = 0.45
        addGestureRecognizer(longPress)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        captionScrim.frame = CGRect(
            x: 0,
            y: bounds.height * 0.58,
            width: bounds.width,
            height: bounds.height * 0.42
        )
        CATransaction.commit()
    }

    func configure(
        slot: IPTVMultiviewStreamSlot,
        player: IPTVMultiviewPanePlayer?,
        currentProgramme: IPTVProgramme?
    ) {
        if boundPlayer !== player {
            boundPlayer?.unbind(surface: surface)
            player?.bind(surface: surface)
            boundPlayer = player
        }

        if let currentProgramme, !currentProgramme.title.isEmpty {
            captionLabel.text = "\(slot.channel.name) · \(currentProgramme.title)"
        } else {
            captionLabel.text = slot.channel.name
        }

        switch slot.playbackState {
        case .loading, .buffering, .failed:
            if slot.isUnavailable {
                spinner.stopAnimating()
            } else {
                spinner.startAnimating()
            }
        case .playing, .paused:
            spinner.stopAnimating()
        }
        pausedIcon.isHidden = (slot.playbackState != .paused)
        unavailableLabel.isHidden = !slot.isUnavailable
        speakerIcon.isHidden = slot.isMuted
    }

    func setShowsCaption(_ shows: Bool) {
        focusScale = shows ? 1.05 : 1.04
        if isFocused {
            transform = CGAffineTransform(scaleX: focusScale, y: focusScale)
        }
        captionLabel.alpha = shows ? 1 : 0
        captionScrim.opacity = shows ? 1 : 0
    }

    func release() {
        boundPlayer?.unbind(surface: surface)
        boundPlayer = nil
    }

    @objc private func selected() {
        if releaseBelongsToLongPress {
            releaseBelongsToLongPress = false
            return
        }
        onSelect?()
    }

    @objc private func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        releaseBelongsToLongPress = true
        onLongPress?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.releaseBelongsToLongPress = false
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = (context.nextFocusedView === self)
        coordinator.addCoordinatedAnimations {
            self.transform = focused
                ? CGAffineTransform(scaleX: self.focusScale, y: self.focusScale)
                : .identity
        }
    }
}

// MARK: - Add More Channel Card Cell

private final class IPTVMultiviewAddMoreCell: UICollectionViewCell {
    static let reuseID = "IPTVMultiviewAddMoreCell"

    private let cardView = UIView()
    private let logoContainer = UIView()
    private let logoImageView = UIImageView()
    private let monogramLabel = UILabel()
    private let favoriteIcon = UIImageView(image: UIImage(systemName: "star.fill"))
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var progressWidthConstraint: NSLayoutConstraint?

    private var currentLogoURL: URL?
    private var logoTask: Task<Void, Never>?

    private static let palette: [UIColor] = [
        UIColor(red: 0.15, green: 0.40, blue: 0.85, alpha: 1),
        UIColor(red: 0.85, green: 0.20, blue: 0.35, alpha: 1),
        UIColor(red: 0.10, green: 0.65, blue: 0.45, alpha: 1),
        UIColor(red: 0.55, green: 0.25, blue: 0.85, alpha: 1),
        UIColor(red: 0.90, green: 0.45, blue: 0.15, alpha: 1),
        UIColor(red: 0.20, green: 0.60, blue: 0.85, alpha: 1)
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear

        cardView.backgroundColor = UIColor.white.withAlphaComponent(0.09)
        cardView.layer.cornerRadius = 16
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 1.5
        cardView.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        cardView.clipsToBounds = true
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        logoContainer.layer.cornerRadius = 10
        logoContainer.layer.cornerCurve = .continuous
        logoContainer.clipsToBounds = true
        logoContainer.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(logoContainer)

        logoImageView.contentMode = .scaleAspectFit
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        logoContainer.addSubview(logoImageView)

        monogramLabel.font = .systemFont(ofSize: 20, weight: .bold)
        monogramLabel.textColor = .white
        monogramLabel.textAlignment = .center
        monogramLabel.translatesAutoresizingMaskIntoConstraints = false
        logoContainer.addSubview(monogramLabel)

        favoriteIcon.tintColor = .systemYellow
        favoriteIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        favoriteIcon.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(favoriteIcon)

        titleLabel.font = .systemFont(ofSize: 21, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(titleLabel)

        subtitleLabel.font = .systemFont(ofSize: 16, weight: .medium)
        subtitleLabel.textColor = UIColor.white.withAlphaComponent(0.72)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(subtitleLabel)

        progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        progressTrack.layer.cornerRadius = 2
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(progressTrack)

        progressFill.backgroundColor = .white
        progressFill.layer.cornerRadius = 2
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)

        let widthConstraint = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor, multiplier: 0.01)
        progressWidthConstraint = widthConstraint

        NSLayoutConstraint.activate([
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            logoContainer.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 18),
            logoContainer.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 18),
            logoContainer.widthAnchor.constraint(equalToConstant: 64),
            logoContainer.heightAnchor.constraint(equalToConstant: 46),

            logoImageView.leadingAnchor.constraint(equalTo: logoContainer.leadingAnchor, constant: 4),
            logoImageView.trailingAnchor.constraint(equalTo: logoContainer.trailingAnchor, constant: -4),
            logoImageView.topAnchor.constraint(equalTo: logoContainer.topAnchor, constant: 4),
            logoImageView.bottomAnchor.constraint(equalTo: logoContainer.bottomAnchor, constant: -4),

            monogramLabel.centerXAnchor.constraint(equalTo: logoContainer.centerXAnchor),
            monogramLabel.centerYAnchor.constraint(equalTo: logoContainer.centerYAnchor),

            favoriteIcon.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -18),
            favoriteIcon.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 20),

            subtitleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 18),
            subtitleLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -18),
            subtitleLabel.bottomAnchor.constraint(equalTo: progressTrack.topAnchor, constant: -10),

            titleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 18),
            titleLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -18),
            titleLabel.bottomAnchor.constraint(equalTo: subtitleLabel.topAnchor, constant: -4),

            progressTrack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 18),
            progressTrack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -18),
            progressTrack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -16),
            progressTrack.heightAnchor.constraint(equalToConstant: 4),

            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            widthConstraint
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        logoTask?.cancel()
        logoTask = nil
        currentLogoURL = nil
        logoImageView.image = nil
    }

    func configure(channel: IPTVBaseChannel, currentProgramme: IPTVProgramme?, isFavorite: Bool) {
        titleLabel.text = channel.name
        favoriteIcon.isHidden = !isFavorite

        let brandColor = Self.palette[abs(channel.brandColorIndex) % Self.palette.count]
        logoContainer.backgroundColor = brandColor.withAlphaComponent(0.32)
        monogramLabel.text = channel.logoText

        if let currentProgramme {
            subtitleLabel.text = currentProgramme.title
            let total = currentProgramme.end.timeIntervalSince(currentProgramme.start)
            let rawProgress = total > 0 ? Date().timeIntervalSince(currentProgramme.start) / total : 0
            let progress = max(0.02, min(1.0, rawProgress))
            updateProgressMultiplier(CGFloat(progress))
            progressTrack.isHidden = false
        } else {
            subtitleLabel.text = channel.group.isEmpty ? channel.sourceName : channel.group
            progressTrack.isHidden = true
        }

        if let url = channel.logoURL {
            if let cached = IPTVLogoImageCache.shared.cachedImage(for: url) {
                logoImageView.image = cached
                monogramLabel.isHidden = true
                logoContainer.backgroundColor = UIColor.white.withAlphaComponent(0.1)
                currentLogoURL = url
            } else if currentLogoURL != url {
                currentLogoURL = url
                logoImageView.image = nil
                monogramLabel.isHidden = false
                logoTask?.cancel()
                logoTask = Task { @MainActor [weak self] in
                    let img = await IPTVLogoImageCache.shared.loadImage(for: url, maxPixelSize: 160)
                    guard !Task.isCancelled, let self, self.currentLogoURL == url else { return }
                    if let img {
                        self.logoImageView.image = img
                        self.monogramLabel.isHidden = true
                        self.logoContainer.backgroundColor = UIColor.white.withAlphaComponent(0.1)
                    }
                }
            }
        } else {
            logoTask?.cancel()
            logoTask = nil
            currentLogoURL = nil
            logoImageView.image = nil
            monogramLabel.isHidden = false
        }
    }

    private func updateProgressMultiplier(_ multiplier: CGFloat) {
        progressWidthConstraint?.isActive = false
        let updated = progressFill.widthAnchor.constraint(
            equalTo: progressTrack.widthAnchor,
            multiplier: max(0.01, min(1.0, multiplier))
        )
        updated.isActive = true
        progressWidthConstraint = updated
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = (context.nextFocusedView === self)
        coordinator.addCoordinatedAnimations {
            self.transform = focused ? CGAffineTransform(scaleX: 1.06, y: 1.06) : .identity
            self.cardView.backgroundColor = focused
                ? UIColor.white.withAlphaComponent(0.20)
                : UIColor.white.withAlphaComponent(0.09)
            self.cardView.layer.borderColor = focused
                ? UIColor.white.cgColor
                : UIColor.white.withAlphaComponent(0.14).cgColor
            self.cardView.layer.borderWidth = focused ? 3 : 1.5
        }
    }
}
