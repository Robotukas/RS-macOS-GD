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
        "Sources/GDHub/Developer/DevUSBInterfaceTap.swift",
        "Sources/GDHub/Developer/DevAudioWatcher.swift",
        // Who holds a USB interface (V3.5 P4): registry properties only, nothing opened.
        "Sources/GDHub/Developer/DevUSBHolders.swift",
        // What the registry says about GDHub's own pad, recorded by the PlayStation pad row (PS2): registry properties only, nothing opened or sent.
        "Sources/GDHub/Developer/DevPadRegistry.swift",
        "Sources/GDHub/Developer/DevListening.swift",
        "Sources/GDHub/Developer/HIDReportDescriptor.swift",
        "Sources/GDHub/HID/USBPresenceWatcher.swift",
        // The Developer input monitor of a listed controller: it reads through the taps above and sends nothing.
        "Sources/GDHub/Developer/DevInputMonitorCore.swift",
        "Sources/GDHub/Developer/DevInputMonitor.swift",
        "Sources/GDHub/UI/DevInputMonitorView.swift",
        // The read-only interface lease a row asks the engine for (O3a): two requests on the link, nothing else.
        "Sources/GDHub/Output/VirtualHID/EngineInterfaceLease.swift",
    ]

    /// Safety rule 1's list, and the keys that would read a serial number, plus the neighbours that would change or open the device another way.
    private let forbidden = [
        "IOHIDDeviceSetReport", "IOHIDDeviceGetReport", "IOHIDDeviceSetValue", "IOHIDDeviceGetValue", "IOHIDDeviceCopyValueMultiple",
        "IOHIDTransaction", "IOHIDDeviceSetProperty", "kIOHIDOptionsTypeSeizeDevice", "DeviceRequest", "IOServiceOpen",
        "kIOHIDSerialNumberKey", "SerialNumber", "USB Serial Number", "kUSBSerialNumberString",
        "IOHIDManagerSetProperty", "IORegistryEntrySetCFProperty", "IOConnectCall", "IOConnectSet", "IOHIDDeviceSetInputValueMatching",
    ]

    // MARK: The one seize (O7m)

    /// The files that may name `kIOHIDOptionsTypeSeizeDevice`, each with the owner's word that allows it. Everything else keeps safety rule 1's "no
    /// seize" (the listening files above are scanned for the token one by one; this scan is the whole source tree).
    private let seizeAllowList: [String: String] = [
        // The engine's reader of the Omega receiver's keyboard interface (page 1, usage 6) opens it exclusively first, and shared when macOS refuses:
        // the owner's word, 2026-12-10 09:09, "Yes, engine first" (docs/plans/omega-plan.md, O7m).
        "Sources/GDHub/Engine/Omega/KeyListReader.swift": "owner's word 2026-12-10 09:09",
    ]

    func testOnlyTheKeyboardReaderMayNameTheSeizeOption() throws {
        let sources = root.appendingPathComponent("Sources")
        var named: [String] = []
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let url as URL in walker where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains("SeizeDevice") { named.append(String(url.path.dropFirst(root.path.count + 1))) }
        }
        XCTAssertEqual(named.sorted(), seizeAllowList.keys.sorted(), "a file other than the allow-listed one names the seize option")
        XCTAssertTrue(seizeAllowList.values.allSatisfy { $0.contains("owner's word") })
    }

    /// In the allow-listed file the seize is used in one place only: `openKeyboard`'s first try, never after a refusal, and the shared open is the
    /// fallback with no option.
    func testTheSeizeIsTheKeyboardReadersFirstTryAndAShareOpenFollowsARefusal() throws {
        let text = try code("Sources/GDHub/Engine/Omega/KeyListReader.swift")
        XCTAssertEqual(text.components(separatedBy: "kIOHIDOptionsTypeSeizeDevice").count - 1, 1)
        XCTAssertEqual(text.components(separatedBy: "IOHIDDeviceOpen(").count - 1, 1, "one open call: the default of the `openDevice` seam")
        XCTAssertTrue(text.contains("IOOptionBits(kIOHIDOptionsTypeNone)"))
        XCTAssertFalse(text.contains("IOHIDManagerOpen"), "the manager opens nothing")
    }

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
        // Amended for O3a's one request by name (docs/plans/omega-plan.md V3.3): the read-only INTERFACE lease (`interfaceLease...`) is allowed;
        // every word of the controller lease, the takeover and the input path stays banned.
        for word in ["pathControl", "DevInputPathControl", "snapshot", "writePath", "restorePath", "reader", "takeover", "device?", "frameTap",
                     "DevControllerLeasing", "DevLeaseSource", "EngineLeaseSource", "ControllerOp", "leaseBegin", "leaseConsent", "leaseOp",
                     "leaseRestore", "leaseEnd", "leaseJob", "grantConsent", "endLease", "engineLeases", "developerLeaseSource"] {
            XCTAssertFalse(body.contains(word), "the listening functions mention \(word)")
        }
        // The one lease they may ask for is the interface lease: its name is what they use, and it is asked for in one place.
        XCTAssertTrue(body.contains("interfaceLeaseSource"))
        XCTAssertEqual(body.components(separatedBy: ".release(device:").count - 1, 1)
    }

    func testTheRunCoreHandsAListeningRunNoPathLeaseOrControllerAction() throws {
        let text = try code("Sources/GDHub/Developer/DevRunCore.swift")
        // The ways a listening run could reach a controller are all behind "not listening": the target is forced to in-app (no snapshot, no path
        // write, no restore), the consent grants nothing, and no step of a listening template has ops.
        XCTAssertTrue(text.contains("if s.template.isListening { s.target = .inApp }"))
        XCTAssertTrue(text.contains("if !isListening { a.append(.grantConsent) }"))
    }

    // MARK: The USB-interface listener (the owner's one exception, 2026-12-05): it reads one IN endpoint and sends nothing

    private let usbTapFile = "Sources/GDHub/Developer/DevUSBInterfaceTap.swift"
    /// The engine's own reader of the same interface (O3a, V3.3): the other file with IOUSBHost calls. Its logic (presence, retries, the
    /// lease) is in `XInputInterfaceReader.swift`, which makes no IOKit call, so this scan's token list stays honest.
    private let engineUSBFile = "Sources/GDHub/Engine/Omega/XInputUSBHostBackend.swift"
    private var usbFiles: [String] { [usbTapFile, engineUSBFile] }

    /// Everything that would send, write, reconfigure, restart, seize or capture. A comment may not name them either.
    func testTheUSBInterfaceListenerNeverSendsConfiguresRestartsSeizesOrAbortsAnything() throws {
        let tokens = [
            // Requests to the device, in every spelling the framework has.
            "sendDeviceRequest", "enqueueDeviceRequest", "DeviceRequest", "sendControlRequest", "enqueueControlRequest", "IOUSBDeviceRequest",
            "IOUSBDevRequest", "ControlRequest",
            // Writing to a pipe: a send of data, or an empty packet sent on purpose.
            "sendIORequest", "enqueueIORequest(with: nil", "enqueueIORequest(withData: nil", "enqueueIORequest(with: Data(",
            "WritePipe", "WriteAsync",
            // Changing the device or the interface.
            "setConfiguration", "SetConfiguration", "selectAlternateSetting", "setIdleTimeout", "ClearPipeStall", "clearStall",
            "ResetDevice", "USBDeviceReEnumerate", "reset", "Reset",
            // Taking the device from others.
            "DeviceCapture", "DeviceSeize", "deviceCapture", "deviceSeize", "SeizeDevice", "IOServiceOpen", "IOServiceAuthorize",
            // Aborting anything (the interface is simply destroyed at the end; its own pending read is then completed as aborted by the system).
            "abortDevice", "abortWith", ".abort(", "__abort", "abortWithOption", "IOUSBHostAbortOption",
            // A unit's number.
            "serial", "Serial",
        ]
        for file in usbFiles {
            let whole = try source(file)
            for t in tokens { XCTAssertFalse(whole.contains(t), "\(file) contains \(t)") }
        }
        // The reader's logic file is held to the same list: it names no IOUSBHost call at all.
        let logic = try code("Sources/GDHub/Engine/Omega/XInputInterfaceReader.swift")
        for t in ["IOUSBHost", "copyPipe", "enqueueIORequest", "IOServiceOpen", "IOConnectCall", "interface.destroy"] {
            XCTAssertFalse(logic.contains(t), "XInputInterfaceReader.swift contains \(t)")
        }
    }

    func testTheUSBInterfaceListenerOpensWithNoOptionsAndAsksForOnePipeFromTheCheckedEndpoint() throws {
        for file in usbFiles { try checkOneInterfaceListener(file) }
    }

    private func checkOneInterfaceListener(_ file: String) throws {
        let text = try code(file)
        let lines = text.split(separator: "\n").map(String.init)
        // The interface is opened in one place, with no options.
        let opens = lines.filter { $0.contains("IOUSBHostInterface(") }
        XCTAssertEqual(opens.count, 1)
        XCTAssertTrue(opens[0].contains("options: []"), opens[0])
        // A pipe is asked for in one place, and only for the address of a `DevUSBReadableEndpoint` (the value only the IN check can make).
        let pipes = lines.filter { $0.contains("copyPipe(") }
        XCTAssertEqual(pipes.count, 1)
        XCTAssertTrue(pipes[0].contains("withAddress: endpoint.address"), pipes[0])
        let readFunction = try XCTUnwrap(lines.first { $0.contains("func read(_ endpoint: DevUSBReadableEndpoint") })
        XCTAssertTrue(readFunction.contains("DevUSBReadableEndpoint"))
        // The one constructor of that value is private to the tap's file and is called once, after the IN and interrupt check; the
        // engine's file can only be given one made there.
        if file == usbTapFile {
            XCTAssertEqual(lines.filter { $0.contains("DevUSBReadableEndpoint(address:") }.count, 1, "its one use")
            let make = try XCTUnwrap(lines.firstIndex { $0.contains("return DevUSBReadableEndpoint(address:") })
            XCTAssertTrue(lines[make - 1].contains("isIn && $0.isInterrupt"), lines[make - 1])
        } else {
            XCTAssertEqual(lines.filter { $0.contains("DevUSBReadableEndpoint(address:") }.count, 0, "it makes none: `readableEndpoint` does")
        }
        // Reads only: every enqueue is a read request on the pipe with the interface's own buffer and no timeout.
        let enqueues = lines.filter { $0.contains("enqueueIORequest(") }
        XCTAssertEqual(enqueues.count, 1)
        XCTAssertTrue(enqueues[0].contains("with: buffer, completionTimeout: 0"), enqueues[0])
        XCTAssertTrue(text.contains("interface.ioData(withCapacity:"), "the buffer is the interface's own")
        // Closed by destroying the interface, and nothing else is done to it.
        XCTAssertEqual(lines.filter { $0.contains("interface.destroy()") }.count, 1)
        // `buffer.length` is read and never set (setting it on kernel memory raises an exception that ends the process).
        XCTAssertFalse(lines.contains { $0.contains(".length =") || $0.contains("setLength") || $0.contains("increaseLength") })
    }

    func testTheUSBInterfaceListenerReadsOnlyTheRegistryKeysOfTheWatcherAndTheClassNamesOfWhatHoldsTheInterface() throws {
        let text = try code(usbTapFile)
        for line in text.split(separator: "\n") where line.contains("IORegistryEntryCreateCFProperty") {
            XCTAssertTrue(line.contains("key as CFString"), "only a named key is read: \(line)")
        }
        let keys = Set(text.components(separatedBy: "DevUSBWatcher.Keys.").dropFirst().map { String($0.prefix { $0.isLetter }) })
        XCTAssertEqual(keys, ["vendor", "product", "productName", "release", "interfaceNumber", "interfaceClass", "interfaceSubClass", "interfaceProtocol"])
        XCTAssertFalse(text.contains("IORegistryEntrySetCFProperty"))
        XCTAssertFalse(text.contains("IOConnectCall"))
        // The engine's backend reads registry properties by named keys of its own, the same ones, and sets none.
        let engine = try code(engineUSBFile)
        for line in engine.split(separator: "\n") where line.contains("IORegistryEntryCreateCFProperty") {
            XCTAssertTrue(line.contains("key as CFString"), "only a named key is read: \(line)")
        }
        XCTAssertEqual(XInputUSBHostBackend.Keys.vendor, DevUSBWatcher.Keys.vendor)
        XCTAssertEqual([XInputUSBHostBackend.Keys.product, XInputUSBHostBackend.Keys.interfaceNumber, XInputUSBHostBackend.Keys.interfaceClass,
                        XInputUSBHostBackend.Keys.interfaceSubClass, XInputUSBHostBackend.Keys.interfaceProtocol],
                       [DevUSBWatcher.Keys.product, DevUSBWatcher.Keys.interfaceNumber, DevUSBWatcher.Keys.interfaceClass,
                        DevUSBWatcher.Keys.interfaceSubClass, DevUSBWatcher.Keys.interfaceProtocol])
        XCTAssertFalse(engine.contains("IORegistryEntrySetCFProperty"))
        XCTAssertFalse(engine.contains("IOConnectCall"))
        XCTAssertFalse(engine.contains("OUT endpoint"), "no OUT endpoint is ever named in the code")
    }

    /// A listening row never reaches the controller lease, its source or its operations; the one lease it asks for is the interface's.
    func testListeningRowsNeverReferenceTheControllerLease() throws {
        for file in listeningFiles {
            let text = try code(file)
            for word in ["DevControllerLeasing", "EngineLeaseSource", "ControllerOp"] {
                XCTAssertFalse(text.contains(word), "\(file) references \(word)")
            }
        }
        // And the interface lease does not reach the controller's side: its two files name none of the controller guard's words.
        for file in ["Sources/GDHub/Output/VirtualHID/EngineInterfaceLease.swift", "Sources/GDHub/Engine/Omega/EngineInterfaceLeases.swift"] {
            let text = try code(file)
            for word in ["ControllerTakeover", "ControllerHold", "DevInputPathControl", "ControlActor", "controllerHost", "EngineLeaseSource"] {
                XCTAssertFalse(text.contains(word), "\(file) references \(word)")
            }
        }
    }

    /// The holder reader (`watchUSBHolders`) reads the registry and nothing else: no service is opened, no property is set, and the only
    /// property read by a name of its own is the user client's creator; the others are the watcher's keys. It has no pid in what it keeps.
    func testTheHolderReaderOnlyReadsRegistryPropertiesAndOpensNothing() throws {
        let file = "Sources/GDHub/Developer/DevUSBHolders.swift"
        let text = try code(file)
        for token in ["IOServiceOpen", "IOConnectCall", "IORegistryEntrySetCFProperty", "IOUSBHostInterface(", "IOUSBHostDevice(", "IOHIDManagerOpen",
                      "IOHIDDeviceOpen", "enqueueIORequest", "sendDeviceRequest", "copyPipe", "destroy()", "IOServiceAddMatchingNotification"] {
            XCTAssertFalse(text.contains(token), "\(file) contains \(token)")
        }
        for line in text.split(separator: "\n") where line.contains("IORegistryEntryCreateCFProperty") {
            XCTAssertTrue(line.contains("key as CFString"), "only a named key is read: \(line)")
        }
        let keys = Set(text.components(separatedBy: "DevUSBWatcher.Keys.").dropFirst().map { String($0.prefix { $0.isLetter }) })
        XCTAssertEqual(keys, ["product", "interfaceNumber", "interfaceClass", "interfaceSubClass", "interfaceProtocol"])
        XCTAssertTrue(text.contains("\"IOUserClientCreator\""))
        // The session reads it only through the factory-made sampler, and the core only calls that sampler.
        let session = try code("Sources/GDHub/Developer/DevSession.swift")
        XCTAssertEqual(session.components(separatedBy: "DevUSBHolders.sampler(").count - 1, 1)
        XCTAssertFalse(try code("Sources/GDHub/Developer/DevRunCore.swift").contains("IOKit"))
    }

    func testTheSessionClosesTheUSBInterfaceListenerEverywhereItClosesTheTap() throws {
        let text = try code("Sources/GDHub/Developer/DevSession.swift")
        let stop = try XCTUnwrap(text.range(of: "private func stopListening()"))
        let body = String(text[stop.lowerBound...].prefix(900))
        XCTAssertTrue(body.contains("usbTap.stop()"))
        XCTAssertTrue(body.contains("usbInterfaceTap = nil"))
        let starts = text.components(separatedBy: "usbInterfaceTapFactory(match").count - 1
        XCTAssertEqual(starts, 1, "the listener is made in one place (startListening), next to the tap")
    }

    // MARK: Nothing in the code names a device

    func testNoListeningCodeNamesTheOmegaOrItsIds() throws {
        let files = listeningFiles + ["Sources/GDHub/Developer/DevRunCore.swift", "Sources/GDHub/Developer/DevSession.swift",
                                      "Sources/GDHub/UI/DeveloperRun.swift", "Sources/GDHub/UI/ListedDeviceScreen.swift",
                                      "Sources/GDHub/UI/DevHighlightOutline.swift", "Sources/GDHub/Devices/ListedDevice.swift",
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
