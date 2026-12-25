#if LOOM_PORTABLE
import Foundation
import LoomCore
import LoomCoreAnimation
import LoomNavigation

public typealias LoomLayerPlaybackTarget = LoomKeyframePlaybackTarget<SimpleLayer>

final class LoomLayerKeyframes: LoomHostMotionPlayer {
    struct Pose: Equatable {
        var opacity: Double?
        var offset = CGPoint.zero
        var scale = CGSize(width: 1, height: 1)
        var cornerRadius: Double?
    }

    private(set) var pose = Pose()
    private(set) var moves: Bool
    private let sample: () -> (pose: Pose, ended: Bool)
    private let mask: LoomLayerKeyframeMask?
    let transitionEnd: Double?
    private let holdsLastFrame: Bool
    private let completesWhenCut: Bool
    private var completion: ((Bool) -> Void)?
    private let changed: () -> Void
    private let ended: () -> Void

    init(_ frames: LoomKeyframes, _ options: LoomKeyframeMirrorOptions, on layer: SimpleLayer, completion: (() -> Void)?, changed: @escaping () -> Void, ended: @escaping () -> Void) {
        var frames = frames
        frames.duration = min(frames.duration, options.maximumDuration)
        frames.repeatCount = min(frames.repeatCount, options.maximumRepeats)
        let clock = LoomKeyframeClock(frames, start: (frames.since ?? LoomHostMotion.now()) + min(frames.delay, options.maximumDuration))
        let tracks = Dictionary(uniqueKeysWithValues: frames.values.map { ($0.key, LoomKeyframeTrack($0.value, in: frames, named: $0.key)) })
        let mask = LoomLayerKeyframeMask(frames, on: layer), end = options.holdsLastFrame && frames.autoreverse ? 0.0 : 1.0
        sample = {
            let progress = clock.progress(at: LoomHostMotion.now())
            mask?.show(at: progress ?? end)
            return (Self.pose(tracks, at: progress ?? end), progress == nil)
        }
        self.mask = mask
        transitionEnd = frames.repeatCount == 0 && !frames.autoreverse ? LoomHostMotion.now() + clock.duration - clock.elapsed(at: LoomHostMotion.now()) : nil
        moves = tracks.keys.contains { $0 != "opacity" }
        holdsLastFrame = options.holdsLastFrame
        completesWhenCut = options.completesWhenCut
        (self.completion, self.changed, self.ended) = (completion.map { done in { _ in done() } }, changed, ended)
        pose = sample().pose
    }

    init(for duration: Double, holds: Bool, _ look: @escaping (_ elapsed: Double) -> Pose, completion: ((Bool) -> Void)?, changed: @escaping () -> Void, ended: @escaping () -> Void) {
        let start = LoomHostMotion.now()
        sample = {
            let elapsed = LoomHostMotion.now() - start
            return (look(min(duration, max(0, elapsed))), elapsed >= duration)
        }
        (moves, holdsLastFrame, completesWhenCut, mask, transitionEnd) = (true, holds, true, nil, start + duration)
        (self.completion, self.changed, self.ended) = (completion, changed, ended)
        pose = sample().pose
    }

    func advance(to time: TimeInterval) -> Bool {
        let next = sample()
        if next.pose != pose {
            pose = next.pose
            changed()
        }
        guard next.ended else { return true }
        moves = false
        let done = completion
        completion = nil
        if !holdsLastFrame { ended() }
        done?(true)
        return false
    }

    var isUnattended: Bool { transitionEnd != nil && !holdsLastFrame && completion == nil }

    func cut() {
        LoomHostMotion.stop(self)
        let done = completion
        completion = nil
        if completesWhenCut { done?(false) }
    }

    func restMask() { mask?.rest() }

    private static func pose(_ tracks: [String: LoomKeyframeTrack], at progress: Double) -> Pose {
        func value(_ name: String) -> Double? { tracks[name].map { $0.value(at: progress) }.flatMap { $0.isFinite ? LoomLayerKeyframeMask.bounded($0) : nil } }
        let scale = value("scale") ?? 1
        return Pose(opacity: value("opacity").map { min(1, max(0, $0)) }, offset: CGPoint(x: value("x") ?? 0, y: value("y") ?? 0),
                    scale: CGSize(width: scale * (value("scaleX") ?? 1), height: scale * (value("scaleY") ?? 1)), cornerRadius: value("cornerRadius").map { max(0, $0) })
    }
}

extension SimpleLayer: LoomKeyframeTarget {
    public func applyKeyframes(_ frames: LoomKeyframes, _ options: LoomKeyframeMirrorOptions, completion: (() -> Void)?) {
        play { LoomLayerKeyframes(frames, options, on: self, completion: completion, changed: $0, ended: $1) }
    }

    func play(for duration: Double, holds: Bool, _ look: @escaping (_ elapsed: Double) -> LoomLayerKeyframes.Pose, completion: ((Bool) -> Void)? = nil) {
        play { LoomLayerKeyframes(for: duration, holds: holds, look, completion: completion, changed: $0, ended: $1) }
    }

    private func play(_ make: (_ changed: @escaping () -> Void, _ ended: @escaping () -> Void) -> LoomLayerKeyframes) {
        removeKeyframes()
        runs?.cover()
        let player = make({ [weak self] in self?.setNeedsDisplay() }, { [weak self] in
            self?.keyframes = nil
            self?.setNeedsDisplay()
        })
        keyframes?.cut()
        keyframes = player
        LoomHostMotion.play(player)
    }

    public func removeAllAnimations() {
        keyframes?.restMask()
        stopKeyframes()
        for key in ["opacity", "position"] { stopOwnMotion(forKey: key) }
        runs?.removeAll()
    }

    public func removeKeyframes() {
        if mask?.name == LoomKeyframeMirrorSampling.maskName { mask = nil }
        stopKeyframes()
    }

    private func stopKeyframes() {
        keyframes?.cut()
        keyframes = nil
        setNeedsDisplay()
    }
}

extension LoomHostView: LoomKeyframeTarget {
    public func applyKeyframes(_ frames: LoomKeyframes, _ options: LoomKeyframeMirrorOptions, completion: (() -> Void)?) { layer?.applyKeyframes(frames, options, completion: completion) }
    public func removeKeyframes() { layer?.removeKeyframes() }
}

extension LoomView {
    @discardableResult
    public func mirrorKeyframes(of id: String, onto target: LoomKeyframeTarget, flipped: Bool = true, holdsLastFrame: Bool = false, completesWhenCut: Bool = false, completion: (() -> Void)? = nil) -> Bool {
        LoomKeyframeMirrorRegistry.mirror(in: &keyframeMirrors, id: id, target: target, flipped: flipped, holdsLastFrame: holdsLastFrame, completesWhenCut: completesWhenCut, completion: completion,
                                          resolve: { element(id: $0)?.style.keyframes }, maxDuration: LoomLimits.of(trust).duration, maxRepeats: LoomLimits.of(trust).repeats, maxBlur: Double(LoomLimits.of(trust).blur))
    }

    public func stopMirroringKeyframes(onto target: LoomKeyframeTarget) { LoomKeyframeMirrorRegistry.stop(in: &keyframeMirrors, onto: target) }

    public func forgetKeyframeMirrors() { LoomKeyframeMirrorRegistry.forgetAll(in: &keyframeMirrors) }

    func syncKeyframeMirrors() {
        guard !keyframeMirrors.isEmpty else { return }
        LoomKeyframeMirrorRegistry.sync(in: &keyframeMirrors, resolve: { element(id: $0)?.style.keyframes }, maxDuration: LoomLimits.of(trust).duration, maxRepeats: LoomLimits.of(trust).repeats, maxBlur: Double(LoomLimits.of(trust).blur))
    }
}
#endif
