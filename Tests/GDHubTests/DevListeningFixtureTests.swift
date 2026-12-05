import XCTest
@testable import GDHub

/// The listening run report that scripts/tools/test_raw_survey.py (and the documentation test) read: produced by the real encoder from
/// synthetic data (the Omega's descriptors from scuf-omega/captures, a scripted clock, made-up reports), so the format cannot change
/// without the fixture changing. Regenerate with
/// `GDHUB_WRITE_DEV_FIXTURES=1 swift test --filter DevListeningFixtureTests/testListeningFixtureMatchesTheEncoder`.
final class DevListeningFixtureTests: XCTestCase {
    private typealias F = ListenFixtures

    private static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/dev-runs/listening-sample.json")

    private func step(_ id: String, _ kind: DevKind, _ title: String, seconds: Double? = nil, learn: Bool = false,
                      choices: [String]? = nil) -> DevStep {
        var s = DevStep(id: id, kind: kind, title: title, seconds: seconds)
        var e = DevExpect()
        if learn { e.learnNoise = true }
        if let choices { e.choices = .list(choices) }
        if learn || choices != nil { s.expect = e }
        return s
    }

    /// Hands still (bytes 16 to 31 move by themselves), "Press ✕ once" (Button 2 on for 0.2 s, timed from the moment the script sees the window open), a question
    /// during which the receiver goes and comes back as another product with another interface.
    private func built() throws -> DevRunReport {
        let steps = [
            step("still", .listen, "Hands off, hold still", seconds: 1, learn: true),
            step("press-cross", .listen, "Press ✕ once", seconds: 2),
            step("light", .ask, "What did the light do?", choices: ["Nothing changed", "It blinked", "Something else", "Not sure"]),
            step("replug", .ask, "Switch it off and on again", choices: ["Back as it was", "Still the other identity", "Something else", "Not sure"]),
        ]
        var header = DevRunHeader()
        header.appBuild = "41"; header.guiMode = "listen"
        header.templateId = "listen-sample"; header.templateVersion = 1
        header.templateSha256 = String(repeating: "ab", count: 32)
        header.device = DeviceRegistry.listed[0].id
        var template = F.template(steps, id: "listen-sample")
        template.watchAudio = true
        let rig = ListenRig()
        let gamepadHex = F.descriptorHex("scuf-omega/captures/desc_if0_gamepad.hex")
        let vendorHex = F.descriptorHex("scuf-omega/captures/desc_if1_ff42.hex")
        var windowStart: UInt64?
        rig.perReport = { rig, n in
            rig.current = F.moving(n) { b in
                guard rig.src == 0, let w = windowStart else { return }
                let ms = Double(rig.now - w) / 1e6
                if ms >= 1600, ms < 1800 { F.button2(&b) }
            }
        }
        rig.start(template, header: header, attach: false)
        rig.attach(F.interface(src: 0, descriptorHex: gamepadHex))
        // A USB interface read through its interrupt IN endpoint (the Xbox protocol): no descriptor, its own source number, and a note about another
        // one that a driver held.
        rig.attach(F.xinputInterface(src: 1000))
        rig.send(.deviceNote("USB interface 6 (class 255/93/1) of 1B1C:3A29 is held by another driver or program (TestDriver); it was not opened.", tNs: rig.now))
        rig.send(.audioDevices([DevAudioDeviceBlock(name: F.productName, roles: ["matched", "default output"], inputChannels: 1, outputChannels: 2,
                                                    atStart: [DevAudioReading(scope: .output, property: .volume, channel: 0, value: 0.4),
                                                              DevAudioReading(scope: .output, property: .mute, channel: 0, value: 0)])],
                             tNs: rig.now))
        for _ in 0..<400 where rig.core.currentStepIndex == 0 { rig.advance(20) }   // hands still
        for _ in 0..<400 where rig.phase != .window { rig.advance(4) }
        windowStart = rig.now
        var soundChanged = false
        for _ in 0..<400 where rig.core.currentStepIndex == 1 {                      // the press
            rig.advance(20)
            if !soundChanged, Double(rig.now - windowStart!) / 1e6 >= 1500 {
                soundChanged = true       // a made-up sound change in the press step: the volume goes up
                rig.send(.audioChange(DevAudioEvent(device: F.productName, scope: .output, property: .volume, value: 0.46, from: 0.4), tNs: rig.now))
            }
        }
        XCTAssertEqual(rig.core.currentStepIndex, 2)
        rig.advance(200)
        rig.send(.answer("It blinked"))
        // The receiver goes and comes back as another product, with another interface.
        rig.advance(200)
        rig.streaming = false
        rig.detach(0)
        rig.send(.usbObservation(DevUSBObservation(arrived: false, vendorId: F.vendorId, productId: F.productId, productString: F.productName,
                                                   bcdDevice: 0x0402), tNs: rig.now))
        rig.advance(400)
        rig.send(.usbObservation(DevUSBObservation(arrived: true, vendorId: F.vendorId, productId: F.otherProductId, productString: "TEST RECEIVER (BOOT)",
                                                   bcdDevice: 0x0101, interfaces: [DevUSBInterfaceClass(number: 0, interfaceClass: 3, subClass: 0, interfaceProtocol: 0)]),
                                 tNs: rig.now))
        rig.attach(F.interface(src: 1, product: F.otherProductId, descriptor: F.vendorChannel, name: "TEST RECEIVER (BOOT)",
                               usagePage: 0xff42, usage: 1, descriptorHex: vendorHex, bcdDevice: 0x0101))
        rig.src = 1; rig.id = 0
        rig.perReport = { rig, n in rig.current = (0..<64).map { UInt8(truncatingIfNeeded: $0 < 4 ? n >> (8 * $0) : 7) } }
        rig.streaming = true
        rig.advance(300)
        rig.send(.answer("Still the other identity"))
        XCTAssertEqual(rig.core.state, .finished)
        var report = try XCTUnwrap(rig.reports.last)
        report.startedAt = "2026-12-01T10:00:00+01:00"
        report.endedAt = "2026-12-01T10:00:12+01:00"
        return report
    }

    func testListeningFixtureMatchesTheEncoder() throws {
        let report = try built()
        let data = try report.encoded()
        if ProcessInfo.processInfo.environment["GDHUB_WRITE_DEV_FIXTURES"] == "1" {
            try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: Self.url, options: .atomic)
        }
        let committed = try Data(contentsOf: Self.url)
        XCTAssertEqual(String(decoding: committed, as: UTF8.self), String(decoding: data, as: UTF8.self),
                       "listening-sample.json has drifted from the encoder; regenerate with GDHUB_WRITE_DEV_FIXTURES=1")
        XCTAssertEqual(DevRunReport.decode(committed), report)
    }

    func testTheFixtureIsAListeningRunWithNoUnitIdentifierAndTheDescriptorInTheHeader() throws {
        let report = try built()
        let usb = try XCTUnwrap(report.header.usbDevice)
        let first = try XCTUnwrap(usb.interfaces.first)
        XCTAssertEqual(first.descriptor, F.descriptorHex("scuf-omega/captures/desc_if0_gamepad.hex"))
        XCTAssertEqual(report.header.otherUsbDevices?.first?.interfaces.first?.descriptor, F.descriptorHex("scuf-omega/captures/desc_if1_ff42.hex"))
        XCTAssertEqual(report.requestedPath, "none")
        let json = String(decoding: try report.encoded(), as: UTF8.self)
        XCTAssertFalse(json.localizedCaseInsensitiveContains("serial"))
        XCTAssertFalse(json.contains("/Users"))
        XCTAssertFalse(json.contains("@"))
        XCTAssertTrue(json.contains("\"learnedNoise\""))
        XCTAssertTrue(json.contains("\"interfaceEvents\""))
        XCTAssertTrue(json.contains("\"usbEvents\""))
        XCTAssertTrue(json.contains("\"audioEvents\""))
        XCTAssertTrue(json.contains("\"audioDevices\""))
    }
}
