@testable import LoomDesktop
@testable import LoomRenderer
import CLoomHost
import LoomCompiler
import LoomCore
@testable import LoomUI
import XCTest

final class SearchClickStageTests: WindowStageTestCase {
    override var size: CGSize { CGSize(width: 200, height: 120) }
    override var title: String { "Search" }

    override func setUpWithError() throws {
        prepareDesktopText()
        Screen.isWindowActive = { true }
        try super.setUpWithError()
    }

    override func tearDown() {
        super.tearDown()
        Screen.isWindowActive = loom_host_active
    }

    func testAClickedSearchHasOneOwnerAndTakesLetters() throws {
        let source = #"""
        state query = ""
        state log = ""
        VStack(spacing: 0) {
            SearchField("Search", text: $query).frame(width: 200, height: 40).id("search").onFocus { log = "\(log)\(focused) \(responder), " }
            Spacer()
        }
        """#
        let view = LoomView(document: try LoomCompiler.compile(source), frame: CGRect(origin: .zero, size: size), trust: .app)
        window.root.addSubview(view)
        view.updateNow()
        stageFrames(size, 2, step: 0.5)
        let page = try XCTUnwrap(view.surface as? Screen)
        for (text, query) in [("cat", "cat"), ("s", "cats")] {
            stage.screen.click(CGPoint(x: 150, y: 20))
            stageFrames(size, 2, step: 0.5)
            XCTAssertNil(page.painter.field)
            let session = try XCTUnwrap(page.editorSession)
            typeText(0, session: session, text: text)
            stageFrames(size, 1, step: 0.1)
            XCTAssertEqual(view.runtime.value(of: "query"), .string(query))
        }
        XCTAssertEqual(view.runtime.value(of: "log"), .string("true true, "))
        for (query, log) in [("", "true true, "), ("", "true true, false false, ")] {
            stage.screen.click(CGPoint(x: 183, y: 20))
            stageFrames(size, 2, step: 0.5)
            XCTAssertEqual(view.runtime.value(of: "query"), .string(query))
            XCTAssertEqual(view.runtime.value(of: "log"), .string(log))
        }
        window.makeFirstResponder(nil)
        view.removeFromSuperview()
    }
}
