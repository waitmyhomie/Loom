import Foundation

package protocol LoomTextHitHost: AnyObject {
    var runtime: LoomRuntime { get }
    func hit(_ e: Element, _ p: CGPoint, _ match: (Element) -> Bool) -> (Element, CGPoint)?
}

package extension LoomTextHitHost {
    private func occludedHit(at point: CGPoint, matching match: (Element) -> Bool) -> (found: (Element, CGPoint)?, isOccluded: Bool) {
        guard runtime.trust == .app, let id = runtime.document.meta["textInteractionOccluder"]?.asString, !id.isEmpty else { return (hit(runtime.root, point, match), false) }
        let found = hit(runtime.root, point) { $0.style.id == id || match($0) }
        return found.map { match($0.0) } == false ? (nil, true) : (found, false)
    }

    func hitTextInteraction(at point: CGPoint, matching match: (Element) -> Bool, whenOccluded fallback: ((Element) -> Bool)? = nil) -> (Element, CGPoint)? {
        let (found, isOccluded) = occludedHit(at: point, matching: match)
        return isOccluded ? fallback.flatMap { hit(runtime.root, point, $0) } : found
    }

    func isTextInteractionOccluded(at point: CGPoint, matching match: (Element) -> Bool) -> Bool { occludedHit(at: point, matching: match).isOccluded }

    func markedText(at point: CGPoint) -> (Element, CGPoint)? { hitTextInteraction(at: point, matching: { $0.kind == .text && !$0.style.disabled && $0.style.hasMarkup }) }
}
