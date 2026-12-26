@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import XCTest

final class ToggleDragTests: ScreenTestCase {
    override var size: CGSize { CGSize(width: 44, height: 24) }

    private func drag(_ screen: Screen, from x: CGFloat, by steps: CGFloat...) -> [String] {
        events = []
        screen.down(CGPoint(x: x, y: 12), button: 0, clicks: 1, modifiers: 0)
        for dx in steps { screen.move(CGPoint(x: x + dx, y: 12), held: true) }
        screen.up(CGPoint(x: x + (steps.last ?? 0), y: 12), button: 0, clicks: 1, modifiers: 0)
        screen.frame(screen.initialSize, scale: 1, time: 0)
        return events
    }

    func testASwitchFollowsTheDragInsteadOfTheClick() throws {
        for on in [false, true] {
            let toward: CGFloat = on ? -1 : 1, turned = ["on \(!on)"]
            let source = "Toggle(value: \(on)).onChange { emit(\"on\", newValue) }"
            XCTAssertEqual(drag(try open(source), from: 20), turned)
            XCTAssertEqual(drag(try open(source), from: 20, by: toward * 2), turned)
            XCTAssertEqual(drag(try open(source), from: 20, by: toward * 5), [])
            XCTAssertEqual(drag(try open(source), from: 20, by: toward * 9), turned)
            XCTAssertEqual(drag(try open(source), from: 20, by: toward * -12), [])
            XCTAssertEqual(drag(try open(source), from: 20, by: toward * 12, 0), [])
            XCTAssertEqual(drag(try open(source), from: 20, by: toward * 90), turned, "released outside of the switch")
        }
    }

    func testADisabledSwitchTapsOnAClickButNotOnADrag() throws {
        let source = "Toggle(value: false).onTap { emit(\"tap\") }.disabled(true)"
        XCTAssertEqual(drag(try open(source), from: 20), ["tap"])
        XCTAssertEqual(drag(try open(source), from: 20, by: 1), ["tap"])
        XCTAssertEqual(drag(try open(source), from: 20, by: 8), [])
        XCTAssertEqual(drag(try open(source), from: 20, by: 8, 0), [])
    }

    func testADraggedSwitchTapsAtItsCenter() throws {
        let source = "state on = false\nToggle(isOn: $on).onTap { emit(\"tap\", x, y) }"
        XCTAssertEqual(drag(try open(source), from: 10, by: 9), ["tap 22 12"])
        XCTAssertEqual(drag(try open(source), from: 10, by: 90), ["tap 22 12"], "released outside of the switch")
        XCTAssertEqual(drag(try open(source), from: 10), ["tap 10 12"])
    }

    func testAPaddedSwitchTurnsHalfwayAlongItsOwnTrack() throws {
        let source = "Toggle(value: false).onChange { emit(\"on\", newValue) }.padding(10).frame(width: 108, height: 68)", size = CGSize(width: 108, height: 68)
        XCTAssertEqual(drag(try open(source, size: size), from: 40, by: 13), [])
        XCTAssertEqual(drag(try open(source, size: size), from: 40, by: 16), ["on true"])
        XCTAssertEqual(drag(try open(source, size: size), from: 4, by: 16), ["on true"])
    }

    func testADragWritesTheBindingBeforeTheTapSeesIt() throws {
        let screen = try open("state on = false\nToggle(isOn: $on).onTap { emit(\"tap\", on) }")
        XCTAssertEqual(drag(screen, from: 10, by: 12), ["tap true"])
        XCTAssertEqual(drag(screen, from: 30, by: 8), [])
        XCTAssertEqual(drag(screen, from: 30, by: -12), ["tap false"])
    }

    func testASwitchTurnsTheRowThatOwnsIt() throws {
        let screen = try open("""
        state on = false
        HStack { Spacer(); Toggle(value: on).frame(width: 44, height: 24) }.frame(width: 100, height: 24)
            .onTap { on = !on; emit("row", on) }.onDrag { emit("drag") }
        """, size: CGSize(width: 100, height: 24))
        XCTAssertEqual(drag(screen, from: 66, by: 12), ["row true"])
        XCTAssertEqual(drag(screen, from: 80, by: 5), [])
        XCTAssertEqual(drag(screen, from: 80, by: -12), ["row false"])
        XCTAssertEqual(drag(screen, from: 10, by: 12), ["drag", "drag"])
    }

    func testEscapeAndADisabledSwitchLeaveTheValue() throws {
        let screen = try open("Toggle(value: false).onChange { emit(\"on\", newValue) }")
        for dx in [0, 12] as [CGFloat] {
            screen.down(CGPoint(x: 10, y: 12), button: 0, clicks: 1, modifiers: 0)
            screen.move(CGPoint(x: 10 + dx, y: 12), held: true)
            XCTAssertTrue(screen.takes("escape", modifiers: 0))
            XCTAssertNil(screen.painter.toggleDrag)
            screen.up(CGPoint(x: 10 + dx, y: 12), button: 0, clicks: 1, modifiers: 0)
        }
        XCTAssertEqual(events, [])
        XCTAssertFalse(screen.cancelToggle())
        XCTAssertEqual(drag(try open("Toggle(value: false).disabled(true).onChange { emit(\"on\", newValue) }"), from: 10, by: 12), [])
    }

    func testASwitchDisabledDuringADragSkipsTapOnRelease() throws {
        let screen = try open("""
        state on = false
        state locked = false
        on lock() { locked = true }
        Toggle(isOn: $on).disabled(locked).onTap { emit("tap", on) }
        """)
        events = []
        screen.down(CGPoint(x: 10, y: 12), button: 0, clicks: 1, modifiers: 0)
        screen.move(CGPoint(x: 22, y: 12), held: true)
        _ = screen.runtime.handle("lock", [])
        screen.frame(size, scale: 1, time: 0)
        screen.up(CGPoint(x: 22, y: 12), button: 0, clicks: 1, modifiers: 0)
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(events, [])
        XCTAssertEqual(screen.runtime.value(of: "on"), .bool(false))
    }

    func testASwitchDisabledDuringADragInsideATappableRowGoesBackAndTheRowIsTapped() throws {
        let screen = try open("""
        state locked = false
        on lock() { locked = true }
        HStack { Spacer(); Toggle(value: false).disabled(locked).frame(width: 44, height: 24) }.frame(width: 100, height: 24).onTap { emit("row") }
        """, size: CGSize(width: 100, height: 24))
        events = []
        screen.down(CGPoint(x: 66, y: 12), button: 0, clicks: 1, modifiers: 0)
        screen.move(CGPoint(x: 78, y: 12), held: true)
        _ = screen.runtime.handle("lock", [])
        screen.frame(CGSize(width: 100, height: 24), scale: 1, time: 0)
        screen.up(CGPoint(x: 78, y: 12), button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(events, ["row"])
        XCTAssertTrue(screen.painter.toggleChoices.isEmpty)
    }

    func testAMirroredSwitchTurnsOnTowardsTheLeft() throws {
        let source = "Toggle(value: false).flipsForRightToLeft().onChange { emit(\"on\", newValue) }"
        XCTAssertEqual(drag(try open(source, rightToLeft: true), from: 30, by: -12), ["on true"])
        XCTAssertEqual(drag(try open(source, rightToLeft: true), from: 30, by: 12), [])
    }

    func testAHeldSwitchIsDrawnOnTheSideOfThePointer() throws {
        let requested = GlassSetting.requested
        GlassSetting.requested = .flat
        defer { GlassSetting.requested = requested }
        func shot(_ on: Bool, dx: CGFloat?) throws -> Data {
            let screen = try Screen(document: LoomCompiler.compile("Toggle(value: \(on)).onChange { emit(\"on\", newValue) }"), title: "", size: size, state: [:])
            let file = temporaryFile(".png")
            let held = dx.map { ["--mouse-down", "20,12", "--mouse-drag", "\(20 + $0),12"] } ?? []
            XCTAssertTrue(try Desktop.run(screen, Options(["toggle.loom", "--shot", file.path] + held)))
            return try Data(contentsOf: file)
        }
        let off = try shot(false, dx: nil), on = try shot(true, dx: nil)
        XCTAssertNotEqual(off, on)
        XCTAssertEqual(try shot(false, dx: 14), on)
        XCTAssertEqual(try shot(true, dx: -14), off)
        XCTAssertNotEqual(try shot(false, dx: 6), off)
    }
}
