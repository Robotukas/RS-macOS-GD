import Foundation

/// Who is on the other end of a connection, as the engine knows it: the process id the connection reports and the executable
/// that process runs. The code-signing requirement (see `PeerRequirement`) says the peer is GDHub; this says which copy of it.
struct EnginePeer: Equatable, Sendable {
    var pid: Int32
    /// nil when the process is gone or its path cannot be read.
    var executablePath: String?

    /// Looks the executable of `pid` up (`proc_pidpath`).
    static func resolve(pid: Int32) -> EnginePeer {
        var buffer = [CChar](repeating: 0, count: 4096)             // PROC_PIDPATHINFO_MAXSIZE is 4 * MAXPATHLEN
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = n > 0 ? String(cString: buffer) : nil
        return EnginePeer(pid: pid, executablePath: path)
    }
}

/// Who may change the controller (controller-in-engine-plan, C2). A display-only copy built by `bundle.sh` passes the signing
/// requirement (same team, same identifier) but runs from another folder, so it gets reads only.
struct EnginePeerPolicy: Equatable, Sendable {
    var controllerPath: String

    static let standard = EnginePeerPolicy(controllerPath: GDHubID.appExecutablePath)

    func mayChangeController(_ peer: EnginePeer) -> Bool {
        guard let path = peer.executablePath else { return false }
        return path == controllerPath
    }
}
