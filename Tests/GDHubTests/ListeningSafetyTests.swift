import XCTest
@testable import GDHub

/// Safety rule 1 of docs/plans/omega-plan.md, pinned as source scans (the way `EngineIsolationTests` pins the engine): GDHub sends nothing to
/// a controller it only listens to. The new listening files may not contain a call that writes to, reads a value from, seizes or
/// reconfigures a device, nor a key that names a unit's serial. A repository test lists every set-report and get-report call site that exists.
final class ListeningSafetyTests: XCTestCase {
    private let root = ListenFixtures.repoRoot

    /// The files that are on the listening path: the tap, the USB watcher, the recording, the descriptor parser, and the earlier registry-only watcher.
    private let listeningFiles = [
        "Sources/GDHub/Developer/DevRawTap.swift",
        "Sources/GDHub/Developer/DevUSBWatcher.swift",
        "Sources/GDHub/Developer/DevAudioWatcher.swift",
        "Sources/GDHub/Developer/DevListening.swift",
        "Sources/GDHub/Developer/HIDReportDescriptor.swift",
        "Sources/GDHub/HID/USBPresenceWatcher.swift",
    ]

    /// Safety rule 1's list, and the keys that would read a serial number, plus the neighbours that would change or open the device another way.
    private let forbidden = [
        "IOHIDDeviceSetReport", "IOHIDDeviceGetReport", "IOHIDDeviceSetValue", "IOHIDDeviceGetValue", "IOHIDDeviceCopyValueMultiple",
        "IOHIDTransaction", "IOHIDDeviceSetProperty", "kIOHIDOptionsTypeSeizeDevice", "DeviceRequest", "IOServiceOpen",
        "kIOHIDSerialNumberKey", "SerialNumber", "USB Serial Number", "kUSBSerialNumberString",
        "IOHIDManagerSetProperty", "IORegistryEntrySetCFProperty", "IOConnectCall", "IOConnectSet", "IOHIDDeviceSetInputValueMatching",
    ]

    private func source(_ relative: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }

    /// The source with `//` comments removed (a comment may say what the code never does).
    private func code(_ relative: String) throws -> String {
        try source(relative).split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let r = line.range(of: "//") else { return String(line) }
            return String(line[..<r.lowerBound])
        }.joined(separator: "\n")
    }

    // MARK: The listening files

    func testNoListeningFileContainsAForbiddenCallOrAKeyThatNamesASerial() throws {
        for file in listeningFiles {
            let text = try source(file)        // the whole text, comments too: a comment is not a place to name them either
            XCTAssertFalse(text.isEmpty, file)
            for token in forbidden {
                XCTAssertFalse(text.contains(token), "\(file) contains \(token)")
            }
            XCTAssertFalse(text.localizedCaseInsensitiveContains("serial"), "\(file) names a serial")
        }
    }

    func testEveryOpenOfTheTapIsNonExclusive() throws {
        let text = try code("Sources/GDHub/Developer/DevRawTap.swift")
        let opens = text.split(separator: "\n").filter { $0.contains("IOHIDManagerOpen(") || $0.contains("IOHIDDeviceOpen(") || $0.contains("IOHIDManagerCreate(") }
        XCTAssertEqual(opens.count, 3, "the manager is created once and opened once, and each device is opened once")
        for line in opens { XCTAssertTrue(line.contains("kIOHIDOptionsTypeNone"), "\(line)") }
        XCTAssertFalse(text.contains("kIOHIDOptionsTypeSeize"))
        XCTAssertTrue(text.contains("IOHIDDeviceRegisterInputReportWithTimeStampCallback"), "the kernel timestamp, on the same clock as the latency code")
        XCTAssertTrue(text.contains("LatencyMeter.nanos(fromMach:"))
        for close in text.split(separator: "\n") where close.contains("IOHIDManagerClose(") || close.contains("IOHIDDeviceClose(") {
            XCTAssertTrue(close.contains("kIOHIDOptionsTypeNone"), "\(close)")
        }
    }

    func testTheUSBWatcherReadsOnlyTheseRegistryKeys() throws {
        let keys = [DevUSBWatcher.Keys.vendor, DevUSBWatcher.Keys.product, DevUSBWatcher.Keys.productName, DevUSBWatcher.Keys.release,
                    DevUSBWatcher.Keys.interfaceNumber, DevUSBWatcher.Keys.interfaceClass, DevUSBWatcher.Keys.interfaceSubClass,
                    DevUSBWatcher.Keys.interfaceProtocol]
        XCTAssertEqual(keys, ["idVendor", "idProduct", "USB Product Name", "bcdDevice", "bInterfaceNumber", "bInterfaceClass",
                              "bInterfaceSubClass", "bInterfaceProtocol"])
        let text = try code("Sources/GDHub/Developer/DevUSBWatcher.swift")
        for line in text.split(separator: "\n") where line.contains("IORegistryEntryCreateCFProperty") {
            XCTAssertTrue(line.contains("key as CFString"), "only a named key from `Keys` is read: \(line)")
        }
        XCTAssertFalse(text.contains("IOServiceOpen"))
        XCTAssertFalse(text.contains("IOCreatePlugInInterface"))
        XCTAssertFalse(text.contains("IOUSBHostDeviceOpen"))
    }

    func testTheUSBWatcherMatchesTheVendorThroughIOPropertyMatchNotATopLevelKey() throws {
        let d = DevUSBWatcher.matchingDictionary(vendorId: 0x1B1C) as NSDictionary
        XCTAssertEqual(d["IOProviderClass"] as? String, "IOUSBHostDevice")
        XCTAssertNil(d["idVendor"], "the USB family matches nothing on idVendor alone at the top level")
        let property = try XCTUnwrap(d["IOPropertyMatch"] as? NSDictionary)
        XCTAssertEqual(property.count, 1)
        XCTAssertEqual((property["idVendor"] as? NSNumber)?.intValue, 0x1B1C)
        XCTAssertEqual(d.count, 2, "the provider class and the property match, nothing else")
        let text = try code("Sources/GDHub/Developer/DevUSBWatcher.swift")
        XCTAssertEqual(text.components(separatedBy: "IOServiceAddMatchingNotification(").count - 1, 1)
        XCTAssertTrue(text.contains("Self.matchingDictionary(vendorId: vendorId)"), "both notifications use the one dictionary")
        // The sidebar's watch matches idVendor and idProduct together, which is valid; it stays as it is.
        let presence = try code("Sources/GDHub/HID/USBPresenceWatcher.swift")
        XCTAssertTrue(presence.contains("idVendor") && presence.contains("idProduct"))
    }

    func testTheTapReadsOnlyPropertiesAndTheUserClientCreatorOfTheRegistry() throws {
        let text = try code("Sources/GDHub/Developer/DevRawTap.swift")
        XCTAssertTrue(text.contains("IOHIDDeviceGetProperty"))
        for line in text.split(separator: "\n") where line.contains("IORegistryEntryCreateCFProperty") {
            XCTAssertTrue(line.contains("IOUserClientCreator"), "\(line)")
        }
        // The only keys it asks the device object for.
        let used = Set(text.components(separatedBy: "kIOHID").dropFirst().map { part in String(part.prefix { $0.isLetter || $0.isNumber }) })
        let allowed: Set<String> = ["VendorIDKey", "ProductIDKey", "ProductKey", "VersionNumberKey", "PrimaryUsagePageKey", "PrimaryUsageKey",
                                    "DeviceUsagePairsKey", "DeviceUsagePageKey", "DeviceUsageKey", "MaxInputReportSizeKey", "MaxOutputReportSizeKey",
                                    "MaxFeatureReportSizeKey", "ReportDescriptorKey", "OptionsTypeNone"]
        XCTAssertEqual(used.subtracting(allowed), [], "a registry key the tap should not read")
    }

    // MARK: The session's listening path

    func testTheSessionsListeningFunctionsNeverTouchThePathThePadReaderOrALease() throws {
        let text = try code("Sources/GDHub/Developer/DevSession.swift")
        let from = try XCTUnwrap(text.range(of: "private func launchListening"))
        let to = try XCTUnwrap(text.range(of: "/// The run's hold on the controller is over") ?? text.range(of: "private func endLease"))
        let body = String(text[from.lowerBound..<to.lowerBound])
        XCTAssertTrue(body.contains("startListening"))
        XCTAssertTrue(body.contains("stopListening"))
        for word in ["pathControl", "DevInputPathControl", "snapshot", "writePath", "restorePath", "reader", "lease", "Lease", "takeover", "device?", "frameTap"] {
            XCTAssertFalse(body.contains(word), "the listening functions mention \(word)")
        }
    }

    func testTheRunCoreHandsAListeningRunNoPathLeaseOrControllerAction() throws {
        let text = try code("Sources/GDHub/Developer/DevRunCore.swift")
        // The ways a listening run could reach a controller are all behind "not listening": the target is forced to in-app (no snapshot, no path
        // write, no restore), the consent grants nothing, and no step of a listening template has ops.
        XCTAssertTrue(text.contains("if s.template.isListening { s.target = .inApp }"))
        XCTAssertTrue(text.contains("if !isListening { a.append(.grantConsent) }"))
    }

    // MARK: Nothing in the code names a device

    func testNoListeningCodeNamesTheOmegaOrItsIds() throws {
        let files = listeningFiles + ["Sources/GDHub/Developer/DevRunCore.swift", "Sources/GDHub/Developer/DevSession.swift",
                                      "Sources/GDHub/UI/DeveloperRun.swift", "Sources/GDHub/UI/ListedDeviceScreen.swift",
                                      "Sources/GDHub/Developer/DevTemplates.swift"]
        for file in files {
            let text = try code(file).lowercased()
            for token in ["omega", "0x3a29", "0x3a2a", "0x3a28", "0x1b1c", "3a29", "3a2a", "3a28", "scuf"] {
                // The file name of the plan and the device registry's own words are in comments; code never has them.
                XCTAssertFalse(text.contains(token), "\(file) names \(token)")
            }
        }
    }

    // MARK: Every set-report and get-report call site in the repository

    /// Every call of the two functions that write to a device or read a report from it, under `Sources/` and `scuf-envision/tools/`, as the
    /// lines of code (comment lines left out) per file. A new call site fails this test until it is looked at and added here.
    func testTheCallSitesOfSetReportAndGetReportArePinned() throws {
        var found: [String: [String: Int]] = [:]
        let names = ["IOHIDDeviceSetReport", "IOHIDDeviceGetReport"]
        for folder in ["Sources", "scuf-envision/tools"] {
            let base = root.appendingPathComponent(folder)
            let en = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let url as URL in en {
                guard ["swift", "m", "mm", "c", "h", "py"].contains(url.pathExtension),
                      let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                for raw in text.split(separator: "\n") {
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    if line.hasPrefix("//") || line.hasPrefix("#") || line.hasPrefix("*") { continue }
                    for n in names where line.contains(n) {
                        found[String(url.path.dropFirst(root.path.count + 1)), default: [:]][n, default: 0] += 1
                    }
                }
            }
        }
        XCTAssertEqual(found, [
            // The Envision's control channel (Bragi): the owner's own controller, with the owner's yes for each test.
            "Sources/GDHub/HID/HIDMonitor.swift": ["IOHIDDeviceSetReport": 1],
            "Sources/GDHub/HID/ControlInterfaceLink.swift": ["IOHIDDeviceSetReport": 1],
            "Sources/GDHub/Engine/InterfaceFourReader.swift": ["IOHIDDeviceSetReport": 1],
            // GDHub's own virtual pad, read back (not a controller).
            "Sources/GDHub/Output/VirtualPad/VirtualPadReader.swift": ["IOHIDDeviceGetReport": 1],
            // The command-line tool for the Envision's control channel (3A08 and 3A09 only).
            "scuf-envision/tools/bragi.swift": ["IOHIDDeviceSetReport": 1],
        ])
    }

    func testTheBragiToolStaysOnTheEnvisionsTwoProducts() throws {
        let text = try code("scuf-envision/tools/bragi.swift")
        XCTAssertTrue(text.contains("0x3A08") || text.contains("0x3a08"), "bragi.swift matches the Envision's receiver ids")
        XCTAssertFalse(text.lowercased().contains("0x3a29"))
    }

    // MARK: Fixtures carry no serial

    func testNoFixtureOrCaptureCarriesASerialNumberKey() throws {
        let key = try NSRegularExpression(pattern: #"("?(USB Serial Number|kUSBSerialNumberString|SerialNumber|IOHIDSerialNumber)"?)\s*[=:]\s*"[^"]+""#,
                                          options: .caseInsensitive)
        for folder in ["Tests/GDHubTests/Fixtures", "scuf-omega", "scuf-envision/captures"] {
            let base = root.appendingPathComponent(folder)
            guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in en {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let range = NSRange(text.startIndex..., in: text)
                XCTAssertNil(key.firstMatch(in: text, range: range), "\(url.lastPathComponent) has a serial number key")
            }
        }
    }

    // MARK: A retired interface keeps no device (the leaked IOHIDLibUserClient handles, 2026-12-05)

    /// A retired context must not hold its device: the IOHIDDeviceRef it kept alive kept IOKit's user client open after every run.
    @MainActor
    func testARetiredContextReleasesItsDeviceAndTapButKeepsItsBuffer() {
        let tap = DevRawTap(match: DevMatch(vendorId: 1, productIds: [2], usagePages: nil))
        let ctx = DevRawTap.Context(src: 3, size: 16, device: nil, tap: tap)
        XCTAssertNotNil(ctx.tap)
        ctx.retire()
        XCTAssertNil(ctx.device)
        XCTAssertNil(ctx.tap)
        XCTAssertEqual(ctx.buffer[15], 0, "the buffer stays valid for a late callback")
        XCTAssertEqual(ctx.src, 3)
    }

    func testEveryRetirementGoesThroughRetireAndNothingReadsTheDeviceAfterIt() throws {
        let text = try code("Sources/GDHub/Developer/DevRawTap.swift")
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.filter { $0.contains("Self.retired.append(") }.count, 2)
        for (i, line) in lines.enumerated() where line.contains("Self.retired.append(") {
            XCTAssertTrue(lines[i - 1].contains(".retire()"), "a context is retired (device released) before it is kept: \(line)")
        }
        XCTAssertFalse(text.contains("ctx.tap = nil") || text.contains("c.tap = nil"))
    }
}
