#if LOOM_PORTABLE
import Foundation
import LoomCore
import LoomNavigation

public extension LoomView {
    var pointerLocked: Bool { surface.holdsPointer }
    var inputCaptureHintShown: Bool { surface.showsInputCaptureHint }
    func hideInputCaptureHint() { surface.hideInputCaptureHint() }

    func routeCapturedPointer(_ event: LoomInputEvent) -> Bool {
        guard pointerLocked else { return false }
        switch LoomPointerLockPolicy.capturedPointerAction(kind: event.eventKind, hasValidTarget: { true }) {
        case .accumulate:
            return true
        case .forwardGesture:
            deliverCapturedGesture(event)
            return true
        case .release, .ignore:
            return false
        }
    }

    func capturesGesture(_ event: LoomInputEvent) -> Bool {
        if pointerLocked { return true }
        let point = convert(event.locationInWindow, from: nil)
        return visibleRect.contains(point) && surface.capturesGesture(event.eventKind, at: point)
    }

    func deliverCapturedGesture(_ event: LoomInputEvent) { surface.deliverGesture(event, at: convert(event.locationInWindow, from: nil)) }

    func routeGameKey(_ event: LoomInputEvent, down: Bool) {
        if down, event.keyCode == LoomPointerLockPolicy.escapeKeyCode { releasePointerLock() }
        let name = LoomPluginHostPlan.keyName(keyCode: event.keyCode, charactersIgnoringModifiers: event.charactersIgnoringModifiers)
        if surface.takesGameKey(name, down: down, isRepeat: event.isARepeat) { return }
        if down {
            _ = handle("key", [.string(name), LoomView.keyModifiers(event.eventModifiers), .bool(event.isARepeat)])
        } else {
            _ = handle("keyUp", [.string(name)])
        }
    }
}
#endif
