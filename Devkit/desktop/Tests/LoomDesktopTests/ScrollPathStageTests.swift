@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
@testable import LoomNavigation
@testable import LoomUI
import XCTest

private final class Pattern: LoomHostedArtwork, LoomScrollPathContent {
    let spots = [SimpleLayer(), SimpleLayer()]
    var scrollPaths: [(layer: LoomHostLayer, path: LoomScrollPath)] = []
    var onScrollPathsChange: (() -> Void)?

    init() {
        let layer = SimpleLayer()
        super.init(layer)
        for (index, spot) in spots.enumerated() {
            spot.backgroundColor = .black
            spot.frame = CGRect(x: 20 * CGFloat(index), y: 100, width: 20, height: 20)
            layer.addSublayer(spot)
        }
    }
}

final class ScrollPathStageTests: OpenStageTestCase {
    private let size = CGSize(width: 80, height: 160)
    private var view: LoomView!
    private var start = 0.0
    private var hostStart = 0.0
    private var time = 0.0
    private var documents: [LoomLayerHost] = []
    private let pattern = Pattern()
    private let hosted = LoomHostView(frame: .zero)

    override func tearDown() {
        super.tearDown()
        Desktop.draw = nil
        Desktop.ahead += 2
        view = nil
        documents = []
    }

    private static func artwork() -> LoomHostedArtwork {
        let layer = SimpleLayer()
        layer.backgroundColor = .black
        return LoomHostedArtwork(layer)
    }

    private func show(_ views: String, page: String = "Rect().fill(\"#000000\").frame(width: 20, height: 20)") throws {
        let window = LoomViewWindow(size: size), context = LoomUIContext(theme: .light, localize: { $0 }), inner = try LoomCompiler.compile(page)
        view = LoomView(document: try LoomCompiler.compile("""
        import scroll
        state shown = true
        on jump(y) { scroll.toOffset("scroll", y, false) }
        ZStack(alignment: .topLeading) {
            ScrollView { Rect().fill("#ffffff").frame(height: 2000).fillWidth() }.fillWidth().fillHeight().id("scroll")
            \(views)
        }.fillWidth().fillHeight().background("#ffffff")
        """), context: context, frame: window.root.bounds, trust: .app)
        view.hostedLayers = { [unowned self] element in
            switch element.style.image {
            case "sticker": return Self.artwork()
            case "document":
                let layer = LoomDocumentLayer(), host = LoomLayerHost(document: inner, context: context, size: element.frame.size, layers: { _ in Self.artwork() })
                documents.append(host)
                layer.host = host
                return LoomHostedArtwork(layer)
            case "pattern": return pattern
            default: return nil
            }
        }
        hosted.backgroundColor = .black
        view.media = { [hosted] _, _ in LoomHostedControl(hosted) }
        window.root.addSubview(view)
        view.updateNow()
        stage = try DesktopStage(window, title: "Paths")
        stage.show()
        stageFrames(size, 2, step: 0.5)
        let screen = try XCTUnwrap(view.surface as? Screen)
        (start, hostStart) = (screen.clock.now + 1, max(LoomHostMotion.now(), LoomHostMotion.latest) + 1)
        for clock in [screen.clock, stage.screen.clock] { clock.uptime = { 0 } }
    }

    private func draw() {
        time += 0.02
        let hostTime = hostStart + time
        LoomHostMotion.now = { hostTime }
        stage.draw(in: size, at: start + time)
    }

    private func turnWheel(to offset: CGFloat) throws {
        let page = try XCTUnwrap(view.element(id: "scroll"))
        scroll(78, 150, 0, Float(page.scrollOffset.y - offset), false)
        XCTAssertEqual(page.scrollOffset.y, offset)
    }

    private func column(_ x: Int, line: UInt = #line) throws -> [Range<Int>] {
        Desktop.draw = { [unowned self] _ in self.draw() }
        let picture = try XCTUnwrap(TestPNG.decode(captureData(size)), line: line)
        let dark = (0 ..< Int(size.height)).filter { picture.rgb(x, $0).r < 128 }
        return dark.reduce(into: []) { runs, y in
            if let last = runs.last, last.upperBound == y { runs[runs.count - 1] = last.lowerBound ..< y + 1 } else { runs.append(y ..< y + 1) }
        }
    }

    func testWhatAMovedViewHostsMovesWithIt() throws {
        try show("\(hosts).offset(y: 100).scrollPath(offset: 0, at: [0, 200], y: [100, 20])")
        for (offset, top) in [(0, 100), (100, 60), (200, 20), (0, 100)] as [(CGFloat, Int)] {
            try turnWheel(to: offset)
            for x in [10, 30, 50, 70] { XCTAssertEqual(try column(x), [top ..< top + 20], "\(x) at \(offset)") }
        }
    }

    private let hosts = """
    HStack(spacing: 0) {
        Rect().fill("#000000").frame(width: 20, height: 20)
        Media("sticker").frame(width: 20, height: 20)
        Media("view").frame(width: 20, height: 20)
        Media("document").frame(width: 20, height: 20)
    }
    """

    func testWhatRestsOffThePageIsDrawnWhereThePathBringsIt() throws {
        try show("\(hosts).offset(y: 900).scrollPath(offset: 0, at: [0, 200], y: [900, 20])")
        XCTAssertEqual(try [10, 30, 50, 70].map { try column($0) }, [[], [], [], []])
        try turnWheel(to: 200)
        for x in [10, 30, 50, 70] { XCTAssertEqual(try column(x), [20 ..< 40], "\(x)") }
    }

    func testWhatAMovedViewHostsShrinksAndFadesWithIt() throws {
        try show("\(hosts).offset(y: 100).scrollPath(offset: 0, at: [0, 100, 200], y: [100, 100, 100], scale: [1, 0.5, 0.5], opacity: [1, 1, 0]).animation(.easeOut, duration: 5)")
        try turnWheel(to: 100)
        for x in [5, 15, 25, 35] { XCTAssertEqual(try column(x), [100 ..< 110], "\(x)") }
        XCTAssertEqual(try column(45), [])
        try turnWheel(to: 200)
        for x in [5, 15, 25, 35] { XCTAssertEqual(try column(x), [], "\(x)") }
        try turnWheel(to: 0)
        for x in [10, 30, 50, 70] { XCTAssertEqual(try column(x), [100 ..< 120], "\(x)") }
    }

    func testAViewOfADocumentInALayerFollowsTheScrollOfThePageAroundIt() throws {
        try show("Media(\"document\").fillWidth().fillHeight().scrollPath(offset: 0, at: [0])", page: """
        ZStack(alignment: .topLeading) {
            Rect().fill("#000000").frame(width: 20, height: 20).offset(y: 100).scrollPath(offset: 0, at: [0, 200], y: [100, 20])
            Media("sticker").frame(width: 20, height: 20).offset(x: 20, y: 100).scrollPath(offset: 0, at: [0, 200], x: [20, 20], y: [100, 20])
            Media("sticker").frame(width: 20, height: 20).offset(x: 40, y: 900).scrollPath(offset: 0, at: [0, 200], x: [40, 40], y: [900, 20])
            ScrollView { Rect().frame(height: 900).fillWidth() }.frame(width: 80, height: 10)
        }.fillWidth().fillHeight()
        """)
        for (offset, top) in [(0, 100), (100, 60), (200, 20)] as [(CGFloat, Int)] {
            try turnWheel(to: offset)
            for x in [10, 30] { XCTAssertEqual(try column(x), [top ..< top + 20], "\(x) at \(offset)") }
        }
        XCTAssertEqual(try column(50), [20 ..< 40])
    }

    func testTheLayersOfAHostFollowTheScrollAndRestWithoutIt() throws {
        pattern.scrollPaths = zip(pattern.spots, [20, 60]).map { spot, end in
            (spot, LoomScrollPath(.record(["offset": .int(0), "at": .list([.int(0), .int(200)]), "y": .list([.int(100), .int(end)]), "scale": .list([.int(1), .double(0.5)])]))!)
        }
        try show("Media(\"pattern\").fillWidth().fillHeight().scrollPath(offset: 0, at: [0])")
        XCTAssertEqual(try column(1), [100 ..< 120])
        for (offset, first, second) in [(200, 20 ..< 30, 60 ..< 70), (40, 84 ..< 102, 92 ..< 110)] as [(CGFloat, Range<Int>, Range<Int>)] {
            try turnWheel(to: offset)
            XCTAssertEqual(try column(1), [first], "\(offset)")
            XCTAssertEqual(try column(21), [second], "\(offset)")
        }
        XCTAssertEqual(pattern.spots[0].shownFrame, CGRect(x: 0, y: 84, width: 18, height: 18))
        let paths = pattern.scrollPaths
        pattern.scrollPaths = []
        pattern.onScrollPathsChange?()
        XCTAssertEqual(try column(1), [100 ..< 120])
        pattern.scrollPaths = paths
        pattern.onScrollPathsChange?()
        XCTAssertEqual(try column(1), [84 ..< 102])
        try turnWheel(to: 0)
        draw()
        XCTAssertEqual(pattern.spots.map(\.shownFrame.minY), [100, 100])
        XCTAssertNil(pattern.spots[0].animationKeys())
    }

    func testAScrollByACommandAsksForTheFrameThatBringsTheHostedViews() throws {
        pattern.scrollPaths = [(pattern.spots[0], LoomScrollPath(.record(["offset": .int(0), "at": .list([.int(0), .int(200)]), "y": .list([.int(100), .int(20)])]))!)]
        try show("Media(\"pattern\").fillWidth().fillHeight().scrollPath(offset: 0, at: [0])\nMedia(\"view\").frame(width: 20, height: 20).scrollPath(offset: 0, at: [0, 200], opacity: [1, 0])")
        draw()
        XCTAssertFalse(view.slotsLag)
        XCTAssertTrue(view.handle("jump", [.int(200)]))
        draw()
        XCTAssertEqual(try XCTUnwrap(view.element(id: "scroll")).scrollOffset.y, 200)
        XCTAssertTrue(view.slotsLag)
        draw()
        XCTAssertFalse(view.slotsLag)
        XCTAssertEqual(pattern.spots[0].shownFrame.minY, 20)
        XCTAssertEqual(hosted.alphaValue, 0)
    }

    func testAHostedViewKeepsItsOwnOpacityBesideAPath() throws {
        hosted.alphaValue = 0.5
        try show("if shown { Media(\"view\").frame(width: 20, height: 20) }\nRect().frame(width: 10, height: 10).scrollPath(offset: 0, at: [0, 200], y: [0, 20])")
        XCTAssertNotNil(hosted.superview)
        for shown in [false, true] {
            view.publish("shown", .bool(shown))
            view.updateNow()
            draw()
            XCTAssertEqual(hosted.alphaValue, 0.5, "\(shown)")
        }
    }
}
