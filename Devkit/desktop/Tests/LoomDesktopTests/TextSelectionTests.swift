import CLoomHost
@testable import LoomDesktop
@testable import LoomRenderer
@testable import LoomUI
import LoomCore
import XCTest

final class TextSelectionTests: DesktopTextTestCase {
    private func piece(_ text: String, _ offset: Int, _ unit: TextSelection.Unit) -> String {
        String(decoding: Array(text.utf8)[TextSelection.span(text, offset, unit)], as: UTF8.self)
    }

    func testUnitsKeepWholeCharacters() {
        XCTAssertEqual(piece("Héllo wörld_1!", 2, .word), "Héllo")
        XCTAssertEqual(piece("Héllo wörld_1!", 8, .word), "wörld_1")
        XCTAssertEqual(piece("Héllo wörld_1!", 15, .word), "!")
        XCTAssertEqual(piece("a 👩‍👧 b", 5, .word), "👩‍👧")
        XCTAssertEqual(piece("one\ntwo three\nfour", 6, .paragraph), "two three")
        XCTAssertEqual(piece("one\ntwo", 0, .whole), "one\ntwo")
        XCTAssertEqual(TextSelection.span("é", 1, .character), 0..<0)
        for unit in [TextSelection.Unit.character, .word, .paragraph, .whole] { XCTAssertEqual(TextSelection.span("", 4, unit), 0..<0) }
    }

    func testSharedParagraphAndCopyBoundaries() {
        let text = "one\r\n🙂 two\n"
        XCTAssertEqual(TextSelection.part(text, TextSelection.span(text, 1, .paragraph)), "one\r")
        XCTAssertEqual(TextSelection.span(text, 4, .paragraph), 5..<5)
        XCTAssertEqual(TextSelection.part(text, TextSelection.span(text, 6, .word)), "🙂")
        XCTAssertEqual(TextSelection.part(text, TextSelection.span(text, 10, .paragraph)), "🙂 two")
        XCTAssertEqual(TextSelection.span(text, text.utf8.count, .paragraph), text.utf8.count..<text.utf8.count)
        XCTAssertEqual(TextSelection.span("don't", 3, .word), 0..<5)
        XCTAssertEqual(TextSelection.span("word", 4, .word), 4..<4)
        XCTAssertEqual(TextSelection.part(text, 6..<9), "")
        XCTAssertEqual(TextSelection.part(text, 0..<Int.max), "")
    }

    func testADoubleClickSelectsTheWordUnderThePointerInBothDirections() throws {
        func selectable(_ text: String) throws -> Screen {
            try open("Text(\"\(text)\").selectable().frame(width: 400, height: 100)", size: CGSize(width: 400, height: 100))
        }
        for words in [["one", "two", "three"], ["שלום", "עולם", "טוב"], ["שלום", "abc", "עולם"], ["one", "שלום", "two"]] {
            let screen = try selectable(words.joined(separator: " "))
            let placed = screen.type.placed(screen.runtime.root)
            var byte = 0
            for word in words {
                for letter in word {
                    let rect = try XCTUnwrap(placed.rects(byte..<byte + letter.utf8.count).first)
                    byte += letter.utf8.count
                    for part in [0.1, 0.4, 0.6, 0.9] {
                        let p = CGPoint(x: rect.minX + rect.width * part, y: rect.midY)
                        screen.click(p, clicks: 2)
                        XCTAssertEqual(screen.selectedText, word, "\(letter) at \(part)")
                    }
                }
                byte += 1
            }
        }
        for (line, away) in [("one two", 40.0), ("שלום עולם", -40.0)] {
            let screen = try selectable(line + "\\nthree")
            let placed = screen.type.placed(screen.runtime.root), whole = try XCTUnwrap(placed.rects(0..<line.utf8.count).first)
            let start = CGPoint(x: away > 0 ? whole.minX + 4 : whole.maxX - 4, y: whole.midY), end = CGPoint(x: (away > 0 ? whole.maxX : whole.minX) + away, y: whole.midY)
            screen.down(start, button: 0, clicks: 2, modifiers: 0)
            screen.move(end, held: true)
            XCTAssertEqual(screen.selectedText, line)
            screen.up(end, button: 0, clicks: 2, modifiers: 0)
        }
    }

    func testAShiftPressNeverLosesTheSelection() throws {
        let size = CGSize(width: 300, height: 160)
        let screen = try open("""
        VStack(alignment: .leading, spacing: 0) {
            Text("one two three\\nfour").selectable().id("first").frame(height: 60)
            Text("a rather long second line").selectable().id("second").frame(height: 40)
            Rect().frame(width: 300, height: 60).onTap { emit("tap") }
        }.frame(width: 300, height: 160, alignment: .topLeading)
        """, size: size)
        func press(_ p: CGPoint, clicks: Int = 1, modifiers: UInt32 = 0) {
            screen.click(p, clicks: clicks, modifiers: modifiers)
            screen.frame(size, scale: 1, time: 0)
        }
        func place(_ id: String, _ range: Range<Int>) throws -> CGRect {
            let e = try element(screen, id)
            return screen.window(e).bounds(try XCTUnwrap(screen.type.placed(e).rects(range).first))
        }
        let word = try place("first", 0..<3), later = try place("first", 8..<13), short = try place("first", 14..<18), other = try place("second", 0..<25)
        func select() {
            press(CGPoint(x: word.midX, y: word.midY), clicks: 2)
            XCTAssertEqual(screen.selectedText, "one")
        }
        for clear in [CGPoint(x: other.maxX - 2, y: other.midY), CGPoint(x: 290, y: 150), CGPoint(x: short.maxX + 6, y: short.midY)] {
            select()
            press(clear, modifiers: 1)
            XCTAssertEqual(screen.selectedText, "one", "\(clear)")
        }
        XCTAssertEqual(events, ["tap"])
        select()
        press(CGPoint(x: later.maxX - 1, y: later.midY), modifiers: 1)
        XCTAssertEqual(screen.selectedText, "one two three")
        press(CGPoint(x: other.midX, y: other.midY))
        XCTAssertNil(screen.selectedText)
        for (clicks, taken) in [(2, "one"), (3, "one two three"), (4, "one"), (5, "one")] {
            press(CGPoint(x: word.midX, y: word.midY), clicks: clicks)
            XCTAssertEqual(screen.selectedText, taken, "\(clicks)")
        }
    }

    private func renderSelection(_ source: String, size: String, selection: String, colors: String, active: Bool = true, dark: Bool = false) throws -> (Screen, Data) {
        let folder = try temporaryFolder()
        let theme = folder.appendingPathComponent("theme.json"), page = folder.appendingPathComponent("page.loom"), image = folder.appendingPathComponent("page.png")
        try Data("{\"Mine\": {\"isDark\": \(dark), \"fonts\": {}, \"colors\": {\(colors)}}}".utf8).write(to: theme)
        try Data(source.utf8).write(to: page)
        let options = try Options([page.path, "--theme", theme.path + ":Mine", "--size", size, "--scale", "1", "--select", selection, "--shot", image.path])
        let screen = try Screen(options)
        if !active { screen.painter.glass.keyWindow = { false } }
        XCTAssertTrue(try Desktop.run(screen, options))
        return (screen, try Data(contentsOf: image))
    }

    func testTheSelectionTakesTheColourOfTheThemeAndTurnsGreyInAnInactiveWindow() throws {
        func shot(_ colors: String, active: Bool = true, dark: Bool = false) throws -> Data {
            let (screen, image) = try renderSelection(#"Text("one two three").selectable().frame(width: 200, height: 40)"#, size: "200x40", selection: "10,20,10,20,2", colors: colors, active: active, dark: dark)
            XCTAssertEqual(screen.selectedText, "one")
            return image
        }
        let accent = "\"accent\": \"#0000ff\""
        for dark in [false, true] {
            XCTAssertEqual(try shot(accent, dark: dark), try shot(accent + ", \"selection\": \"#0000ff4d\"", dark: dark))
            XCTAssertEqual(try shot(accent + ", \"selection\": \"#ff0000\"", dark: dark), try shot("\"accent\": \"#00ff00\", \"selection\": \"#ff0000\"", dark: dark))
            for colors in [accent, accent + ", \"selection\": \"#ff0000\""] {
                XCTAssertEqual(try shot(colors, active: false, dark: dark), try shot("\"selection\": \"#aaaaaa\"", dark: dark))
            }
        }
    }

    func testSelectionShapeSegmentsCoverAllLineLayouts() {
        let single = LoomSelectionShapeModel.segments([CGRect(x: 10, y: 10, width: 80, height: 20)], radius: 5)
        XCTAssertEqual(single.filter { if case .arc = $0 { return true }; return false }.count, 4)

        let multi = LoomSelectionShapeModel.segments([
            CGRect(x: 10, y: 10, width: 120, height: 20),
            CGRect(x: 10, y: 34, width: 60, height: 20),
        ], radius: 5)
        XCTAssertEqual(multi.filter { if case .close = $0 { return true }; return false }.count, 1)
        XCTAssertEqual(multi.filter { if case .arc = $0 { return true }; return false }.count, 6)

        let apart = LoomSelectionShapeModel.segments([
            CGRect(x: 10, y: 10, width: 80, height: 20),
            CGRect(x: 10, y: 60, width: 80, height: 20),
        ], radius: 5)
        XCTAssertEqual(apart.filter { if case .close = $0 { return true }; return false }.count, 2)

        let rtl = LoomSelectionShapeModel.segments([
            CGRect(x: 40, y: 10, width: 100, height: 20),
            CGRect(x: 80, y: 34, width: 60, height: 20),
        ], radius: 5)
        XCTAssertEqual(rtl.filter { if case .close = $0 { return true }; return false }.count, 1)
    }

    func testMultiLineSelectedTextFillsOneRoundedShapeAcrossLineGap() throws {
        let source = ##"Text("First line of text\nSecond").fontSize(20).lineHeight(1.6).selectable().frame(width: 240, height: 80).background("#ffffff")"##
        let (screen, image) = try renderSelection(source, size: "240x80", selection: "4,16,100,60,1", colors: ##""text": "#000000", "selection": "#ff0000""##)
        let rects = screen.type.placed(screen.runtime.root).rects(try XCTUnwrap(screen.painter.selection).range)
        guard rects.count == 2 else { return XCTFail("expected 2 selection rects, got \(rects.count): \(rects), text=\(screen.selectedText ?? "nil")") }
        XCTAssertGreaterThan(rects[1].minY - rects[0].maxY, 2)
        let decoded = try XCTUnwrap(TestPNG.decode(image))
        let gapY = Int(((rects[0].maxY + rects[1].minY) / 2).rounded())
        let gapX = Int((rects[0].minX + 10).rounded())
        let gap = decoded.rgb(gapX, gapY)
        XCTAssertGreaterThan(gap.r, 200)
        XCTAssertLessThan(gap.g, 40)
        XCTAssertLessThan(gap.b, 40)
        let drawn = try XCTUnwrap(screen.type.placed(screen.runtime.root).selectionRects(try XCTUnwrap(screen.painter.selection).range).first)
        let corner = decoded.rgb(Int(drawn.minX.rounded(.down)), Int(drawn.minY.rounded(.down)))
        XCTAssertGreaterThan(corner.g, 200)
        XCTAssertGreaterThan(corner.b, 200)
    }

    func testASelectedBlankLineJoinsTheLinesAroundIt() throws {
        let source = ##"Text("some words here\n\nand more").font(size: 16).selectable().frame(width: 240, height: 80).background("#ffffff")"##
        let (screen, image) = try renderSelection(source, size: "240x80", selection: "1,10,200,70,1", colors: ##""selection": "#ff0000""##)
        XCTAssertEqual(screen.selectedText, "some words here\n\nand more")
        let rects = screen.type.placed(screen.runtime.root).rects(0..<25), first = try XCTUnwrap(rects.first), last = try XCTUnwrap(rects.last)
        let band = try XCTUnwrap(TestPNG.decode(image)).rgb(Int(first.minX.rounded()), Int((first.maxY + last.minY) / 2))
        XCTAssertEqual([band.r, band.g, band.b], [255, 0, 0])
    }

    private let middle = CGPoint(x: 100, y: 20), cover = "Rect().fill(.clear).frame(width: 200, height: 40).onTap { emit(\"cover\") }.onLongPress { emit(\"held\") }.id(\"cover\")"

    private func page(_ text: String, under top: String, trust: LoomTrust = .app) throws -> Screen {
        try open("meta textInteractionOccluder = \"cover\"\nstate text = nil\nZStack { \(text).font(size: 20).textAlign(.center).frame(width: 200, height: 40).id(\"text\"); \(top) }", size: CGSize(width: 200, height: 40), trust: trust, held: true)
    }

    private func answer(_ screen: Screen) -> [String] {
        events = []
        screen.move(middle, held: false)
        screen.frame(CGSize(width: 200, height: 40), scale: 1, time: 0)
        screen.click(middle)
        return events + (screen.shownCursor == .some(UInt32(LOOM_CURSOR_POINTING_HAND)) ? ["hand"] : [])
    }

    func testTheTextWithTheLinkAnswersUnlessTheOccluderCoversIt() throws {
        let plain = "Text(\"8:45\").frame(width: 200, height: 40)", link = "Text(\"[Terms](terms)\").markdown().onLink { emit(\"link\") }", hidden = "Text { Span(\"MMMM\").spoiler() }.onTextAction { emit(\"act\", phase) }"
        for (text, heard) in [(link, "link"), (hidden, "act reveal")] {
            XCTAssertEqual(answer(try page(text, under: plain)), [heard, "hand"])
            XCTAssertEqual(answer(try page(text, under: cover)), ["cover"])
            XCTAssertEqual(answer(try page(text, under: cover, trust: .untrusted)), [heard, "hand"])
        }
        XCTAssertNotNil(try page(link, under: cover).holdDelay(middle))
        XCTAssertNil(try page(link, under: cover, trust: .untrusted).holdDelay(middle))
        let screen = try page("Text(\"wonderful\").selectable()", under: plain)
        screen.click(middle, clicks: 2)
        XCTAssertEqual(screen.selectedText, "wonderful")
    }

    func testTheTextWithTheActionAnswersUnlessTheOccluderCoversIt() throws {
        let label = LoomCoreTextBackend.Label("wonderful", font: .systemFont(ofSize: 20), color: .black)
        let layout = try XCTUnwrap(label.layout(width: 200)).withActions([LoomHostTextAction(range: NSRange(location: 0, length: 9), id: "act")]).withFixedColors()
        for (top, heard) in [("Text(\"8:45\").frame(width: 200, height: 40)", ["act enter", "act tap", "hand"]), (cover, ["cover"])] {
            let screen = try page("Text(spans: [[\"text\": \"wonderful\"]]).onTextAction { emit(\"act\", phase) }", under: top), hosted = HostedText(layout, generation: 1, palette: screen.painter.palette)
            screen.type.hostedText = { _ in hosted }
            XCTAssertEqual(answer(screen), heard)
        }
    }

    #if os(Linux)
    func testASelectionIsAsHighAsInLoomUI() throws {
        let type = try Typesetter(palette: Palette(file: nil, name: "Day"), images: Images(icons: nil, media: nil))
        for (size, lineHeight, top, height) in [(13, nil, -14.08, 20), (14, nil, -15.84, 22), (16, nil, -17.6, 25), (28, nil, -31.68, 44), (14, 30, -26.4, 34)] as [(Double, Double?, CGFloat, CGFloat)] {
            let spans = [Span(text: "some words here\n\nand more", face: Face(family: "IBM Plex Sans", size: size, weight: 400))]
            let placed = Typesetter.Placed(content: Typesetter.Content(spans: spans, marks: [], lineHeight: lineHeight), block: type.block(Typesetter.Key(spans: spans, width: 400, lineHeight: lineHeight)), align: .start, width: 400, origin: .zero)
            let rects = placed.selectionRects(0..<25)
            XCTAssertEqual(rects.count, 3)
            for (rect, baseline) in zip(rects, placed.block.baselines) {
                XCTAssertEqual(rect.minY - placed.origin.y - CGFloat(baseline), top, accuracy: 0.001, "\(size)")
                XCTAssertEqual(rect.height, height, "\(size)")
            }
            XCTAssertEqual(rects.map(\.minX), [0, 0, 0])
            XCTAssertEqual(rects[1].width, 0)
        }
    }
    #endif
}
