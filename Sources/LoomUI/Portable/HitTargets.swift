import Foundation
import LoomCore

extension Element {
    func isInteractive(nativeKinds: @autoclosure () -> Set<NodeKind>) -> Bool {
        guard isInteractive else { return false }
        switch kind {
        case .toggle: return style.binding != nil || style.onTap != nil || !nativeKinds().contains(.toggle)
        case .stepSlider, .segments: return !nativeKinds().contains(kind)
        default: return true
        }
    }
}
