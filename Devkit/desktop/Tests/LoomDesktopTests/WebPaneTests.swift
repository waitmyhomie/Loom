#if os(Linux) && LOOM_PLATFORM_SERVICES
@testable import LinuxPortal
@testable import LoomDesktop
@testable import LoomRenderer
import LoomNavigation
@testable import LoomUI
import PlatformLinux
import PlatformServices
import XCTest

final class WebPaneTests: XCTestCase {
    private final class Window: LoomViewWindow, PlatformWindow {
        let isExposed = true, contentHost: PlatformHost? = nil, pointerLocation = CGPoint.zero
        func hasFocus(in _: PlatformHost) -> Bool { false }
        func convertToScreen(_ rect: CGRect) -> CGRect { rect }
        func convertFromScreen(_ rect: CGRect) -> CGRect { rect }
        func host(at _: CGPoint) -> PlatformHost? { nil }
    }

    private final class Client: LinuxWebPageClient {
        var windows: [PlatformWindow?] = []
        func receive(_ event: LinuxWebEvent) { if case let .window(window) = event { windows.append(window) } }
    }

    func testAPageHearsOfTheWindowItsPaneEntersAndLeaves() {
        let window = Window(size: CGSize(width: 200, height: 100)), pane = WebPane(), client = Client()
        let page = HostWebPage([:], pane: pane, client: client)
        window.root.addSubview(pane)
        XCTAssertEqual(client.windows.count, 1)
        XCTAssertTrue(client.windows.last! === window)
        pane.removeFromSuperview()
        XCTAssertEqual(client.windows.count, 2)
        XCTAssertTrue(client.windows.last! == nil)
        window.root.addSubview(pane)
        page.close()
        XCTAssertEqual(client.windows.count, 3)
    }

    func testAMenuOfAPageOpensInAWindowWithoutDocumentsAndPasteWaitsForAChoice() throws {
        DesktopStage.install()
        let window = Window(size: CGSize(width: 300, height: 200)), pane = WebPane(), page = HostWebPage([:], pane: pane, client: Client()), stage = try DesktopStage(window, title: "")
        stage.show()
        defer { (Desktop.stage, Desktop.screen, Desktop.back) = (nil, nil, nil) }
        window.root.addSubview(pane)
        window.mouseLocationOutsideOfEventStream = CGPoint(x: 90, y: 55)
        var answers: [Int?] = []
        for (area, selected, chosen) in [(nil, nil, nil), (CGRect(x: 60, y: 40, width: 90, height: 20), 0, 0)] as [(CGRect?, Int?, Int?)] {
            pane.offer([HostWebOption(["title": "One"])], over: area) { answers.append($0) }
            let level = try XCTUnwrap(Desktop.window.menu?.presenter.levels.first)
            XCTAssertEqual(level.selected, selected)
            XCTAssertEqual(level.frame.insetBy(dx: 20, dy: 20).contains(CGPoint(x: 90, y: -55)), area != nil)
            XCTAssertTrue(stage.takesKey("enter", modifiers: 0))
            page.load(URL(fileURLWithPath: "/"), prefersCache: false)
            XCTAssertEqual(answers.last, chosen)
            XCTAssertNil(Desktop.window.menu)
        }
    }
}
#endif
