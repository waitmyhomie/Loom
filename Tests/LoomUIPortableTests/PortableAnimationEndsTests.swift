#if LOOM_PORTABLE
import Foundation
import LoomCompiler
import LoomCore
@testable import LoomNavigation
@_spi(LoomDesktop) @testable import LoomUI
import XCTest

final class PortableAnimationEndsTests: XCTestCase {
    private var now = 0.0, start = 0.0
    private var ended: [String] = []
    private let window = LoomViewWindow(size: CGSize(width: 200, height: 200))
    private let page = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
    private let card = LoomHostView(frame: CGRect(x: 20, y: 20, width: 100, height: 60))
    private let linear = LoomStageCurve.linear
    private let options = LoomKeyframeMirrorOptions(maximumDuration: 60, maximumRepeats: 1000)

    override func setUp() {
        super.setUp()
        now = max(LoomHostClock.now, LoomHostMotion.latest)
        start = now
        LoomHostMotion.now = { [unowned self] in self.now }
        window.root.addSubview(page)
        page.addSubview(card)
    }

    override func tearDown() {
        page.removeFromSuperview()
        pass(30)
        LoomHostMotion.now = { LoomHostClock.now }
        super.tearDown()
    }

    private func pass(_ seconds: Double) {
        now += seconds
        LoomHostMotion.advance(to: now)
    }

    private func layer(of view: LoomHostView) throws -> SimpleLayer { try XCTUnwrap(view.layer) }
    private func lasts(_ view: LoomHostView) -> Double { view.transitionEnd(from: now) - start }
    private func note(_ name: String) -> (Bool) -> Void { { [unowned self] in ended.append("\(name) \($0)") } }

    func testAStillViewEndsNow() throws {
        XCTAssertEqual(lasts(card), 0)
        _ = try layer(of: card)
        pass(1)
        XCTAssertEqual(lasts(card), 1, accuracy: 0.001)
    }

    func testTheLongestMotionOfAViewAndItsParentsCounts() throws {
        try layer(of: card).animateAlpha(from: 0, to: 1, duration: 0.2, timingFunction: linear)
        XCTAssertEqual(lasts(card), 0.2, accuracy: 0.001)
        try layer(of: card).animatePosition(from: .zero, to: CGPoint(x: 20, y: 20), duration: 0.4, timingFunction: linear)
        XCTAssertEqual(lasts(card), 0.4, accuracy: 0.001)
        XCTAssertEqual(lasts(page), 0)
        try layer(of: page).apply(LoomCurve(kind: .timing("linear"), duration: 0.5, delay: 0.1), keyPath: "transform.scale", from: 0.5, to: 1)
        XCTAssertEqual(lasts(card), 0.6, accuracy: 0.001)
        try layer(of: card).applyKeyframes(LoomKeyframes(values: ["x": [10, 0]], duration: 0.7, delay: 0.2), options, completion: nil)
        XCTAssertEqual(lasts(card), 0.9, accuracy: 0.001)
        XCTAssertEqual(lasts(page), 0.6, accuracy: 0.001)
        pass(0.65)
        XCTAssertEqual(lasts(page), 0.65, accuracy: 0.001)
        XCTAssertEqual(lasts(card), 0.9, accuracy: 0.001)
        pass(0.5)
        XCTAssertEqual(lasts(card), 1.15, accuracy: 0.001)
    }

    func testEndlessAndReturningMotionHasNoEnd() throws {
        let layer = try layer(of: card)
        for frames in [LoomKeyframes(values: ["opacity": [0, 1]], duration: 2, repeatCount: .infinity), LoomKeyframes(values: ["opacity": [0, 1]], duration: 2, autoreverse: true)] {
            layer.applyKeyframes(frames, options, completion: nil)
            XCTAssertEqual(lasts(card), 0)
            card.dropAppearAnimations()
            XCTAssertNotNil(layer.keyframes)
        }
    }

    func testAStoppedMotionNoLongerCounts() throws {
        let layer = try layer(of: card)
        layer.animateAlpha(from: 0, to: 1, duration: 0.2, timingFunction: linear)
        layer.animatePosition(from: .zero, to: CGPoint(x: 20, y: 20), duration: 0.4, timingFunction: linear)
        layer.removeAnimation(forKey: "position")
        XCTAssertEqual(lasts(card), 0.2, accuracy: 0.001)
        layer.removeAllAnimations()
        XCTAssertEqual(lasts(card), 0)
    }

    func testAHostedLayerCounts() throws {
        let view = LoomLayerView(SimpleLayer(frame: CGRect(x: 0, y: 0, width: 20, height: 20)))
        card.addSubview(view)
        view.hosted.animateAlpha(from: 0, to: 1, duration: 0.3, timingFunction: linear)
        XCTAssertEqual(lasts(view), 0.3, accuracy: 0.001)
        page.dropAppearAnimations()
        XCTAssertEqual(lasts(view), 0)
    }

    func testDroppedMotionPutsEveryViewAtItsPlace() throws {
        let inner = SimpleLayer(frame: CGRect(x: 5, y: 5, width: 10, height: 10))
        try layer(of: card).addSublayer(inner)
        try layer(of: page).animateAlpha(from: 0, to: 1, duration: 1, timingFunction: linear)
        try layer(of: card).animatePosition(from: .zero, to: CGPoint(x: 20, y: 20), duration: 1, timingFunction: linear)
        inner.animateAlpha(from: 0, to: 1, duration: 1, timingFunction: linear)
        pass(0.25)
        XCTAssertEqual(page.shownOpacity, 0.25, accuracy: 0.01)
        XCTAssertEqual(card.shownFrame.minX, 5, accuracy: 0.01)
        XCTAssertEqual(inner.shownOpacity, 0.25, accuracy: 0.01)
        page.dropAppearAnimations()
        XCTAssertEqual(page.shownOpacity, 1)
        XCTAssertEqual(card.shownFrame.minX, 20)
        XCTAssertEqual(inner.shownOpacity, 1)
        XCTAssertNil(inner.animationKeys())
    }

    func testMotionSomebodyWaitsForGoesOn() throws {
        let inner = SimpleLayer(frame: CGRect(x: 5, y: 5, width: 10, height: 10))
        try layer(of: card).addSublayer(inner)
        try layer(of: page).animateAlpha(from: 0, to: 1, duration: 1, timingFunction: linear, completion: note("page"))
        try layer(of: card).animatePosition(from: .zero, to: CGPoint(x: 20, y: 20), duration: 1, timingFunction: linear, completion: note("card"))
        inner.animateAlpha(from: 0, to: 1, duration: 1, timingFunction: linear, completion: note("inner"))
        try layer(of: card).applyKeyframes(LoomKeyframes(values: ["scale": [0.5, 1]], duration: 1), options) { [unowned self] in ended.append("keyframes") }
        pass(0.5)
        page.dropAppearAnimations()
        XCTAssertEqual(ended, [])
        XCTAssertEqual(page.shownOpacity, 0.5, accuracy: 0.01)
        XCTAssertEqual(inner.shownOpacity, 0.5, accuracy: 0.01)
        pass(0.6)
        XCTAssertEqual(ended.sorted(), ["card true", "inner true", "keyframes", "page true"])
    }

    func testAPressAndADelayedSlideCount() throws {
        let button = LoomView(document: try LoomCompiler.compile("Rect()"), context: LoomUIContext(theme: .light, localize: { $0 }), frame: card.bounds, trust: .app)
        card.addSubview(button)
        button.press(try XCTUnwrap(LoomPressScale(0.9, pressed: true, isDown: false)))
        XCTAssertEqual(lasts(button), LoomPressFeedback.springDuration, accuracy: 0.001)
        page.slide(from: CGPoint(x: 9, y: 9), LoomCurve(kind: .timing("linear"), duration: 2, delay: 3), completion: nil)
        XCTAssertEqual(lasts(page), 5, accuracy: 0.001)
    }

    func testOnlyKeyframesThatGoBackAreDropped() throws {
        let layer = try layer(of: card), frames = LoomKeyframes(values: ["scale": [0.5, 1]], duration: 1)
        for holds in [false, true] {
            var kept = options
            kept.holdsLastFrame = holds
            layer.applyKeyframes(frames, kept, completion: nil)
            card.dropAppearAnimations()
            XCTAssertEqual(layer.keyframes != nil, holds)
        }
    }

    func testMotionThatStaysAtItsEndIsKept() throws {
        let layer = try layer(of: card)
        layer.apply(LoomCurve(kind: .timing("linear"), duration: 1, delay: 0), keyPath: "transform.scale", from: 1, to: 0.5, removeOnCompletion: false)
        card.dropAppearAnimations()
        pass(2)
        XCTAssertEqual(layer.shownScale.width, 0.5, accuracy: 0.01)
    }

    func testAnElementIsProtectedUntilItIsLetGo() throws {
        let source = "state wide = false\nZStack { Rect().frame(width: wide ? 80 : 40, height: 40).id(\"pins\") }"
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: page.bounds, trust: .app)
        page.addSubview(view)
        view.updateNow()
        let previous = LoomHostMotion.onNeedsFrame
        defer { LoomHostMotion.onNeedsFrame = previous }
        var frames = 0
        LoomHostMotion.onNeedsFrame = { frames += 1 }
        func protects(_ id: String, _ isProtected: Bool) -> Bool {
            LoomView.updateWaiting()
            frames = 0
            view.protectFromCapture(element: id, isProtected)
            return frames > 0
        }
        func isProtected() throws -> Bool { try XCTUnwrap(view.element(id: "pins")).style.preventsCapture }
        XCTAssertFalse(protects("nobody", true))
        XCTAssertFalse(try isProtected())
        XCTAssertTrue(protects("pins", true))
        view.publish("wide", .bool(true))
        view.updateNow()
        XCTAssertEqual(view.element(id: "pins")?.frame.width, 80)
        XCTAssertTrue(try isProtected())
        XCTAssertFalse(protects("pins", true))
        XCTAssertTrue(protects("pins", false))
        XCTAssertFalse(try isProtected())
    }
}
#endif
