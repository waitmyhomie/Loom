#if LOOM_PORTABLE
import Foundation
import LoomCompiler
import LoomCore
@testable import LoomNavigation
@testable import LoomUI
import XCTest

final class PortableHostPartsTests: XCTestCase {
    private final class Control: LoomNativeControl {
        let view = LoomHostView(frame: .zero)
        var mountHost: LoomHost { view }
        func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
    }

    private final class Plugin: LoomViewPlugin {
        var log: [String] = []
        func didRender(_ view: LoomView) { if log.last != "render" { log.append("render") } }
        func mouseDown(_ view: LoomView, at point: CGPoint, event: LoomInputEvent) -> Bool { log.append("down \(Int(point.x))"); return true }
        func mouseUp(_ view: LoomView, at point: CGPoint) -> Bool { log.append("up"); return true }
        func detach(_ view: LoomView) { log.append("detach") }
    }

    private final class SearchTextBackend: LoomTextPictureBackend {
        func image(of picture: LoomVectorPicture) -> LoomPixelImage? { nil }

        func image(of texts: [LoomPlacedText], width: Int, height: Int, scale: CGFloat) -> LoomPixelImage? {
            LoomRasterSpace.context(width: width, height: height)?.makeImage()
        }
    }

    private let window = LoomViewWindow(size: CGSize(width: 300, height: 200))

    private func view(_ source: String, size: CGSize = CGSize(width: 100, height: 40)) throws -> LoomView {
        LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(origin: .zero, size: size), trust: .app)
    }

    private func searchChrome(_ view: LoomView) -> LoomRecord? {
        guard case let .record(facts)? = view.runtime.value(of: "chrome") else { return nil }
        return facts
    }

    func testMarginsShareTheChangeOfTheParent() {
        let parent = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        parent.autoresizesSubviews = true
        func child(_ mask: LoomHostView.AutoresizingMask) -> LoomHostView {
            let child = LoomHostView(frame: CGRect(x: 30, y: 20, width: 40, height: 60))
            child.autoresizingMask = mask
            parent.addSubview(child)
            return child
        }
        let centered = child([.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]), trailing = child(.minXMargin), wide = child([.width, .minYMargin]), fixed = child([])
        parent.setFrameSize(CGSize(width: 160, height: 120))
        XCTAssertEqual(centered.frame, CGRect(x: 60, y: 30, width: 40, height: 60))
        XCTAssertEqual(trailing.frame, CGRect(x: 90, y: 20, width: 40, height: 60))
        XCTAssertEqual(wide.frame, CGRect(x: 30, y: 40, width: 100, height: 60))
        XCTAssertEqual(fixed.frame, CGRect(x: 30, y: 20, width: 40, height: 60))
    }

    func testTheHostedViewOfAnElementIsFoundWhileItIsMounted() throws {
        let view = try view("state shown = true\nVStack(spacing: 0) { if shown { Media(\"slot\").frame(width: 20, height: 20).id(\"slot\") } }"), control = Control()
        view.media = { _, _ in control }
        window.root.addSubview(view)
        view.updateNow()
        let element = try XCTUnwrap(view.element(id: "slot"))
        XCTAssertTrue(view.nativeView(for: element) === control.view)
        view.runtime.set("shown", .bool(false))
        view.updateNow()
        XCTAssertNil(view.nativeView(for: element))
        XCTAssertNil(control.view.superview)
    }

    private final class Dial: LoomNativeAnimatedControl {
        let view = LoomHostView(frame: .zero)
        var mountHost: LoomHost { view }
        var levels: [Double] = []
        func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
        func apply(_ values: [String: Double]) { levels += values["level"].map { [$0] } ?? [] }
    }

    func testKeyframesOfAHostedViewDriveItsParametersUntilItLeaves() throws {
        let now = LoomHostMotion.now
        defer { LoomHostMotion.now = now }
        var time = 100.0
        LoomHostMotion.now = { time }
        let view = try view("state shown = true\nVStack { if shown { Media(\"dial\").frame(width: 20, height: 20).keyframes(duration: 1, params: [\"level\": [0, 10]]) } }"), dial = Dial()
        view.media = { _, _ in dial }
        window.root.addSubview(view)
        view.updateNow()
        XCTAssertEqual(dial.levels, [0])
        time += 0.5
        view.tickControlTimelines()
        XCTAssertEqual(try XCTUnwrap(dial.levels.last), 5, accuracy: 0.01)
        view.runtime.set("shown", .bool(false))
        view.updateNow()
        XCTAssertTrue(view.controlTimelines.isEmpty)
        time += 0.5
        view.tickControlTimelines()
        XCTAssertEqual(try XCTUnwrap(dial.levels.last), 5, accuracy: 0.01)
    }

    func testOnlyTheSelectedSectionIsMountedAndASelectionMovesToTheNextOne() {
        let pages = (0 ..< 3).map { _ in LoomHostView(frame: .zero) }
        let sections = LoomSections(frame: CGRect(x: 0, y: 0, width: 100, height: 80), pages: pages, selected: 1)
        window.root.addSubview(sections.view)
        XCTAssertTrue(LoomSections.hosting(sections.view) === sections)
        XCTAssertEqual(pages.map { $0.superview === sections.view }, [false, true, false])
        XCTAssertEqual(pages[1].frame, CGRect(x: 0, y: 0, width: 100, height: 80))
        var selected: [Int] = []
        sections.onSelect = { selected.append($0) }
        sections.select(2, animated: false)
        XCTAssertEqual(sections.selectedIndex, 2)
        XCTAssertEqual(pages.map { $0.superview === sections.view }, [false, false, true])
        XCTAssertEqual(pages[2].frame, CGRect(x: 0, y: 0, width: 100, height: 80))
        sections.view.setFrameSize(CGSize(width: 140, height: 80))
        XCTAssertEqual(pages[2].frame.width, 140)
    }

    func testContentOfASectionIsReplaced() {
        let sections = LoomSections(frame: CGRect(x: 0, y: 0, width: 100, height: 80), count: 2), first = LoomHostView(frame: .zero), second = LoomHostView(frame: .zero)
        window.root.addSubview(sections.view)
        sections.setContent(first, at: 0)
        XCTAssertTrue(first.superview === sections.view && sections.content(at: 0) === first)
        sections.setContent(second, at: 0)
        XCTAssertNil(first.superview)
        XCTAssertEqual(second.frame, CGRect(x: 0, y: 0, width: 100, height: 80))
        sections.setContent(first, at: 5)
        XCTAssertNil(sections.content(at: 5))
    }

    private func searchField(_ color: LoomColor = .clear) throws -> LoomSearchField {
        let image = try XCTUnwrap(LoomBitmap.image([UInt8](repeating: 255, count: 16), width: 2, height: 2, bytesPerRow: 8, space: LoomRasterSpace.sRGB))
        return LoomSearchField(frame: CGRect(x: 0, y: 0, width: 200, height: 30), style: .init(background: .clear, searchImage: image, clearImage: image, placeholder: "Search", textColor: color, placeholderColor: color))
    }

    func testTheSearchFieldReportsTextFocusAndCancel() throws {
        let field = try searchField()
        let document = try LoomCompiler.compile("state chrome = null\non searchChrome(value, animated) { chrome = value }\non searchResize(animated) { }\non searchPointerDown(x, y) { }\non searchPointerUp(x, y) { }\nMedia(\"search.editor\").fillWidth().fillHeight().id(\"editor\")")
        var states: [LoomSearchField.State] = [], texts: [String] = [], responders: [Bool] = []
        field.onState = { state, _, _ in states.append(state) }
        field.onText = { texts.append($0) }
        field.onResponder = { responders.append($0) }
        let presentation = field.makeLoomPresentation(document: document)
        presentation.frame = CGRect(x: 0, y: 0, width: 200, height: 30)
        window.root.addSubview(presentation)
        presentation.updateNow()
        XCTAssertTrue(field.window === window)
        XCTAssertNotNil(field.textInput)
        field.focus()
        XCTAssertEqual(states, [.focus])
        XCTAssertEqual(responders, [true])
        field.setString("two words\n")
        XCTAssertEqual(texts, ["two words"])
        XCTAssertEqual(field.query, "two words")
        XCTAssertEqual(field.snapshot.query, "two words")
        let editor = try XCTUnwrap((field.textInput as? LoomViewInput)?.view)
        field.cancel(false)
        XCTAssertEqual(states, [.focus, .none])
        XCTAssertEqual(texts, ["two words"])
        XCTAssertEqual(editor.runtime.value(of: "query"), .string(""))
        XCTAssertTrue(field.isEmpty && !field.isResponder)
    }

    func testTheSearchFieldRefusesABlankTypedIntoAnEmptyField() throws {
        for allowed in [nil, false, true] {
            let field = try searchField()
            if let allowed { field.installEditorPolicy(try LoomCompiler.compile("state allowsReplacement = false\non searchValidateReplacement(start, blank, newline, empty) { allowsReplacement = \(allowed) || !blank }\nRect()")) }
            let view = field.makeLoomPresentation(document: try LoomCompiler.compile("state chrome = null\non searchChrome(value, animated) { chrome = value }\nMedia(\"search.editor\").fillWidth().fillHeight()"))
            window.root.addSubview(view)
            var texts: [String] = []
            field.onText = { texts.append($0) }
            let editor = try XCTUnwrap((field.textInput as? LoomViewInput)?.view)
            func type(_ text: String) {
                editor.runtime.set("query", .string(text))
                editor.updateNow()
            }
            type(" ")
            XCTAssertEqual(field.query, "")
            XCTAssertEqual(editor.runtime.value(of: "query"), .string(allowed == true ? " " : ""))
            XCTAssertEqual(texts, [])
            type("a")
            type("a ")
            XCTAssertEqual(editor.runtime.value(of: "query"), .string("a "))
            XCTAssertEqual(texts, ["a"])
            view.removeFromSuperview()
        }
    }

    func testTheSearchFieldTakesItsTextsFromTheViewThatShowsIt() throws {
        let before = uiLocalizationFunc
        defer { uiLocalizationFunc = before }
        uiLocalizationFunc = { "app " + $0 }
        let field = try searchField()
        let presentation = field.makeLoomPresentation(document: try LoomCompiler.compile("on searchChrome(value, animated) { }\nMedia(\"search.editor\").fillWidth().fillHeight()"))
        window.root.addSubview(presentation)
        presentation.updateNow()
        let editor = try XCTUnwrap((field.textInput as? LoomViewInput)?.view)
        XCTAssertEqual(editor.runtime.environment?.localized("Copy"), "app Copy")
        presentation.update(context: LoomUIContext(theme: .light, localize: { "view " + $0 }))
        XCTAssertEqual(editor.runtime.environment?.localized("Copy"), "view Copy")
    }

    func testAClickAnywhereInTheSearchFieldStartsTheSearch() throws {
        let field = try searchField()
        let document = try LoomCompiler.compile("state chrome = null\non searchChrome(value, animated) { chrome = value }\non searchResize(animated) { }\non searchPointerDown(x, y) { emit(\"searchFocus\") }\non searchPointerUp(x, y) { }\nMedia(\"search.editor\").frame(width: 100, height: 20).margin(20).id(\"editor\")")
        var states: [LoomSearchField.State] = [], responders: [Bool] = []
        field.onState = { state, _, _ in states.append(state) }
        field.onResponder = { responders.append($0) }
        let presentation = field.makeLoomPresentation(document: document)
        presentation.frame = CGRect(x: 0, y: 0, width: 200, height: 60)
        window.root.addSubview(presentation)
        presentation.updateNow()
        let inside = CGPoint(x: 50, y: 30)
        XCTAssertTrue(window.root.hitTest(inside) === presentation)
        _ = window.send(HostEvent(.primaryDown, in: window, at: inside))
        XCTAssertEqual(states, [.focus])
        XCTAssertEqual(responders, [true])
        XCTAssertFalse(window.root.hitTest(inside) === presentation)
    }

    func testTheSearchFieldPublishesThePlaceholderAndOrientationItWasGiven() throws {
        let before = LoomPictureBackends.current
        LoomPictureBackends.current = SearchTextBackend()
        defer { LoomPictureBackends.current = before }
        let field = try searchField(.black)
        field.isLeftOriented = false
        let document = try LoomCompiler.compile("state chrome = null\non searchChrome(value, animated) { chrome = value }\non searchResize(animated) { }\non searchPointerDown(x, y) { }\non searchPointerUp(x, y) { }\nMedia(\"search.editor\").fillWidth().fillHeight().id(\"editor\")")
        let presentation = field.makeLoomPresentation(document: document)
        XCTAssertEqual(presentation.frame, CGRect(x: 0, y: 0, width: 200, height: 30))
        presentation.frame = CGRect(x: 0, y: 0, width: 200, height: 30)
        window.root.addSubview(presentation)
        presentation.updateNow()
        let initial = try XCTUnwrap(searchChrome(presentation))
        XCTAssertEqual(initial["leftOriented"], .bool(false))
        let placeholder = try XCTUnwrap(initial["placeholder"]?.asString)
        let icon = try XCTUnwrap(initial["icon"]?.asString)
        let clear = try XCTUnwrap(initial["clear"]?.asString)
        XCTAssertTrue(placeholder.hasPrefix("loom.search.placeholder."))
        XCTAssertTrue(icon.hasPrefix("loom.search.icon."))
        XCTAssertTrue(clear.hasPrefix("loom.search.clear."))
        XCTAssertEqual(icon.split(separator: ".").last, clear.split(separator: ".").last)
        XCTAssertEqual(placeholder.split(separator: ".").last, icon.split(separator: ".").last)
        let font = LoomFont.systemFont(ofSize: 13)
        let line = LoomCoreTextBackend.line("Search", font: font, ink: LoomColor.black)
        let lineHeight = LoomTextBaseline.lineHeight(font)
        let spacing = LoomTextBaseline.spacing(lineHeight: lineHeight)
        let lift = LoomTextBaseline.lift(font, lineHeight: lineHeight, spacing: spacing)
        let expected = LoomSearchPlaceholderRasterPlan(lineWidth: LoomTypesetter.lineWidth(line), lineHeight: lineHeight, baselineLift: lift).size
        XCTAssertGreaterThan(expected.width, 0)
        XCTAssertGreaterThan(expected.height, 0)
        XCTAssertEqual(try XCTUnwrap(initial["placeholderW"]?.asDouble), Double(expected.width), accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(initial["placeholderH"]?.asDouble), Double(expected.height), accuracy: 0.001)
        let input = try XCTUnwrap((field.textInput as? LoomViewInput)?.element)
        XCTAssertEqual(input.style.placeholder, "")
        XCTAssertEqual(input.style.accessibilityLabel, "Search")
        field.isLeftOriented = true
        let updated = try XCTUnwrap(searchChrome(presentation))
        XCTAssertEqual(updated["leftOriented"], .bool(true))
    }

    func testTheSearchFieldConsumesPrimaryPressesAndDrags() throws {
        let field = try searchField()
        let document = try LoomCompiler.compile("state chrome = null\nstate events = []\non searchChrome(value, animated) { chrome = value }\non searchResize(animated) { }\non searchPointerDown(x, y) { events = events + [[\"down\", x, y]] }\non searchPointerUp(x, y) { events = events + [[\"up\", x, y]] }\nMedia(\"search.editor\").fillWidth().fillHeight().id(\"editor\")")
        let presentation = field.makeLoomPresentation(document: document)
        presentation.frame = CGRect(x: 0, y: 0, width: 200, height: 30)
        window.root.addSubview(presentation)
        presentation.updateNow()
        XCTAssertTrue(presentation.takesOffered(HostEvent(.primaryDown, in: window, at: CGPoint(x: 7, y: 9))))
        XCTAssertTrue(presentation.takesOffered(HostEvent(.primaryDragged, in: window, at: CGPoint(x: 8, y: 10))))
        XCTAssertTrue(presentation.takesOffered(HostEvent(.primaryUp, in: window, at: CGPoint(x: 9, y: 11))))
        XCTAssertEqual(try XCTUnwrap(presentation.runtime.value(of: "events")?.asList), [
            .list([.string("down"), .double(7), .double(9)]),
            .list([.string("up"), .double(9), .double(11)])
        ])
    }

    func testTheSearchFieldReportsLeavingAWindowWhenItMovesToAnotherOne() throws {
        let field = try searchField()
        let document = try LoomCompiler.compile("state chrome = null\non searchChrome(value, animated) { chrome = value }\non searchResize(animated) { }\non searchPointerDown(x, y) { }\non searchPointerUp(x, y) { }\nMedia(\"search.editor\").fillWidth().fillHeight().id(\"editor\")")
        let presentation = field.makeLoomPresentation(document: document)
        presentation.frame = CGRect(x: 0, y: 0, width: 200, height: 30)
        window.root.addSubview(presentation)
        presentation.updateNow()
        var departures = 0
        field.onWindowDeparture = { departures += 1 }
        let other = LoomViewWindow(size: CGSize(width: 300, height: 200))
        presentation.move(to: other)
        XCTAssertTrue(field.window === other)
        XCTAssertEqual(departures, 1)
        presentation.removeFromSuperview()
        XCTAssertNil(field.window)
        XCTAssertEqual(departures, 2)
    }

    func testAPluginSeesPressesBeforeTheDocument() throws {
        var made: [Plugin] = []
        LoomPlugins.register { _, document in
            guard document.meta["portablePlugin"]?.isTruthy == true else { return nil }
            made.append(Plugin())
            return made.last
        }
        let view = try view("meta portablePlugin = true\nRect().fillWidth().fillHeight().onTap { emit(\"tapped\") }")
        window.root.addSubview(view)
        view.updateNow()
        let plugin = try XCTUnwrap(view.plugin(Plugin.self))
        for kind in [LoomEventKind.primaryDown, .primaryUp] { XCTAssertTrue(view.takesPointer(HostEvent(kind, in: window, at: CGPoint(x: 7, y: 7)))) }
        XCTAssertEqual(plugin.log.filter { $0 != "render" }, ["down 7", "up"])
        XCTAssertNil(try self.view("Rect()").plugin(Plugin.self))
    }

    func testATooltipLivesAsLongAsItsOwner() throws {
        let view = try view("Rect()")
        var owner: AnyObject? = view.hostTooltips([CGRect(x: 10, y: 0, width: 20, height: 20)]) { "Tip" }
        XCTAssertEqual(view.hostTooltip(at: CGPoint(x: 15, y: 5)), "Tip")
        XCTAssertNil(view.hostTooltip(at: CGPoint(x: 5, y: 5)))
        XCTAssertNotNil(owner)
        owner = nil
        XCTAssertNil(view.hostTooltip(at: CGPoint(x: 15, y: 5)))
    }

    func testTheLayerOfAViewIsTheViewItself() {
        let view = LoomHostView(frame: CGRect(x: 10, y: 20, width: 40, height: 20)), layer = view.layer
        XCTAssertTrue(view.layer === layer)
        layer?.opacity = 0.5
        layer?.cornerRadius = 4
        layer?.position = CGPoint(x: 50, y: 50)
        XCTAssertEqual(view.alphaValue, 0.5)
        XCTAssertEqual(view.cornerRadius, 4)
        XCTAssertEqual(view.frame, CGRect(x: 30, y: 40, width: 40, height: 20))
        XCTAssertFalse(view.isAnimatingKeyframes)
    }

    func testAChangedOverrideReachesItsScreen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("loom-overrides-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let watcher = LoomOverrideWatcher(directory: directory), changed = expectation(description: "changed")
        changed.assertForOverFulfill = false
        let subscription = watcher.subscribe(id: "sample.screen") { changed.fulfill() }
        watcher.start { _ in }
        XCTAssertGreaterThanOrEqual(watcher.scans, 0)
        try Data("Rect()".utf8).write(to: directory.appendingPathComponent("sample.screen.loom"))
        wait(for: [changed], timeout: 10)
        withExtendedLifetime(subscription) {}
    }
}
#endif
