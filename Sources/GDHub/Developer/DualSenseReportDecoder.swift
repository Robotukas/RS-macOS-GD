import Foundation

/// What the Developer reader, the run core and the judge need of a decoder of the virtual pad's input reports. `PadReportDecoder` (the Xbox
/// identities, built on the GDHM tables) and `DualSenseReportDecoder` (a PlayStation pad, its own offsets) both are one.
protocol PadReportDecoding {
    /// The input reports the pad sends: ID and length including the ID byte. The reader asks the device for each once, to seed its held state.
    var seedReports: [(id: UInt8, length: Int)] { get }
    /// True when a report that did not change the decoded state is not a report at all (a keep-alive repeats the last one): the judge counts and
    /// the reader keeps only reports that changed it.
    var countsOnlyChanges: Bool { get }
    /// Folds one report (ID byte first) into `state`; true when the state changed.
    @discardableResult
    func apply(reportID: UInt8, bytes: [UInt8], to state: inout PadDecodedState) -> Bool
}

extension PadReportDecoder: PadReportDecoding {
    var seedReports: [(id: UInt8, length: Int)] { reports.map { (id: UInt8($0.id), length: Int($0.length)) } }
    var countsOnlyChanges: Bool { false }
}

/// The decoder of a wired DualSense's report 0x01 (docs/plans/ps-pad-identity-plan.md, D2 and D4): Swift only, its own offsets (no GDHM
/// placements, no `GDX_ENC_*`), into `PadDecodedState`'s numbering (Xbox button names; the hat 0 none, 1 N … 8 NW). It ignores the bytes the sink
/// stamps (7, 12-15, 28-31), so a keep-alive decodes to the state before it and, with `countsOnlyChanges`, is not counted.
struct DualSenseReportDecoder: PadReportDecoding {
    static let reportID: UInt8 = 0x01
    static let reportLength = 64

    var seedReports: [(id: UInt8, length: Int)] { [(Self.reportID, Self.reportLength)] }
    var countsOnlyChanges: Bool { true }

    /// Byte 8 bits 4-7: square (X), cross (A), circle (B), triangle (Y).
    private static let faceButtons: [(bit: UInt8, item: PadItem)] = [(0x10, .x), (0x20, .a), (0x40, .b), (0x80, .y)]
    /// Byte 9: L1, R1, (L2 and R2 digital: the analog bytes carry them), Create, Options, L3, R3.
    private static let shoulderButtons: [(bit: UInt8, item: PadItem)] = [(0x01, .lb), (0x02, .rb), (0x10, .view), (0x20, .menu), (0x40, .ls), (0x80, .rs)]

    /// Stick byte → -1...1 with 0x80 as the centre.
    static func axis(_ b: UInt8) -> Double { b >= 0x80 ? Double(b - 0x80) / 127 : Double(Int(b) - 0x80) / 128 }

    /// The Sony hat (0 N … 7 NW, 8 and above none) in `PadDecodedState`'s numbering.
    static func hat(_ nibble: UInt8) -> UInt8 { nibble <= 7 ? nibble + 1 : 0 }

    @discardableResult
    func apply(reportID: UInt8, bytes: [UInt8], to state: inout PadDecodedState) -> Bool {
        guard reportID == Self.reportID, bytes.count >= Self.reportLength, bytes.first == Self.reportID else { return false }
        let before = state
        state.lx = Self.axis(bytes[1]); state.ly = -Self.axis(bytes[2])
        state.rx = Self.axis(bytes[3]); state.ry = -Self.axis(bytes[4])
        state.lt = Double(bytes[5]) / 255; state.rt = Double(bytes[6]) / 255
        state.hat = Self.hat(bytes[8] & 0x0F)
        var buttons = Set<PadItem>()
        for f in Self.faceButtons where bytes[8] & f.bit != 0 { buttons.insert(f.item) }
        for f in Self.shoulderButtons where bytes[9] & f.bit != 0 { buttons.insert(f.item) }
        state.buttons = buttons
        state.guide = bytes[10] & 0x01 != 0
        return state != before
    }
}

/// Which decoder reads which pad identity: the identity names its report layout, never the saved settings.
enum PadDecoders {
    static func decoder(forIdentityID id: String?) -> PadReportDecoding {
        guard let id, let identity = PadIdentity.named(id) else { return PadReportDecoder.xboxBT16 }
        return decoder(for: identity)
    }

    static func decoder(for identity: PadIdentity) -> PadReportDecoding {
        identity.id == PadIdentity.dualSenseUSB.id ? DualSenseReportDecoder() : PadReportDecoder.xboxBT16
    }
}
