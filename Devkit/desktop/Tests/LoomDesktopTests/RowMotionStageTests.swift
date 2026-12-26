@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
@testable import LoomNavigation
@testable import LoomUI
import XCTest

final class RowMotionStageTests: OpenStageTestCase {
    private let size = CGSize(width: 60, height: 160)
    private var view: LoomView!
    private var start = 0.0
    private var hostStart = 0.0
    private var shown = 0.0
    private var parts: [String: CGFloat] = [:]
    private var screen: Screen? { view.surface as? Screen }

    override func tearDown() {
        super.tearDown()
        Desktop.draw = nil
        Desktop.ahead += 2
        view = nil
    }

    private func showList(_ source: String? = nil, documents: Bool = false) throws {
        let window = LoomViewWindow(size: size), page = try LoomCompiler.compile("Rect().fill(\"#000000\").frame(width: 20, height: 20)"), context = LoomUIContext(theme: .light, localize: { $0 })
        view = LoomView(document: try LoomCompiler.compile(source ?? """
        state rows = [1, 2, 3]
        VStack(alignment: .leading, spacing: 20) {
            for row in rows key row {
                HStack(spacing: 0) {
                    Rect().fill("#000000").frame(width: 20, height: 20)
                    Media("sticker").frame(width: 20, height: 20)
                    Media("view").frame(width: 20, height: 20)
                }.cornerRadius(4).clip().id("row-\\(row)")
            }
            Spacer()
        }.frame(width: 60, height: 160).background("#ffffff")
        """), context: context, frame: window.root.bounds, trust: .app)
        view.hostedLayers = { element in
            guard element.style.image == "sticker" else { return nil }
            let layer = LoomDocumentLayer()
            if documents { layer.host = LoomLayerHost(document: page, context: context, size: CGSize(width: 20, height: 20)) } else { layer.backgroundColor = .black }
            return LoomHostedArtwork(layer)
        }
        view.media = { _, _ in
            let hosted = LoomHostView(frame: .zero)
            hosted.backgroundColor = .black
            return LoomHostedControl(hosted)
        }
        window.root.addSubview(view)
        view.updateNow()
        stage = try DesktopStage(window, title: "Rows")
        stage.show()
        stageFrames(size, 2, step: 0.5)
        let screen = try XCTUnwrap(view.surface as? Screen)
        (start, hostStart) = (screen.clock.now + 1, max(LoomHostMotion.now(), LoomHostMotion.latest) + 1)
        for clock in [screen.clock, stage.screen.clock] { clock.uptime = { 0 } }
    }

    private func showMessage(_ source: String? = nil) throws -> LoomRowMotion {
        try showList(source ?? """
        state head = 0
        state lines = 1
        VStack(alignment: .leading, spacing: 0) {
            Rect().frame(width: 10, height: head)
            VStack(alignment: .leading, spacing: 0) {
                Image("text").frame(width: 60, height: 20)
                if lines > 1 { Image("more").frame(width: 60, height: 30) }
                HStack(spacing: 0) { Image("time").frame(width: 20, height: 10) }
                Image("mark").frame(width: 20, height: 10).animation(0.2)
            }.background("#ffffff").id("row-1")
            Spacer()
        }.frame(width: 60, height: 160)
        """)
        screen?.painter.art = { [unowned self] name, canvas, rect in
            parts[name] = canvas.t.bounds(rect).minY
            return true
        }
        show(at: 0)
        return LoomRowMotion(policy: LoomRowMotionPolicy(document: try LoomCompiler.compile("""
        meta duration = 0.4
        meta curve = "linear"
        state entryDirectives = map(range(128), n => (floor(n / 4) % 2 == 1 ? 1 : 0) + (floor(n / 32) % 2 == 1 ? 4 : 0))
        state clippingDirectives = map(range(32), n => n >= 16)
        Spacer()
        """)))
    }

    private func change(_ state: [String: Int], _ motion: LoomRowMotion, _ plan: LoomRowMotionPlan = LoomRowMotionPlan(slides: true, resizes: true), animated duration: Double = 0) {
        func rows() -> [AnyHashable: Element] { view.element(id: "row-1").map { [1: $0] } ?? [:] }
        motion.begin(view: view, reshaping: [1], rows: rows)
        state.forEach { view.runtime.set($0, .int($1)) }
        view.updateNow(movingRows: duration)
        motion.end(plan, view: view, rows: rows)
    }

    private func check(_ tops: [String: CGFloat], at time: Double, line: UInt = #line) {
        parts = [:]
        show(at: time)
        XCTAssertEqual(parts.keys.sorted(), tops.keys.sorted(), "\(time)", line: line)
        for (name, top) in tops { XCTAssertEqual(parts[name] ?? -1, top, accuracy: 0.01, "\(name) at \(time)", line: line) }
    }

    private func show(at time: Double) {
        shown = time
        let hostTime = hostStart + time
        LoomHostMotion.now = { hostTime }
        stage.draw(in: size, at: start + time)
    }

    private func check(_ tops: [Int], at time: Double, after change: (() -> Void)? = nil, line: UInt = #line) throws {
        var next = change == nil ? time : shown
        Desktop.draw = { [unowned self] _ in self.show(at: next) }
        let picture = try XCTUnwrap(TestPNG.decode(captureData(size, step: { index in
            guard let change, index == 0 else { return false }
            change()
            next = time
            return true
        })), line: line)
        func column(_ x: Int) -> [Int] { (0 ..< Int(size.height)).map { picture.rgb(x, $0).r } }
        let painted = column(10)
        XCTAssertEqual(painted.indices.filter { painted[$0] < 250 }, Set(tops.flatMap { $0 ..< $0 + 20 }).sorted(), "painted at \(time)", line: line)
        for (part, x) in [("sticker", 30), ("view", 50)] {
            XCTAssertLessThanOrEqual(zip(column(x), painted).map { abs($0 - $1) }.max() ?? 255, 2, "\(part) at \(time): \(column(x))", line: line)
        }
    }

    func testWhatARowHostsIsDrawnInsideItsMovingRow() throws {
        try showList()
        try checkMovingRows()
    }

    func testADocumentInALayerOfARowMovesAndFadesWithTheRow() throws {
        try showList(documents: true)
        try checkMovingRows()
    }

    private func checkMovingRows() throws {
        let motion = LoomRowMotion(policy: LoomRowMotionPolicy(document: try LoomCompiler.compile("""
        meta duration = 0.4
        meta curve = "linear"
        state entryDirectives = map(range(128), n => (floor(n / 4) % 2 == 1 ? 1 : 0) + (floor(n / 32) % 2 == 1 ? 4 : 0))
        Spacer()
        """)))
        func rows() -> [AnyHashable: Element] {
            Dictionary(uniqueKeysWithValues: (0...3).compactMap { row in view.element(id: "row-\(row)").map { (AnyHashable(row), $0) } })
        }
        func change(_ next: [Int], _ plan: LoomRowMotionPlan) {
            motion.begin(view: view, removing: plan.fadeOut, rows: rows)
            view.runtime.set("rows", .list(next.map { .int($0) }))
            view.updateNow()
            motion.end(plan, view: view, rows: rows)
        }
        try check([0, 40, 80], at: 0)
        change([0, 1, 2, 3], LoomRowMotionPlan(slides: true, fadeIn: [0]))
        try check([0, 40, 80], at: 0)
        try check([0, 10, 50, 90], at: 0.1)
        try check([0, 20, 60, 100], at: 0.2)
        change([1, 2, 3], LoomRowMotionPlan(slides: true))
        try check([20, 60, 100], at: 0.2)
        try check([15, 55, 95], at: 0.3)
        try check([0, 40, 80], at: 0.7)
        try check([0, 40, 70], at: 0.8) { change([1, 3], LoomRowMotionPlan(slides: true, fadeOut: [2])) }
        try check([0, 40], at: 1.2)
        change([0, 1, 3], LoomRowMotionPlan(slides: true))
        try check([0, 10, 50], at: 1.3)
        try check([0, 25, 50], at: 1.5) { change([0, 1], LoomRowMotionPlan(slides: true, fadeOut: [3])) }
    }

    func testThePartsOfARowThatChangesItsHeightAreDrawnWhereTheyWereAndSlide() throws {
        let motion = try showMessage()
        change(["head": 10, "lines": 2], motion)
        check(["text": 0, "more": 20, "time": 20, "mark": 30], at: 0)
        check(["text": 5, "more": 25, "time": 40, "mark": 65], at: 0.2)
        change(["lines": 1], motion)
        check(["text": 5, "time": 40, "mark": 65], at: 0.2)
        check(["text": 7.5, "time": 35, "mark": 37.5], at: 0.4)
        check(["text": 10, "time": 30, "mark": 40], at: 0.6)
        show(at: 0.7)
        XCTAssertEqual(screen?.painter.rowMoves.isEmpty, true)
        change(["lines": 2], motion)
        change(["lines": 1], motion)
        check(["text": 10, "time": 30, "mark": 40], at: 0.7)
    }

    func testAnAnimatedUpdateInTheSameChangeDoesNotMoveThePartsTwice() throws {
        change(["lines": 2], try showMessage(), animated: 0.4)
        check(["text": 0, "more": 20, "time": 20, "mark": 30], at: 0)
        check(["text": 0, "more": 20, "time": 50 - 30 * CGFloat(1 - LoomTimingCurve(.named("easeOut")).value(at: 0.5)), "mark": 60], at: 0.2)
        check(["text": 0, "more": 20, "time": 50, "mark": 60], at: 0.5)
    }

    func testTheBubbleOfAMessageIsDrawnWhereItWasAndSlidesSideways() throws {
        let motion = try showMessage("""
        state side = 0
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Rect().frame(width: side, height: 30)
                VStack(alignment: .leading, spacing: 0) { Image("text").frame(width: 20, height: 10) }.background("#ffffff").margin(top: side)
            }.id("row-1")
            Spacer()
        }.frame(width: 60, height: 160)
        """)
        var place = CGPoint.zero
        screen?.painter.art = { _, canvas, rect in
            place = canvas.t.bounds(rect).origin
            return true
        }
        func check(_ places: [(Double, CGFloat)]) {
            for (time, passed) in places {
                show(at: time)
                XCTAssertEqual(place.x, passed, accuracy: 0.01, "\(time)")
                XCTAssertEqual(place.y, passed, accuracy: 0.01, "\(time)")
            }
        }
        change(["side": 20], motion)
        check([(0, 0), (0.1, 5), (0.2, 10)])
        change(["side": 0], motion)
        check([(0.2, 10), (0.4, 5), (0.6, 0)])
    }

    func testARunningFadeAndClipOfARowGoOnInTheNextChange() throws {
        let motion = try showMessage(), row = try XCTUnwrap(view.element(id: "row-1")), screen = try XCTUnwrap(screen)
        change(["lines": 2], motion, LoomRowMotionPlan(slides: true, resizes: true, fadeIn: [1], clips: [1]))
        show(at: 0.1)
        change(["head": 10], motion, LoomRowMotionPlan(slides: true))
        for (time, shift) in [(0.1, -10), (0.2, -7.5)] as [(Double, CGFloat)] {
            show(at: time)
            let pose = try XCTUnwrap(screen.painter.rowMoves.pose(of: row, at: screen.clock.now))
            XCTAssertEqual(pose.shift.y, shift, accuracy: 0.01)
            XCTAssertEqual(pose.opacity, LoomTimingCurve(.named("easeOut")).value(at: time / 0.4), accuracy: 0.001)
            XCTAssertEqual(pose.height ?? 0, 40 + 30 * CGFloat(time / 0.4), accuracy: 0.01)
        }
        show(at: 0.45)
        let pose = try XCTUnwrap(screen.painter.rowMoves.pose(of: row, at: screen.clock.now))
        XCTAssertEqual(pose.shift.y, -1.25, accuracy: 0.01)
        XCTAssertEqual(pose.opacity, 1)
        XCTAssertNil(pose.height)
    }

    func testZeroDurationMovesAndGhostsFinishWithoutNaN() throws {
        try showList()
        let screen = try XCTUnwrap(screen), row = try XCTUnwrap(view.element(id: "row-1"))
        let picture = try XCTUnwrap(FlightPicture.taken(of: row, in: screen))
        screen.painter.rowMoves.add(row, offset: CGPoint(x: 0, y: 20), fades: true, height: 10, duration: 0, curve: "linear", at: 1)
        XCTAssertNil(screen.painter.rowMoves.pose(of: row, at: 0))
        screen.painter.rowMoves.add(picture, as: "zero", in: CGRect(x: 0, y: 0, width: 20, height: 20), duration: 0, at: 1)
        XCTAssertEqual(screen.painter.rowMoves.ghostOpacity(for: "zero", at: 1), 0)
    }
}
