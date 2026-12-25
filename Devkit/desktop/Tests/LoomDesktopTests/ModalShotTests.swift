#if LOOM_CAPTURE && LOOM_PORTABLE
@testable import LoomDesktop
import CLoomHost
import LoomCompiler
import LoomCore
import LoomNavigation
import LoomUI
import XCTest

final class ModalShotTests: XCTestCase {
    private let size = CGSize(width: 240, height: 160)
    private static var count = 0
    private var wasDrawing = false, wasReduced = LoomModalView.reduceMotion
    private var time = LoomHostClock.now + 100
    private lazy var window = LoomPresentedWindow(size: size)

    override func setUp() {
        super.setUp()
        (wasDrawing, wasReduced) = (Desktop.drawsFrames, LoomModalView.reduceMotion)
        LoomModalView.reduceMotion = { false }
        DesktopStage.install()
        LoomHostMotion.now = { [unowned self] in time }
    }

    override func tearDown() {
        LoomModalView.closeAll()
        (Desktop.layers, Desktop.screen, Desktop.back, Desktop.stage) = ([], nil, nil, nil)
        Desktop.drawsFrames = wasDrawing
        LoomModalView.reduceMotion = wasReduced
        LoomHostMotion.now = { LoomHostClock.now }
        LoomHostMotion.onNeedsFrame = nil
        LoomView.makeSurface = nil
        super.tearDown()
    }

    private func capture() throws -> TestPNG.Picture {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(loom_host_capture(file.path, Float(size.width), Float(size.height), 2, { frame($0, $1, $2, $3) },
                                        { _, _, _, _, _, _ in }, { _, _, _, _, _ in }, { _, _, _ in }, { _ in false }))
        if let shots = ProcessInfo.processInfo.environment["LOOM_SHOTS"] {
            Self.count += 1
            try? FileManager.default.copyItem(atPath: file.path, toPath: shots + "/\(Self.count).png")
        }
        return try XCTUnwrap(TestPNG.decode(Data(contentsOf: file)))
    }

    private func page(_ source: String, _ frame: CGRect) throws -> LoomView {
        LoomView(document: try LoomCompiler.compile(source), theme: .light, frame: frame, trust: .app)
    }

    private func width(of picture: TestPNG.Picture, _ matches: ((r: Int, g: Int, b: Int)) -> Bool) -> Int {
        (0 ..< picture.width).filter { matches(picture.rgb($0, picture.height / 2)) }.count
    }

    func testAModalGrowsRoundOverADarkWindow() throws {
        try DesktopStage(window, title: "Modal").show()
        let behind = try page("Rect().fill(\"#C8DCF0\").fillWidth().fillHeight()", window.root.bounds)
        window.root.addSubview(behind)
        let light = try capture()
        XCTAssertTrue(light.rgb(20, 20) == (200, 220, 240))
        let content = try page("ZStack { Rect().fill(\"#F04020\").fillWidth().fillHeight(); Rect().fill(\"#FFFFFF\").frame(width: 60, height: 10) }", .zero)
        let modal = LoomModalView.present(content, size: CGSize(width: 120, height: 80), in: window.root, style: .init(shadow: false), appear: .scaleCenter)
        time += 0.06
        let growing = try capture()
        time += 1
        let shown = try capture()
        XCTAssertTrue(shown.rgb(20, 20) == (80, 88, 96), "\(shown.rgb(20, 20))")
        XCTAssertTrue(shown.rgb(140, 100) == (240, 64, 32), "\(shown.rgb(140, 100))")
        XCTAssertTrue(shown.rgb(122, 82) == (80, 88, 96), "\(shown.rgb(122, 82))")
        XCTAssertTrue(shown.rgb(240, 160) == (255, 255, 255))
        let bar = width(of: shown) { $0.g > 200 }, small = width(of: growing) { $0.g > 160 && $0.b > 130 }
        XCTAssertEqual(bar, 120, accuracy: 2)
        XCTAssertGreaterThan(small, 60)
        XCTAssertLessThan(small, 116)
        modal.close()
        time += 1
        XCTAssertTrue(try capture().rgb(240, 160) == (200, 220, 240))
    }
}
#endif
