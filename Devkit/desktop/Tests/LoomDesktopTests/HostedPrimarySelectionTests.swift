@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import LoomNavigation
@testable import LoomUI
import XCTest

final class HostedPrimarySelectionTests: HostedEditorTestCase {
    private let offer = Screen.offerSelection, paste = Screen.pasteSelection
    private final class SelectingWindow: LoomViewWindow {
        var selection: String?
        override var selectedText: String? { selection }
    }

    private lazy var shown = SelectingWindow(size: size)
    private var page: LoomView!
    private var offered: [String] = []
    private var pastes = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        Screen.offerSelection = { [unowned self] in offered.append($0) }
        Screen.pasteSelection = { [unowned self] in pastes += 1 }
        let source = "state name = \"\"\nTextField(text: $name).fillWidth().frame(height: 40).id(\"field\")"
        page = LoomView(document: try LoomCompiler.compile(source), frame: CGRect(x: 20, y: 10, width: 200, height: 40), trust: .app)
        try mountEditor(frame: CGRect(x: 20, y: 100, width: 300, height: 160), extra: [page], in: shown)
        editor.setAttributedText(NSAttributedString(string: "one two\nthree four", attributes: editor.typingAttributes))
        settle()
    }

    override func tearDown() {
        (Screen.offerSelection, Screen.pasteSelection) = (offer, paste)
        page = nil
        super.tearDown()
    }

    private func point(_ index: Int) -> CGPoint {
        let caret = view.convert(editor.caretRect(at: index), to: nil)
        return CGPoint(x: caret.minX, y: caret.midY)
    }

    private func press(_ start: CGPoint, to end: CGPoint? = nil, button: UInt32 = 0, clicks: UInt32 = 1, modifiers: UInt32 = 0, hover: (() -> Void)? = nil) {
        let end = end ?? start
        mouse(1, Float(start.x), Float(start.y), button, clicks, modifiers)
        if hover != nil { mouse(0, Float(start.x + 10), Float(start.y), button + 1, 1, modifiers) }
        if end != start { mouse(0, Float(end.x), Float(end.y), button + 1, 1, modifiers) }
        hover?()
        mouse(2, Float(end.x), Float(end.y), button, clicks, modifiers)
        settle()
    }

    private var session: UInt32 { Screen.nextSession() - 1 }

    private func pasted(_ text: String, session: UInt32? = nil) { XCTAssertTrue(stage.takesText(4, session: session ?? self.session, text: text)) }

    func testThePointerIsAnIBeamOverAnEditorThatIsASubviewOfAnotherView() throws {
        let fill = try LoomCompiler.compile("Rect().fillWidth().fillHeight()")
        let holder = LoomView(document: fill, frame: CGRect(origin: .zero, size: size), trust: .app)
        window.root.addSubview(holder)
        holder.addSubview(view)
        settle()
        let text = point(4), outside = CGPoint(x: 390, y: 290), beam = CursorName.kind("iBeam")
        func shape(_ kind: UInt32, _ at: CGPoint, _ button: UInt32 = 0) -> UInt32 {
            mouse(kind, Float(at.x), Float(at.y), button, 1, 0)
            settle()
            return stage.screen.pointerCursorKind
        }
        XCTAssertEqual([shape(0, text), shape(0, outside)], [beam, 0])
        XCTAssertEqual([shape(1, text), shape(0, outside, 1), shape(2, outside)], [beam, beam, 0])
        XCTAssertEqual([shape(1, outside), shape(0, text, 1), shape(2, text)], [0, 0, beam])
        let host = TestRenderWindow(), shown = RenderWindows.current
        RenderWindows.current = host
        defer { RenderWindows.current = shown }
        func redraws(_ at: CGPoint) -> Int {
            host.redraws = 0
            _ = shape(0, at)
            return host.redraws
        }
        _ = shape(0, outside)
        let editable = [redraws(text), redraws(point(5)), redraws(outside)]
        editor.isEditable = false
        let readOnly = [redraws(text), redraws(point(5)), redraws(outside)]
        XCTAssertEqual(editable, [readOnly[0] + 1, readOnly[1], readOnly[2] + 1])
        XCTAssertEqual(shape(0, text), 0)
        window.root.addSubview(LoomView(document: fill, frame: view.frame, trust: .app))
        settle()
        XCTAssertEqual(stage.screen.pointerCursorKind, 0)
    }

    func testAFieldThatWaitsAsksForTheKeyboardOnceForEachPress() {
        let host = TestRenderWindow(), shown = RenderWindows.current
        (host.screen, host.stage, RenderWindows.current) = (stage.screen, stage, host)
        defer { RenderWindows.current = shown }
        func asks(_ change: () -> Void) -> [Bool?] {
            host.keyboards = []
            change()
            settle()
            return host.keyboards.filter { $0 != false }
        }
        view.opensKeyboard = false
        XCTAssertEqual(asks { window.makeFirstResponder(view) }, [])
        XCTAssertFalse(host.keyboards.isEmpty)
        for _ in 0..<2 { XCTAssertEqual(asks { press(point(4)) }, [true]) }
        XCTAssertEqual(asks { view.opensKeyboard? = true }, [true])
        view.opensKeyboard = nil
        XCTAssertEqual(Set(asks { press(point(5)) }), [nil])
        XCTAssertNil(view.opensKeyboard)
    }

    func testAMouseSelectionInAnEditorIsOffered() {
        press(point(4))
        XCTAssertEqual(offered, [])
        press(point(4), to: point(7))
        press(point(9), clicks: 2)
        press(point(4), to: point(13))
        XCTAssertEqual(offered, ["two", "three", "two\nthree"])
        press(point(0))
        press(point(3), modifiers: 1)
        XCTAssertEqual(offered.dropFirst(3), ["one"])
        editor.select(NSRange(location: 0, length: 7))
        settle()
        XCTAssertEqual(offered.count, 4)
    }

    func testASelectionOfTheAppIsOfferedWhenAPressOrAKeyChangesIt() {
        var kept: String?, released: String? = "from a message"
        for kind in [LoomEventKind.primaryDown, .primaryUp] {
            window.router.setPointer(kind, with: self, priority: .low) { [unowned self] _ in
                shown.selection = kind == .primaryDown ? kept : released
                return .invoked
            }
        }
        let start = CGPoint(x: 5, y: 5)
        press(start, clicks: 2)
        press(start, to: CGPoint(x: 390, y: 290))
        XCTAssertEqual(offered, ["from a message", "from a message"])
        kept = released
        press(start)
        released = nil
        press(start)
        XCTAssertEqual(offered.count, 2)
        window.router.setKey(124, with: self, priority: .low) { [unowned self] _ in
            shown.selection = "from two messages"
            return .invoked
        }
        for _ in 0..<2 { _ = stage.takesKey("right", modifiers: 1) }
        XCTAssertEqual(offered.dropFirst(2), ["from two messages"])
    }

    func testAKeyboardSelectionInAnEditorIsOffered() {
        press(point(7))
        XCTAssertEqual(offered, [])
        XCTAssertTrue(stage.takesKey("home", modifiers: 1))
        XCTAssertEqual(offered, ["one two"])
        XCTAssertTrue(stage.takesKey("left", modifiers: 0))
        XCTAssertTrue(stage.takesKey("c", modifiers: 16))
        XCTAssertEqual(offered, ["one two"])
        XCTAssertTrue(stage.takesKey("a", modifiers: 16))
        XCTAssertEqual(offered, ["one two", "one two\nthree four"])
    }

    func testASecureEditorOffersNothingByMouseOrKey() {
        view.setAccessibilitySubrole(.secureTextField)
        press(point(4), to: point(7))
        XCTAssertTrue(stage.takesKey("home", modifiers: 1))
        XCTAssertTrue(stage.takesKey("a", modifiers: 16))
        XCTAssertEqual(offered, [])
    }

    func testAnEditorOffersWhatIsSelectedWhenThePointerLeavesIt() {
        press(point(14), to: CGPoint(x: 390, y: 290))
        XCTAssertEqual(offered, ["four"])
    }

    func testStyledTextIsOfferedAsPlainText() {
        let text = NSMutableAttributedString(string: "plain bold", attributes: editor.typingAttributes)
        text.addAttribute(.font, value: LoomFont.boldSystemFont(ofSize: 15), range: NSRange(location: 6, length: 4))
        var picture = editor.typingAttributes
        picture[.attachment] = LoomTextInlineAttachment(identifier: "smile", size: CGSize(width: 18, height: 18), text: ":)")
        text.append(NSAttributedString(string: "\u{fffc}", attributes: picture))
        editor.setAttributedText(text)
        settle()
        press(point(3), to: point(11))
        XCTAssertEqual(offered, ["in bold:)"])
    }

    func testAMiddleClickPastesIntoAnEditorAtThePointer() {
        press(point(3), button: 2)
        XCTAssertEqual(pastes, 1)
        XCTAssertTrue(stage.isTyping)
        XCTAssertEqual(editor.selection, NSRange(location: 3, length: 0))
        let session = session
        pasted(" and a half", session: session)
        XCTAssertEqual(editor.string, "one and a half two\nthree four")
        press(point(0), to: point(3))
        press(point(24), button: 2)
        pasted(" times", session: session)
        XCTAssertEqual(editor.string, "one and a half two\nthree times four")
        XCTAssertEqual(offered, ["one"])
    }

    func testAMiddleClickMovesTheKeysFromAFieldToTheEditor() {
        XCTAssertTrue(page.focusField(id: "field"))
        settle()
        XCTAssertFalse(stage.isTyping)
        press(point(18), button: 2)
        XCTAssertTrue(stage.isTyping)
        pasted("!")
        XCTAssertEqual(editor.string, "one two\nthree four!")
        XCTAssertEqual(page.runtime.value(of: "name"), .string(""))
    }

    func testAMiddleClickOpensASearchThatIsClosedAndPastesIntoIt() throws {
        let icon = try XCTUnwrap(LoomBitmap.image([UInt8](repeating: 0, count: 16), width: 2, height: 2, bytesPerRow: 8, space: LoomRasterSpace.sRGB))
        let search = LoomSearchField(frame: CGRect(x: 0, y: 0, width: 200, height: 30), style: .init(background: .clear, searchImage: icon, clearImage: icon, placeholder: "Search", textColor: .black, placeholderColor: .black))
        let closed = search.makeLoomPresentation(document: try LoomCompiler.compile("""
        state width = 200
        state height = 30
        state facts = [:]
        on searchChrome(value, animated) { facts = value }
        on searchPointerDown(x, y) { }
        on searchPointerUp(x, y) { emit("searchFocus") }
        Media("search.editor").frame(width: 200, height: 18)
        """))
        closed.frame = CGRect(x: 20, y: 60, width: 200, height: 30)
        shown.root.addSubview(closed)
        settle()
        let paste = Screen.pasteSelection
        Screen.pasteSelection = nil
        press(CGPoint(x: 100, y: 75), button: 2)
        XCTAssertEqual(search.state, .none)
        Screen.pasteSelection = paste
        press(CGPoint(x: 100, y: 75), button: 2)
        XCTAssertEqual(search.state, .focus)
        XCTAssertEqual(pastes, 1)
        let session = session
        typeText(4, session: session, text: "orange banana")
        settle()
        XCTAssertEqual(search.query, "orange banana")
        press(CGPoint(x: 210, y: 75), button: 2)
        XCTAssertEqual(pastes, 2)
        typeText(4, session: session, text: "!")
        settle()
        XCTAssertEqual(search.query, "orange banana!")
    }

    func testAMiddleClickEndsACompositionBeforeItPastes() {
        press(point(18))
        XCTAssertTrue(stage.takesText(1, session: session, text: "ni", selected: 2..<2))
        press(point(0), button: 2)
        pasted("zero ")
        XCTAssertEqual(editor.string, "zero one two\nthree fourni")
        XCTAssertEqual(editor.markedRange.location, NSNotFound)
    }

    func testAMiddleClickLeavesAnEditorThatOnlyShows() {
        editor.isEditable = false
        press(point(3), button: 2)
        XCTAssertFalse(stage.isTyping)
        XCTAssertEqual(pastes, 0)
        press(point(4), to: point(7))
        XCTAssertEqual(offered, ["two"])
    }

    func testAMiddleClickPastesNothingWhereTheSystemHasNoSelection() {
        (Screen.offerSelection, Screen.pasteSelection) = (nil, nil)
        press(point(3), button: 2)
        XCTAssertFalse(stage.isTyping)
        XCTAssertEqual(editor.selection.length, 0)
        press(point(4), to: point(7))
        XCTAssertEqual(editor.selection, NSRange(location: 4, length: 3))
    }

    func testOnlyTheMainButtonPressesAViewAndDragsASelection() {
        var kinds: [LoomEventKind] = []
        view.onHostPrimaryPointer = { event, _ in
            kinds.append(event.eventKind)
            return true
        }
        for button: UInt32 in [2, 3] { press(point(4), to: point(7), button: button) }
        XCTAssertEqual(kinds, [])
        press(point(4), to: point(7))
        XCTAssertEqual(kinds, [.primaryDown, .primaryDragged, .primaryUp])
    }

    func testExternalTextHoversAndDropsIntoHostedEditorAndNestedField() throws {
        let screen = stage.screen
        let target = point(4)
        screen.carry(DraggedContent(text: ""))
        screen.dragFiles(to: target)
        settle()
        XCTAssertEqual(editor.dropCaretIndex, 4)
        screen.dragFiles(to: CGPoint(x: 390, y: 290))
        XCTAssertNil(editor.dropCaretIndex)
        screen.dragFiles(to: target)
        XCTAssertEqual(editor.dropCaretIndex, 4)
        screen.dragFiles(to: nil)
        XCTAssertNil(editor.dropCaretIndex)

        screen.carry(DraggedContent(text: "big "))
        XCTAssertTrue(screen.dropFiles(at: target))
        settle()
        XCTAssertNil(editor.dropCaretIndex)
        XCTAssertEqual(editor.string, "one big two\nthree four")
        XCTAssertEqual(editor.selection, NSRange(location: 4, length: 4))
        XCTAssertTrue(stage.isTyping)
        XCTAssertTrue(editor.performCommand("undo:"))
        XCTAssertEqual(editor.string, "one two\nthree four")

        let fieldPoint = CGPoint(x: 60, y: 30)
        screen.carry(DraggedContent(text: ""))
        screen.dragFiles(to: fieldPoint)
        let pageScreen = try XCTUnwrap(page.surface as? Screen)
        XCTAssertNotNil(pageScreen.painter.fieldDrop)
        screen.carry(DraggedContent(text: "hello"))
        XCTAssertTrue(screen.dropFiles(at: fieldPoint))
        settle()
        XCTAssertNil(pageScreen.painter.fieldDrop)
        XCTAssertEqual(page.runtime.value(of: "name"), .string("hello"))
        XCTAssertFalse(stage.isTyping)

        editor.isEditable = false
        screen.carry(DraggedContent(text: ""))
        screen.dragFiles(to: target)
        XCTAssertNil(editor.dropCaretIndex)
        screen.carry(DraggedContent(text: "nope"))
        XCTAssertFalse(screen.dropFiles(at: target))
        XCTAssertEqual(editor.string, "one two\nthree four")

        editor.isEditable = true
        let cover = LoomHostView(frame: window.root.bounds)
        window.root.addSubview(cover)
        settle()
        screen.carry(DraggedContent(text: "blocked"))
        XCTAssertFalse(screen.dropFiles(at: target))
        XCTAssertFalse(screen.dropFiles(at: fieldPoint))
        XCTAssertEqual(editor.string, "one two\nthree four")
        XCTAssertEqual(page.runtime.value(of: "name"), .string("hello"))
    }

    func testRegisteredEditorAndTokenFieldCopySelectionsAndCancelOnReadOnly() throws {
        let comment = NativeControlStageTests.Input()
        page.removeFromSuperview()
        view.removeFromSuperview()
        view.frame.origin = .zero
        comment.field.addSubview(view)
        comment.focusTarget = view
        let context = LoomUIContext(theme: .light, localize: { $0 }, nativeControls: [.textField],
                                    makeNativeControl: { element, _ in element.kind == .textField ? comment : nil })
        let form = try LoomCompiler.compile("""
        state name = "[]"
        VStack(spacing: 0) {
            TokenField("To", text: $name, tokens: []).frame(width: 300, height: 40).id("field")
            TextField("Comment").frame(width: 300, height: 160).id("comment")
        }
        """)
        page = LoomView(document: form, context: context, frame: CGRect(x: 0, y: 0, width: 300, height: 200), trust: .app)
        window.root.addSubview(page)
        settle()
        XCTAssertTrue(page.focusField(id: "field", selectAll: true))
        settle()
        let screen = try XCTUnwrap(page.surface as? Screen)
        let box = try XCTUnwrap(screen.painter.field.flatMap { screen.caret($0.session, 1..<1) })
        let token = CGPoint(x: box.minX, y: box.midY)
        hold(Screen.copy, { _ in XCTFail("Local drag tried to copy text"); return false }) { Screen.copy = $0 }
        hold(Screen.dragBoard, ("drag", { _, _ in XCTFail("Local drag tried to write the drag board") })) { Screen.dragBoard = $0 }
        press(token, to: point(4)) { XCTAssertEqual(self.editor.dropCaretIndex, 4) }
        XCTAssertNil(editor.dropCaretIndex)
        XCTAssertTrue(window.focusTarget === view)
        XCTAssertEqual(editor.string, "one []two\nthree four")
        XCTAssertEqual(page.runtime.value(of: "name"), .string("[]"))
        XCTAssertTrue(editor.performCommand("undo:"))
        XCTAssertEqual(editor.string, "one two\nthree four")
        for cancel in [true, false] {
            press(point(0))
            press(point(4), to: point(7))
            press(point(5), to: token) {
                XCTAssertNotNil(screen.painter.fieldDrop)
                guard cancel else { return }
                self.editor.isEditable = false
                XCTAssertNil(self.editor.draggedRange)
                XCTAssertNil(screen.painter.fieldDrop)
                self.editor.isEditable = true
            }
            XCTAssertEqual(page.runtime.value(of: "name"), .string(cancel ? "[]" : "[two]"))
            XCTAssertEqual(editor.string, "one two\nthree four")
        }
        XCTAssertEqual(page.focusedFieldId, "field")
        screen.key("z", modifiers: 18)
        XCTAssertEqual(page.runtime.value(of: "name"), .string("[]"))
    }
}
