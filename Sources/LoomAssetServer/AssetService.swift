import Foundation
@_exported import LoomAssetCore
import LoomAssetWire
import LoomServiceSandbox

public final class LoomAssetService: NSObject, NSXPCListenerDelegate, LoomAssetServiceProtocol {
    private let connections = LoomXPCConnections()
    private let processor = LoomAssetProcessor { exit(EXIT_FAILURE) }
    private static let sandboxed = LoomServiceSandbox.isActive

    public static func run() -> Never { LoomServiceSandbox.run(LoomAssetService()) }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connections.accept(connection, exportedObject: self, interface: LoomAssetServiceInterface.make(), maxRequests: LoomAssetServiceInterface.maxRequests)
    }

    public func prepare(_ input: Data, operation: Int32, reply: @escaping (Int32, Data?, NSDictionary?) -> Void) {
        guard Self.sandboxed, NSXPCConnection.current() != nil else {
            reply(LoomAssetServiceInterface.Status.unavailable.rawValue, nil, nil)
            return
        }
        processor.prepare(input, operation: operation) { status, output in
            switch output {
            case let .files(files)?: reply(status.rawValue, nil, files as NSDictionary)
            case let .value(payload)?: reply(status.rawValue, payload, nil)
            case nil: reply(status.rawValue, nil, nil)
            }
        }
    }
}
