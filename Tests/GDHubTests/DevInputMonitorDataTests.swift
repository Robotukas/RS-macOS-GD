import XCTest
import CryptoKit
@testable import GDHub

/// The input monitor's data: the Omega's description file (its identities, what it reads, its signal tables), the Envision's description (none
/// of it), every control id of the tables against the drawing's file, and every name of the tables against what the decoder really produces
/// from the report descriptors of the repository's captures. Plus the source scans of the monitor's files.
final class DevInputMonitorDataTests: XCTestCase {
    private typealias F = ListenFixtures
    private let root = F.repoRoot

    private var omega: DeviceDescription { DeviceRegistry.listed[0] }

    private func text(_ relative: String) throws -> String { try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8) }

    private func code(_ relative: String) throws -> String {
        try text(relative).split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let r = line.range(of: "//") else { return String(line) }
            return String(line[..<r.lowerBound])
        }.joined(separator: "\n")
    }

    // MARK: The description file

    func testTheOmegaFileDecodesAndTheThreeExistingIdentitiesAreUnchangedByteForByte() throws {
        let file = try text("Sources/GDHub/Resources/omega-device.json")
        for line in [#"{ "vendorId": "0x1b1c", "productId": "0x3a29", "role": "linked" },"#,
                     #"{ "vendorId": "0x1b1c", "productId": "0x3a2a", "role": "pcMode" },"#,
                     #"{ "vendorId": "0x1b1c", "productId": "0x3a28", "role": "cable" }"#] {
            XCTAssertTrue(file.contains(line), "the identity line is untouched: \(line)")
        }
        let d = try JSONDecoder().decode(DeviceDescription.self, from: Data(file.utf8))
        XCTAssertNil(d.problem)
        XCTAssertEqual(d.identities.map(\.role), ["linked", "pcMode", "cable", "cablePlayStation"])
        XCTAssertEqual(d.identities.last, DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a27, role: "cablePlayStation"))
        XCTAssertEqual(d, omega, "the registry loads the same description")
    }

    func testTheOmegaReadsTheXboxProtocolInterfaceAndSaysItsRolesInWords() throws {
        let listen = try XCTUnwrap(omega.listen)
        XCTAssertEqual(listen.usbInterfaces, [DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)])
        for role in omega.identities.map(\.role) {
            XCTAssertNotNil(listen.roleWords?[role], "\(role) has its words")
        }
        let profile = try XCTUnwrap(DevInputMonitorProfile(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id)))
        XCTAssertEqual(profile.vendorId, 0x1b1c)
        XCTAssertEqual(profile.productIds, [0x3a29, 0x3a2a, 0x3a28, 0x3a27])
        XCTAssertEqual(profile.match.productIds, profile.productIds)
        XCTAssertNil(profile.match.usagePages, "every HID interface of the products")
        XCTAssertEqual(profile.match.usbInterfaces, listen.usbInterfaces)
    }

    @MainActor
    func testTheEnvisionsDescriptionHasNoSignalsAndNoMonitor() {
        XCTAssertNil(DeviceRegistry.envision.signals)
        XCTAssertNil(DeviceRegistry.envision.listen)
        XCTAssertNil(DevInputMonitorProfile(description: DeviceRegistry.envision, layout: nil))
        XCTAssertNil(DevInputMonitor(description: DeviceRegistry.envision, layout: nil))
    }

    func testASignalsGroupThatNamesARoleNoIdentityHasMakesTheDescriptionInvalid() {
        var d = DeviceDescription(id: "x", displayName: "X", identities: [DeviceIdentity(vendorId: 1, productId: 2, role: "linked")])
        XCTAssertNil(d.problem)
        d.signals = [DeviceSignalGroup(roles: ["linked"], rows: [:])]
        XCTAssertNil(d.problem)
        d.signals = [DeviceSignalGroup(roles: ["linked", "other"], rows: [:])]
        XCTAssertNotNil(d.problem)
    }

    func testTheDescriptionRoundTripsWithItsSignals() throws {
        let data = try JSONEncoder().encode(omega)
        XCTAssertEqual(try JSONDecoder().decode(DeviceDescription.self, from: data), omega)
    }

    // MARK: The tables

    func testEveryControlIdOfTheTablesIsInTheDrawingsFile() throws {
        let layout = try XCTUnwrap(ControlLayout.loadBundled(forDevice: omega.id))
        let ids = Set(layout.controls.map(\.id))
        XCTAssertFalse(ids.isEmpty)
        var checked = 0
        for g in try XCTUnwrap(omega.signals) {
            for (name, row) in g.rows {
                for id in ([row.control].compactMap { $0 }) + (row.same ?? []) + (row.also ?? []) {
                    XCTAssertTrue(ids.contains(id), "\(name) names \(id), which the drawing does not have")
                    checked += 1
                }
                XCTAssertTrue(row.control != nil || !(row.same ?? []).isEmpty, "\(name) says nothing")
            }
        }
        XCTAssertGreaterThan(checked, 40)
    }

    func testThePositionsShareTheirTables() throws {
        XCTAssertEqual(omega.signalRows(forRole: "linked"), omega.signalRows(forRole: "cablePlayStation"))
        XCTAssertEqual(omega.signalRows(forRole: "pcMode"), omega.signalRows(forRole: "cable"))
        XCTAssertNotEqual(omega.signalRows(forRole: "linked"), omega.signalRows(forRole: "pcMode"))
        XCTAssertTrue(omega.signalRows(forRole: "idle").isEmpty)
    }

    func testTheMeasuredCopiesAreInTheTables() throws {
        let ps = omega.signalRows(forRole: "linked"), pc = omega.signalRows(forRole: "pcMode")
        XCTAssertEqual(ps["Button 2"], DeviceSignalRow(control: "a", same: nil, also: nil, maybe: ["paddle_outer_left"]))
        XCTAssertEqual(ps["Button 14"], DeviceSignalRow(control: nil, same: ["touchpad_left", "touchpad_right"], also: nil))
        XCTAssertEqual(pc["A"], DeviceSignalRow(control: "a", same: nil, also: nil, maybe: ["paddle_outer_left", "sax_left"]),
                       "A comes from the outer left paddle (blue, red profiles) or the left side button (green)")
        XCTAssertEqual(pc["D-pad left"]?.maybe, ["paddle_outer_left", "paddle_inner_left"])
        XCTAssertEqual(pc["LB"]?.maybe, ["sax_left"])
        XCTAssertEqual(pc["Back"], DeviceSignalRow(control: "view", same: ["touchpad_left", "touchpad_right"], also: nil))
        XCTAssertEqual(pc["consumer 0xea"]?.control, "g2")
        XCTAssertEqual(pc["consumer 0xe9"]?.control, "g4")
        XCTAssertEqual(pc["Guide"]?.control, "start")
        XCTAssertEqual(ps["Rx"]?.control, "lt", "L2's analogue axis is byte 5")
        XCTAssertEqual(ps["Ry"]?.control, "rt")
    }

    // MARK: Names against the decoder

    /// Every name the game pad descriptor can give a press, a pulled trigger or a hat direction, as the monitor's core words them.
    private func padNames(_ d: HIDReportDescriptor) -> Set<String> {
        var out = Set<String>()
        for id in d.reportIDs {
            for f in d.layout(forReport: id)?.fields ?? [] {
                for e in 0..<f.count {
                    if f.isHat, f.isVariable {
                        for v in f.logicalMin...f.logicalMax { out.insert("Hat 0 (\(HIDReportDescriptor.hatName(v, field: f)))") }
                    } else if f.isList {
                        // A list's slots hold usages: every one the descriptor declares is a word the decoder can say.
                        for u in f.usages { out.insert(HIDReportDescriptor.name(ofUsage: u, page: f.usagePage)) }
                    } else if f.bitClass == .press {
                        out.insert(HIDReportDescriptor.name(of: f, element: e))
                    }
                    if let word = f.triggerName(ofElement: e) { out.insert(word) }
                }
            }
        }
        return out
    }

    func testEveryPlayStationNameIsOneTheDecoderProducesAndEveryButtonHasARow() throws {
        let produced = padNames(F.gamepad)
        let rows = omega.signalRows(forRole: "linked")
        for name in rows.keys { XCTAssertTrue(produced.contains(name), "the decoder never says \(name)") }
        for n in 1...14 { XCTAssertNotNil(rows["Button \(n)"], "Button \(n) has a row") }
        for dir in ["N", "NE", "E", "SE", "S", "SW", "W", "NW"] { XCTAssertNotNil(rows["Hat 0 (\(dir))"], "hat \(dir) has a row") }
        XCTAssertTrue(produced.contains("Rx") && produced.contains("Ry"))
    }

    func testEveryPCPositionNameIsOneTheDecodersProduce() throws {
        let keyboard = F.descriptor("scuf-omega/captures/desc_pc_if1_keyboard.hex")
        XCTAssertFalse(keyboard.inputs.isEmpty, "the keyboard interface's descriptor is committed and parses")
        var produced = Set(padNames(keyboard))
        produced.formUnion(HIDReportDescriptor.xinputButtons)
        produced.formUnion(["LT", "RT"])
        let x = HIDReportDescriptor.xinput(packetSize: 20)
        produced.formUnion(padNames(x))
        // The touchpad's report is told by the monitor as touch (O7c): the click's halves are the names its lines carry (`DevInputMonitorCore.touch`).
        for half in try XCTUnwrap(omega.touchLayout).click.halves { produced.insert("Touchpad click (\(half.word) half)") }
        let rows = omega.signalRows(forRole: "pcMode")
        for name in rows.keys { XCTAssertTrue(produced.contains(name), "the decoder never says \(name)") }
        for name in ["A", "B", "X", "Y", "D-pad up", "D-pad down", "D-pad left", "D-pad right", "Start", "Back", "LS", "RS", "LB", "RB", "Guide",
                     "LT", "RT", "consumer 0xea", "consumer 0xe9"] {
            XCTAssertNotNil(rows[name], "\(name) has a row")
        }
        for n in 1...5 {
            XCTAssertEqual(rows["key \(n)"]?.control, "g\(n)", "the top-row digit \(n) is G\(n)")
            XCTAssertNil(rows["keypad \(n)"], "measured (Omega 8, 23:22): the receiver sends the top-row digits, so the keypad has no row")
            XCTAssertNil(rows["key \(n)"]?.same)
            XCTAssertTrue(produced.contains("key \(n)") && produced.contains("keypad \(n)"), "the keyboard descriptor can say both")
        }
        XCTAssertTrue(produced.contains("key Left Shift"), "the modifier bitmap is named in words")
        XCTAssertTrue(try code("Sources/GDHub/Resources/omega-device.json").contains("owner's own setting in SCUF's app"))
    }

    func testTheKeyboardInterfacesDescriptorIsCommittedAndIsTheOneTheRunReportNamed() throws {
        let hex = F.descriptorHex("scuf-omega/captures/desc_pc_if1_keyboard.hex")
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            bytes.append(try XCTUnwrap(UInt8(hex[i..<j], radix: 16)))
            i = j
        }
        XCTAssertEqual(bytes.count, 356)
        let sha = SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(sha.hasPrefix("025aa60f"), sha)
    }

    // MARK: Source scans

    func testTheCoreHasNoIOKitNoClockAndNoTimer() throws {
        let c = try code("Sources/GDHub/Developer/DevInputMonitorCore.swift")
        for token in ["import IOKit", "IOHID", "IOUSB", "Date()", "Date(", "LatencyMeter", "DispatchQueue", "Timer", "clock_gettime", "mach_"] {
            XCTAssertFalse(c.contains(token), "the pure core must not contain \(token)")
        }
    }

    func testTheMonitorsFilesSendNothingAndOpenNothingThemselves() throws {
        for file in ["Sources/GDHub/Developer/DevInputMonitorCore.swift", "Sources/GDHub/Developer/DevInputMonitor.swift",
                     "Sources/GDHub/UI/DevInputMonitorView.swift"] {
            let c = try code(file)
            for token in ["IOHIDDevice", "IOHIDManager", "IOUSBHost", "IOServiceOpen", "SetReport", "GetReport", "enqueue", "sendDeviceRequest",
                          "FileManager", "write(to", "UserDefaults", "createFile", ".write("] {
                XCTAssertFalse(c.contains(token), "\(file) contains \(token)")
            }
        }
    }

    func testOnlyTheSessionAndTheMonitorMakeAUSBInterfaceTap() throws {
        var makers: [String] = []
        let base = root.appendingPathComponent("Sources")
        let en = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
        for case let url as URL in en where url.pathExtension == "swift" {
            let c = try code(String(url.path.dropFirst(root.path.count + 1)))
            if c.contains("DevUSBHostBackend()") || c.contains("DevUSBInterfaceTap(match") { makers.append(url.lastPathComponent) }
        }
        XCTAssertEqual(Set(makers), ["DevSession.swift", "DevInputMonitor.swift"])
    }
}
