#if LOOM_PORTABLE
import Foundation
import LoomCore
import LoomNavigation

private extension SimpleLayer {
    var transitionEnd: Double? { [runs?.transitionEnd, keyframes?.transitionEnd, (self as? LoomViewLayer)?.press?.transitionEnd].compactMap { $0 }.max() }

    func dropUnattendedMotion() {
        for key in runs?.unattendedKeys ?? [] { runs?.remove(key) }
        if keyframes?.isUnattended == true { removeKeyframes() }
        for layer in sublayers ?? [] { layer.dropUnattendedMotion() }
    }
}

private extension LoomHostView {
    var ownLayer: SimpleLayer? { (self as? LoomLayerView)?.hosted ?? backing as? LoomViewLayer }
}

public extension LoomHostView {
    func transitionEnd(from now: TimeInterval) -> TimeInterval {
        sequence(first: self) { $0.superview }.flatMap { [$0.transitionEnd, $0.ownLayer?.transitionEnd] }.compactMap { $0 }.reduce(now, max)
    }

    func dropAppearAnimations() {
        dropUnattendedMotion()
        ownLayer?.dropUnattendedMotion()
        for view in subviews { view.dropAppearAnimations() }
    }
}

public extension LoomView {
    func protectFromCapture(element id: String, _ isProtected: Bool) {
        guard let element = element(id: id) else { return }
        runtime.protectFromCapture(element, isProtected)
    }
}
#endif
