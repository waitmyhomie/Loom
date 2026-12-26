@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import LoomNavigation
import LoomUI
import XCTest

final class ListMembersTests: DesktopStageTestCase {
    private static let size = CGSize(width: 100, height: 100)
    private static let plain = """
    state rows = range(0, 40)
    ScrollView { List(spacing: 0) { for row in rows key row {
        Rect().fill(row == 1 ? "#ff0000" : row == 30 ? "#00ff00" : "#0000ff").frame(width: 100, height: 20)
    } } }.frame(height: 100).background("#ffffff")
    """
    private static let clear = """
    state rows = range(0, 40)
    ScrollView { List(spacing: 0) { for row in rows key row {
        ZStack { Rect().fill(row == 3 ? "#ff0000" : "#0000ff").frame(width: 40, height: 20) }.frame(width: 100, height: 20)
    } } }.frame(height: 100).background("#ffffff")
    """

    override func setUp() {
        super.setUp()
        hold(Desktop.drawsFrames, true) { Desktop.drawsFrames = $0 }
    }

    override func tearDown() {
        Desktop.leaveStage()
        super.tearDown()
    }

    private func view(_ source: String) throws -> LoomView {
        LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(origin: .zero, size: Self.size), trust: .app)
    }

    private func picture(_ view: LoomView, at times: Double...) throws -> TestPNG.Picture { try picture(view, times) }

    private func picture(_ view: LoomView, _ times: [Double]) throws -> TestPNG.Picture {
        let screen = try XCTUnwrap(view.surface as? Screen)
        return try XCTUnwrap(TestPNG.decode(paintedData(Self.size) { _ in times.forEach { screen.frame(ListMembersTests.size, scale: 1, time: $0) } }))
    }

    private func moving(_ source: String, _ key: Int, to index: Int, prepare: (LoomView) -> Void) throws -> LoomView {
        let view = try view(source)
        view.structuralAnimation = 1
        view.lazyKeep = 100
        prepare(view)
        _ = try picture(view, at: 1)
        XCTAssertTrue(view.runtime.applyListOps("rows", [.move(key: .int(key), to: index)]))
        view.updateNow()
        return view
    }

    private func color(_ picture: TestPNG.Picture, _ x: Int, _ y: Int) -> [Int] {
        let color = picture.rgb(x, y)
        return [color.r, color.g, color.b]
    }

    func testARowThatLeavesTheScreenFadesWhereItWas() throws {
        for fades in [true, false] {
            func shown(_ times: Double...) throws -> TestPNG.Picture {
                let view = try moving(Self.plain, 1, to: 30) { $0.fadesOffscreenListMoves = fades }
                return try picture(view, times)
            }
            XCTAssertEqual(color(try shown(10), 50, 30), [255, 0, 0], "\(fades)")
            let middle = color(try shown(10, 10.5), 50, 22)
            XCTAssertEqual(middle[0], 255, "\(fades) \(middle)")
            if fades {
                XCTAssertTrue((100...230).contains(middle[1]), "\(middle)")
            } else {
                XCTAssertEqual(middle[1], 255, "\(middle)")
            }
            XCTAssertEqual(color(try shown(10, 11.5), 50, 30), [0, 0, 255], "\(fades)")
        }
    }

    func testARowThatComesOntoTheScreenFadesInItsPlace() throws {
        for fades in [true, false] {
            func shown(_ times: Double...) throws -> TestPNG.Picture {
                let view = try moving(Self.plain, 30, to: 1) { $0.fadesOffscreenListMoves = fades }
                return try picture(view, times)
            }
            XCTAssertEqual(color(try shown(10), 50, 10), [0, 0, 255], "\(fades)")
            let middle = color(try shown(10, 10.5), 50, 24)
            XCTAssertEqual(middle[1], 255, "\(fades) \(middle)")
            if fades {
                XCTAssertTrue((30...180).contains(middle[0]), "\(middle)")
            } else {
                XCTAssertEqual(middle[0], 0, "\(middle)")
            }
            XCTAssertEqual(color(try shown(10, 11.5), 50, 30), [0, 255, 0], "\(fades)")
        }
    }

    func testAScrolledListKeepsItsPlaceWhenItsRowsMoveToTheTop() throws {
        for (moved, offset, ids) in [([10], 205, [9, 11, 12, 13, 14]), ([40], 225, [10, 11, 12, 13, 14]), ([10, 12], 225, [9, 11, 13, 14, 15])] as [([Int], CGFloat, [Int])] {
            let view = try view("""
            state rows = range(0, 60)
            ScrollView { List(spacing: 0) { for row in rows key row {
                Rect().fill(row % 3 == 0 ? "#ff0000" : row % 3 == 1 ? "#00ff00" : "#0000ff").frame(width: 100, height: 20)
            } } }.frame(height: 100).background("#ffffff")
            """)
            func shown(at time: Double) throws -> [[Int]] {
                let picture = try picture(view, at: time)
                return [5, 25, 45, 65, 85].map { color(picture, 50, $0) }
            }
            func colors(_ ids: [Int]) -> [[Int]] { ids.map { id in (0..<3).map { $0 == id % 3 ? 255 : 0 } } }
            _ = try picture(view, at: 1)
            XCTAssertTrue(try XCTUnwrap(view.surface as? Screen).scroll(CGPoint(x: 50, y: 50), dx: 0, dy: -205, precise: true))
            view.updateNow()
            let scroll = try XCTUnwrap(view.firstScroll())
            XCTAssertEqual(scroll.scrollOffset.y, 205)
            XCTAssertEqual(try shown(at: 2), colors(Array(10...14)))
            XCTAssertTrue(view.runtime.applyListOps("rows", moved.map { .move(key: .int($0), to: 0) }))
            view.updateNow()
            XCTAssertEqual(scroll.scrollOffset.y, offset, "\(moved)")
            XCTAssertEqual(try shown(at: 3), colors(ids), "\(moved)")
        }
    }

    func testAScrolledGridKeepsItsPlaceWhenItsFirstVisibleCellsLeave() throws {
        let paints = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 0], [0, 255, 255]]
        let cases: [(name: String, header: Int, offset: Double, cells: [Int], ids: [Int])] = [
            ("the first visible cell leaves", 0, 65, [9], Array(10...24)),
            ("the first two leave", 0, 65, [9, 10], Array(11...25)),
            ("the first cell leaves below the header", 40, 25, [0], Array(1...12)),
        ]
        for (name, header, offset, cells, ids) in cases {
            let view = try view("""
            state cells = range(0, 60)
            state paints = ["#ff0000", "#00ff00", "#0000ff", "#ffff00", "#00ffff"]
            ScrollView { VStack(spacing: 0, alignment: .leading) {
                Rect().fill("#ffffff").frame(width: 100, height: \(header))
                LazyGrid(columns: 3, spacing: 0, rowSpacing: 0) { for cell in cells key cell {
                    Rect().fill(paints[cell % 5]).frame(width: 33, height: 20)
                } }.frame(width: 100)
            } }.frame(height: 100).background("#ffffff")
            """)
            _ = try picture(view, at: 1)
            let screen = try XCTUnwrap(view.surface as? Screen)
            XCTAssertTrue(screen.scroll(CGPoint(x: 50, y: 50), dx: 0, dy: -offset, precise: true), name)
            view.updateNow()
            let scroll = try XCTUnwrap(view.firstScroll())
            XCTAssertEqual(scroll.scrollOffset.y, CGFloat(offset), name)
            _ = try picture(view, at: 2)
            let rest = (0..<60).filter { !cells.contains($0) }
            view.runtime.set("cells", .list(rest.map { .int($0) }))
            view.updateNow()
            let drawn = try picture(view, at: 3), top = header > 0 ? 25 : 5
            XCTAssertEqual(scroll.scrollOffset.y, CGFloat(offset), name)
            for (index, id) in ids.enumerated() {
                XCTAssertEqual(color(drawn, 16 + index % 3 * 33, top + index / 3 * 20), paints[id % 5], "\(name), cell \(id)")
            }
        }
    }

    func testAMovingRowWithABackdropIsDrawnAboveTheOthersOnIt() throws {
        for backdrop in ["accent", "nothingOfThisName", nil] {
            func shown(_ times: Double...) throws -> TestPNG.Picture {
                let view = try moving(Self.clear, 3, to: 1) { $0.listMoveBackdrop = backdrop }
                return try picture(view, times)
            }
            let middle = try shown(10, 10.5), lifted = backdrop == "accent"
            XCTAssertEqual(color(middle, 50, 40), lifted ? [255, 0, 0] : [0, 0, 255], "\(backdrop ?? "none")")
            XCTAssertEqual(color(middle, 90, 40) == [255, 255, 255], !lifted, "\(backdrop ?? "none") \(color(middle, 90, 40))")
            let end = try shown(10, 11.5)
            XCTAssertEqual(color(end, 90, 30), [255, 255, 255], "\(backdrop ?? "none")")
            XCTAssertEqual(color(end, 50, 30), [255, 0, 0], "\(backdrop ?? "none")")
        }
    }

    func testAMovingRowOfAHorizontalListIsDrawnAboveTheOthersToo() throws {
        for backdrop in ["accent", nil] {
            func shown(_ times: Double...) throws -> TestPNG.Picture {
                let view = try moving("""
                state rows = range(0, 40)
                ScrollView(.horizontal) { HList(spacing: 0) { for row in rows key row {
                    ZStack { Rect().fill(row == 3 ? "#ff0000" : "#0000ff").frame(width: 20, height: 40) }.frame(width: 20, height: 100)
                } } }.frame(width: 100, height: 100).background("#ffffff")
                """, 3, to: 1) { $0.listMoveBackdrop = backdrop }
                return try picture(view, times)
            }
            let middle = try shown(10, 10.5), lifted = backdrop == "accent"
            XCTAssertEqual(color(middle, 40, 50), lifted ? [255, 0, 0] : [0, 0, 255], backdrop ?? "none")
            XCTAssertEqual(color(middle, 40, 90) == [255, 255, 255], !lifted, backdrop ?? "none")
            XCTAssertEqual(color(try shown(10, 11.5), 30, 50), [255, 0, 0], backdrop ?? "none")
        }
    }

    func testContentOfARigidRowStaysWithItsRow() throws {
        for rigid in [true, false] {
            let view = try view("""
            state tall = false
            ScrollView { List(spacing: 0) { for row in range(0, 10) key row {
                HStack(spacing: 0) { Rect().fill("#000000").frame(width: 10, height: 10) }.frame(width: 100, height: row == 0 && tall ? 60 : 20)
            } } }.frame(height: 100).background("#ffffff")
            """)
            view.structuralAnimation = 1
            view.rigidListRows = rigid
            _ = try picture(view, at: 1)
            view.runtime.set("tall", .bool(true))
            view.updateNow()
            let start = try picture(view, at: 10)
            let at = (0..<100).first { y in (0..<100).contains { x in color(start, x, y) == [0, 0, 0] } }
            XCTAssertEqual(at, rigid ? 25 : 5, "\(rigid)")
        }
    }

    func testAListedFrameIsNotRoundedToPixels() throws {
        let source = "ZStack(alignment: .topLeading) { Rect().fill(\"#000000\").frame(width: 10, height: 10).offset(x: 10.5).id(\"dot\") }.fillWidth().fillHeight().background(\"#ffffff\")"
        for ids in [[], ["dot"]] as [Set<String>] {
            let view = try view(source)
            view.fractionalLayerFrameIDs = ids
            let edge = color(try picture(view, at: 1), 10, 5)[0]
            XCTAssertEqual(edge == 0 || edge == 255, ids.isEmpty, "\(ids) \(edge)")
        }
    }
}
