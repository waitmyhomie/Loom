import LoomCore

extension Screen {
    func keyUp(_ name: String) { releaseKey(Self.documented[name] ?? name.lowercased()) }
}

#if !os(Android)
import Loom2D

extension Screen {
    var playsGame: Bool { physicsSimulation?.isRunning == true || scenes?.isRunning == true || nestedScreens.contains(where: \.playsGame) }

    func playKey(_ name: String, modifiers: UInt32) -> Bool? {
        let isRepeat = modifiers & 32 != 0
        if isRepeat || modifiers & 30 == 0 {
            if physicsSimulation?.pressKey(name, name: name, isRepeat: isRepeat, offer: { offers("key", $0) }) == true { return true }
            if scenes?.pressKey(name, isRepeat: isRepeat) == true { return true }
        }
        return physicsSimulation?.hearsKeys == true || scenes?.hearsKeys == true ? false : nil
    }

    @discardableResult
    func releaseKey(_ name: String) -> Bool {
        let taken = [physicsSimulation?.releaseKey(name), scenes?.releaseKey(name)].contains(true)
        return nestedScreens.reduce(taken) { $1.releaseKey(name) || $0 }
    }

    func releaseKeys() {
        for name in physicsSimulation?.gameKeys.pressed ?? [] { physicsSimulation?.releaseKey(name) }
        for name in scenes?.gameKeys.pressed ?? [] { scenes?.releaseKey(name) }
        for child in nestedScreens { child.releaseKeys() }
    }
}
#else
extension Screen {
    var playsGame: Bool { false }
    func playKey(_ name: String, modifiers: UInt32) -> Bool? { nil }
    @discardableResult func releaseKey(_ name: String) -> Bool { false }
    func releaseKeys() {}
}
#endif
