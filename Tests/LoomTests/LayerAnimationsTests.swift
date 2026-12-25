import Foundation
import LoomCore
import LoomCoreAnimation
import LoomGeometry
import XCTest

final class LayerAnimationsTests: XCTestCase {
    private typealias Animation = LoomLayerAnimation<LoomAnimatedValue>
    private typealias Animations = LoomLayerAnimations<LoomAnimatedValue>
    private let linear = LoomCurve(kind: .timing("linear"), duration: 1, delay: 0)
    private let model = LoomAnimatedValue.point(CGPoint(x: 20, y: 20))
    private var ends: [String] = []

    private func animation(_ curve: LoomCurve, _ path: String, _ from: Any, _ to: Any, at now: Double = 0, additive: Bool = false, removes: Bool = true, name: String? = nil) throws -> Animation {
        var animation = try Animation(curve, path, from: XCTUnwrap(LoomAnimatedValue(from)), to: XCTUnwrap(LoomAnimatedValue(to)), at: now)
        (animation.additive, animation.removes, animation.fillsAfter) = (additive, removes, !removes)
        if let name { animation.completion = { [weak self] in self?.ends.append("\(name) \($0)") } }
        return animation
    }

    private func report(_ endings: [Animations.Ending]) { for ending in endings { ending.report() } }

    private func shown(_ list: Animations, _ property: String, at now: Double, over model: LoomAnimatedValue) -> LoomAnimatedValue? {
        list.pose(at: now).value(of: property, over: model)
    }

    private func number(_ list: Animations, _ property: String, at now: Double, over model: CGFloat = 0) -> CGFloat? {
        guard case let .number(value)? = shown(list, property, at: now, over: .number(model)) else { return nil }
        return value
    }

    func testEveryKindOfPropertyMovesHalfway() throws {
        let blue = LoomColor.loomSRGB(red: 0, green: 0, blue: 1, alpha: 1), clear = LoomColor.loomSRGB(red: 1, green: 0, blue: 0, alpha: 0)
        let cases: [(Any, Any, LoomAnimatedValue)] = [
            (0, 3, .number(1.5)), (Float(1), 2.0, .number(1.5)), (CGPoint(x: 0, y: 4), CGPoint(x: 2, y: 0), .point(CGPoint(x: 1, y: 2))),
            (CGSize(width: 2, height: 0), CGSize(width: 4, height: 6), .size(CGSize(width: 3, height: 3))),
            (CGRect(x: 0, y: 0, width: -10, height: 0), CGRect(x: 2, y: 4, width: 10, height: 8), .rect(CGRect(x: 1, y: 2, width: 0, height: 4))),
            (blue, clear, .color(LoomColor.loomSRGB(red: 0.5, green: 0, blue: 0.5, alpha: 0.5))),
            (LoomTransform.identity, LoomTransform(translationX: 10, y: 4), .transform(LoomTransform3D(affine: LoomTransform(translationX: 5, y: 2)))),
            ([0.0, 1], [1.0, 1], .numbers([0.5, 1])),
        ]
        for (from, to, half) in cases {
            var list = Animations()
            report(list.add(try animation(linear, "any", from, to), forKey: "any", at: 0))
            XCTAssertEqual(shown(list, "any", at: 0.5, over: half), half)
        }
        XCTAssertNil(LoomAnimatedValue("text"))
    }

    func testOnlyMotionThatEndsHasAnEnd() throws {
        var list = Animations()
        XCTAssertNil(list.transitionEnd)
        report(list.add(try animation(linear, "opacity", 0, 1), forKey: "fade", at: 0))
        var fast = try animation(LoomCurve(kind: .timing("linear"), duration: 6, delay: 1), "position.x", 0, 1, name: "x")
        fast.speed = 2
        report(list.add(fast, forKey: "x", at: 0))
        XCTAssertEqual(list.transitionEnd, 4)
        report(list.add(try animation(linear, "cornerRadius", 0, 1, removes: false), forKey: "kept", at: 0))
        var endless = try animation(LoomCurve(kind: .timing("linear"), duration: 9, delay: 0), "position.y", 0, 1)
        endless.repeats = true
        report(list.add(endless, forKey: "y", at: 0))
        var still = endless
        (still.repeats, still.speed) = (false, 0)
        report(list.add(still, forKey: "still", at: 0))
        XCTAssertEqual(list.transitionEnd, 4)
        XCTAssertEqual(list.unattendedKeys, ["fade", "still"])
    }

    func testPartsOfAPropertyChangeOnlyThemselves() throws {
        let still = LoomCurve(kind: .timing("linear"), duration: 9, delay: 0)
        func shown(_ model: LoomAnimatedValue, _ steps: [(String, Any, Bool)]) throws -> LoomAnimatedValue? {
            var list = Animations()
            for (index, step) in steps.enumerated() { report(list.add(try animation(still, step.0, step.1, step.1, additive: step.2), forKey: "\(index)", at: 0)) }
            return self.shown(list, LoomLayerKeyPath(steps[0].0).property, at: 1, over: model)
        }
        XCTAssertEqual(try shown(model, [("position.x", 3, false)]), .point(CGPoint(x: 3, y: 20)))
        XCTAssertEqual(try shown(model, [("position.y", 3, true)]), .point(CGPoint(x: 20, y: 23)))
        let box = LoomAnimatedValue.rect(CGRect(x: 1, y: 2, width: 30, height: 40))
        XCTAssertEqual(try shown(box, [("bounds.size.width", 5, false), ("bounds.size.height", -4, true)]), .rect(CGRect(x: 1, y: 2, width: 5, height: 36)))
        XCTAssertEqual(try shown(box, [("bounds", CGRect(x: 4, y: 0, width: -10, height: 0), true)]), .rect(CGRect(x: 5, y: 2, width: 20, height: 40)))
        XCTAssertEqual(try shown(box, [("bounds.origin", CGPoint(x: 9, y: 9), false)]), .rect(CGRect(x: 9, y: 9, width: 30, height: 40)))
        XCTAssertEqual(LoomLayerKeyPath("shadow.unknown").property, "shadow.unknown")
    }

    func testScalesAndTransformsAddUpAsInCoreAnimation() throws {
        var list = Animations()
        let still = LoomCurve(kind: .timing("linear"), duration: 9, delay: 0)
        report(list.add(try animation(still, "transform.scale", 0.5, 0.5), forKey: "scale", at: 0))
        report(list.add(try animation(still, "transform.scale", 0.25, 0.25, additive: true), forKey: "more", at: 0))
        report(list.add(try animation(still, "transform", LoomTransform(translationX: 10, y: 0), LoomTransform(translationX: 10, y: 0), additive: true), forKey: "move", at: 0))
        let turned = LoomTransform(a: cos(0.5), b: sin(0.5), c: -sin(0.5), d: cos(0.5), tx: 0, ty: 0)
        guard case let .transform(shown)? = shown(list, "transform", at: 1, over: .transform(LoomTransform3D(affine: turned))) else { return XCTFail() }
        for (value, expected) in [(shown.m11, 0.6581869214177796), (shown.m12, 0.35956915395315225), (shown.m21, -0.35956915395315225), (shown.m41, 6.581869214177796), (shown.m42, 3.5956915395315225)] {
            XCTAssertEqual(value, CGFloat(expected), accuracy: 1e-9)
        }
        let zero = LoomAnimatedValue.transform(LoomTransform3D(affine: LoomTransform(a: 0, b: 0, c: 0, d: 0, tx: 0, ty: 0)))
        XCTAssertEqual(LoomAnimatedValue.number(1).applied(to: zero, at: .scale, additive: false), .transform(.identity))
        guard case let .number(angle)? = LoomAnimatedValue.number(1).applied(to: .transform(.identity), at: .rotation, additive: false).value(of: .rotation) else { return XCTFail() }
        XCTAssertEqual(angle, 1, accuracy: 1e-9)
    }

    func testAMirroredTransformHasTheScalesCoreAnimationReports() {
        for (x, y) in [(-2.0, 3.0), (2, -3)] {
            let mirrored = LoomAnimatedValue.transform(LoomTransform3D(affine: LoomTransform(scaleX: CGFloat(x), y: CGFloat(y))))
            XCTAssertEqual([mirrored.value(of: .scaleX), mirrored.value(of: .scaleY)], [.number(-2), .number(-3)])
            XCTAssertEqual(LoomAnimatedValue.number(-2).applied(to: mirrored, at: .scaleX, additive: false), mirrored)
        }
        let flipped = LoomAnimatedValue.transform(LoomTransform3D(affine: LoomTransform(scaleX: 1, y: -1)))
        XCTAssertEqual(LoomAnimatedValue.number(0).applied(to: flipped, at: .rotation, additive: false), flipped)
    }

    func testColorsOfAGradientMixOneByOne() throws {
        let (black, white) = (LoomColor.loomSRGB(red: 0, green: 0, blue: 0, alpha: 1), LoomColor.loomSRGB(red: 1, green: 1, blue: 1, alpha: 1))
        let from = try XCTUnwrap(LoomAnimatedValue([black, white])), to = try XCTUnwrap(LoomAnimatedValue([white, white]))
        XCTAssertEqual(from.mixed(to: to, by: 0.5), .colors([.loomSRGB(red: 0.5, green: 0.5, blue: 0.5, alpha: 1), white]))
        XCTAssertEqual(from.mixed(to: .colors([white]), by: 0.5), from, "lists of two lengths change at the end")
    }

    func testCoveredAnimationsAreLeftOutOnRequest() throws {
        var list = Animations()
        let still = LoomCurve(kind: .timing("linear"), duration: 9, delay: 0)
        report(list.add(try animation(still, "opacity", 0.2, 0.2), forKey: "old", at: 0))
        list.cover()
        XCTAssertNil(list.pose(at: 1).value(of: "opacity", over: .number(1), uncovered: true))
        report(list.add(try animation(still, "opacity", 0.1, 0.1, additive: true), forKey: "new", at: 0))
        XCTAssertEqual(list.pose(at: 1).value(of: "opacity", over: .number(0.5), uncovered: true), .number(0.6))
        XCTAssertEqual(list.pose(at: 1).value(of: "opacity"), .number(0.1))
    }

    func testSumsFollowTheOrderInWhichAnimationsWereAdded() throws {
        let still = LoomCurve(kind: .timing("linear"), duration: 9, delay: 0)
        func place(_ steps: [(CGPoint, Bool)]) throws -> LoomAnimatedValue? {
            var list = Animations()
            for (index, step) in steps.enumerated() { report(list.add(try animation(still, "position", step.0, step.0, additive: step.1), forKey: "\(index)", at: 0)) }
            return shown(list, "position", at: 1, over: model)
        }
        XCTAssertEqual(try place([(CGPoint(x: 100, y: 0), true), (CGPoint(x: 50, y: 50), false)]), .point(CGPoint(x: 50, y: 50)))
        XCTAssertEqual(try place([(CGPoint(x: 50, y: 50), false), (CGPoint(x: 100, y: 0), true), (CGPoint(x: 1, y: 2), true)]), .point(CGPoint(x: 151, y: 52)))
    }

    func testTwoAdditiveAnimationsOfOnePropertyRunSideBySide() throws {
        var list = Animations()
        report(list.add(try animation(linear, "position", CGPoint(x: 100, y: 0), CGPoint.zero, additive: true, name: "across"), forKey: "across", at: 0))
        let slow = LoomCurve(kind: .timing("linear"), duration: 2, delay: 0)
        report(list.add(try animation(slow, "position", CGPoint(x: 0, y: 40), CGPoint.zero, additive: true, name: "down"), forKey: "down", at: 0))
        XCTAssertEqual(shown(list, "position", at: 0.5, over: model), .point(CGPoint(x: 70, y: 50)))
        XCTAssertEqual(shown(list, "position", at: 0.5, over: .point(.zero)), .point(CGPoint(x: 50, y: 30)), "the model moves under them")
        report(list.advance(to: 1))
        XCTAssertEqual(shown(list, "position", at: 1, over: model), .point(CGPoint(x: 20, y: 40)))
        XCTAssertEqual([list.keys, ends], [["down"], ["across true"]])
        report(list.remove("down"))
        XCTAssertNil(shown(list, "position", at: 1, over: model))
        XCTAssertEqual(ends, ["across true", "down false"])
    }

    func testAnInterruptedSpringGoesOnFromWhereItIs() throws {
        let spring = LoomCurve.spring(response: 0.4, bounce: 0.3)
        var list = Animations()
        report(list.add(try animation(spring, "position.x", 0, 100, name: "there"), forKey: "position", at: 0))
        guard case let .point(before)? = shown(list, "position", at: 0.1, over: model) else { return XCTFail() }
        XCTAssertTrue((10 ... 95).contains(before.x))
        report(list.add(try animation(spring, "position.x", before.x, 0, at: 0.1, name: "back"), forKey: "position", at: 0.1))
        XCTAssertEqual(shown(list, "position", at: 0.1, over: model), .point(before))
        guard case let .point(after)? = shown(list, "position", at: 0.101, over: model) else { return XCTFail() }
        XCTAssertEqual(after.x, before.x, accuracy: 0.5)
        report(list.advance(to: 60))
        XCTAssertEqual(ends, ["there false", "back true"])
        XCTAssertTrue(list.isEmpty)
    }

    func testCompletionsComeOnceWithTheRightFlag() throws {
        var list = Animations()
        report(list.add(try animation(linear, "opacity", 0, 1, name: "ended"), forKey: "a", at: 0))
        report(list.add(try animation(linear, "opacity", 0, 1, removes: false, name: "kept"), forKey: "b", at: 0))
        report(list.add(try animation(linear, "opacity", 0, 1, name: "replaced"), forKey: "c", at: 0))
        report(list.add(try animation(linear, "opacity", 0, 1, at: 0.5, name: "removed"), forKey: "c", at: 0.5))
        XCTAssertEqual(ends, ["replaced false"])
        report(list.advance(to: 1))
        report(list.advance(to: 1))
        XCTAssertEqual(ends, ["replaced false", "ended true", "kept true"])
        report(list.remove("c"))
        report(list.remove("c"))
        XCTAssertEqual(ends.last, "removed false")
        XCTAssertEqual(number(list, "opacity", at: 5), 1)
        XCTAssertFalse(list.isRunning(at: 5))
        report(list.removeAll())
        XCTAssertEqual(ends.count, 4)
        XCTAssertNil(number(list, "opacity", at: 5))
    }

    func testBeginTimesDelaysAndSpeeds() throws {
        var list = Animations()
        let late = LoomCurve(kind: .timing("linear"), duration: 1, delay: 0.5)
        report(list.add(try animation(late, "late", 2, 4, at: 10), forKey: "late", at: 10))
        for (now, shown) in [(10, 2), (10.5, 2), (11, 3), (11.4, 3.8)] { XCTAssertEqual(try XCTUnwrap(number(list, "late", at: now)), CGFloat(shown), accuracy: 1e-9) }
        XCTAssertNil(number(list, "late", at: 11.5))
        var plain = Animation("begun", values: [.number(0), .number(1)], begin: 1, duration: 1) { (0, 1, $0) }
        plain.speed = 2
        report(list.add(plain, forKey: "begun", at: 0))
        XCTAssertNil(number(list, "begun", at: 0.5))
        XCTAssertEqual(number(list, "begun", at: 1.25), 0.5)
        XCTAssertNil(number(list, "begun", at: 1.5))
        var stands = try animation(linear, "stands", 0, 1, name: "stands")
        (stands.speed, stands.offset) = (0, 0.25)
        list = Animations()
        report(list.add(stands, forKey: "stands", at: 0))
        report(list.advance(to: 1000))
        XCTAssertEqual(number(list, "stands", at: 1000), 0.25)
        XCTAssertFalse(list.isRunning(at: 1000), "a still layer asks for no frames")
        XCTAssertEqual(ends, [])
    }

    func testADelayedAnimationNeedsNoFramesAndNamesItsNextMoment() throws {
        let late = LoomCurve(kind: .timing("linear"), duration: 1, delay: 0.5)
        var list = Animations()
        report(list.add(try animation(late, "opacity", 0, 1, at: 10, name: "late"), forKey: "late", at: 10))
        XCTAssertEqual([10, 10.4, 10.5, 11.4, 11.5].map { list.isRunning(at: $0) }, [false, false, true, true, false])
        XCTAssertEqual([10, 10.4, 10.5, 11.4].map { list.nextEvent(after: $0) }, [10.5, 10.5, 11.5, 11.5])
        report(list.add(try animation(linear, "opacity", 0, 1, at: 10), forKey: "silent", at: 10))
        XCTAssertEqual(list.nextEvent(after: 10.6), 11.5, "nobody waits for the end of the silent one, frames show it")
        report(list.remove("late"))
        XCTAssertNil(list.nextEvent(after: 10.6))
        var loop = try animation(linear, "opacity", 0, 1, at: 20)
        loop.repeats = true
        report(list.add(loop, forKey: "silent", at: 10))
        XCTAssertEqual([list.nextEvent(after: 10), list.nextEvent(after: 25)], [20, nil])
    }

    func testWhatCannotBePlayedEndsAtOnce() throws {
        var list = Animations()
        let none = LoomCurve(kind: .timing("linear"), duration: 0, delay: 0)
        report(list.add(try animation(none, "opacity", 0, 0.5, name: "none"), forKey: "a", at: 0))
        report(list.add(try animation(none, "opacity", 0, 0.5, removes: false, name: "held"), forKey: "held", at: 0))
        XCTAssertEqual([list.keys, ends], [["held"], ["none true", "held true"]])
        XCTAssertEqual(number(list, "opacity", at: 1), 0.5)
        ends = []
        let broken: [(LoomCurve, Any, Any)] = [
            (linear, CGFloat.nan, 1), (linear, 0, CGFloat.infinity), (LoomCurve(kind: .timing("linear"), duration: .nan, delay: 0), 0, 1),
            (LoomCurve(kind: .timing("linear"), duration: .infinity, delay: 0), 0, 1), (LoomCurve(kind: .bezier(2, 0, 0, 1), duration: 1, delay: 0), 0, 1),
            (LoomCurve(kind: .spring(mass: 0, stiffness: 1, damping: 1), duration: 1, delay: 0), 0, 1), (.spring(response: .nan, bounce: 0), 0, 1),
        ]
        for (curve, from, to) in broken { report(list.add(try animation(curve, "opacity", from, to, name: "broken"), forKey: "b", at: 0)) }
        XCTAssertEqual(ends, Array(repeating: "broken false", count: broken.count))
        XCTAssertEqual(list.keys, ["held"])
    }

    func testExtremeTimesStayWithinTheValues() {
        let extremes: [Double] = [1e-310, .leastNonzeroMagnitude, 1, 1e300, .greatestFiniteMagnitude]
        for duration in extremes {
            for speed in extremes + [0] {
                for offset in [0, -Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude] {
                    for (repeats, discrete) in [(true, true), (true, false), (false, true), (false, false)] {
                        var run = Animation("x", values: [.number(0), .number(1), .number(2)], begin: 0, duration: duration) { (0, 2, $0) }
                        (run.speed, run.offset, run.repeats, run.discrete, run.fillsAfter, run.removes) = (speed, offset, repeats, discrete, true, false)
                        var list = Animations()
                        report(list.add(run, forKey: "x", at: 0))
                        for now in [0, 0.5, 1e9, Double.greatestFiniteMagnitude] {
                            guard let value = number(list, "x", at: now) else { return XCTFail("\(duration) \(speed) \(offset) \(now)") }
                            XCTAssertTrue((0 ... 2).contains(value))
                            report(list.advance(to: now))
                        }
                    }
                }
            }
        }
    }

    func testARunWithoutAMeasurablePlaceShowsADefinedValue() {
        var run = Animation("contents", values: [.number(4), .number(5)], begin: 0, duration: 1e-310)
        (run.repeats, run.discrete) = (true, true)
        var list = Animations()
        report(list.add(run, forKey: "contents", at: 0))
        XCTAssertEqual(number(list, "contents", at: 1), 4)
        for sample in [(0, 1, Double.nan), (0, 1, .infinity), (0, 7, 0.5), (-1, 1, 0.5)] {
            let lost = Animation("lost", values: [.number(4), .number(5)], begin: 0, duration: 2) { _ in sample }
            report(list.add(lost, forKey: "lost", at: 0))
            XCTAssertEqual(number(list, "lost", at: 1), 5)
        }
    }

    func testSpringsSettleAndMoveAsInCoreAnimation() throws {
        let measured: [(Double, Double, Double, Double)] = [
            (1, 100, 10, 1.4727003346780927), (1, 157.9, 25.13, 0.9062537844901495), (3, 1000, 500, 0.6), (1, 100, 1, 13.91321015404625), (1, 100, 20, 1), (1, 100, 40, 1),
            (2, 50, 5, 5.709949219777522), (1, 1000, 5, 2.7936290965492487), (1, 1, 2, 9.3), (1, 157.9, 20, 0.7746818360646033), (10000, 1, 1, 138254.8576536679), (1, 100, 0, 3.4028234663852886e38),
        ]
        for (mass, stiffness, damping, duration) in measured {
            let own = LoomCurve.settlingDuration(mass: mass, stiffness: stiffness, damping: damping)
            XCTAssertEqual(own / duration, 1, accuracy: 1e-9, "\(mass) \(stiffness) \(damping)")
        }
        for (kind, x) in [(LoomCurve.Kind.spring(mass: 3, stiffness: 1000, damping: 500), 54.47784066200256), (.spring(mass: 1, stiffness: 100, damping: 10), 34.02998447418213)] {
            var list = Animations()
            report(list.add(try animation(LoomCurve(kind: kind, duration: 0.5, delay: 0), "x", 0, 100), forKey: "x", at: 0))
            XCTAssertEqual(try XCTUnwrap(number(list, "x", at: 0.1)), CGFloat(x), accuracy: 1e-3)
        }
        XCTAssertEqual(LoomCurve(kind: .spring(mass: 1, stiffness: 1, damping: 1, springDuration: 3), duration: 0.5, delay: 0).playingDuration, 0.5)
    }
}
