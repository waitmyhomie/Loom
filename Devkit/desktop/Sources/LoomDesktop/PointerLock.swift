import CLoomHost
import Foundation
import LoomCore

struct PointerCapture {
    static let system = PointerCapture(lock: loom_pointer_lock, isLocked: loom_pointer_locked, move: {
        let move = loom_pointer_move()
        return CGSize(width: Double(move.dx), height: Double(move.dy))
    }, unlock: loom_pointer_unlock)

    var lock: () -> Bool
    var isLocked: () -> Bool
    var move: () -> CGSize
    var unlock: () -> Void
}

final class PointerLock {
    static var capture = PointerCapture.system
    static var hint: String? = "Press Esc to exit"
    static var scale = 1.0
    private(set) static var current: PointerLock?

    static var active: PointerLock? {
        guard let look = current, look.window === Desktop.window else { return nil }
        if look.isValid { return look }
        look.release()
        return nil
    }

    private let window = Desktop.window
    private weak var screen: Screen?
    private weak var root: Screen?
    private weak var element: Element?
    private let place: CGPoint
    private let startedAt: Double
    private var spot: CGPoint?
    private var awaitsRelease = true
    private var travel = LoomPointerLockPolicy.Travel()

    private init(_ element: Element, on screen: Screen, at place: CGPoint, time: Double) {
        (self.element, self.screen, self.place, startedAt) = (element, screen, place, time)
        root = Array(sequence(first: screen, next: \.parent)).last
    }

    static func begin(_ element: Element, on screen: Screen, at place: CGPoint, time: Double) -> Bool {
        guard capture.lock() else { return false }
        let look = PointerLock(element, on: screen, at: place, time: time)
        current = look
        look.report(locked: true)
        return true
    }

    private var target: (Screen, Element)? {
        guard let screen, let element, element.style.onLook != nil, screen.shows(element) else { return nil }
        return (screen, element)
    }

    private var isValid: Bool {
        guard Self.capture.isLocked(), let root, Desktop.screen === root, !root.showsMenu, !root.editing, let element = target?.1 else { return false }
        return !element.style.disabled
    }

    private func report(locked: Bool) {
        guard let (screen, element) = target else { return }
        screen.look(element, travel.take().arguments(locked: locked, scale: Self.scale))
    }

    private func collect() -> Bool {
        let move = Self.capture.move()
        travel.add(move.width, move.height)
        return Self.capture.isLocked()
    }

    func release() {
        guard Self.current === self else { return }
        Self.current = nil
        if Self.capture.isLocked() { _ = collect() }
        Self.capture.unlock()
        report(locked: false)
        loom_host_redraw()
    }

    static func frame(scale: Double) {
        guard current == nil || current?.window === Desktop.window else { return }
        Self.scale = scale
        guard let look = active else { return }
        guard look.collect() else { return look.release() }
        if !look.travel.isEmpty { look.report(locked: true) }
    }

    func route(_ kind: UInt32, _ p: CGPoint, button: UInt32) -> CGPoint? {
        switch kind {
        case 0:
            if !collect() || !travel.isEmpty { loom_host_redraw() }
            return nil
        case 1:
            if LoomPointerLockPolicy.shouldReleaseOnMonitor(kind: button == 1 ? .secondaryDown : .primaryDown, keyCode: 0, hasCommand: false, hasControl: false, sameWindow: true) { release() }
            return spot
        case 2:
            guard awaitsRelease else { return spot }
            (awaitsRelease, spot) = (false, spot ?? p)
            return nil
        default: return nil
        }
    }

    static func end(in window: HostWindow) {
        guard let current, current.window === window else { return }
        current.release()
    }

    static func end() { current?.release() }

    static func end(on screen: Screen) {
        guard let current, current.screen === screen else { return }
        current.release()
    }

    func start(at p: CGPoint) { spot = spot ?? p }

    func scroll(dx: Double, dy: Double, precise: Bool) { screen?.scrollAction(at: place, dx: dx, dy: dy, precise: precise) }

    func pinch(by magnification: Double, _ phase: Screen.Pinch) { screen?.pinch(place, by: magnification, phase) }

    static func takesKey(_ name: String, modifiers: UInt32) -> Bool {
        guard let look = active else { return false }
        let key = name == "escape" ? LoomPointerLockPolicy.escapeKeyCode : 0
        guard LoomPointerLockPolicy.shouldReleaseOnMonitor(kind: .keyDown, keyCode: key, hasCommand: modifiers & 8 != 0, hasControl: false, sameWindow: true) else { return false }
        let root = look.root
        look.release()
        guard name == "escape" else { return false }
        if Desktop.stage?.offersKey(name, modifiers: modifiers) != true { _ = root?.takes(name, modifiers: modifiers) }
        return true
    }

    static func holds(_ screen: Screen) -> Bool { current?.screen === screen }

    static func shownHint(on screen: Screen, at time: Double) -> (text: String, elapsed: Double)? {
        let look = current.flatMap { $0.screen === screen ? $0 : nil }
        guard let start = look?.startedAt ?? screen.captureHintStart, let hint = screen.inputCaptureHint ?? (look == nil ? nil : hint), !hint.isEmpty else { return nil }
        let elapsed = time - start
        return elapsed <= LoomCaptureHintPlan.fadeIn || LoomCaptureHintPlan.opacity(after: elapsed) > 0 ? (hint, elapsed) : nil
    }

    static func paintHint(on screen: Screen, _ canvas: Canvas, at time: Double) -> Double? {
        guard let (hint, elapsed) = shownHint(on: screen, at: time) else { return nil }
        let opacity = LoomCaptureHintPlan.opacity(after: elapsed), end = LoomCaptureHintPlan.visibleDuration
        screen.painter.paint(hint: hint, opacity: opacity, in: screen.size, on: canvas)
        return opacity < 1 || elapsed >= end ? 1.0 / 60 : end - elapsed
    }
}

extension Screen {
    func startsLook(at p: CGPoint, modifiers: UInt32) -> Bool {
        guard LoomPointerLockPolicy.canBeginLock(
            lookHandlers: runtime.lookHandlers, alreadyLocked: PointerLock.current != nil, kind: .primaryDown, hasCaptureHint: PointerLock.hint?.isEmpty == false,
            hasDisallowedModifier: modifiers & 14 != 0, sameWindow: true, isKeyWindow: true, appActive: painter.isActive(), hasModal: false,
            playbackActive: true, visible: true, containsPoint: CGRect(origin: .zero, size: size).contains(p)
        ), let e = hit(p, { $0.style.onLook != nil && !$0.style.disabled })?.element,
              !e.isBelowControl(isInteractive: Self.interactive, hit: { hit(p, $0)?.element }) else { return false }
        return PointerLock.begin(e, on: self, at: p, time: clock.now)
    }

    func shows(_ e: Element) -> Bool {
        guard fieldIsVisible(e) else { return false }
        guard let parent else { return true }
        return parent.nested.values.contains { $0 === self } && hostElement.map(parent.shows) == true
    }

    func look(_ e: Element, _ arguments: [Value]) {
        guard let action = e.style.onLook else { return }
        painter.followsPointer = true
        runtime.perform(action: action, on: e, arguments: arguments)
        loom_host_redraw()
    }
}

extension Painter {
    func paint(hint text: String, opacity: Double, in size: CGSize, on canvas: Canvas) {
        var face = palette.face(.init())
        (face.size, face.weight) = (12, 500)
        let block = type.block(Typesetter.Key(spans: [Span(text: text, face: face, ink: palette.ink(.token("background"), "background"))], width: Double(max(40, size.width - 40)), limit: 1))
        let plan = LoomCaptureHintPlan(text: block.size, width: size.width, top: 0), canvas = canvas.opaque(opacity)
        canvas.fill(plan.frame, Radii(Double(plan.frame.height / 2)), palette.ink(.token("text"), "text").opaque(0.86))
        canvas.text(block, x: Double(plan.frame.minX + plan.label.minX), y: Double(plan.frame.minY + plan.label.minY), width: Double(plan.label.width), align: .start)
    }
}
