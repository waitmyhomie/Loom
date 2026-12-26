@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import LoomNavigation
@testable import LoomUI
import XCTest

final class SlotFadeStageTests: OpenStageTestCase {
    private let size = CGSize(width: 200, height: 200)

    private func document(_ source: String, _ size: CGSize) throws -> LoomView {
        LoomView(document: try LoomCompiler.compile("meta background = \"clear\"\n" + source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(origin: .zero, size: size), trust: .app)
    }

    private func show(_ stops: String, duration: Double = 0, turn: CGFloat = 0, in holder: LoomHostView = LoomHostView(frame: .zero)) throws -> LoomView {
        let page = LoomHostView(frame: .zero), content = try document("Rect().fill(\"#ff0000\").frame(width: 120, height: 100)", CGSize(width: 120, height: 100))
        page.addSubview(content)
        content.frameCenterRotation = turn
        let view = try document("""
        state stops = \(stops)
        state top = 50
        ZStack(alignment: .topLeading) {
            Rect().fill("#ffffff").frame(width: 200, height: 200)
            Media("slot").frame(width: 120, height: 100).mask(["verticalFade": stops, "duration": \(duration), "curve": "linear"]).margin(leading: 40, top: top)
        }
        """, size)
        let slot = LoomViewSlot(page)
        view.media = { _, _ in slot }
        holder.frame = CGRect(origin: .zero, size: size)
        holder.addSubview(view)
        window = LoomViewWindow(size: size)
        window.root.addSubview(holder)
        stage = try DesktopStage(window, title: "Fade")
        stage.show()
        draw()
        return view
    }

    private func draw() { stageFrames(size, 2, step: 0.5) }

    private func strengths(_ rows: [Int], x: Int = 100) throws -> [Double] {
        let picture = try XCTUnwrap(TestPNG.decode(captureData(size)))
        return rows.map { row in
            let color = picture.rgb(x, row)
            XCTAssertEqual(color.r, 255, "\(x), \(row)")
            XCTAssertEqual(color.g, color.b, "\(x), \(row)")
            return 1 - Double(color.g) / 255
        }
    }

    private func check(_ rows: [Int], _ expected: [Double], x: Int = 100, _ message: String = "", line: UInt = #line) throws {
        for (row, (shown, expected)) in zip(rows, zip(try strengths(rows, x: x), expected)) { XCTAssertEqual(shown, expected, accuracy: 0.02, "\(message) row \(row)", line: line) }
    }

    private var hasGroup: Bool {
        guard case let .list(views)? = stage.screen.runtime.value(of: "views") else { return false }
        return views.contains { if case let .record(view) = $0 { view["members"] != nil } else { false } }
    }

    func testTheContentOfASlotFadesOutAtBothEnds() throws {
        let view = try show("[0.4, 0.8]")
        try check([49, 50, 60, 70, 80, 89, 90, 110, 129, 130, 140, 149, 150], [0, 0.0125, 0.2625, 0.5125, 0.7625, 0.9875, 1, 1, 1, 0.975, 0.475, 0.025, 0])
        for x in [39, 160] { try check([60, 100, 140], [0, 0, 0], x: x) }
        for x in [40, 159] { try check([70, 100], [0.5125, 1], x: x) }
        view.runtime.set("stops", .list([.double(0), .double(0.5)]))
        view.updateNow()
        draw()
        try check([49, 50, 99, 125, 149, 150], [0, 1, 1, 0.49, 0.01, 0], "only the lower end")
        XCTAssertTrue(hasGroup)
        view.runtime.set("stops", .list([.double(0), .double(1)]))
        view.updateNow()
        draw()
        try check([49, 50, 100, 149, 150], [0, 1, 1, 1, 0], "nothing is hidden")
        XCTAssertFalse(hasGroup, "an open slot is drawn without a group")
    }

    func testAFadeKeepsItsPlaceInASlotThatIsPartlyOutsideTheWindow() throws {
        let view = try show("[0.4, 0.8]")
        for (top, rows, expected) in [(-50, [0, 29, 40, 49, 50], [1, 1, 0.475, 0.025, 0]), (-20, [0, 10, 20, 70, 80], [0.5125, 0.7625, 1, 0.475, 0]),
                                      (110, [109, 110, 130, 189, 199], [0, 0.0125, 0.5125, 1, 0.525]), (150, [149, 150, 170, 190, 199], [0, 0.0125, 0.5125, 1, 1])] as [(Int, [Int], [Double])] {
            view.runtime.set("top", .int(top))
            view.updateNow()
            draw()
            try check(rows, expected, "from \(top)")
        }
    }

    func testAFadeMovesOnTheScreenAndThenRests() throws {
        let view = try show("[0, 1]", duration: 0.2)
        var time = LoomHostMotion.now()
        LoomHostMotion.now = { time }
        view.runtime.set("stops", .list([.double(0.5), .double(1)]))
        view.updateNow()
        for (passed, expected, moves) in [(0.1, [0, 0.02, 0.42, 0.98, 1, 1, 0], true), (0.2, [0, 0.01, 0.21, 0.49, 0.99, 1, 0], false)] as [(Double, [Double], Bool)] {
            time += passed
            draw()
            try check([49, 50, 60, 74, 99, 149, 150], expected, "after \(passed)")
            XCTAssertEqual(LoomHostMotion.isRunning, moves)
        }
    }

    func testAFadeTurnsAndMirrorsWithItsContent() throws {
        _ = try show("[0.4, 1]", turn: 180)
        try check([50, 100, 109, 130, 149], [1, 1, 1, 0.4875, 0.0125], "turned")
        let container = LoomNativeContainerView(frame: .zero)
        container.mirror = CGPoint(x: 1, y: -1)
        _ = try show("[0.4, 1]", in: container)
        try check([49, 50, 109, 130, 149, 150], [0, 1, 1, 0.4875, 0.0125, 0], "mirrored")
    }
}
