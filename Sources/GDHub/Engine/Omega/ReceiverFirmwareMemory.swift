import Foundation

/// K2c of docs/plans/omega-keys-driver-plan.md, D3/firmware gate: what the engine remembers of a receiver whose keyboard interface it has read under the
/// pinned descriptor. Written when the shared reader opens the interface (`KeyListReader.onDescriptorSeen`), in the engine's state folder
/// (`DeviceFiles.receiverFirmware`, atomically, only when it changed). In driver mode the engine has no IOHID device to read the descriptor from, so it
/// decodes with these bytes, and the arm carries `bcdDevice` and `descriptorLength`: the driver declines a receiver whose firmware or descriptor length
/// differs (Apple's driver then takes it, the shared reader sees the new firmware, and the memory is written again). Nothing in it is private: a firmware
/// release number and the bytes of a public HID descriptor.
struct ReceiverFirmwareMemory: Codable, Equatable, Sendable {
    static let schema = 1

    var schema = ReceiverFirmwareMemory.schema
    /// The receiver's USB `bcdDevice`.
    var bcdDevice: Int
    /// The keyboard interface's report descriptor length (what the arm sends).
    var descriptorLength: Int
    /// Lowercase hex SHA-256 of the descriptor: always the description's pin (`validated(pin:)` refuses anything else).
    var descriptorSHA256: String
    /// The descriptor bytes, base64.
    var descriptorBase64: String

    init?(bcdDevice: Int?, descriptor: Data) {
        guard let bcdDevice, (1...0xFFFF).contains(bcdDevice), (1...0xFFFF).contains(descriptor.count) else { return nil }
        self.bcdDevice = bcdDevice
        descriptorLength = descriptor.count
        descriptorSHA256 = KeyboardReportDecoding.sha256Hex(descriptor)
        descriptorBase64 = descriptor.base64EncodedString()
    }

    /// The descriptor's bytes, or nil when they do not hash to the pin, to the stored hash, or do not have the stored length. A memory that fails this is
    /// not used (the engine does not arm).
    func validatedDescriptor(pin: String) -> Data? {
        guard schema == Self.schema, let data = Data(base64Encoded: descriptorBase64), data.count == descriptorLength,
              KeyboardReportDecoding.isPinned(data, sha256: pin), descriptorSHA256 == pin.lowercased(),
              (1...0xFFFF).contains(bcdDevice) else { return nil }
        return data
    }
}

/// The file. Writes are atomic and happen only when the memory differs from what the file holds.
struct ReceiverFirmwareStore: Sendable {
    let url: URL

    init(url: URL) { self.url = url }
    init(files: DeviceFiles) { self.url = files.receiverFirmwareURL }

    func load() -> ReceiverFirmwareMemory? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ReceiverFirmwareMemory.self, from: data)
    }

    /// True when the file now holds `memory` and had not before.
    @discardableResult
    func record(_ memory: ReceiverFirmwareMemory) -> Bool {
        if load() == memory { return false }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        guard let data = try? e.encode(memory) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
