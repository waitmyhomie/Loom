import Foundation
import LoomAssetWire
import LoomServiceSandbox

public final class LoomCMSVerifier: NSObject, NSXPCListenerDelegate, LoomCMSVerifierProtocol {
    private let lock = NSLock()
    private let connections = LoomXPCConnections()
    private var active = false
    private let worker = DispatchQueue(label: "loom.cms-verifier")
    private let watchdog = DispatchQueue(label: "loom.cms-verifier.watchdog")

    public static func run() -> Never { LoomServiceSandbox.run(LoomCMSVerifier()) }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connections.accept(connection, exportedObject: self, interface: LoomCMSVerifierInterface.make(), maxRequests: LoomCMSVerifierInterface.maxRequests)
    }

    public func verify(_ signature: Data, digest: Data, certificate: Data, reply: @escaping (Data?) -> Void) {
        guard LoomServiceSandbox.isActive, LoomCMSVerifierInterface.acceptable(signature, digest: digest, certificate: certificate) else {
            reply(nil)
            return
        }
        lock.lock()
        guard !active else { lock.unlock(); reply(nil); return }
        active = true
        lock.unlock()
        let timeout = DispatchWorkItem { exit(EXIT_FAILURE) }
        watchdog.asyncAfter(deadline: .now() + LoomCMSVerifierInterface.serviceTimeout, execute: timeout)
        worker.async {
            let record = Self.verifySignature(signature, digest: digest, certificate: certificate)
                ? LoomCMSSignerExtractor.record(signature)?.encoded : nil
            timeout.cancel()
            self.lock.lock()
            self.active = false
            self.lock.unlock()
            reply(record)
        }
    }

    public static func verifySignature(_ signature: Data, digest: Data, certificate: Data) -> Bool {
        LoomCMSSignature.verify(signature, digest: digest, certificate: certificate)
    }
}
