import Foundation

public enum LoomTextMenuKind: Equatable {
    case anywhere
    case linksOrSelection

    public static func of(_ element: Element, hasLinks: () -> Bool) -> Self? {
        guard element.kind == .text, !element.style.hidden else { return nil }
        if element.style.onLink != nil { return .anywhere }
        if hasLinks() {
            var parent = element.parent
            while let current = parent {
                if current.style.onLink != nil { return .anywhere }
                parent = current.parent
            }
        }
        return element.style.selectable ? .linksOrSelection : nil
    }
}

public struct LoomTextMenuSelection {
    public let range: NSRange?
    public let text: String
    public let linkText: String?
    public let attributedRange: NSRange?

    public init?(kind: LoomTextMenuKind, string: NSString, selected: NSRange?, hasLink: Bool, linkRange: NSRange?, linkHeader: String?,
                 selectionOnly: Bool, nativeSelection: Bool, word: () -> NSRange?) {
        func inside(_ range: NSRange) -> Bool { range.length > 0 && LoomShownTextSelection.holds(range, length: string.length) }
        if let selected, selected.location != NSNotFound, inside(selected) {
            range = selected
        } else if hasLink {
            range = linkRange
        } else {
            range = kind == .anywhere ? word().flatMap { inside($0) ? $0 : nil } : nil
        }
        if kind == .linksOrSelection, range == nil, !hasLink { return nil }
        let copied = range.flatMap { LoomShownTextSelection.copy(in: string, utf16: $0) }
        if range != nil, copied == nil { return nil }
        text = copied ?? linkHeader ?? (selectionOnly ? "" : string as String)
        linkText = linkRange.flatMap { LoomShownTextSelection.copy(in: string, utf16: $0) } ?? linkHeader
        attributedRange = range ?? (nativeSelection || linkHeader != nil ? nil : NSRange(location: 0, length: string.length))
    }
}
