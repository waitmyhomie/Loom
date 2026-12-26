@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import XCTest

final class VanishedControlTests: ScreenTestCase {
    override var size: CGSize { CGSize(width: 200, height: 100) }
    override var holdsClock: Bool { true }
    private let ways = ["removed", "removed parent", "hidden", "hidden parent"]

    private func open(_ control: String) throws -> Screen {
        try super.open("""
        state gone = ""
        state days = [1704067200.0, 1704153600.0, 1704240000.0]
        state series = [["id": "a", "name": "A", "values": [1.0, 3.0, 2.0]]]
        VStack(spacing: 0, alignment: .leading) {
            if gone != "removed parent" {
                HStack(spacing: 0) {
                    if gone != "removed" { \(control).onChange { emit("change") }.hidden(gone == "hidden").disabled(gone == "disabled") }
                }.hidden(gone == "hidden parent").busy(gone == "busy")
            }
        }
        """)
    }

    private func change(_ screen: Screen, to gone: String, at time: Double) {
        screen.show(["gone": .string(gone)])
        screen.frame(size, scale: 1, time: time)
    }

    private func embed(_ child: Screen, in source: String = """
        VStack {
            if gone != "removed" { Media("screen:child").frame(width: 200, height: 100).hidden(gone == "hidden") }
        }.frame(width: 200, height: 100).onDoubleTap { emit("around") }
        """) throws -> Screen {
        let window = try Screen(document: LoomCompiler.compile("state gone = \"\"\n" + source), title: "", size: size, state: [:])
        window.clock.uptime = { 0 }
        window.emitted = child.emitted
        window.embedded = { $0 == "screen:child" ? child : nil }
        window.frame(size, scale: 1, time: 0)
        return window
    }

    private func drag(_ control: String, gone: String, embedded: Bool = false) throws -> [String] {
        let child = try open(control), screen = try embedded ? embed(child) : child, isVertical = control.contains("vertical")
        let end = isVertical ? CGPoint(x: 15, y: 12) : CGPoint(x: 185, y: 20)
        screen.down(CGPoint(x: 15, y: isVertical ? 10 : 47), button: 0, clicks: 1, modifiers: 0)
        change(screen, to: gone, at: 0.1)
        if ways.contains(gone) { XCTAssertNil(child.painter.scrub, "\(gone) \(control)") }
        events = []
        screen.move(end, held: true)
        screen.up(end, button: 0, clicks: 1, modifiers: 0)
        screen.frame(size, scale: 1, time: 1)
        XCTAssertNil(child.painter.scrub)
        return events
    }

    private let controls = [
        "Slider(0, min: 0, max: 100).frame(width: 200, height: 100)",
        "Slider(0, min: 0, max: 100, knob: 16).frame(width: 200, height: 100)",
        "Slider(0, min: 0, max: 100, lineWidth: 3).linear([:]).frame(width: 200, height: 100)",
        "Slider(0, min: 0, max: 100, lineWidth: 3).linear([\"live\": false]).frame(width: 200, height: 100).onScrub { if phase == \"move\" { emit(\"move\") } }",
        "Slider(50, min: 0, max: 100, vertical: true).frame(width: 30, height: 100)",
        "StepSlider(value: 0, steps: [\"A\", \"B\", \"C\"]).padding(h: 14, v: 12).frame(width: 200, height: 70)",
        "ColorPicker(color: \"#2481cc\").frame(width: 200, height: 100)",
        "ChartPreview(type: .line, series: series, x: days, range: [0.0, 0.4]).frame(width: 200, height: 100)",
    ]

    func testADragOfAControlThatDisappearedChangesNothing() throws {
        for control in controls {
            XCTAssertFalse(try drag(control, gone: "").isEmpty, control)
            for gone in ways { XCTAssertEqual(try drag(control, gone: gone), [], "\(gone) \(control)") }
        }
    }

    func testADragOfADisabledOrBusyControlChangesNothing() throws {
        for control in controls {
            for gone in ["disabled", "busy"] { XCTAssertEqual(try drag(control, gone: gone), [], "\(gone) \(control)") }
        }
    }

    func testADragGoesOnWhenTheSliderIsNoLongerBusy() throws {
        let screen = try open(controls[0])
        screen.down(CGPoint(x: 15, y: 47), button: 0, clicks: 1, modifiers: 0)
        for (time, gone, expected) in [(0.1, "busy", []), (0.2, "", ["change"])] {
            change(screen, to: gone, at: time)
            events = []
            screen.move(CGPoint(x: 100 + time * 100, y: 47), held: true)
            XCTAssertEqual(events, expected, gone)
        }
    }

    func testALongPressOfAViewThatDisappearedDoesNotRun() throws {
        for view in ["Rect().frame(width: 200, height: 100)", "Button(\"Send\") { }.frame(width: 200, height: 100)"] {
            for gone in [""] + ways {
                let screen = try open(view + ".onLongPress { emit(\"hold\") }")
                screen.down(CGPoint(x: 15, y: 47), button: 0, clicks: 1, modifiers: 0)
                change(screen, to: gone, at: 0.1)
                screen.frame(size, scale: 1, time: 1)
                XCTAssertEqual(events, gone.isEmpty ? ["hold"] : [], "\(gone) \(view)")
            }
        }
    }

    func testADragInAScreenThatWentAwayChangesNothing() throws {
        for control in controls {
            XCTAssertFalse(try drag(control, gone: "", embedded: true).isEmpty, control)
            for gone in ["removed", "hidden"] { XCTAssertEqual(try drag(control, gone: gone, embedded: true), [], "\(gone) \(control)") }
        }
    }

    func testADragInAScreenThatScrolledAwayGoesOn() throws {
        let media = "Media(\"screen:child\").frame(width: 200, height: 100)"
        for list in ["VStack(spacing: 0) { \(media); Rect().frame(width: 200, height: 8000) }",
                     "List(spacing: 0) { for row in range(200) key row { if row == 0 { \(media) } else { Rect().frame(width: 200, height: 40) } } }"] {
            let child = try open(controls[0])
            let window = try embed(child, in: "ScrollView { \(list) }.fillWidth().fillHeight()")
            window.down(CGPoint(x: 15, y: 47), button: 0, clicks: 1, modifiers: 0)
            window.scroll(CGPoint(x: 15, y: 47), dx: 0, dy: -4000, precise: true)
            for time in [0.1, 0.2] { window.frame(size, scale: 1, time: time) }
            XCTAssertFalse(window.nested.values.contains { $0 === child }, list)
            events = []
            window.move(CGPoint(x: 185, y: 47), held: true)
            XCTAssertEqual(events, ["change"], list)
            window.up(CGPoint(x: 185, y: 47), button: 0, clicks: 1, modifiers: 0)
        }
    }

    func testAScrubInAScreenThatWentAwayReportsNoEnd() throws {
        let slider = "Slider(0, min: 0, max: 100, lineWidth: 3).linear([\"live\": false]).frame(width: 200, height: 100).onScrub { if phase == \"end\" { emit(\"end\") } }"
        for gone in ["", "removed", "hidden"] {
            let window = try embed(open(slider)), point = CGPoint(x: 15, y: 47)
            window.down(point, button: 0, clicks: 1, modifiers: 0)
            change(window, to: gone, at: 0.1)
            window.up(point, button: 0, clicks: 1, modifiers: 0)
            XCTAssertEqual(events.filter { $0 == "end" }, gone.isEmpty ? ["end"] : [], gone)
        }
    }

    func testAClickInAScreenThatWentAwayDoesNothing() throws {
        let point = CGPoint(x: 15, y: 47)
        for (handler, clicks) in [("onTap", 1), ("onDoubleTap", 2)] {
            for gone in ["", "removed", "hidden"] {
                let window = try embed(open("Rect().frame(width: 200, height: 100).\(handler) { emit(\"click\") }"))
                window.down(point, button: 0, clicks: clicks, modifiers: 0)
                change(window, to: gone, at: 0.1)
                window.up(point, button: 0, clicks: clicks, modifiers: 0)
                XCTAssertEqual(events, gone.isEmpty ? ["click"] : [], "\(gone) \(handler)")
            }
        }
    }

    func testALongPressInAScreenThatWentAwayDoesNotRunWhenItComesBack() throws {
        for gone in ["", "removed", "hidden"] {
            let window = try embed(open("Rect().frame(width: 200, height: 100).onLongPress { emit(\"hold\") }"))
            window.down(CGPoint(x: 15, y: 47), button: 0, clicks: 1, modifiers: 0)
            change(window, to: gone, at: 0.1)
            change(window, to: "", at: 0.2)
            window.frame(size, scale: 1, time: 1)
            XCTAssertEqual(events, gone.isEmpty ? ["hold"] : [], gone)
        }
    }
}
