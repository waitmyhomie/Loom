import Foundation
import LoomCoreAnimation
import LoomGeometry

public struct LoomLayerKeyPath: Hashable, Sendable {
    public enum Part: Sendable { case whole, x, y, width, height, origin, size, scale, scaleX, scaleY, translation, translationX, translationY, rotation }

    public let property: String
    public let part: Part

    private static let parts: [String: Part] = [
        "x": .x, "y": .y, "width": .width, "height": .height, "origin": .origin, "origin.x": .x, "origin.y": .y, "size": .size, "size.width": .width, "size.height": .height,
        "scale": .scale, "scale.x": .scaleX, "scale.y": .scaleY, "translation": .translation, "translation.x": .translationX, "translation.y": .translationY,
        "rotation": .rotation, "rotation.z": .rotation,
    ]

    public init(_ text: String) {
        let dot = text.firstIndex(of: "."), known = dot.flatMap { Self.parts[String(text[text.index(after: $0)...])] }
        property = known == nil ? text : String(text[..<(dot ?? text.endIndex)])
        part = known ?? .whole
    }
}

public protocol LoomAnimatable: Equatable {
    var isFinite: Bool { get }
    func mixed(to other: Self, by fraction: Double) -> Self
    func applied(to shown: Self, at part: LoomLayerKeyPath.Part, additive: Bool) -> Self
}

public enum LoomAnimatedValue: LoomAnimatable {
    case number(CGFloat)
    case point(CGPoint)
    case size(CGSize)
    case rect(CGRect)
    case color(LoomColor)
    case transform(LoomTransform3D)
    case numbers([Double])
    case colors([LoomColor])

    public init?(_ value: Any) {
        if let color = LoomColor.attribute(value) {
            self = .color(color)
            return
        }
        if let list = value as? [Any], !list.isEmpty {
            let colors = list.compactMap(LoomColor.attribute)
            if colors.count == list.count {
                self = .colors(colors)
                return
            }
        }
        switch value {
        case let value as LoomAnimatedValue: self = value
        case let value as CGPoint: self = .point(value)
        case let value as CGSize: self = .size(value)
        case let value as CGRect: self = .rect(value)
        case let value as LoomTransform3D: self = .transform(value)
        case let value as LoomTransform: self = .transform(LoomTransform3D(affine: value))
        case let value as CGFloat: self = .number(value)
        case let value as Double: self = .number(CGFloat(value))
        case let value as Float: self = .number(CGFloat(value))
        case let value as Int: self = .number(CGFloat(value))
        case let value as [Double]: self = .numbers(value)
        case let value as NSNumber: self = .number(CGFloat(value.doubleValue))
        case let value as [NSNumber]: self = .numbers(value.map(\.doubleValue))
        default: return nil
        }
    }

    public var isFinite: Bool {
        switch self {
        case let .number(value): return value.isFinite
        case let .point(value): return value.x.isFinite && value.y.isFinite
        case let .size(value): return value.width.isFinite && value.height.isFinite
        case let .rect(value): return value.origin.x.isFinite && value.origin.y.isFinite && value.size.width.isFinite && value.size.height.isFinite
        case let .color(value): return Self.channels(value).allSatisfy(\.isFinite)
        case let .transform(m):
            return [m.m11, m.m12, m.m13, m.m14, m.m21, m.m22, m.m23, m.m24, m.m31, m.m32, m.m33, m.m34, m.m41, m.m42, m.m43, m.m44].allSatisfy(\.isFinite)
        case let .numbers(values): return values.allSatisfy(\.isFinite)
        case let .colors(values): return values.allSatisfy { Self.channels($0).allSatisfy(\.isFinite) }
        }
    }

    public func mixed(to other: LoomAnimatedValue, by fraction: Double) -> LoomAnimatedValue {
        let part = CGFloat(fraction)
        if case let (.transform(a), .transform(b)) = (self, other) { return .transform(a.interpolated(to: b, by: part)) }
        return combined(with: other) { $0 + ($1 - $0) * part } ?? (fraction < 1 ? self : other)
    }

    private func combined(with other: LoomAnimatedValue, _ join: (CGFloat, CGFloat) -> CGFloat) -> LoomAnimatedValue? {
        func joined(_ a: CGSize, _ b: CGSize) -> CGSize { CGSize(width: join(a.width, b.width), height: join(a.height, b.height)) }
        func joined(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: join(a.x, b.x), y: join(a.y, b.y)) }
        func joined(_ a: LoomColor, _ b: LoomColor) -> LoomColor {
            let mixed = zip(Self.channels(a), Self.channels(b)).map { min(1, max(0, join($0, $1))) }
            return .loomSRGB(red: mixed[0], green: mixed[1], blue: mixed[2], alpha: mixed[3])
        }
        switch (self, other) {
        case let (.number(a), .number(b)): return .number(join(a, b))
        case let (.point(a), .point(b)): return .point(joined(a, b))
        case let (.size(a), .size(b)): return .size(joined(a, b))
        case let (.rect(a), .rect(b)):
            let size = joined(a.size, b.size)
            var rect = CGRect(origin: joined(a.origin, b.origin), size: .zero)
            rect.size = size
            return .rect(rect)
        case let (.color(a), .color(b)): return .color(joined(a, b))
        case let (.colors(a), .colors(b)) where a.count == b.count: return .colors(zip(a, b).map(joined))
        case let (.numbers(a), .numbers(b)) where a.count == b.count:
            return .numbers(zip(a, b).map { Double(join(CGFloat($0), CGFloat($1))) })
        default: return nil
        }
    }

    private static func channels(_ color: LoomColor) -> [CGFloat] {
        let parts = color.components ?? []
        if parts.count >= 4 { return Array(parts[..<4]) }
        return parts.count == 2 ? [parts[0], parts[0], parts[0], parts[1]] : [0, 0, 0, 0]
    }

    public func applied(to shown: LoomAnimatedValue, at part: LoomLayerKeyPath.Part, additive: Bool) -> LoomAnimatedValue {
        if part != .whole {
            guard let old = shown.value(of: part), let new = additive ? old.combined(with: self, +) : self else { return shown }
            return shown.replacing(part, with: new)
        }
        if case .rect = shown, case .size = self { return applied(to: shown, at: .size, additive: additive) }
        guard additive else { return self }
        if case let (.transform(own), .transform(base)) = (self, shown) { return .transform(own.concatenating(base)) }
        return shown.combined(with: self, +) ?? shown
    }

    public func value(of part: LoomLayerKeyPath.Part) -> LoomAnimatedValue? {
        switch (part, self) {
        case (.whole, _): return self
        case let (.x, .point(value)): return .number(value.x)
        case let (.y, .point(value)): return .number(value.y)
        case let (.x, .rect(value)): return .number(value.origin.x)
        case let (.y, .rect(value)): return .number(value.origin.y)
        case let (.origin, .rect(value)): return .point(value.origin)
        case let (.size, .rect(value)): return .size(value.size)
        case let (.width, .rect(value)): return .number(value.size.width)
        case let (.height, .rect(value)): return .number(value.size.height)
        case let (.width, .size(value)): return .number(value.width)
        case let (.height, .size(value)): return .number(value.height)
        case let (.scale, .transform(value)), let (.scaleX, .transform(value)): return .number(value.planeScale.width)
        case let (.scaleY, .transform(value)): return .number(value.planeScale.height)
        case let (.translation, .transform(value)): return .size(CGSize(width: value.m41, height: value.m42))
        case let (.translationX, .transform(value)): return .number(value.m41)
        case let (.translationY, .transform(value)): return .number(value.m42)
        case let (.rotation, .transform(value)): return .number(value.planeRotation)
        default: return nil
        }
    }

    private func replacing(_ part: LoomLayerKeyPath.Part, with new: LoomAnimatedValue) -> LoomAnimatedValue {
        switch (self, new) {
        case (.point(var value), .number(let next)):
            if part == .x { value.x = next } else { value.y = next }
            return .point(value)
        case (.size(var value), .number(let next)):
            if part == .width { value.width = next } else { value.height = next }
            return .size(value)
        case (.rect(var value), .number(let next)):
            switch part {
            case .x: value.origin.x = next
            case .y: value.origin.y = next
            case .width: value.size.width = next
            default: value.size.height = next
            }
            return .rect(value)
        case (.rect(var value), .point(let next)):
            value.origin = next
            return .rect(value)
        case (.rect(var value), .size(let next)):
            value.size = next
            return .rect(value)
        case (.transform(var value), .size(let next)) where part == .translation:
            (value.m41, value.m42) = (next.width, next.height)
            return .transform(value)
        case (.transform(var value), .number(let next)):
            switch part {
            case .translationX: value.m41 = next
            case .translationY: value.m42 = next
            case .rotation: value.turnPlane(to: next)
            case .scaleX: value.scalePlane(width: next)
            case .scaleY: value.scalePlane(height: next)
            case .scale: value.scalePlane(width: next, height: next)
            default: break
            }
            return .transform(value)
        default: return self
        }
    }
}

private extension LoomTransform3D {
    var planeSign: CGFloat { m11 * m22 - m12 * m21 < 0 ? -1 : 1 }
    var planeRotation: CGFloat {
        if m12 == 0, m21 == 0, m11 > 0, m22 < 0 { return 0 }
        return m11 == 0 && m12 == 0 ? atan2(-m21, m22) : atan2(m12 * planeSign, m11 * planeSign)
    }
    var planeScale: CGSize { CGSize(width: planeSign * hypot(m11, m12), height: planeSign * hypot(m21, m22)) }

    mutating func scalePlane(width: CGFloat? = nil, height: CGFloat? = nil) {
        let old = planeScale, turn = planeRotation
        if let width { (m11, m12) = old.width == 0 ? (cos(turn) * width, sin(turn) * width) : (m11 / old.width * width, m12 / old.width * width) }
        if let height { (m21, m22) = old.height == 0 ? (-sin(turn) * height, cos(turn) * height) : (m21 / old.height * height, m22 / old.height * height) }
    }

    mutating func turnPlane(to angle: CGFloat) {
        let change = angle - planeRotation, across = cos(change), up = sin(change)
        (m11, m12) = (m11 * across - m12 * up, m11 * up + m12 * across)
        (m21, m22) = (m21 * across - m22 * up, m21 * up + m22 * across)
    }
}

public struct LoomLayerAnimation<Value: LoomAnimatable> {
    public typealias Sample = (from: Int, to: Int, fraction: Double)

    public let keyPath: LoomLayerKeyPath
    public let values: [Value]
    public var sample: (Double) -> Sample?
    public var begin: Double
    public var duration: Double
    public var offset = 0.0
    public var speed = 1.0
    public var repeats = false
    public var additive = false
    public var discrete = false
    public var fillsBefore = false
    public var fillsAfter = false
    public var removes = true
    public var completion: ((Bool) -> Void)?
    private var hasPlayableCurve = true

    public init(_ keyPath: String, values: [Value], begin: Double, duration: Double, sample: @escaping (Double) -> Sample? = { _ in nil }) {
        (self.keyPath, self.values, self.sample) = (LoomLayerKeyPath(keyPath), values, sample)
        (self.begin, self.duration) = (begin, duration)
    }

    public init(_ curve: LoomCurve, _ keyPath: String, from: Value, to: Value, at now: Double) {
        var played = curve
        (played.duration, played.delay) = (curve.playingDuration, 0)
        self.init(keyPath, values: [from, to], begin: now + max(0, curve.delay), duration: max(0, played.duration)) { [played] part in (0, 1, played.progress(at: part * played.duration)) }
        hasPlayableCurve = curve.isPlayable
        fillsBefore = true
    }

    public var isPlayable: Bool {
        hasPlayableCurve && begin.isFinite && duration.isFinite && duration >= 0 && offset.isFinite && speed.isFinite && speed >= 0 && values.allSatisfy(\.isFinite)
    }

    private var end: Double { begin + (duration - offset) / speed }

    public var transitionEnd: Double? { repeats || speed <= 0 ? nil : end }

    public func hasEnded(at now: Double) -> Bool { !repeats && speed > 0 && now >= end.nextDown.nextDown }

    public func isRunning(at now: Double) -> Bool { speed > 0 && values.count > 1 && now >= begin && !hasEnded(at: now) }

    public func nextEvent(after now: Double) -> Double? {
        if now < begin { return begin }
        guard speed > 0, !repeats, !hasEnded(at: now), completion != nil || values.count < 2 else { return nil }
        return end
    }

    public func value(at now: Double) -> Value? {
        if hasEnded(at: now) { return fillsAfter ? values.last : nil }
        guard let first = values.first else { return nil }
        if now < begin { return fillsBefore ? first : nil }
        guard duration > 0 else { return nil }
        let turns = ((now - begin) * speed + offset) / duration
        guard turns.isFinite else { return repeats ? first : values.last }
        let part = repeats ? turns - turns.rounded(.down) : min(1, max(0, turns))
        if discrete { return values[min(values.count - 1, Int(part * Double(values.count)))] }
        guard let found = sample(part), found.fraction.isFinite, values.indices.contains(found.from), values.indices.contains(found.to) else { return values.last }
        return values[found.from].mixed(to: values[found.to], by: found.fraction)
    }
}

public struct LoomLayerPose<Value: LoomAnimatable>: Equatable {
    struct Step: Equatable {
        let keyPath: LoomLayerKeyPath
        let additive: Bool
        let value: Value
        let isCovered: Bool
    }

    var steps: [Step] = []

    public init() {}

    public func shows(_ property: String) -> Bool { steps.contains { $0.keyPath.property == property } }

    public func value(of property: String, over model: Value, uncovered: Bool = false) -> Value? {
        var shown: Value?
        for step in steps where step.keyPath.property == property && !(uncovered && step.isCovered) { shown = step.value.applied(to: shown ?? model, at: step.keyPath.part, additive: step.additive) }
        return shown
    }

    public func value(of property: String) -> Value? { steps.last { $0.keyPath.property == property }?.value }

    public func differs(from other: Self, ignoring property: String) -> Bool {
        steps.lazy.filter { $0.keyPath.property != property }.elementsEqual(other.steps.lazy.filter { $0.keyPath.property != property }) == false
    }
}

public struct LoomLayerAnimations<Value: LoomAnimatable> {
    public struct Ending {
        fileprivate let completion: (Bool) -> Void
        fileprivate let finished: Bool

        public func report() { completion(finished) }
    }

    private typealias Entry = (key: String, animation: LoomLayerAnimation<Value>, isCovered: Bool)
    private var entries: [Entry] = []

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    public var keys: [String] { entries.map(\.key) }
    public var transitionEnd: Double? { entries.compactMap(\.animation.transitionEnd).max() }
    public var unattendedKeys: [String] { entries.filter { $0.animation.removes && $0.animation.completion == nil && !$0.animation.repeats }.map(\.key) }

    public mutating func add(_ animation: LoomLayerAnimation<Value>, forKey key: String, at now: Double) -> [Ending] {
        var endings = remove(key)
        if animation.isPlayable {
            entries.append((key, animation, false))
            endings += advance(to: now)
        } else if let completion = animation.completion {
            endings.append(Ending(completion: completion, finished: false))
        }
        return endings
    }

    public mutating func remove(_ key: String) -> [Ending] { take(finished: false) { $0.key == key } }

    public mutating func cover() {
        for index in entries.indices { entries[index].isCovered = true }
    }

    public mutating func removeAll() -> [Ending] { take(finished: false) { _ in true } }

    public mutating func advance(to now: Double) -> [Ending] {
        var endings = take(finished: true) { $0.animation.removes && $0.animation.hasEnded(at: now) }
        for index in entries.indices where entries[index].animation.hasEnded(at: now) {
            guard let completion = entries[index].animation.completion else { continue }
            entries[index].animation.completion = nil
            endings.append(Ending(completion: completion, finished: true))
        }
        return endings
    }

    public func isRunning(at now: Double, _ matches: (LoomLayerAnimation<Value>) -> Bool = { _ in true }) -> Bool {
        entries.contains { $0.animation.isRunning(at: now) && matches($0.animation) }
    }

    public func nextEvent(after now: Double) -> Double? { entries.compactMap { $0.animation.nextEvent(after: now) }.min() }

    public func pose(at now: Double) -> LoomLayerPose<Value> {
        var pose = LoomLayerPose<Value>()
        pose.steps = entries.compactMap { entry in
            entry.animation.value(at: now).map { LoomLayerPose.Step(keyPath: entry.animation.keyPath, additive: entry.animation.additive, value: $0, isCovered: entry.isCovered) }
        }
        return pose
    }

    private mutating func take(finished: Bool, _ matches: (Entry) -> Bool) -> [Ending] {
        var endings: [Ending] = []
        entries.removeAll { entry in
            guard matches(entry) else { return false }
            entry.animation.completion.map { endings.append(Ending(completion: $0, finished: finished)) }
            return true
        }
        return endings
    }
}
