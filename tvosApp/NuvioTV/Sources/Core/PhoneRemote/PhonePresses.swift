import SwiftUI
import UIKit

/// Presses the remote's buttons from the phone. A press goes to the same gesture recognizers and
/// views as one of the remote: tvOS moves the focus itself, and every screen's Back, Play and
/// arrows work without knowing about the phone.
@MainActor
enum PhonePresses {
    nonisolated static let tap = 0.03
    nonisolated static let hold = 0.9

    private static var last: Task<Void, Never>?
    private static var waiting = 0

    static func press(_ type: UIPress.PressType, for duration: Double = tap) {
        // Rather a press less than a focus that runs on after the finger is gone.
        guard waiting < 4 else { return }
        waiting += 1
        let before = last
        last = Task {
            await before?.value
            await send(type, for: duration)
            // The recognizers start anew only after the press before has ended.
            try? await Task.sleep(for: .milliseconds(25))
            waiting -= 1
        }
    }

    static var window: UIWindow? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    private static func responders() -> [UIResponder] {
        guard let window else { return [] }
        var environment: UIFocusEnvironment? = UIFocusSystem.focusSystem(for: window)?.focusedItem
        while let current = environment, !(current is UIResponder) { environment = current.parentFocusEnvironment }
        // Nothing has the focus while the player loads: then the page in front gets the press.
        let front = window.rootViewController.flatMap { sequence(first: $0, next: \.presentedViewController).suffix(1).first?.viewIfLoaded }
        return Array(sequence(first: (environment as? UIResponder) ?? front ?? window, next: \.next))
    }

    private static func send(_ type: UIPress.PressType, for duration: Double) async {
        let responders = responders()
        guard let first = responders.first else { return }
        let press = PhonePress(type, on: first), presses: Set<UIPress> = [press], event = PhonePressesEvent(presses)
        let recognizers = responders.compactMap { ($0 as? UIView)?.gestureRecognizers }.flatMap { $0 }.filter {
            (duration > 0.5 || !Self.waitsForHold($0)) && $0.isEnabled && $0.state == .possible && $0.allowedPressTypes.contains(NSNumber(value: type.rawValue))
                && $0.delegate?.gestureRecognizer?($0, shouldReceive: press) != false
        }
        // Back goes to a view only when Nuvio's own view waits for it: at the end of the chain it closes the app.
        let target = type == .menu ? responders.first { ($0 is UIView || $0 is UIViewController) && handlesPresses($0) } : first

        for recognizer in recognizers { recognizer.pressesBegan(presses, with: event) }
        if type != .menu { target?.pressesBegan(presses, with: event) }
        try? await Task.sleep(for: .seconds(duration))
        press.now = .ended
        var isTaken = false
        for recognizer in recognizers {
            // tvOS' own on the window throw when a press they let go of ends.
            if recognizer.view is UIWindow, recognizer.state == .possible, String(describing: Swift.type(of: recognizer)).hasPrefix("_UI") { continue }
            recognizer.pressesEnded(presses, with: event)
            if !(recognizer.view is UIWindow), recognizer.cancelsTouchesInView, [.began, .changed, .ended].contains(recognizer.state) { isTaken = true }
        }
        if type == .menu {
            guard !isTaken else { return }
            target?.pressesBegan(presses, with: event)
            target?.pressesEnded(presses, with: event)
            return
        }
        // A press goes on from a view to the ones around it. What was pressed may have taken its view
        // away meanwhile: those around would hold the press for good, and open a menu for it.
        let ends = [first] + zip(responders, responders.dropFirst()).filter { $0.next !== $1 }.map(\.1)
        for responder in ends { isTaken ? responder.pressesCancelled(presses, with: event) : responder.pressesEnded(presses, with: event) }
    }

    /// tvOS' own for context menus, which don't notice the end of a short press and open the menu for it.
    private static func waitsForHold(_ recognizer: UIGestureRecognizer) -> Bool {
        ["_UISimplePressGestureRecognizer", "_UIRelationshipGestureRecognizer"].contains(String(describing: type(of: recognizer)))
    }

    /// Whether the view's class in Nuvio itself has a say in presses.
    private static func handlesPresses(_ responder: UIResponder) -> Bool {
        guard let method = class_getInstanceMethod(type(of: responder), #selector(UIResponder.pressesEnded(_:with:))) else { return false }
        var info = Dl_info()
        guard dladdr(unsafeBitCast(method_getImplementation(method), to: UnsafeRawPointer.self), &info) != 0, let path = info.dli_fname else { return false }
        return String(cString: path).hasPrefix(Bundle.main.bundlePath) && !String(cString: path).contains("/Frameworks/")
    }
}

private final class PhonePress: UIPress {
    private let kind: UIPress.PressType
    private weak var target: UIResponder?
    var now = UIPress.Phase.began

    init(_ kind: UIPress.PressType, on target: UIResponder) {
        self.kind = kind
        self.target = target
        super.init()
    }

    override var type: UIPress.PressType { kind }
    override var phase: UIPress.Phase { now }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
    override var force: CGFloat { now == .began ? 1 : 0 }
    override var responder: UIResponder? { target }
    override var window: UIWindow? { (target as? UIView)?.window }
    override var gestureRecognizers: [UIGestureRecognizer]? { [] }
    override var key: UIKey? { nil }
}

private final class PhonePressesEvent: UIPressesEvent {
    private let presses: Set<UIPress>

    init(_ presses: Set<UIPress>) {
        self.presses = presses
        super.init()
    }

    override var allPresses: Set<UIPress> { presses }
    override func presses(for gesture: UIGestureRecognizer) -> Set<UIPress> { presses }
    override var type: UIEvent.EventType { .presses }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

// MARK: - The arrow

/// The arrow of Nuvio's own browser over every screen, moved from the phone. What is under its tip
/// gets an outline, and the focus only with a tap: rows slide to the focused card, which would then
/// run away from the arrow.
@MainActor
final class PhonePointer {
    static let shared = PhonePointer()
    private static let reach: CGFloat = 60

    private let arrow = AddonSetupPointerView()
    private let outline = UIView()
    private var point = CGPoint(x: 960, y: 540)
    private var aimed: (item: UIFocusItem, frame: CGRect)?
    private var lastAim = Date.distantPast
    private var lastPush = Date.distantPast
    private var aiming: Task<Void, Never>?
    private var hiding: Task<Void, Never>?

    private init() {
        outline.layer.borderColor = UIColor.white.cgColor
        outline.layer.borderWidth = 5
        outline.layer.cornerRadius = 14
        outline.layer.cornerCurve = .continuous
        outline.alpha = 0
    }

    func move(by x: Double, _ y: Double) {
        guard let overlay = PhoneOverlay.shared.window else { return }
        let size = overlay.bounds.size, wanted = CGPoint(x: point.x + x, y: point.y + y)
        point = CGPoint(x: min(max(wanted.x, 0), size.width - 6), y: min(max(wanted.y, 0), size.height - 6))
        if arrow.superview == nil {
            arrow.alpha = 0
            overlay.addSubview(outline)
            overlay.addSubview(arrow)
        }
        if arrow.alpha == 0 {
            arrow.center = point
            UIView.animate(withDuration: 0.12) { self.arrow.alpha = 1 }
        } else {
            UIView.animate(withDuration: 0.05, delay: 0, options: [.curveLinear, .beginFromCurrentState]) { self.arrow.center = self.point }
        }
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { hide() }
        }
        // Pushing against an edge goes on past it, so rows and pages scroll.
        let edge: UIPress.PressType? = wanted.x > size.width ? .rightArrow : wanted.x < 0 ? .leftArrow : wanted.y > size.height ? .downArrow : wanted.y < 0 ? .upArrow : nil
        if let edge {
            guard -lastPush.timeIntervalSinceNow > 0.35 else { return }
            lastPush = Date()
            // The row the arrow is in, not the one that has the focus.
            if edge == .rightArrow || edge == .leftArrow, let window = PhonePresses.window {
                let focused = (UIFocusSystem.focusSystem(for: window)?.focusedItem).flatMap { frame(of: $0, in: window) }
                if let aimed = aimed ?? item(in: window), let focused, !(focused.minY...focused.maxY).contains(point.y) { focus(aimed.item, in: window) }
            }
            PhonePresses.press(edge)
            aim(after: 0.4)
        } else {
            aim(after: -lastAim.timeIntervalSinceNow > 0.08 ? 0 : 0.08)
        }
    }

    func click() {
        guard let window = PhonePresses.window else { return }
        aimed = item(in: window)
        if arrow.alpha > 0, let aimed { focus(aimed.item, in: window) }
        // Beside everything it is a press all the same: over a video it brings up the controls.
        PhonePresses.press(.select)
        aim(after: 0.6)
    }

    func hide() {
        hiding?.cancel()
        aiming?.cancel()
        aimed = nil
        guard arrow.alpha > 0 else { return }
        UIView.animate(withDuration: 0.25) {
            self.arrow.alpha = 0
            self.outline.alpha = 0
        }
    }

    private func aim(after seconds: Double) {
        aiming?.cancel()
        guard seconds > 0 else { aim(); return }
        if seconds > 0.1 { outline.alpha = 0 }
        aiming = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled, arrow.alpha > 0 { aim() }
        }
    }

    private func aim() {
        guard let window = PhonePresses.window else { return }
        lastAim = Date()
        aimed = item(in: window)
        guard let aimed else { outline.alpha = 0; return }
        let frame = aimed.frame.insetBy(dx: -4, dy: -4)
        outline.layer.cornerRadius = min(16, frame.height / 2)
        guard outline.alpha > 0 else {
            outline.frame = frame
            outline.alpha = 1
            return
        }
        UIView.animate(withDuration: 0.08, delay: 0, options: [.curveLinear, .beginFromCurrentState]) { self.outline.frame = frame }
    }

    private func frame(of item: UIFocusItem, in window: UIWindow) -> CGRect? {
        var parent = item.parentFocusEnvironment
        while let current = parent {
            if let container = current.focusItemContainer { return container.coordinateSpace.convert(item.frame, to: window) }
            parent = current.parentFocusEnvironment
        }
        return nil
    }

    /// The item under the tip, or the nearest one within reach, so a gap between two is no dead spot.
    private func item(in window: UIWindow) -> (item: UIFocusItem, frame: CGRect)? {
        guard let container = window.focusItemContainer else { return nil }
        let around = CGRect(origin: point, size: .zero).insetBy(dx: -Self.reach, dy: -Self.reach)
        var best: (item: UIFocusItem, frame: CGRect, distance: CGFloat, area: CGFloat)?
        for (item, frame) in items(in: container, around: around, of: window, depth: 0) {
            // Only the part that shows: rows go on beyond their edges.
            var seen = frame.intersection(window.bounds)
            var parent: UIFocusEnvironment? = item
            while let current = parent {
                if let scroll = current as? UIScrollView { seen = seen.intersection(scroll.convert(scroll.bounds, to: nil)) }
                parent = current.parentFocusEnvironment
            }
            guard !seen.isEmpty else { continue }
            let distance = hypot(max(seen.minX - point.x, 0, point.x - seen.maxX), max(seen.minY - point.y, 0, point.y - seen.maxY))
            let area = seen.width * seen.height
            guard distance < Self.reach else { continue }
            if best == nil || distance < best!.distance || (distance == best!.distance && area < best!.area) { best = (item, seen, distance, area) }
        }
        return best.map { ($0.item, $0.frame) }
    }

    private func items(in container: UIFocusItemContainer, around rect: CGRect, of window: UIWindow, depth: Int) -> [(UIFocusItem, CGRect)] {
        guard depth < 40 else { return [] }
        let space = container.coordinateSpace
        return container.focusItems(in: space.convert(rect, from: window)).flatMap { item -> [(UIFocusItem, CGRect)] in
            let own = item.canBecomeFocused ? [(item, space.convert(item.frame, to: window))] : []
            return own + (item.focusItemContainer.map { items(in: $0, around: rect, of: window, depth: depth + 1) } ?? [])
        }
    }

    private func focus(_ item: UIFocusItem, in window: UIWindow) {
        guard let system = UIFocusSystem.focusSystem(for: window), system.focusedItem !== item else { return }
        // tvOS grants a focus asked for by the window, and refuses one an item asks for itself.
        if !(window is PhoneFocusWindow) {
            guard type(of: window) == UIWindow.self else { return }
            object_setClass(window, PhoneFocusWindow.self)
        }
        PhoneFocusWindow.target = item
        system.requestFocusUpdate(to: window)
        system.updateFocusIfNeeded()
        PhoneFocusWindow.target = nil
    }
}

private final class PhoneFocusWindow: UIWindow {
    static weak var target: UIFocusItem?
    override var preferredFocusEnvironments: [UIFocusEnvironment] { Self.target.map { [$0] } ?? super.preferredFocusEnvironments }
}
