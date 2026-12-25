import Foundation
import MacVitalKit

/// Entry point for the privileged helper.
///
/// Registered by the app through `SMAppService.daemon(plistName:)`, launched on
/// demand by launchd, and idle-exits after 30 seconds without activity via
/// `IdleShutdownMonitor`. It holds no state between connections.
final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let idleMonitor: IdleShutdownMonitor

    init(idleMonitor: IdleShutdownMonitor) {
        self.idleMonitor = idleMonitor
        super.init()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        idleMonitor.touch()
        connection.exportedInterface = NSXPCInterface(with: MacVitalHelperProtocol.self)
        connection.exportedObject = HelperService(
            clientUID: connection.effectiveUserIdentifier,
            activityMonitor: idleMonitor
        )
        connection.resume()
        return true
    }
}

let idleMonitor = IdleShutdownMonitor(timeout: 30) {
    NSLog("[MacVitalHelper] idle timeout reached; exiting")
    exit(0)
}

let listener = NSXPCListener(machServiceName: HelperConstants.machServiceName)
let delegate = ListenerDelegate(idleMonitor: idleMonitor)
listener.delegate = delegate

// The gate. Public API since macOS 13, and strictly better than the audit-token
// dance it replaces: launchd hands us the peer's code signature and refuses the
// connection before our delegate ever sees it.
//
// The requirement is derived from *this binary's* team identifier, so a helper
// installed by one signed build will not accept a differently-signed client —
// including an unsigned debug build of the same app.
if let requirement = CodeRequirement.forClient() {
    listener.setConnectionCodeSigningRequirement(requirement)
    NSLog("[MacVitalHelper] listening, client requirement pinned")
} else {
    // No valid Developer ID team identifier means the helper is unsigned,
    // ad-hoc, self-signed, or development-signed. Refuse to serve at all rather
    // than expose root-level file operations without strict verification.
    NSLog("[MacVitalHelper] refusing to start: cannot derive Developer ID code signing requirement")
    exit(EXIT_FAILURE)
}

listener.resume()
idleMonitor.arm()
RunLoop.main.run()
