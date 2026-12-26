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
#elseif os(Windows) && LOOM_PLATFORM_SERVICES
import CLoomHost
import LoomDesktop
import LoomUI
import PlatformServices
import WinSDK
import XCTest

final class WebPaneTests: XCTestCase {
    func testAPageHasTheKeysAgainAfterItsWindowWasAway() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LOOM_KEYBOARD_SMOKE"] == "1")
        let program = try LoomHostProgram([], size: CGSize(width: 300, height: 200)), window = LoomPresentedWindow(size: program.size)
        let title = "Loom page keyboard test", setup = PlatformWebViewSetup(messageName: "app", store: .ephemeral)
        setup.loaders = ["site": { _, reply in
            let page = "<input><script>for (const kind of ['focus', 'blur']) addEventListener(kind, () => webkit.messageHandlers.app.postMessage({kind}))</script>"
            reply(.success(PlatformWebResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data(page.utf8))))
            return nil
        }]
        func later(_ seconds: Double, _ work: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work) }
        var heard: [String] = [], returns = 0
        func leave() {
            if returns > 0 { XCTAssertEqual(heard, ["blur", "focus"], "return \(returns)") }
            (heard, returns) = ([], returns + 1)
            let own = FindWindowW(nil, Array(title.utf16) + [0])
            if returns == 1 {
                ShowWindow(own, SW_MINIMIZE)
                later(0.5) { ShowWindow(own, SW_RESTORE); SetActiveWindow(own) }
            } else if returns == 2 {
                DispatchQueue.global().async {
                    while GetLastActivePopup(own) == own { Thread.sleep(forTimeInterval: 0.1) }
                    Thread.sleep(forTimeInterval: 0.5)
                    PostMessageW(GetLastActivePopup(own), UINT(WM_CLOSE), 0, 0)
                }
                MessageBoxW(own, nil, nil, UINT(MB_OK))
            } else {
                return loom_host_quit()
            }
            later(1.5, leave)
        }
        let web = try XCTUnwrap(Platform.current.webViews).makeView(setup) { event in
            if case let .decide(_, reply) = event { reply(true) }
            if case let .message(message) = event { heard.append(message.fields["kind"] ?? "") }
            if case .finished = event { later(1.5, leave) }
        }
        let pane = try XCTUnwrap(web.host as? LoomHostView)
        pane.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        window.root.addSubview(pane)
        window.makeFirstResponder(pane)
        web.load(PlatformWebRequest(try XCTUnwrap(URL(string: "site://pages/one"))))
        later(20, loom_host_quit)
        XCTAssertTrue(try program.run(window, title: title))
        XCTAssertEqual(returns, 3)
    }
}
#endif
