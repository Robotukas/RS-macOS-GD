import Foundation

/// A keep-alive an identity asks the sink for (docs/plans/ps-pad-identity-plan.md, D3): while the pad is the engine's and nothing was posted for
/// `silenceNs`, the sink posts the last report `reportID` again (the identity's neutral when none was sent yet), so a host that reads the pad
/// through SDL 2 sees a report within its 16 ms start-up window and does not drop a silent pad.
struct PadKeepAlive: Equatable {
    var reportID: UInt8
    /// Nothing posted for this long (ns) before the keep-alive posts.
    var silenceNs: UInt64
}

/// Bytes of a report the sink fills at post time (D3), because a pure builder cannot know them: a sequence counter (+1 per post) and
/// timestamps in `timestampUnitsPerMs`-ths of a millisecond from the pad's creation. One counter per created pad.
struct PadStamping: Equatable {
    var reportID: UInt8
    /// Offset in the report (the ID byte is 0) of the sequence byte.
    var sequenceOffset: Int
    /// Offsets of the four-byte little-endian timestamps.
    var timestampOffsets: [Int]
    /// Timestamp units per millisecond (a DualSense counts 0.33 µs: about 3000).
    var unitsPerMs: Double
}

/// Identity catalogue (design §4.2): data only. D3 carries the two primary Xbox identities; the fallbacks arrive in D6; the PlayStation
/// identity (docs/plans/ps-pad-identity-plan.md) is in `all` but never the default.
struct PadIdentity: Equatable {
    let id: String
    let title: String
    let vendorID: UInt32
    let productID: UInt32
    let versionNumber: UInt32
    let transport: String
    let manufacturer: String
    let product: String
    let serialNumber: String
    let locationID: UInt32
    let reportIntervalUs: UInt32
    let descriptor: [UInt8]
    /// reportID → padded send length (only `xbox-pr208`).
    let sendLengths: [UInt8: Int]
    let builder: (PadState) -> [PadReport]
    /// Data, not an id test: what the sink does for this identity beyond posting the builder's reports.
    var keepAlive: PadKeepAlive? = nil
    var stamping: PadStamping? = nil
    /// What the pad is called in words (the watcher's "(…)" note on a copy of GDHub's own pad).
    var familyName = "Xbox 360"
    /// True: if another device already has this identity's VID:PID, the Xbox default is published instead (and the status says why).
    var fallsBackToDefault = false
    /// False: left out of the in-app Driver menu's identity list (that menu saves what it publishes).
    var inDriverMenu = true
    /// What the Developer-only Driver menu calls the pad ("Game pad: DualSense (PlayStation), for the SCUF Omega").
    var menuName = "Xbox"
    /// What the Mapping menu and the labels call this pad's buttons (docs/plans/ps-pad-identity-plan.md, D4).
    var buttonNames = PadButtonNames.xbox
    /// Data, not an id test: the report has touch fields (a DualSense's two touch points), so the fingers of `PadState.touch` reach it. The
    /// others drop them (and show a touchpad click as View).
    var supportsTouch = false

    static func == (l: PadIdentity, r: PadIdentity) -> Bool { l.id == r.id }

    /// The serial every GDHub pad carries; the duplicate check (D4) uses it to recognise its own device.
    static let serial = "GDHub-1"

    private static func xbox(id: String, title: String, productID: UInt32) -> PadIdentity {
        PadIdentity(id: id, title: title, vendorID: 0x045E, productID: productID, versionNumber: 0x0513,
                    transport: "Bluetooth Low Energy", manufacturer: "Microsoft", product: "Xbox Wireless Controller",
                    serialNumber: serial, locationID: 0x4744_4801, reportIntervalUs: 1000,
                    descriptor: PadDescriptors.xboxBT16, sendLengths: [:], builder: PadReportBuilders.xboxBT16)
    }

    static let xboxBT16_02E0 = xbox(id: "xbox-bt16-02e0", title: "Xbox 02E0 (compact 16 B)", productID: 0x02E0)
    static let xboxBT16 = xbox(id: "xbox-bt16", title: "Xbox 0B13 (compact 16 B)", productID: 0x0B13)

    /// A wired DualSense (054C:0CE6) on the App path (docs/plans/ps-pad-identity-plan.md, D1). Never the default, never the fallback.
    /// Report 0x01 is 64 bytes (the descriptor is Sony's); the keep-alive and the stamped bytes are D3's.
    static let dualSenseUSB = PadIdentity(
        id: "dualsense-usb", title: "PlayStation DualSense (USB, 64 B)", vendorID: 0x054C, productID: 0x0CE6, versionNumber: 0x0100,
        transport: "USB", manufacturer: "Sony Interactive Entertainment", product: "DualSense Wireless Controller",
        serialNumber: serial, locationID: 0x4744_4801, reportIntervalUs: 4000,
        descriptor: PadDescriptors.dualSenseUSB, sendLengths: [:], builder: PadReportBuilders.dualSenseUSB,
        keepAlive: PadKeepAlive(reportID: 0x01, silenceNs: 8_000_000),
        stamping: PadStamping(reportID: 0x01, sequenceOffset: 7, timestampOffsets: [12, 28], unitsPerMs: 3000),
        familyName: "PlayStation DualSense", fallsBackToDefault: true, inDriverMenu: false,
        menuName: "DualSense (PlayStation)", buttonNames: .playStation, supportsTouch: true)

    static let all: [PadIdentity] = [xboxBT16_02E0, xboxBT16, dualSenseUSB]
    static let `default` = xboxBT16_02E0

    static func named(_ id: String) -> PadIdentity? { all.first { $0.id == id } }

    /// Reports for one state, in the descriptor's input order.
    func reports(for state: PadState) -> [PadReport] { builder(state) }

    /// Builds the DeviceSpec. `UserDefaults` `vhid.pad.productOverride` replaces the product string (cosmetic test only).
    func spec(productOverride override: String? = UserDefaults.standard.string(forKey: "vhid.pad.productOverride")) throws -> DeviceSpec {
        let inputs = try HIDReportSizer.inputs(descriptor)
        let neutral = Dictionary(uniqueKeysWithValues: reports(for: .neutral).map { ($0.id, $0.bytes) })
        return DeviceSpec(slot: .pad, vendorID: vendorID, productID: productID, versionNumber: versionNumber,
                          locationID: locationID, reportIntervalUs: reportIntervalUs,
                          transport: transport, manufacturer: manufacturer,
                          product: (override?.isEmpty == false ? override! : product), serialNumber: serialNumber,
                          descriptor: descriptor, sendLengths: sendLengths,
                          neutralReports: inputs.map { neutral[$0.id] ?? [] })
    }
}
