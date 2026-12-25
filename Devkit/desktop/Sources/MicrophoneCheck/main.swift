import Foundation
import PlatformServices
import PlatformWindows
@testable import WindowsClipboard

setvbuf(stdout, nil, _IONBF, 0)
let mode = CommandLine.arguments.dropFirst().first ?? "record"
let limit = mode == "unplug" ? 90.0 : 10.0
let devices = WindowsCaptureDevices(microphone: HostMicrophone())
let queue = DispatchQueue(label: "microphone")
let ended = DispatchSemaphore(value: 0)
var (bytesSeen, peak, sum, losses, routes, late) = (0, 0, 0.0, 0, 0, 0)
var (first, last, lostAt): (Date?, Date?, Date?) = (nil, nil, nil)
let begun = Date()
print("mode \(mode), microphones listed: \(devices.microphones.count)")
do {
    let microphone = try devices.startMicrophone(uniqueID: nil, on: queue) { event in
        let now = Date()
        switch event {
        case let .sound(bytes):
            if lostAt != nil { late += 1 }
            (first, last) = (first ?? now, now)
            bytesSeen += bytes.count
            for index in stride(from: 0, to: bytes.count - 1, by: 2) {
                let level = abs(Int(Int16(bitPattern: UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8)))
                peak = max(peak, level)
                sum += Double(level * level)
            }
        case .routeChanged:
            routes += 1
            print("another device after \(now.timeIntervalSince(begun)) s")
        case .lost:
            losses += 1
            lostAt = now
            ended.signal()
        }
    }
    print("recording at \(microphone.sampleRate) Hz")
    let result = ended.wait(timeout: .now() + limit)
    let asked = Date()
    microphone.stop()
    print("stop returned after \(Date().timeIntervalSince(asked)) s")
    Thread.sleep(forTimeInterval: 1)
    queue.sync {
        let samples = bytesSeen / 2
        print("length \(Double(samples) / Double(microphone.sampleRate)) s, from the first sound to the stop \(first.map { (lostAt ?? asked).timeIntervalSince($0) } ?? -1) s")
        print("peak \(peak), mean \((sum / Double(max(samples, 1))).squareRoot()) of 32767")
        print("lost \(losses) times, sound after the loss \(late), other devices \(routes), ended by \(result == .success ? "the loss" : "the clock")")
        if let last, let lostAt { print("from the last sound to the loss \(lostAt.timeIntervalSince(last)) s") }
    }
} catch {
    print("refused after \(Date().timeIntervalSince(begun)) s: \(error)")
}
