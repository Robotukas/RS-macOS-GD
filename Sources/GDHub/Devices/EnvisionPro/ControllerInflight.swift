import Foundation

/// What the app has changed on the controller and has to give back: software mode, handles it opened, the key table it wrote,
/// and the copy of the key table to put back.
struct ControllerChangeState: Codable, Equatable {
    /// The key table exactly as the controller held it when the run began, from an accepted reading: what the restore writes
    /// back. Set once per lease; nil when there was no accepted reading (then the table is never written).
    var keyTableCopy: [UInt8]?
    /// True when the lease's first read was accepted (`keyTableCopy` is that reading); false when it was not (no copy); nil
    /// before any read. The restore writes the copy only when this is true.
    var keyTableCopyRead: Bool?
    /// This lease wrote the key table.
    var keyTableWritten = false
    var softwareMode = false
    /// Handles this lease opened and has not closed (the lighting handle, the key table's while it is open).
    var opened: [UInt8] = []

    /// The controller is not as its owner left it.
    var isChanged: Bool { softwareMode || keyTableWritten || !opened.isEmpty }
}

/// `dev-runs/.controller-inflight`: written when the controller first becomes changed, updated as the state changes, deleted
/// after a good read-back. A crash leaves it behind and the next launch gives the controller back its settings. The
/// pid and process start tell a file of a running copy from one of a dead process (`DevInputPathControl.processIsAlive`).
struct ControllerInflightFile: Codable, Equatable {
    /// The controller whose change this file records (docs/plans/omega-plan.md §5). A file without it is the Envision's, so a file an older build
    /// wrote still reads; an older build ignores it. The takeover of another controller refuses to adopt or restore this file.
    var deviceID: String
    var pid: Int32
    /// Seconds since 1970 at which that process started: tells a reused pid from the process that wrote the file.
    var processStart: Double?
    var keyTableCopy: [UInt8]?
    /// Not part of the plan's list; says whether the first read was accepted, so the copy is a real reading.
    var keyTableCopyRead: Bool?
    var keyTableWritten: Bool
    var softwareMode: Bool
    var opened: [UInt8]

    init(pid: Int32, processStart: Double?, state: ControllerChangeState, deviceID: String = DeviceRegistry.envisionID) {
        self.deviceID = deviceID
        self.pid = pid; self.processStart = processStart
        keyTableCopy = state.keyTableCopy; keyTableCopyRead = state.keyTableCopyRead
        keyTableWritten = state.keyTableWritten; softwareMode = state.softwareMode; opened = state.opened
    }

    var state: ControllerChangeState {
        ControllerChangeState(keyTableCopy: keyTableCopy, keyTableCopyRead: keyTableCopyRead,
                              keyTableWritten: keyTableWritten, softwareMode: softwareMode, opened: opened)
    }

    private enum CodingKeys: String, CodingKey {
        case deviceID, pid, processStart, keyTableCopy, keyTableCopyRead, keyTableWritten, softwareMode, opened
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = (try c.decodeIfPresent(String.self, forKey: .deviceID)).flatMap { $0.isEmpty ? nil : $0 } ?? DeviceRegistry.envisionID
        pid = try c.decode(Int32.self, forKey: .pid)
        processStart = try c.decodeIfPresent(Double.self, forKey: .processStart)
        keyTableCopy = try c.decodeIfPresent([UInt8].self, forKey: .keyTableCopy)
        keyTableCopyRead = try c.decodeIfPresent(Bool.self, forKey: .keyTableCopyRead)
        keyTableWritten = try c.decode(Bool.self, forKey: .keyTableWritten)
        softwareMode = try c.decode(Bool.self, forKey: .softwareMode)
        opened = try c.decode([UInt8].self, forKey: .opened)
    }
}

/// Reads and writes the file; the folder is the support folder (`GDHUB_SUPPORT_DIR`, a throw-away folder under the unit tests).
struct ControllerInflightStore {
    let url: URL

    static var defaultURL: URL { DeviceFiles.envision.inflightURL }

    /// The in-flight file of the controller `files` names.
    static func forDevice(_ files: DeviceFiles) -> ControllerInflightStore { ControllerInflightStore(url: files.inflightURL) }

    init(url: URL = ControllerInflightStore.defaultURL) { self.url = url }

    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    func write(_ file: ControllerInflightFile) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(file).write(to: url, options: .atomic)
    }

    /// nil when there is no file or it cannot be read.
    func read() -> ControllerInflightFile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ControllerInflightFile.self, from: data)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}
