import Foundation
import LoomCore

extension Screen {
    func textActions(of e: Element) -> [(label: String, hit: LoomTextActionHit)] {
        guard let hosted = type.hosted(e), LoomTextActionRules.handler(of: e) != nil else { return [] }
        return hosted.actions.indices.compactMap { index in
            let label = hosted.actions[index].label(), frame = hosted.actions[index].frames.reduce(CGRect.null) { $0.union($1) }
            return label.isEmpty || frame.isNull ? nil : (label, hosted.hit(index, in: e, frame: frame))
        }
    }

    func textActionHit(at p: CGPoint) -> LoomTextActionHit? {
        guard runtime.document.uses(.onTextAction), let (e, local) = hitTextInteraction(at: p, matching: { Self.enabledText($0) && type.hosted($0)?.actions.isEmpty == false }), let hosted = type.hosted(e), LoomTextActionRules.handler(of: e) != nil else { return nil }
        let origin = hosted.origin(in: e)
        return hosted.action(at: CGPoint(x: local.x - origin.x, y: local.y - origin.y)).map { hosted.hit($0.index, in: e, frame: $0.frame) }
    }

    func perform(_ action: Access.Action, on hit: LoomTextActionHit, of e: Element) {
        guard let now = textActions(of: e).first(where: { $0.hit.isSame(as: hit) })?.hit else { return }
        if action == .reveal { return reveal(e, now.frame) }
        guard action == .press || action == .menu, !e.style.disabled, hostShows(e) else { return }
        menuPoint = layer(e).apply(CGPoint(x: now.frame.midX, y: now.frame.midY))
        now.perform(action == .press ? "tap" : "menu", in: runtime, directInput: action == .press)
    }

    func hoverTextAction(at p: CGPoint?) {
        guard let change = LoomTextActionRules.hoverTransition(from: hoveredTextAction, to: p.flatMap(textActionHit), isSame: { $0.isSame(as: $1) }) else { return }
        hoveredTextAction = change.enter
        if let old = change.exit { old.perform("exit", in: runtime) }
        if let now = change.enter { now.perform("enter", in: runtime) }
    }
}
