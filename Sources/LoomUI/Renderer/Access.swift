import CLoomHost
import Foundation
import LoomCore

public struct Access {
    public enum Role: UInt32 {
        case group, button, checkBox, radioButton, text, link, image, slider, progress, meter, field, area, search, secret, radioGroup, row, menuItem, tabGroup, tab, toggle, scrollBar

        init(_ state: LoomSpokenContent.State) {
            switch state {
            case .checkBox: self = .checkBox
            case .radioButton: self = .radioButton
            case .toggle: self = .toggle
            }
        }

        init(_ role: LoomAccessibilityRole) {
            switch role {
            case .button: self = .button
            case .checkBox: self = .checkBox
            case .radioButton: self = .radioButton
            case .staticText: self = .text
            case .link: self = .link
            case .image: self = .image
            case .slider: self = .slider
            case .levelIndicator: self = .meter
            case .progressIndicator: self = .progress
            case .group: self = .group
            case .row: self = .row
            case .menuItem: self = .menuItem
            case .tabGroup: self = .tabGroup
            case .textField: self = .field
            case .radioGroup: self = .radioGroup
            }
        }

        init?(named name: String) {
            if let state = LoomSpokenContent.State(role: name) {
                self.init(state)
            } else if let role = LoomAccessibilityRole(named: name) {
                self.init(role)
            } else {
                return nil
            }
        }

        var holdsState: Bool { self == .checkBox || self == .radioButton || self == .toggle }
    }

    public enum Action: UInt32 { case press, menu, increment, decrement, focus, edit, reveal, named, select }

    struct Allowed: OptionSet {
        let rawValue: UInt32
        static let press = Allowed(rawValue: 1 << 5), menu = Allowed(rawValue: 1 << 6), adjust = Allowed(rawValue: 1 << 7)
        static let focus = Allowed(rawValue: 1 << 9), edit = Allowed(rawValue: 1 << 11), reveal = Allowed(rawValue: 1 << 12), select = Allowed(rawValue: 1 << 13)
    }

    public struct Node {
        let element: Element
        weak var screen: Screen?
        var part: UInt32 = 0
        public var role: Role
        var frame = CGRect.zero
        public var label = ""
        public var value = ""
        public var help = ""
        public var enabled = true
        var focused = false
        var on: Bool?
        var selected: Bool?
        var range: (value: Double, low: Double, high: Double)?
        var text: FieldSpeech?
        var speaks = false
        var allowed: Allowed = []
        var actions = LoomAccessibilityActions()
        var names: [String] { actions.names }
        public var link: String?
        var textAction: LoomTextActionHit?
        var panel: AnyObject?
        var owner: AnyObject?
        var hostedID: UInt64?
        var marksHost = false
        var act: ((Action, Double) -> Void)?
        var jump = 0.0
        var horizontal = false

        var id: UInt64 { hostedID ?? UInt64(UInt(bitPattern: ObjectIdentifier(owner ?? panel ?? element))) }

        func waiting(_ loading: String) -> Node {
            var node = self
            if on == nil, range == nil, element.isInteractive, !Field.takes(element), !value.hasSuffix(loading) { node.value += value.isEmpty ? loading : ", " + loading }
            node.enabled = false
            node.allowed = []
            node.actions = LoomAccessibilityActions()
            return node
        }

        var flags: UInt32 {
            var flags = allowed.rawValue
            if !enabled { flags |= 1 }
            if let on { flags |= on ? 6 : 2 }
            if let selected { flags |= selected ? 24 : 8 }
            if range != nil { flags |= 1 << 8 }
            if focused { flags |= 1 << 10 }
            if speaks { flags |= 1 << 14 }
            if horizontal { flags |= 1 << 16 }
            if role == .secret || Field.secret(element) { flags |= 1 << 15 }
            return flags
        }

        func send() {
            loom_access_node(id, part, LoomAccessNode(x: Float(frame.minX), y: Float(frame.minY), w: Float(frame.width), h: Float(frame.height), role: role.rawValue, flags: flags,
                                                      value: range?.value ?? 0, low: range?.low ?? 0, high: range?.high ?? 0, jump: jump), Self.clean(label), Self.clean(value), Self.clean(help))
            for name in names { loom_access_action(Self.clean(name)) }
            text?.send()
        }

        private static func clean(_ text: String) -> String {
            text.utf8.contains(0) ? text.replacingOccurrences(of: "\0", with: "") : text
        }
    }

    static let scrollPart = UInt32.max, actionPart: UInt32 = 1 << 31

    let screen: Screen
    let type: Typesetter
    let field: Field?
    let timeEntry: TimeEntry?
    var focus: Element?
    let texts: FieldTexts
    let strings: [String: String]
    public var readsSensitive = false
    public var hidesText = false
    var leavesOut: (Element) -> Bool = { _ in false }
    let place: (Element) -> Affine
    let embedded: (Element) -> Screen?
    private let parsed = Parsed()

    private final class Parsed {
        var element: Element?
        var text: LoomAccessibilityText?
    }

    func nodes(_ root: Element, in area: CGRect? = nil) -> [Node] {
        var found: [Node] = []
        visit(root, in: area ?? bounds(root), &found)
        prefix(&found)
        return found
    }

    static func joinHosts(_ nodes: inout [Node]) {
        func belongs(_ node: Node, to screen: Screen) -> Bool { node.screen.map { sequence(first: $0, next: \.parent).contains { $0 === screen } } == true }
        var screens: [Screen] = []
        for case let screen? in nodes.lazy.map(\.screen) where screens.last !== screen { screens.append(screen) }
        for child in screens.reversed() {
            guard let host = child.accessHost().screen, host !== child, nodes.contains(where: { belongs($0, to: host) }) else { continue }
            let own = nodes.filter { belongs($0, to: child) }
            nodes.removeAll { belongs($0, to: child) }
            nodes.insert(contentsOf: own, at: (nodes.lastIndex { belongs($0, to: host) } ?? nodes.count - 1) + 1)
        }
    }

    private static func clips(_ e: Element) -> Bool { e.kind.isScroll || e.style.clip }

    private func bounds(_ e: Element) -> CGRect { place(e).bounds(CGRect(origin: .zero, size: e.layerFrame.size)) }

    private func cut(_ node: inout Node, to area: CGRect) {
        let isSegmentItem = node.element.kind == .segments && node.role == .radioButton
        node.frame = LoomAccessibilityRole.clippedFrame(node.frame, visible: node.frame.intersection(area), clipped: !isSegmentItem && !node.element.style.accessibilityUnclippedFrame,
                                                        includesOffscreen: isSegmentItem, trusted: screen.runtime.trust == .app)
    }

    private func visit(_ e: Element, in area: CGRect, _ found: inout [Node], inheritedMenu: Bool? = nil) {
        let s = e.style
        if s.hidden || LoomAccessibilityRole.isWithheld(s.accessibilityRole, readsSensitive: readsSensitive) || leavesOut(e) { return }
        let start = found.count
        let menu = (inheritedMenu ?? (e.parent?.menuOwner != nil)) || e.opensMenu
        defer {
            if s.busy {
                let loading = strings["VoiceOver.Common.Loading"] ?? "Loading"
                for i in start..<found.count { found[i] = found[i].waiting(loading) }
            }
        }
        let inside = Self.clips(e) ? area.intersection(bounds(e)) : area
        func add(_ node: inout Node) {
            cut(&node, to: area)
            found.append(node)
        }
        func add(_ nodes: [Node]) { for var node in nodes { add(&node) } }
        if let inner = embedded(e) { return found.append(contentsOf: inner.accessNodes(readsSensitive: readsSensitive, in: area.intersection(bounds(e)), isEmbedded: true)) }
        if hidesText, Field.takes(e) || [.text, .segments, .timePicker, .codeField, .tokenField].contains(e.kind) { return add(secret(e)) }
        if e.kind == .segments { return add(segments(e)) }
        if e.kind == .timePicker { return add(timeFields(e)) }
        if e.kind == .codeField { return add(codeCells(e)) }
        if e.kind == .tokenField { add(tokens(e)) }
        if e.isScrollArea, s.accessibilityRole.isEmpty { add([scrolling(e)]) }
        if let role = shownRole(e) {
            var node = describe(e, role)
            let text = styledText(e)
            node.frame = e.kind == .tokenField ? shown(type.tokens(e).input, in: e) : bounds(e)
            node.selected = s.accessibilitySelected
            node.focused = field?.element === e
            node.link = e.singleLink(in: text)
            node.allowed.formUnion(allowed(e, link: node.link != nil, menu: menu))
            node.text = [.field, .area, .search].contains(node.role) ? fieldText(e) : nil
            if node.text != nil, !s.disabled { node.allowed.insert(.select) }
            node.actions = LoomAccessibilityActions(for: e, moves: screen.rowMoves(e), charts: screen.chartSteps(e))
            if hidesText { (node.value, node.range) = ("", nil) }
            add(&node)
            if e.kind == .text, !s.spans.isNull { add(textActions(e)) }
            if node.link == nil, text?.links.isEmpty == false { add(links(e)) }
            guard LoomAccessibilityRole.exposesNestedChildren(named: s.accessibilityRole) else {
                guard let focus, LoomFocusTraversal.speaks(focus, inside: e, readsSensitive: readsSensitive) else { return }
                let first = found.count
                let around = sequence(first: focus, next: \.parent).dropFirst().prefix { $0 !== e }.filter(Self.clips)
                visit(focus, in: around.reduce(inside) { $0.intersection(bounds($1)) }, &found)
                for i in first..<found.count { found[i].label = LoomSpokenView.inheritedLabel(found[i].label, isButton: found[i].role == .button, from: node.label) }
                return
            }
        }
        if e.isPager {
            let pages = e.layoutChildren
            if !pages.isEmpty { visit(pages[e.selectedPage], in: inside, &found, inheritedMenu: menu) }
            return
        }
        for c in e.children where e.hostsChosenAlternative(c) { visit(c, in: inside, &found, inheritedMenu: menu) }
    }

    private func scrolling(_ e: Element) -> Node {
        let s = e.style
        var node = Node(element: e, screen: screen, part: Self.scrollPart, role: .scrollBar, frame: bounds(e), label: s.accessibilityLabel, help: s.accessibilityHelp, enabled: !s.disabled, allowed: [.reveal, .adjust, .edit])
        node.range = (e.scrolledPercent, 0, 100)
        node.jump = e.pagePercent
        node.horizontal = e.kind == .hscroll
        return node
    }

    private func secret(_ e: Element) -> [Node] {
        guard e.kind != .text || role(of: e) != nil else { return [] }
        let s = e.style
        return [Node(element: e, screen: screen, role: .secret, frame: bounds(e), label: s.accessibilityLabel.isEmpty ? s.placeholder : s.accessibilityLabel, help: s.accessibilityHelp, enabled: !s.disabled,
                     focused: field?.element === e, allowed: allowed(e).subtracting(.edit))]
    }

    private func allowed(_ e: Element, link: Bool = false, menu: Bool? = nil) -> Allowed {
        let s = e.style
        var allowed: Allowed = [.reveal]
        let fieldEntry = Field.takes(e)
        if !s.disabled && (fieldEntry ? e.opensMenu : menu ?? (e.menuOwner != nil)) { allowed.insert(.menu) }
        if e.kind == .searchField, !s.disabled, field?.element !== e { allowed.insert(.press) }
        if fieldEntry { return s.disabled ? allowed : allowed.union(Field.secret(e) ? .focus : [.focus, .edit]) }
        let pressable = Screen.interactive(e) && (![.chart, .chartPreview, .chartLegend].contains(e.kind) || s.onTap != nil)
        let offered = e.takesAccessibilityActions(interactive: pressable, trust: screen.runtime.trust, link: link, hasAdjustables: hasAdjustables)
        if offered.press { allowed.insert(.press) }
        if offered.adjust { allowed.insert(.adjust) }
        if offered.edit { allowed.insert(.edit) }
        return allowed
    }

    private func shownRole(_ e: Element) -> Role? {
        let s = e.style
        if let role = Role(named: s.accessibilityRole) { return role }
        switch e.kind {
        case .text:
            let held: LoomAccessibilityRole? = e !== focus ? nil : pressAction(for: e) != nil ? .button : e.singleLink(in: styledText(e)) == nil ? .staticText : .link
            guard let role = role(of: e) ?? held, role == .button || role == .slider || !text(of: e).isEmpty else { return nil }
            return role == .group ? .text : Role(role)
        case .toggle: return .toggle
        case .image where s.checkmark.isEmpty && s.onTap != nil: return .button
        case .textField: return Field.secret(e) ? .secret : Field.multiline(e) ? .area : .field
        case .searchField: return .search
        case .tokenField: return Field.secret(e) ? .secret : .field
        case .keyEntry, .codeField: return .field
        default: return role(of: e).map(Role.init)
        }
    }

    private func describe(_ e: Element, _ role: Role) -> Node {
        let s = e.style
        var node = Node(element: e, screen: screen, role: role, label: s.accessibilityLabel, help: s.accessibilityHelp, enabled: !s.disabled)
        if e.kind == .keyEntry {
            if s.accessibilityValue != .null, !s.accessibilityValue.text.isEmpty { node.help = s.accessibilityValue.text }
            node.value = s.text
            return node
        }
        let spoken = spoken(e, role: self.role(of: e) ?? .group)
        if let state = spoken.state { node.role = Role(state) }
        (node.label, node.value, node.on, node.help) = (spoken.label, spoken.value ?? "", spoken.isOn, spoken.help)
        node.range = spoken.numericRange(for: e, step: screen.shownStep(e))
        if node.role == .text, !node.value.isEmpty { (node.label, node.value) = (spoken.foldedTextLabel, "") }
        return node
    }

    private func segments(_ e: Element) -> [Node] {
        let s = e.style, pose = place(e), frames = screen.segmentFrames(of: e), actions = allowed(e).intersection([.press, .menu, .reveal])
        let segment = LoomSegmentAccessibility(of: e)
        let buttons = zip(segment.items, frames).enumerated().map { index, item in
            Node(element: e, screen: screen, part: UInt32(index), role: .radioButton, frame: pose.bounds(item.1), label: item.0.title, help: s.accessibilityHelp, enabled: !s.disabled,
                 on: item.0.isSelected, allowed: actions)
        }
        guard let label = segment.groupLabel else { return buttons }
        return [Node(element: e, screen: screen, part: UInt32(segment.items.count), role: .radioGroup, frame: pose.bounds(CGRect(origin: .zero, size: e.layerFrame.size)), label: label,
                     value: segment.groupValue, help: s.accessibilityHelp, enabled: !s.disabled, allowed: .reveal)] + buttons
    }

    private func textActions(_ e: Element) -> [Node] {
        screen.textActions(of: e).map { label, hit in
            Node(element: e, screen: screen, part: Self.actionPart + UInt32(hit.index), role: .link, frame: place(e).bounds(hit.frame), label: label,
                 enabled: !e.style.disabled, allowed: e.style.disabled ? .reveal : [.press, .menu, .reveal], textAction: hit)
        }
    }

    private func links(_ e: Element) -> [Node] {
        let pose = place(e), actions = allowed(e, link: true).intersection([.press, .reveal])
        return type.links(e).enumerated().map { index, link in
            Node(element: e, screen: screen, part: UInt32(index + 1), role: .link, frame: pose.bounds(link.frame), label: link.text,
                 enabled: !e.style.disabled, allowed: actions, link: link.target)
        }
    }

    private func prefix(_ nodes: inout [Node]) {
        let controls = nodes.indices.filter { ![.text, .link, .group].contains(nodes[$0].role) && nodes[$0].part == 0 }
        let headings = LoomSpokenHeadings.find(for: controls, isText: { nodes[$0].role == .text && nodes[$0].screen === nodes[$0 + 1].screen }, label: { nodes[$0].label }, text: { nodes[$0].label })
        for (index, heading) in headings { nodes[index].label = LoomSpokenView.prefixed(nodes[index].label, with: heading) }
    }
}

extension Access: LoomAccessibilityReader {
    public var hasAdjustables: Bool { screen.runtime.hasAdjustables }
    public func pressAction(for e: Element) -> Int32? { (screen.runtime.trust == .app ? e.style.onAccessibilityPress : nil) ?? e.style.onTap }
    public func isReadable(_ e: Element) -> Bool { embedded(e) != nil || shownRole(e) != nil }
    public func offersTextActions(_ e: Element) -> Bool { type.hosted(e)?.actions.isEmpty == false && LoomTextActionRules.handler(of: e) != nil }
    public func secretText(_ e: Element) -> String? { type.secret(e.style) }
    public func readsParts(of e: Element) -> Bool { !LoomAccessibilityRole.exposesNestedChildren(named: e.style.accessibilityRole) }
    public func shownChoice(_ e: Element) -> Bool { screen.painter.toggleChoice(e) ?? (e.style.value != 0) }
    public func shownStep(_ e: Element, count _: Int) -> Int { screen.shownStep(e) }
    public func shownChart(_ e: Element) -> ChartAccessibility { ChartAccessibility(e) }
    public func fieldValue(_ e: Element) -> String? { Field.secret(e) ? nil : field?.element === e ? field?.edit.text ?? "" : texts.text(e) }

    public func styledText(_ e: Element) -> LoomAccessibilityText? {
        if let hosted = type.hosted(e) { return (hosted.text as NSString, hosted.links.map { (hosted.text.units($0.range), $0.target) }) }
        guard e.kind == .text, !e.style.markdown.isEmpty || !e.style.spans.isNull else { return nil }
        if parsed.element !== e {
            let rich = e.textRuns
            let headers = rich.rich.runs.filter(\.opensHeader).compactMap { run in run.quote?.link.map { (range: NSRange(location: NSNotFound, length: 0), target: $0) } }
            parsed.element = e
            parsed.text = (rich.string as NSString, rich.rich.links + headers)
        }
        return parsed.text
    }
}

extension Screen {
    func describe(at time: Double) -> Double? {
        let window = RenderWindows.current
        guard loom_access_active() else {
            window.announcements.clear()
            return nil
        }
        let said = window.announcements.nodes(at: time, on: self)
        let busy = busyNodes(at: time), nodes = accessNodes() + busy.nodes + said.nodes
        described = Dictionary(nodes.map { (Described(id: $0.id, part: $0.part), $0) }, uniquingKeysWith: { first, _ in first })
        for node in nodes { node.send() }
        return [busy.next, said.next].compactMap { $0 }.min().map { max(0, $0 - time) }
    }

    public func perform(_ id: UInt64, part: UInt32, action: UInt32, value: Double, text: String) {
        guard let action = Access.Action(rawValue: action), let node = described[Described(id: id, part: part)], let owner = node.screen else { return }
        if node.panel == nil, action == .focus || action == .edit && node.range == nil || action == .select || action == .press && Field.takes(node.element) {
            guard owner.hasKeyboard() else { return }
            release(except: owner)
        }
        owner.perform(node, action, value: value, text: text)
    }
}
