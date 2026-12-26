import Foundation
import Security

public enum LoomServiceSandbox {
    public static let isActive: Bool = {
        guard let task = SecTaskCreateFromSelf(nil),
              SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool == true,
              let id = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"], !id.isEmpty,
              let user = getpwuid(getuid()), let home = user.pointee.pw_dir else { return false }
        guard let directory = opendir(home) else { return errno == EACCES || errno == EPERM }
        closedir(directory)
        return false
    }()

    public static func run(_ delegate: NSXPCListenerDelegate) -> Never {
        let listener = NSXPCListener.service()
        listener.delegate = delegate
        listener.resume()
        exit(EXIT_FAILURE)
    }
}

public final class LoomXPCConnections {
    private let lock = NSLock()
    private var active: [ObjectIdentifier: NSXPCConnection] = [:]

    public init() {}

    public func accept(_ connection: NSXPCConnection, exportedObject: Any, interface: NSXPCInterface, maxRequests: Int) -> Bool {
        guard LoomServiceSandbox.isActive else { return false }
        let id = ObjectIdentifier(connection)
        lock.lock()
        guard active.count < maxRequests else { lock.unlock(); return false }
        active[id] = connection
        lock.unlock()
        connection.invalidationHandler = { [weak self] in
            self?.lock.lock()
            self?.active.removeValue(forKey: id)
            self?.lock.unlock()
        }
        connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
        connection.exportedInterface = interface
        connection.exportedObject = exportedObject
        connection.resume()
        return true
    }
}
