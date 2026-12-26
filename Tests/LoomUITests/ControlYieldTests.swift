import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ControlYieldTests: LoomUITestCase {
    private func surface(yields: Bool) throws -> LoomView {
        try hostedView("""
        state presses = 0
        state pinches = 0
        state cancels = 0
        state taps = 0
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 400, height: 300)
                .onDrag { }
                .onPress { if pressed { presses += 1 } }
                .onMagnify {
                    pinches += 1
                    if cancelled { cancels += 1 }
                }
                .onScroll { }
                .yieldsToControls(\(yields))
                .id("surface")
            Rect().frame(width: 80, height: 60).margin(leading: 100, top: 50).onTap { taps += 1 }.id("control")
            ScrollView {
                Rect().frame(width: 80, height: 400)
            }.frame(width: 80, height: 100).margin(leading: 250, top: 50).id("list")
        }
        """)
    }

    private let control = CGPoint(x: 130, y: 70)
    private let scrolling = CGPoint(x: 280, y: 90)
    private let empty = CGPoint(x: 20, y: 250)

    func testADragSurfaceYieldsToAControlAboveItWhenAskedTo() throws {
        let view = try surface(yields: true)
        view.gestureMouseDown(control)
        XCTAssertNil(view.gestures.drag)
        view.gestureMouseDown(scrolling)
        XCTAssertNil(view.gestures.drag)
        view.gestureMouseDown(empty)
        XCTAssertNotNil(view.gestures.drag)
        XCTAssertTrue(view.gestureMouseDragged(CGPoint(x: 30, y: 250)))
        _ = view.gestureMouseUp(CGPoint(x: 30, y: 250))
    }

    func testWithoutTheModifierTheSurfaceStillArmsOverControls() throws {
        let view = try surface(yields: false)
        view.gestureMouseDown(control)
        XCTAssertNotNil(view.gestures.drag)
        view.gestureMouseDown(scrolling)
        XCTAssertNotNil(view.gestures.drag)
    }

    func testAPressSurfaceYieldsToo() throws {
        let view = try surface(yields: true)
        view.pressBegin(at: control)
        XCTAssertNil(view.gestures.press)
        view.pressBegin(at: empty)
        XCTAssertNotNil(view.gestures.press)
        XCTAssertEqual(number(view, "presses"), 1, accuracy: 0.0001)
        view.pressEnd(at: empty)
        let plain = try surface(yields: false)
        plain.pressBegin(at: control)
        XCTAssertNotNil(plain.gestures.press)
    }

    func testAScrollSurfaceYieldsOnlyToAScrollViewAbove() throws {
        let view = try surface(yields: true)
        XCTAssertFalse(view.gestureScroll(at: scrolling, phase: .began, momentum: [], dx: 0, dy: 5, timestamp: 1))
        XCTAssertFalse(view.gestureScroll(at: scrolling, phase: [], momentum: [], dx: 0, dy: 5, timestamp: 2))
        XCTAssertTrue(view.gestureScroll(at: control, phase: [], momentum: [], dx: 0, dy: 5, timestamp: 3))
        XCTAssertTrue(view.gestureScroll(at: empty, phase: [], momentum: [], dx: 0, dy: 5, timestamp: 4))
        let plain = try surface(yields: false)
        XCTAssertTrue(plain.gestureScroll(at: scrolling, phase: [], momentum: [], dx: 0, dy: 5, timestamp: 1))
    }

    func testPinchYieldsAndReportsACancelledGesture() throws {
        let view = try surface(yields: true)
        XCTAssertFalse(view.gestureMagnify(at: control, phase: .began, magnification: 0.1))
        XCTAssertEqual(number(view, "pinches"), 0, accuracy: 0.0001)
        XCTAssertTrue(view.gestureMagnify(at: empty, phase: .began, magnification: 0.1))
        XCTAssertTrue(view.gestureMagnify(at: empty, phase: .cancelled, magnification: 0))
        XCTAssertEqual(number(view, "pinches"), 2, accuracy: 0.0001)
        XCTAssertEqual(number(view, "cancels"), 1, accuracy: 0.0001)
        XCTAssertTrue(view.gestureMagnify(at: empty, phase: .began, magnification: 0.1))
        XCTAssertTrue(view.gestureMagnify(at: empty, phase: .ended, magnification: 0))
        XCTAssertEqual(number(view, "cancels"), 1, accuracy: 0.0001)
    }

    func testAMenuSurfaceYieldsToAControlWithoutAMenuAndKeepsTheControlsOwnMenu() throws {
        let source = """
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 400, height: 300).onMenu { }.yieldsToControls(YIELDS).id("surface")
            Rect().frame(width: 80, height: 60).margin(leading: 100, top: 50).onTap { }.id("control")
            Rect().frame(width: 80, height: 60).margin(leading: 250, top: 50).onTap { }.onMenu { }.id("menuControl")
        }
        """
        let view = try hostedView(source.replacingOccurrences(of: "YIELDS", with: "true"))
        XCTAssertNil(view.contextMenuElement(at: control))
        XCTAssertEqual(view.contextMenuElement(at: CGPoint(x: 280, y: 70))?.style.id, "menuControl")
        XCTAssertEqual(view.contextMenuElement(at: empty)?.style.id, "surface")
        let plain = try hostedView(source.replacingOccurrences(of: "YIELDS", with: "false"))
        XCTAssertEqual(plain.contextMenuElement(at: control)?.style.id, "surface")
        let text = try hostedView("""
        ZStack(alignment: .topLeading) {
            VStack { Text("Copyable").selectable().frame(width: 400, height: 300) }.onMenu { }.yieldsToControls()
            Rect().frame(width: 80, height: 60).margin(leading: 100, top: 50).onTap { }
        }
        """)
        XCTAssertFalse(text.openContextMenu(NSEvent(), at: control))
        XCTAssertTrue(text.openContextMenu(NSEvent(), at: empty))
    }

    func testAnElementCanDeclineKeyboardFocusForPressesOnIt() throws {
        let view = try hostedView("""
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 400, height: 300).onPress { }.takesFocus(false).id("surface")
            Rect().frame(width: 80, height: 60).margin(leading: 100, top: 50).onTap { }.id("control")
            Rect().frame(width: 80, height: 60).margin(leading: 250, top: 50).onPress { }.takesFocus(true).id("keeps")
        }
        """)
        XCTAssertTrue(view.runtime.declinesFocus)
        XCTAssertTrue(view.pointerDeclinesFocus(at: CGPoint(x: 20, y: 250)))
        XCTAssertFalse(view.pointerDeclinesFocus(at: CGPoint(x: 130, y: 70)))
        XCTAssertFalse(view.pointerDeclinesFocus(at: CGPoint(x: 280, y: 70)))
    }

    func testDocumentsWithoutTakesFocusPayNothing() throws {
        let view = try surface(yields: false)
        XCTAssertFalse(view.runtime.declinesFocus)
        XCTAssertFalse(view.pointerDeclinesFocus(at: empty))
    }
}
