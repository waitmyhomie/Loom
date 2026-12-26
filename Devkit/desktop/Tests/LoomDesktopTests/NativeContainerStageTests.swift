@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import LoomNavigation
import LoomUI
import XCTest

final class NativeContainerStageTests: DesktopStageTestCase {
    private final class Library: LoomHostProvider {
        let nativeHost: LoomHost
        let hitPolicy = LoomNativeHitPolicy.none
        private let layer: SimpleLayer

        init(_ layer: SimpleLayer) { (self.layer, nativeHost) = (layer, LoomLayerView(layer)) }
        func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
        func frame(for rect: CGRect) -> CGRect {
            layer.frame = CGRect(origin: .zero, size: rect.size)
            return rect
        }
    }

    private let size = CGSize(width: 400, height: 300)
    private var stage: DesktopStage!

    override func setUp() {
        super.setUp()
        HeldClock.catchUp()
    }

    override func tearDown() {
        Desktop.leaveStage()
        HeldClock.letGo()
        LoomHostMotion.onNeedsFrame = nil
        stage = nil
        super.tearDown()
    }

    private func show(_ layer: SimpleLayer, _ media: String) throws -> LoomView {
        let container = LoomNativeContainer.wrapping(Library(layer))
        let window = LoomViewWindow(size: size)
        let view = LoomView(document: try LoomCompiler.compile("state side = 1\nZStack(alignment: .topLeading) { Media(\"video\")\(media).offset(x: 100, y: 50) }.frame(width: 400, height: 300)"),
                            frame: window.root.bounds, media: { _, _ in container }, trust: .app)
        window.root.addSubview(view)
        view.updateNow()
        stage = try DesktopStage(window, title: "Loom")
        stage.show()
        draw()
        return view
    }

    private func draw() { stageFrames(size, 2, step: 0.5) }

    private func mirror(_ view: LoomView) {
        view.runtime.set("side", .int(-1))
        view.updateNow()
        draw()
    }

    private func pictures() -> [[String: Value]] {
        (stage.screen.runtime.value(of: "views")?.asList ?? []).compactMap { $0.fields }.filter { $0["picture"] != .string("") }
    }

    private func numbers(_ piece: [String: Value]?, _ keys: String...) -> [Double] { keys.compactMap { piece?[$0]?.asDouble } }

    private func pictured(_ frame: CGRect) -> SimpleLayer {
        let layer = SimpleLayer(frame: frame)
        layer.contents = LoomPixelImage.made(width: 2, height: 2, bytesPerRow: 8, pixels: [UInt8](repeating: 255, count: 16))
        return layer
    }

    func testAMirroredContainerIsDrawnTurnedOverInItsPlace() throws {
        let root = SimpleLayer(), mark = pictured(CGRect(x: 10, y: 5, width: 30, height: 20))
        root.addSublayer(mark)
        let view = try show(root, ".frame(width: 200, height: 100).scaleX(side)")
        XCTAssertEqual(numbers(pictures().first, "x", "y", "clipWidth", "mirrorX", "mirrorY"), [110, 55, 30, 1, 1])
        mirror(view)
        XCTAssertEqual(numbers(pictures().first, "x", "y", "clipWidth", "mirrorX", "mirrorY"), [260, 55, 30, -1, 1])
        mark.frame.origin.x = -10
        draw()
        XCTAssertEqual(numbers(pictures().first, "x", "clipWidth", "left", "width"), [280, 20, -10, 30])
    }

    func testAMirroredContainerPastTheEdgeShowsItsOtherSide() throws {
        let view = try show(pictured(.zero), ".frame(width: 400, height: 100).scaleX(side)")
        XCTAssertEqual(numbers(pictures().first, "x", "clipWidth", "left", "width"), [100, 300, 0, 400])
        mirror(view)
        XCTAssertEqual(numbers(pictures().first, "x", "clipWidth", "left", "width"), [100, 300, -100, 400])
    }

    func testAContainerRoundsWhatFillsIt() throws {
        let root = pictured(.zero), mark = pictured(CGRect(x: 10, y: 5, width: 30, height: 20))
        root.addSublayer(mark)
        _ = try show(root, ".frame(width: 200, height: 100).cornerRadius(20)")
        XCTAssertEqual(pictures().map { $0["radius"] }, [.double(20), .double(0)])
        XCTAssertEqual(root.cornerRadius, 0)
    }

    func testAContainerRoundsOnlyTheCornersThatItsStyleNames() throws {
        _ = try show(pictured(.zero), ".frame(width: 200, height: 100).cornerRadius(topLeading: 6, topTrailing: 9)")
        XCTAssertEqual(numbers(pictures().first, "radiusTL", "radiusTR", "radiusBL", "radiusBR"), [9, 9, 0, 0])
    }

    func testAMirroredContainerTurnsTheRoundedCornersOfItsPartsOver() throws {
        let root = SimpleLayer(), card = SimpleLayer(frame: CGRect(x: 10, y: 5, width: 60, height: 60)), mark = pictured(CGRect(x: 2, y: 0, width: 58, height: 20))
        (card.cornerRadius, card.masksToBounds, card.maskedCorners) = (12, true, .layerMinXMinYCorner)
        card.addSublayer(mark)
        root.addSublayer(card)
        let view = try show(root, ".frame(width: 200, height: 100).scaleX(side)")
        func clip() -> [Double] { numbers(pictures().first?["clips"]?.asList?.first?.fields, "x", "y", "width", "height", "radiusTL", "radiusTR", "radiusBL", "radiusBR") }
        XCTAssertEqual(clip(), [110, 55, 60, 60, 12, 0, 0, 0])
        (card.borderWidth, card.borderColor) = (2, LoomColor(red: 1, green: 0, blue: 0, alpha: 1))
        draw()
        XCTAssertEqual(pictures().map { $0["clips"]?.asList?.count }, [1, 0])
        mirror(view)
        XCTAssertEqual(clip(), [230, 55, 60, 60, 0, 12, 0, 0])
    }
}
