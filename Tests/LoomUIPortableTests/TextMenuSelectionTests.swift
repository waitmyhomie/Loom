import Foundation
import LoomCompiler
@testable import LoomCore
@testable import LoomUI
import XCTest

final class TextMenuSelectionTests: XCTestCase {
    private let string: NSString = "Read the docs today"
    private let word = NSRange(location: 0, length: 4)
    private let link = NSRange(location: 9, length: 4)

    private func menu(_ kind: LoomTextMenuKind = .anywhere, selected: NSRange? = nil, link: NSRange? = nil, header: String? = nil,
                      selectionOnly: Bool = false, native: Bool = false, word: NSRange? = nil) -> LoomTextMenuSelection? {
        LoomTextMenuSelection(kind: kind, string: string, selected: selected, hasLink: link != nil || header != nil, linkRange: link, linkHeader: header,
                              selectionOnly: selectionOnly, nativeSelection: native, word: { word })
    }

    func testTheSelectionComesBeforeTheLinkAndTheWord() throws {
        let selected = NSRange(location: 5, length: 8)
        let menu = try XCTUnwrap(menu(selected: selected, link: link, word: word))
        XCTAssertEqual(menu.range, selected)
        XCTAssertEqual(menu.text, "the docs")
        XCTAssertEqual(menu.linkText, "docs")
        XCTAssertEqual(menu.attributedRange, selected)
        XCTAssertEqual(self.menu(link: link, word: word)?.text, "docs")
        XCTAssertEqual(self.menu(word: word)?.text, "Read")
    }

    func testASelectionOutsideTheTextIsLeftOut() {
        for selected in [NSRange(location: NSNotFound, length: 0), NSRange(location: 3, length: 0), NSRange(location: 15, length: 9), NSRange(location: 3, length: Int.max)] {
            XCTAssertEqual(menu(selected: selected, word: word)?.range, word)
            XCTAssertNil(menu(.linksOrSelection, selected: selected, word: word))
        }
        XCTAssertNil(menu(word: NSRange(location: 15, length: 9))?.range)
    }

    func testACopyRangeCannotSplitASurrogatePair() {
        let string: NSString = "a🙂b"
        func menu(_ range: NSRange) -> LoomTextMenuSelection? {
            LoomTextMenuSelection(kind: .anywhere, string: string, selected: range, hasLink: false, linkRange: nil, linkHeader: nil,
                                  selectionOnly: false, nativeSelection: false, word: { nil })
        }
        XCTAssertEqual(menu(NSRange(location: 1, length: 2))?.text, "🙂")
        XCTAssertNil(menu(NSRange(location: 1, length: 1)))
        XCTAssertNil(menu(NSRange(location: 2, length: 1)))
    }

    func testSelectableTextNeedsALinkOrASelection() {
        XCTAssertNil(menu(.linksOrSelection, word: word))
        XCTAssertEqual(menu(.linksOrSelection, link: link)?.range, link)
        XCTAssertEqual(menu(.linksOrSelection, selected: word)?.range, word)
    }

    func testAQuoteHeaderIsTheTextOfItsLink() throws {
        let menu = try XCTUnwrap(menu(header: "Source"))
        XCTAssertNil(menu.range)
        XCTAssertEqual(menu.text, "Source")
        XCTAssertEqual(menu.linkText, "Source")
        XCTAssertNil(menu.attributedRange)
    }

    func testWithoutARangeTheWholeTextIsMeant() {
        XCTAssertEqual(menu()?.text, string as String)
        XCTAssertEqual(menu()?.attributedRange, NSRange(location: 0, length: string.length))
        XCTAssertNil(menu(native: true)?.attributedRange)
        XCTAssertEqual(menu(selectionOnly: true, native: true)?.text, "")
    }

    func testTextMenuKindAndViewSwipeRules() throws {
        let doc = try LoomCompiler.compile("""
            state hit = 0
            VStack {
                Text("plain").id("plain")
                Text("sel").selectable().id("sel")
                VStack { Text("linked").selectable().id("linked") }.onLink { hit = 1 }
                Text("hidden").selectable().hidden().id("hidden")
                Spacer().onSwipe { hit = 1 }.disabled(true).id("disabled")
                Spacer().onSwipe { hit = 1 }.id("swipe")
            }
            """)
        let session = LoomLayoutSession(document: doc, measurer: FixedTextMeasurer(text: CGSize(width: 40, height: 12)))
        let root = session.layout(in: CGSize(width: 200, height: 200))
        func element(_ id: String) throws -> Element { try XCTUnwrap(LoomInputLookup.element(id: id, in: root)) }
        XCTAssertNil(LoomTextMenuKind.of(try element("plain")) { false })
        XCTAssertEqual(LoomTextMenuKind.of(try element("sel")) { false }, .linksOrSelection)
        XCTAssertEqual(LoomTextMenuKind.of(try element("linked")) { false }, .linksOrSelection)
        XCTAssertEqual(LoomTextMenuKind.of(try element("linked")) { true }, .anywhere)
        XCTAssertNil(LoomTextMenuKind.of(try element("hidden")) { true })

        let target = try element("swipe")
        XCTAssertFalse(LoomViewSwipe.takes(try element("disabled")))
        XCTAssertTrue(LoomViewSwipe.takes(target))
        var swipe = LoomViewSwipe()
        XCTAssertTrue(swipe.wheel(phase: .began, dx: 0, dy: 0, hit: { target }).consumed)
        XCTAssertTrue(swipe.wheel(phase: .changed, dx: -60, dy: 0, hit: { nil }).consumed)
        let ended = swipe.wheel(phase: .ended, dx: 0, dy: 0, hit: { nil })
        XCTAssertTrue(ended.consumed)
        XCTAssertEqual(ended.fired?.1, target.style.onSwipe)
        XCTAssertEqual(ended.fired?.2, 1)
        target.storedDirection = Element.directionRTL
        XCTAssertEqual(LoomViewSwipe.triggered(target, dx: -60)?.direction, -1)
    }
}
