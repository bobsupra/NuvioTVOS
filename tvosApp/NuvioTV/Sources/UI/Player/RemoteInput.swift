import SwiftUI
import UIKit

/// Window-level Siri Remote trackpad capture. Uses a `UIPanGestureRecognizer`
/// restricted to `.indirect` touches so the focus engine does not swallow pans.
/// Active only while the player needs it (bare video / scrubbing).
struct RemoteTouchCatcher: UIViewRepresentable {
    let allowsSimultaneousTap: () -> Bool
    let isActive: () -> Bool
    let onBegan: () -> Void
    let onMoved: (CGFloat, CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void
    var onPressBegan: (UIPress.PressType) -> Void = { _ in }
    var onPressEnded: (UIPress.PressType) -> Void = { _ in }
    var onResetPresses: () -> Void = {}

    func makeUIView(context: Context) -> TouchHostView {
        let view = TouchHostView()
        view.configure(
            allowsSimultaneousTap: allowsSimultaneousTap,
            isActive: isActive,
            onBegan: onBegan,
            onMoved: onMoved,
            onEnded: onEnded,
            onPressBegan: onPressBegan,
            onPressEnded: onPressEnded,
            onResetPresses: onResetPresses
        )
        return view
    }

    func updateUIView(_ uiView: TouchHostView, context: Context) {
        uiView.configure(
            allowsSimultaneousTap: allowsSimultaneousTap,
            isActive: isActive,
            onBegan: onBegan,
            onMoved: onMoved,
            onEnded: onEnded,
            onPressBegan: onPressBegan,
            onPressEnded: onPressEnded,
            onResetPresses: onResetPresses
        )
    }

    static func dismantleUIView(_ uiView: TouchHostView, coordinator: ()) {
        uiView.removeRecognizers()
    }
}

final class TouchHostView: UIView, UIGestureRecognizerDelegate {
    private var pan: UIPanGestureRecognizer?
    private var pressObserver: RemoteTouchPressObserverRecognizer?
    private weak var attachedWindow: UIWindow?
    private var didBeginPan = false

    private var allowsSimultaneousTap: () -> Bool = { false }
    private var isActive: () -> Bool = { false }
    private var onBegan: () -> Void = {}
    private var onMoved: (CGFloat, CGFloat) -> Void = { _, _ in }
    private var onEnded: (CGFloat, CGFloat) -> Void = { _, _ in }
    private var onPressBegan: (UIPress.PressType) -> Void = { _ in }
    private var onPressEnded: (UIPress.PressType) -> Void = { _ in }
    private var onResetPresses: () -> Void = {}

    func configure(
        allowsSimultaneousTap: @escaping () -> Bool,
        isActive: @escaping () -> Bool,
        onBegan: @escaping () -> Void,
        onMoved: @escaping (CGFloat, CGFloat) -> Void,
        onEnded: @escaping (CGFloat, CGFloat) -> Void,
        onPressBegan: @escaping (UIPress.PressType) -> Void = { _ in },
        onPressEnded: @escaping (UIPress.PressType) -> Void = { _ in },
        onResetPresses: @escaping () -> Void = {}
    ) {
        self.allowsSimultaneousTap = allowsSimultaneousTap
        self.isActive = isActive
        self.onBegan = onBegan
        self.onMoved = onMoved
        self.onEnded = onEnded
        self.onPressBegan = onPressBegan
        self.onPressEnded = onPressEnded
        self.onResetPresses = onResetPresses
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        removeRecognizers()
        guard let window else { return }
        let p = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        p.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        p.cancelsTouchesInView = false
        p.delegate = self
        window.addGestureRecognizer(p)
        pan = p

        let observer = RemoteTouchPressObserverRecognizer(target: nil, action: nil)
        observer.onPressBegan = { [weak self] pressType in self?.onPressBegan(pressType) }
        observer.onPressEnded = { [weak self] pressType in self?.onPressEnded(pressType) }
        window.addGestureRecognizer(observer)
        pressObserver = observer

        attachedWindow = window
    }

    func removeRecognizers() {
        didBeginPan = false
        onResetPresses()
        if let attachedWindow, let pan {
            attachedWindow.removeGestureRecognizer(pan)
        }
        if let attachedWindow, let pressObserver {
            attachedWindow.removeGestureRecognizer(pressObserver)
        }
        pan = nil
        pressObserver = nil
        attachedWindow = nil
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: g.view)
        switch g.state {
        case .began:
            guard isActive() else { return }
            didBeginPan = true
            onBegan()
        case .changed:
            guard isActive(), didBeginPan else { return }
            onMoved(t.x, t.y)
        case .ended, .cancelled, .failed:
            guard didBeginPan else { return }
            didBeginPan = false
            onEnded(t.x, t.y)
        default: break
        }
    }

    func gestureRecognizer(
        _ g: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        if g === pressObserver || other === pressObserver {
            return true
        }
        if other is UILongPressGestureRecognizer {
            return false
        }
        if other is UITapGestureRecognizer {
            return allowsSimultaneousTap()
        }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        g === pan && isActive()
    }
}

/// Passive press observer so physical remote clicks (`upArrow`, `select`, etc.)
/// never get misinterpreted by `TouchHostView` as a horizontal scrub pan.
private final class RemoteTouchPressObserverRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onPressBegan: ((UIPress.PressType) -> Void)?
    var onPressEnded: ((UIPress.PressType) -> Void)?
    private var activePressCount = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = []
        let pressTypes: [UIPress.PressType] = [.select, .upArrow, .downArrow, .leftArrow, .rightArrow, .playPause, .menu]
        allowedPressTypes = pressTypes.map { NSNumber(value: $0.rawValue) }
        delegate = self
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        activePressCount += presses.count
        presses.forEach {
            if $0.type == .playPause {
                transportTrace("source=passivePress phase=began pressTimestamp=\($0.timestamp) activePressCount=\(activePressCount)")
            }
            onPressBegan?($0.type)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        activePressCount -= presses.count
        presses.forEach {
            if $0.type == .playPause {
                transportTrace("source=passivePress phase=\($0.phase == .cancelled ? "cancelled" : "ended") pressTimestamp=\($0.timestamp) activePressCount=\(activePressCount)")
            }
            onPressEnded?($0.type)
        }
        failWhenIdle()
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        pressesEnded(presses, with: event)
    }

    private func failWhenIdle() {
        if activePressCount <= 0 {
            activePressCount = 0
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        activePressCount = 0
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
