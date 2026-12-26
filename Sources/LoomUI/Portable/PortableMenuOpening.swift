#if LOOM_PORTABLE
import Foundation
import LoomCore

extension LoomView: LoomMenuPointHost {
    func menuSegments(_ e: Element, at point: CGPoint) -> (x: CGFloat, slots: [CGRect])? { (point.x - renderedFrame(e).minX, surface.segmentFrames(of: e)) }

    func tapModifiers(onPress: Bool) -> Value { LoomView.keyModifiers((onPress ? pressTapEvent : activationEvent)?.eventModifiers ?? []) }

    func openContextMenu(_ event: LoomInputEvent, at point: CGPoint) -> Bool {
        updateIfPending()
        menuEvent = event
        defer { menuEvent = nil }
        if let isOpened = surface.opensMenu(at: point) { return isOpened }
        guard let found = deepestElement(at: point, where: \.opensMenu) else { return false }
        if found.style.yieldsToControls, found.isBelowControl(isInteractive: { $0.isInteractive(nativeKinds: self.nativeKinds) }, hit: { self.deepestElement(at: point, where: $0) }) { return false }
        return openMenu(found, event: event)
    }
}
#endif
