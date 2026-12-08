import XCTest
@testable import GDHub

/// O5a of docs/plans/omega-plan.md §5, "No sender exists for a device without a control channel", and safety rule 1 (GDHub sends nothing to the Omega
/// or its receiver). The set of things that could put a report on a controller is empty for a device whose description has no control channel.
final class ControlChannelSendersTests: XCTestCase {
    private var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/GDHub")
    }

    private var omega: DeviceDescription { DeviceRegistry.all.first { $0.id == "omega" }! }

    func testTheSetOfSendSinksIsEmptyWithTheOmegasDescription() {
        XCTAssertEqual(ControlChannelSenders.sinks(for: omega), [])
        XCTAssertFalse(omega.hasControlChannel)
        for sink in ControlChannelSenders.Sink.allCases {
            XCTAssertFalse(ControlChannelSenders.sinks(for: omega).contains(sink), sink.rawValue)
        }
    }

    func testEveryListedDeviceButTheEnvisionHasNoSender() {
        for d in DeviceRegistry.listed { XCTAssertEqual(ControlChannelSenders.sinks(for: d), [], d.id) }
    }

    func testTheEnvisionsDescriptionHasAllFiveAndASilentDescriptionHasNone() {
        XCTAssertEqual(Set(ControlChannelSenders.sinks(for: DeviceRegistry.envision)),
                       [.envisionProControl, .controlInterfaceLink, .engineControllerHost, .interfaceFourReader, .hidMonitorOutput])
        let plain = DeviceDescription(id: "plain", displayName: "Plain", identities: [DeviceIdentity(vendorId: 1, productId: 2, role: "linked")])
        XCTAssertEqual(ControlChannelSenders.sinks(for: plain), [], "no capabilities: no sender")
        var explicit = plain
        explicit.capabilities = DeviceCapabilities(controlChannel: false)
        XCTAssertEqual(ControlChannelSenders.sinks(for: explicit), [])
        explicit.capabilities = DeviceCapabilities(controlChannel: true)
        XCTAssertEqual(ControlChannelSenders.sinks(for: explicit).count, 5)
    }

    func testHIDMonitorRefusesADeviceWhoseDescriptionHasNoControlChannel() {
        // The Envision's receiver, with its control interface: may be sent to (as ever). Its other interfaces: not.
        XCTAssertTrue(ControlChannelSenders.maySend(vendorId: 0x1b1c, productId: 0x3a08, hasControlPage: true))
        XCTAssertTrue(ControlChannelSenders.maySend(vendorId: 0x1b1c, productId: 0x3a09, hasControlPage: true))
        XCTAssertFalse(ControlChannelSenders.maySend(vendorId: 0x1b1c, productId: 0x3a08, hasControlPage: false))
        // Every identity of the Omega, with or without a control page: refused.
        for i in omega.identities {
            XCTAssertFalse(ControlChannelSenders.maySend(vendorId: i.vendorId, productId: i.productId, hasControlPage: true), i.role)
            XCTAssertFalse(ControlChannelSenders.maySend(vendorId: i.vendorId, productId: i.productId, hasControlPage: false), i.role)
        }
        // A device no description names: refused.
        XCTAssertFalse(ControlChannelSenders.maySend(vendorId: 0x1234, productId: 0x5678, hasControlPage: true))
        // The file says so: the refusal is in front of the one `IOHIDDeviceSetReport` of the monitor.
        let text = (try? String(contentsOf: sources.appendingPathComponent("HID/HIDMonitor.swift"), encoding: .utf8)) ?? ""
        let body = text.components(separatedBy: "func sendOutputReport(").last ?? ""
        let guardRange = body.range(of: "ControlChannelSenders.maySend")
        let sendRange = body.range(of: "IOHIDDeviceSetReport")
        XCTAssertNotNil(guardRange)
        XCTAssertNotNil(sendRange)
        if let g = guardRange, let s = sendRange { XCTAssertLessThan(g.lowerBound, s.lowerBound) }
        XCTAssertTrue(body.contains("kIOReturnNotPermitted"))
    }

    func testNothingOnTheOmegasPathBuildsASenderAndTheEnginesAreGatedOnTheDescription() throws {
        // No file the Omega's reader, decoder, pad or leases are made of builds or names a sender.
        let omegaFiles = try FileManager.default.contentsOfDirectory(at: sources.appendingPathComponent("Engine/Omega"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertFalse(omegaFiles.isEmpty)
        for url in omegaFiles + [sources.appendingPathComponent("Engine/PadArbiter.swift"), sources.appendingPathComponent("Devices/Input/XInputPadDecoder.swift"),
                                 sources.appendingPathComponent("Devices/Input/GKeySources.swift")] {
            let text = try String(contentsOf: url, encoding: .utf8)
            // (`InterfaceFourReader.describe` and `.inputMonitoringAccess` are the reader's static helpers: nothing is built or sent with them.)
            for token in ["EnvisionProControl(", "ControlInterfaceLink(", "EngineControllerHost(", "InterfaceFourReader(", "sendOutputReport", "IOHIDDeviceSetReport",
                          "BragiPacket"] {
                let code = text.split(separator: "\n").map { $0.components(separatedBy: "//").first ?? "" }.joined(separator: "\n")
                XCTAssertFalse(code.contains(token), "\(url.lastPathComponent) names \(token)")
            }
        }
        // The engine builds the Envision's host only when the Envision's description has a control channel; the in-app control likewise.
        let engine = try String(contentsOf: sources.appendingPathComponent("Engine/EngineService.swift"), encoding: .utf8)
        XCTAssertTrue(engine.contains("ControlChannelSenders.sinks(for: DeviceRegistry.envision)"))
        XCTAssertTrue(engine.contains("!envisionSenders.contains(.engineControllerHost)"))
        let app = try String(contentsOf: sources.appendingPathComponent("App.swift"), encoding: .utf8)
        XCTAssertTrue(app.contains("ControlChannelSenders.sinks(for: DeviceRegistry.envision).contains(.envisionProControl)"))
        // The four sender types are built in these files and nowhere else.
        let allowed: [String: Set<String>] = [
            "EnvisionProControl(": ["App.swift", "EngineControllerHost.swift"],
            "ControlInterfaceLink(": ["App.swift"],
            "EngineControllerHost(": ["EngineService.swift"],
            "InterfaceFourReader(": ["EngineService.swift"],
        ]
        let e = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        while let u = e?.nextObject() as? URL {
            guard u.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: u, encoding: .utf8)
            let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") }.joined(separator: "\n")
            for (token, files) in allowed where code.contains(token) && !(files.contains(u.lastPathComponent) || u.lastPathComponent == token.replacingOccurrences(of: "(", with: "") + ".swift") {
                XCTFail("\(u.lastPathComponent) builds \(token) and is not one of \(files.sorted())")
            }
        }
    }

    func testTheOmegasDescriptionDeclaresNoControlChannelAndTheEnvisionsIsCompiledIn() {
        // O7e, O7f: the Omega's capabilities say how many Button Shifters it has and that it has TrackPad Shifters, and nothing about a control channel.
        XCTAssertNil(omega.capabilities?.controlChannel)
        XCTAssertFalse(omega.hasControlChannel)
        XCTAssertEqual(omega.capabilities, DeviceCapabilities(controlChannel: nil, buttonShifters: 8, trackpadShifters: true))
        XCTAssertEqual(DeviceRegistry.envision.capabilities, DeviceCapabilities(controlChannel: true))
        // A description file that says so is read.
        let json = Data(#"{"id":"x","displayName":"X","identities":[{"vendorId":"0x1","productId":"0x2","role":"linked"}],"capabilities":{"controlChannel":true}}"#.utf8)
        XCTAssertEqual(try? JSONDecoder().decode(DeviceDescription.self, from: json).hasControlChannel, true)
    }
}
