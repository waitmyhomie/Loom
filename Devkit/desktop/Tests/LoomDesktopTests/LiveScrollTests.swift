@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import XCTest

final class LiveScrollTests: ScreenTestCase {
    private let point = CGPoint(x: 100, y: 100)
    private var now = 0.0

    private func open(_ height: Int = 1000) throws -> Screen {
        let screen = try make("""
        import scroll
        on liveScroll(phase, y, id, t) { emit("live", phase, y, id == nil ? "none" : id, t) }
        on jump() { scroll.toOffset("feed", 300, false) }
        ScrollView { Rect().frame(width: 200, height: \(height)) }.fillWidth().fillHeight().id("feed")
        """)
        now = 0
        screen.clock.uptime = { [unowned self] in self.now }
        screen.hear { _, arguments in self.events.append(arguments.map(\.text).joined(separator: " ")) }
        frame(screen, at: 0)
        return screen
    }

    private func frame(_ screen: Screen, at time: Double) {
        now = time
        screen.frame(size, scale: 1, time: time)
    }

    func testAGestureReportsItsStartItsStepsAndItsEnd() throws {
        let screen = try open()
        screen.scroll(point, dx: 0, dy: -30, precise: true)
        now = 0.125
        screen.scroll(point, dx: 0, dy: -20, precise: true)
        XCTAssertEqual(events, ["began 0 feed 0", "changed 30 feed 0", "changed 50 feed 0.125"])
        frame(screen, at: 0.25)
        XCTAssertEqual(events.count, 3)
        frame(screen, at: 0.5)
        XCTAssertEqual(events.last, "ended 50 feed 0.5")
        XCTAssertEqual(events.count, 4)
    }

    func testTheGlideBelongsToTheGestureUntilItStops() throws {
        let screen = try open(300)
        screen.scroll(point, dx: 0, dy: -30, precise: true)
        _ = screen.lift()
        for step in 1...3 {
            now = Double(step) * 0.125
            _ = screen.glide(point, dx: 0, dy: -40)
        }
        XCTAssertEqual(events, ["began 0 feed 0", "changed 30 feed 0", "changed 70 feed 0.125", "changed 100 feed 0.25", "ended 100 feed 0.25"])
    }

    func testAWheelStepEndsSoon() throws {
        let screen = try open()
        screen.scroll(point, dx: 0, dy: -40, precise: false)
        frame(screen, at: 0.125)
        XCTAssertEqual(events, ["began 0 feed 0", "changed 40 feed 0", "ended 40 feed 0.125"])
    }

    func testActionsAndTheScrollBarDoNotCount() throws {
        let screen = try open()
        screen.send("jump")
        frame(screen, at: 1)
        screen.click(CGPoint(x: 195, y: 190))
        frame(screen, at: 2)
        XCTAssertEqual(events, [])
    }
}
