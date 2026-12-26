import Foundation
import LoomCore

public struct HostedText {
    struct Piece {
        let span: Span
        let ink: Ink?
        let x: Double
        let baseline: Double
    }

    enum Step {
        case fill(CGRect, Ink)
        case letters(Piece)
    }

    typealias Tile = (picture: FlightPicture, frame: CGRect)
    typealias Tiles = (_ visible: CGRect, _ scale: Double, _ ink: Ink, _ selection: () -> [CGRect]) -> [Tile]?

    struct Placed: SelectableText {
        let hosted: HostedText
        let origin: CGPoint
        let view: CGSize

        var text: String { hosted.text }
        var area: CGRect { CGRect(origin: origin, size: hosted.size) }
        private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - origin.x, y: p.y - origin.y) }
        func covers(_ p: CGPoint) -> Bool { hosted.character(local(p)).isInside }
        func extends(to p: CGPoint) -> Bool { area.contains(p) ? covers(p) : p.x < area.maxX }
        func offset(_ p: CGPoint, under: Bool) -> Int {
            let found = hosted.character(local(p))
            return text.bytes(NSRange(location: 0, length: under ? found.under : found.nearest))?.upperBound ?? 0
        }

        func selectionRects(_ range: Range<Int>) -> [CGRect] { hosted.frames(text.units(range)).map { $0.offsetBy(dx: origin.x, dy: origin.y) } }
        func span(of link: Mark) -> Range<Int> { link.start..<link.end }
    }

    struct Action {
        let id: String
        let payload: Value
        let cursor: String
        let label: () -> String
        let isArea: Bool
        let frames: [CGRect]
    }

    func action(at p: CGPoint) -> (index: Int, frame: CGRect)? {
        LoomTextActionRules.firstHit(in: actions, isArea: \.isArea) { _, action in action.frames.first { $0.contains(p) } }
    }

    func hit(_ index: Int, in e: Element, frame: CGRect) -> LoomTextActionHit {
        let action = actions[index], origin = origin(in: e)
        return LoomTextActionHit(element: e, index: index, id: action.id, payload: action.payload, cursor: action.cursor, frame: frame.offsetBy(dx: origin.x, dy: origin.y))
    }

    let generation: UInt64
    let text: String
    let character: (CGPoint) -> (nearest: Int, under: Int, isInside: Bool)
    let frames: (NSRange) -> [CGRect]
    let size: CGSize
    let bounds: CGRect
    let baseline: CGFloat?
    let lines: Int
    let steps: [Step]
    let tiles: (() -> Tiles)?
    let links: [(text: String, target: String, range: Range<Int>, frames: [CGRect])]
    let actions: [Action]
    let spoilers: [CGRect]
    let spoilerInk: Ink?
    let reveal: (() -> Void)?
    let emoji: [InlineEmoji.Item]
    let emojiInk: Ink?

    static func origin(of size: CGSize, _ e: Element, in inner: CGRect) -> CGPoint {
        let room = max(0, inner.width - size.width)
        let lead = e.style.textAlign == .center ? room / 2 : e.style.textAlign == .end ? room : 0
        return CGPoint(x: inner.minX + lead.rounded(), y: inner.minY + max(0, ((inner.height - size.height) / 2).rounded()))
    }

    func origin(in e: Element) -> CGPoint {
        let s = e.style
        return Self.origin(of: size, e, in: CGRect(x: s.padding.leading, y: s.padding.top, width: e.frame.width - s.padding.horizontal,
                                                   height: e.frame.height - s.padding.top - s.padding.bottom))
    }

    func marks(at point: CGPoint, slop: CGFloat) -> [Mark] {
        func holds(_ rect: CGRect) -> Bool { rect.insetBy(dx: 0, dy: -slop).contains(point) }
        return links.filter { $0.frames.contains(where: holds) }.map { Mark(start: $0.range.lowerBound, end: $0.range.upperBound, link: $0.target) }
            + (spoilers.contains(where: holds) ? [Mark(start: 0, end: 0, spoiler: true, shown: 0)] : [])
    }
}

extension HostedText {
    func draw(on c: Canvas, at origin: CGPoint, type: Typesetter, current: Ink) {
        for step in steps {
            switch step {
            case let .fill(rect, ink): c.fill(rect.offsetBy(dx: origin.x, dy: origin.y), ink)
            case let .letters(piece):
                var span = piece.span
                span.ink = piece.ink ?? current
                let block = type.block(Typesetter.Key(spans: [span], width: .infinity, limit: 1))
                c.struckText(block, x: Double(origin.x) + piece.x, y: Double(origin.y) + piece.baseline - (block.baselines.first ?? 0), width: Double(block.size.width), align: .start, tint: nil)
            }
        }
    }
}

extension Painter {
    func draw(_ text: HostedText, _ e: Element, _ look: Look, _ c: Canvas, at origin: CGPoint, _ visible: Area) {
        let ink = palette.ink(e.effectiveForeground, "text")
        draw(text, at: origin, ink: ink, c, tiles: tiles(of: text, e, look, at: origin, ink: ink, c, visible))
    }

    private func tiles(of text: HostedText, _ e: Element, _ look: Look, at origin: CGPoint, ink: Ink, _ c: Canvas, _ visible: Area) -> [HostedText.Tile]? {
        if look.tiles?.generation != text.generation { look.tiles = text.tiles.map { (text.generation, $0()) } }
        guard let draw = look.tiles?.draw, let back = c.t.inverse else { return nil }
        var place = origin
        if c.t.isStraight {
            let corner = c.t.apply(origin)
            place = back.apply(CGPoint(x: (corner.x * c.scale).rounded() / c.scale, y: (corner.y * c.scale).rounded() / c.scale))
        }
        let tiles = draw(back.bounds(visible.rect).offsetBy(dx: -place.x, dy: -place.y), c.scale, ink) {
            selection.map { $0.element === e ? text.frames(text.text.units($0.range)) : [] } ?? []
        }
        return tiles?.map { ($0.picture, $0.frame.offsetBy(dx: place.x, dy: place.y)) }
    }

    func drawEmoji(of text: HostedText.Placed, _ e: Element, _ c: Canvas) {
        let items = text.hosted.emoji
        for (item, picture) in zip(items, emoji(items, of: e, at: text.origin, tint: text.hosted.emojiInk)) where !item.spoiler {
            draw(picture, named: item.id, of: e, c, item.rect.offsetBy(dx: text.origin.x, dy: text.origin.y))
        }
    }

    func draw(_ text: HostedText, at origin: CGPoint, ink base: Ink, _ c: Canvas, tiles: [HostedText.Tile]? = nil) {
        if let tiles {
            for tile in tiles { _ = c.image(recorded(tile.picture.id), tile.frame, picture: tile.frame, Radii(), time: 0, tint: nil) }
        } else {
            text.draw(on: c, at: origin, type: type, current: base)
        }
        cover(text.spoilers.map { $0.offsetBy(dx: origin.x, dy: origin.y) }, c, text.spoilerInk ?? base)
    }
}

#if LOOM_PORTABLE
@_spi(LoomDesktop) import LoomUI

final class LabelShaper: LoomTextShaper {
    private let shaper = HostTextShaper()
    private let backgroundShaper = HostTextShaper()
    private let backgroundLock = NSLock()
    private let palette: Palette

    init(_ palette: Palette) { self.palette = palette }

    func clusters(of text: String, style: LoomClusterStyle) -> [LoomGlyphCluster] {
        func shaped(by shaper: HostTextShaper) -> [LoomGlyphCluster] {
            shaper.clusters(of: text, style: shaper.style(palette.face(FontSpec(style.font)), italic: style.font.isItalic, kern: Double(style.kern)))
        }
        return Thread.isMainThread ? shaped(by: shaper) : backgroundLock.withLock { shaped(by: backgroundShaper) }
    }

    func lineBreaks(in text: String) -> [Int]? { shaper.lineBreaks(in: text) }

    func mask(of text: String, font: LoomFont, scale: CGFloat, x: CGFloat) -> LoomTextMask? {
        let face = palette.face(FontSpec(font))
        guard (0.5...8).contains(scale), face.size == Double(font.pointSize) else { return nil }
        return shaper.mask(of: text, face, italic: font.isItalic, scale: Float(scale), x: Float(x))
    }
}

extension HostedText {
    init(_ layout: LoomHostTextLayout, generation: UInt64, palette: Palette) {
        self.generation = generation
        let string = layout.string as String
        text = string
        character = layout.character
        frames = layout.frames
        size = layout.size
        baseline = layout.origins.first?.y
        lines = layout.lines.count
        bounds = layout.drawnBounds
        steps = layout.steps.flatMap { step -> [Step] in
            switch step {
            case let .fill(rect, color): return Ink(color).map { [.fill(rect, $0)] } ?? []
            case let .letters(pieces):
                return pieces.map { piece in
                    var span = Span(text: piece.text, face: palette.face(FontSpec(piece.style.font)), kern: Double(piece.style.kern))
                    if piece.style.font.isItalic { span.flags |= 1 }
                    if piece.style.underline { span.flags |= 2 }
                    if piece.style.strikethrough { span.flags |= 4 }
                    return .letters(Piece(span: span, ink: piece.style.color.flatMap(Ink.init), x: Double(piece.frame.minX), baseline: Double(piece.baseline)))
                }
            }
        }
        tiles = !layout.needsTiles ? nil : {
            let tiles = LoomHostTextTiles(layout) { FlightPicture($0) }
            return { visible, scale, ink, selection in
                tiles.tiles(in: visible, scale: CGFloat(scale), color: .loomSRGB(red: ink.r, green: ink.g, blue: ink.b, alpha: ink.a), selection: selection)
            }
        }
        links = layout.links.compactMap { link in
            guard let range = string.bytes(link.range) else { return nil }
            return (layout.string.substring(with: link.range), link.target, range, layout.frames(of: link.range))
        }
        actions = layout.actions.map { action in
            let (isArea, frames): (Bool, [CGRect])
            switch action.area {
            case let .rect(frame): (isArea, frames) = (true, [frame])
            case let .range(range): (isArea, frames) = (false, layout.frames(of: range))
            }
            return Action(id: action.id, payload: action.payload, cursor: action.cursor, label: { [text = layout.string] in action.spokenLabel(in: text) }, isArea: isArea, frames: frames)
        }
        spoilers = layout.spoilers.map(\.rect)
        spoilerInk = layout.spoilerColor.flatMap(Ink.init)
        reveal = layout.onSpoilerReveal
        emoji = layout.emojiRects
        emojiInk = layout.inlineMediaTint.flatMap(Ink.init)
    }
}
#endif
