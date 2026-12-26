#if LOOM_PORTABLE
import Foundation
import LoomCore
import LoomUI

extension Screen: LoomSurfaceControls {
    public var controls: LoomSurfaceControls? { self }

    public func pinShift(_ element: Element) -> CGFloat {
        var shift: CGFloat = 0
        var row = element
        while let loop = row.parent {
            if let pin = PinnedRow.holding(row, in: loop) { shift += pin.dy }
            row = loop
        }
        return shift
    }

    public func openMenu(of element: Element, at local: CGPoint?) -> Bool {
        guard let target = element.menuOwner,
              let action = target.style.onMenu else { return false }
        let point = window(element).apply(local ?? CGPoint(x: element.frame.width / 2, y: element.frame.height / 2))
        showMenu(target, action, inside(point, of: target) ?? .zero, point)
        return true
    }

    public func focus(on element: Element) { focusControl(element) }

    public func press(_ key: String) -> Bool {
        guard let chord = LoomKeyChord(key) else { return false }
        let name = HostKeystroke.key(chord.key)
        var mask: UInt32 = 0
        if chord.modifiers.contains(.shift) { mask |= 1 }
        if chord.modifiers.contains(.control) { mask |= 2 | 16 }
        if chord.modifiers.contains(.option) { mask |= 4 }
        if chord.modifiers.contains(.command) { mask |= 8 }
        if !takesShortcut(name, modifiers: mask), editing || !takes(name, modifiers: mask) {
            self.key(name, modifiers: mask)
        }
        return true
    }

    public func type(_ text: String, intoSecretField element: Element) -> Bool {
        focusControl(element)
        guard editing else { return false }
        type(text)
        return true
    }

    public func select(_ index: Int, in element: Element) -> Bool {
        guard !element.style.disabled, !isBusy(element) else { return false }
        pick(element, index)
        return true
    }

    public func move(_ element: Element, to index: Int) -> String? {
        guard !isBusy(element) else { return "it is busy" }
        guard let (loop, row) = element.reorderableRow else { return "neither it nor a row around it is in a loop with .onMove { … }" }
        guard let from = loop.reorderIndex(of: row) else { return "its row is not realised; scroll(…) to it first" }
        guard let range = loop.movableRange(around: from) else { return "its row cannot move (.moveDisabled)" }
        guard range.contains(index) else { return "index \(index) is outside \(range.lowerBound)…\(range.upperBound), where its row can move" }
        if index == from { return nil }
        guard runtime.moveRow(loop, from: from, to: index) else { return "the loop refused the move" }
        if let hostingView { hostingView.updateNow() } else { relayout() }
        runtime.performMove(loop, from: from, to: index)
        return nil
    }
}
#endif
