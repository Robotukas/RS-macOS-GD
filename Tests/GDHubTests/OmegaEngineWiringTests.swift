import XCTest
@testable import GDHub

/// O3a's wiring that needs no device (docs/plans/omega-plan.md V3.10): which description the engine reads and what `disabledDevices` does, the
/// Omega's factory mapping and that the Envision's profiles never act on it, the pad sink's C core for it, the description's `engineRead`, the
/// additive `devices` of the status, and source scans that keep Omega frames away from the Envision-only parts.
final class OmegaEngineWiringTests: XCTestCase {
    private var omega: DeviceDescription { DeviceRegistry.all.first { $0.id == "omega" }! }
    private let root = ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub")

    // MARK: disabledDevices and the plan

    func testTheEngineReadsTheOmegaUnlessDisabledDevicesNamesIt() {
        XCTAssertEqual(OmegaPadParts.plan(disabled: [])?.id, "omega")
        XCTAssertNil(OmegaPadParts.plan(disabled: ["omega"]), "neither reader opens")
        XCTAssertEqual(OmegaPadParts.plan(disabled: ["something-else"])?.id, "omega")
        XCTAssertNil(OmegaPadParts.plan(descriptions: [DeviceRegistry.envision], disabled: []), "the Envision has its own reader")
        XCTAssertEqual(OmegaPadParts.disabledDevicesKey, "disabledDevices")
    }

    func testDisabledDevicesIsReadFromDefaults() {
        let suite = "gdhub.tests.disabled.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        XCTAssertEqual(OmegaPadParts.disabledDevices(defaults: d), [])
        d.set(["omega"], forKey: "disabledDevices")
        XCTAssertEqual(OmegaPadParts.disabledDevices(defaults: d), ["omega"])
    }

    func testADescriptionWithoutG1ToG5RowsIsNotRead() {
        var d = omega
        d.signals = []
        XCTAssertNil(OmegaPadParts.plan(descriptions: [DeviceRegistry.envision, d], disabled: []))
    }

    // MARK: The description

    func testTheOmegaDescriptionNamesWhatTheEngineReadsAsData() throws {
        let read = try XCTUnwrap(omega.engineRead)
        XCTAssertEqual(read.role, "pcMode")
        XCTAssertEqual(read.xinputInterface, DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1))
        XCTAssertEqual(read.xinputPacketBytes, 32)
        XCTAssertEqual(read.xinputInterfaceNumber, 5)
        XCTAssertEqual([read.keyList.usagePage, read.keyList.usage, read.keyList.reportID], [1, 6, 1])
        let identity = try XCTUnwrap(omega.identities.first { $0.role == read.role })
        XCTAssertEqual([identity.vendorId, identity.productId], [0x1b1c, 0x3a2a], "the receiver in the PC position: 3A28 (the cable) is not read")
        XCTAssertNil(omega.problem)
        XCTAssertNil(DeviceRegistry.envision.engineRead)
    }

    func testEngineReadRoundTripsAndAnUnknownRoleIsInvalid() throws {
        let data = try JSONEncoder().encode(omega)
        XCTAssertEqual(try JSONDecoder().decode(DeviceDescription.self, from: data), omega)
        var d = omega
        d.engineRead?.role = "nowhere"
        XCTAssertEqual(d.problem, "engineRead names a role no identity has")
    }

    func testTheCableIsLoggedSeenNotReadAndNotMatched() throws {
        let cable = omega.identities.filter { $0.role.hasPrefix("cable") }.map(\.productId)
        XCTAssertEqual(cable, [0x3a28, 0x3a27])
        let source = try String(contentsOf: root.appendingPathComponent("Engine/Omega/XInputUSBHostBackend.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("seen, not read"))
    }

    // MARK: The Omega's factory mapping

    func testTheOmegasMappingIsItsOwnDefaultAndTheEnvisionsProfilesNeverActOnIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-o3a-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mappingStore = MappingStore(url: dir.appendingPathComponent("m.json"))
        let profilesStore = ProfilesStore(besides: mappingStore, files: .envision)
        var remap = Profile(id: "A", name: "Remap")
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "a")
        m.setOutput(.pad(.dpad_down), for: "g1")
        remap.outputs = m.outputs
        profilesStore.save(ProfilesFile(profiles: [remap], apps: [], otherApps: ["A"]))
        let e = EngineProfiles(shared: .default, device: DeviceRegistry.envisionID, mapping: mappingStore, profiles: profilesStore, state: ProfilesStateStore(url: dir.appendingPathComponent("s.json")),
                               marker: .forDevice(.envision), queue: DispatchQueue(label: "t"), debounce: 0.03)
        defer { e.stop() }
        XCTAssertNotEqual(e.composed(holdEngaged: false), .default, "the Envision's active profile remaps A and G1")
        XCTAssertEqual(e.composed(bindings: .default), .default, "the Omega runs its own Default: ControlMapping.default as a whole")
        XCTAssertEqual(e.composed(bindings: .default).outputs, [:])
    }

    func testTheFactoryMappingBindsButtons1To11AndG1ToG5TheWayTheDefaultDoes() {
        let m = ControlMapping.default
        for (id, n) in [("a", 1), ("b", 2), ("x", 3), ("y", 4), ("lb", 5), ("rb", 6), ("view", 7), ("menu", 8), ("l3", 9), ("r3", 10), ("start", 11),
                        ("g1", 12), ("g2", 13), ("g3", 14), ("g4", 15), ("g5", 16)] {
            XCTAssertEqual(m.buttons[id], .button(n), id)
        }
        // The paddles and side buttons are bound to extra bits the Omega's frame never sets, so they never fire.
        let omegaFrame = XInputPadDecoder.decode([0, 0x14, 0xff, 0xff] + [UInt8](repeating: 0xff, count: 16))!
        XCTAssertEqual(omegaFrame.extra, 0)
        for id in ["paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right"] {
            XCTAssertFalse(m.isActive(id, omegaFrame), id)
        }
    }

    func testTheSinkRunsTheCCoreForTheOmegasMappingAndPostsItsFrames() {
        let queue = DispatchQueue(label: "test.omega.sink")
        let env = ManualScheduler(), transport = FakeTransport(env: env)
        let suite = "gdhub.tests.o3a.sink.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let sink = VirtualPadSink(queue: queue, transport: transport, clock: { env.now }, scheduler: env, defaults: defaults, duplicateCheck: { _ in nil })
        let mapping = ControlMapping.default
        queue.sync { sink.publish(.default, persist: false); sink.transportConnected() }
        env.advance(by: 500_000_000 as UInt64)
        var f = GamepadFrame(); f.buttons = 1; f.x = 20000
        sink.submit(frame: f, mapping: mapping, revision: 1, tK: 0, tC: 0)
        env.advance(by: 50_000_000 as UInt64)
        queue.sync {}
        XCTAssertGreaterThanOrEqual(transport.posts.count, 1)
        XCTAssertEqual(queue.sync { sink.xlateStatus }, "c", "the C core, not the Swift fallback")
    }

    // MARK: The status

    func testTheStatusCarriesDevicesAdditively() throws {
        var r = EngineControllerStatus()
        XCTAssertNil(r.devices)
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(r.encoded())) as? [String: Any])
        XCTAssertNil(plain["devices"], "nothing changes in the file while the Envision is the only controller")
        r.devices = [EngineDeviceStatus(id: "envision-pro", status: "active", driving: false, layoutKnown: true),
                     EngineDeviceStatus(id: "omega", status: "active", driving: true, layoutKnown: false)]
        let back = try XCTUnwrap(EngineControllerStatus.decode(try XCTUnwrap(r.encoded())))
        XCTAssertEqual(back.devices, r.devices)
        // An older file has none, and a newer engine's extra keys are ignored.
        let old = try XCTUnwrap(EngineControllerStatus.decode(try XCTUnwrap(EngineControllerStatus().encoded())))
        XCTAssertNil(old.devices)
        var changed = r; changed.devices?[1].driving = false
        XCTAssertNotEqual(r.significant, changed.significant, "a change of who drives is written at once")
    }

    func testTheDriverMenuSaysWhichControllerDrivesTheGamePadWhenItIsNotTheEnvision() {
        var r = EngineControllerStatus()
        XCTAssertNil(EngineControllerStatusMenu.gamePadDrivenBy(report: r))
        XCTAssertNil(EngineControllerStatusMenu.gamePadDrivenBy(report: nil))
        r.devices = [EngineDeviceStatus(id: "envision-pro", status: "active", driving: true, layoutKnown: true),
                     EngineDeviceStatus(id: "omega", status: "active", driving: false, layoutKnown: true)]
        XCTAssertNil(EngineControllerStatusMenu.gamePadDrivenBy(report: r), "the Envision drives: nothing to say")
        r.devices = [EngineDeviceStatus(id: "envision-pro", status: "asleep", driving: false, layoutKnown: true),
                     EngineDeviceStatus(id: "omega", status: "active", driving: true, layoutKnown: true)]
        XCTAssertEqual(EngineControllerStatusMenu.gamePadDrivenBy(report: r), "Game pad driven by: SCUF Omega (App)")
        r.devices?[1].driving = false
        XCTAssertNil(EngineControllerStatusMenu.gamePadDrivenBy(report: r), "nobody drives")
    }

    // MARK: Omega frames never reach the Envision-only parts

    func testTheOmegaFilesNameNothingOfTheEnvisionsSupervisorEdgeOrControl() throws {
        let banned = ["tapSupervisor", "TapSupervisor", "ProfileReleaseEdge", "profileEdge", "LiveWatch", "liveWatch", "FrameRing", "ControllerFrameEdges",
                      "frameEdges", "controllerHost", "EngineControllerHost", "ControllerTakeover", "InterfaceFourReader.shared", "ConsumerKeyMute",
                      "framesSeen", "engineFrames", "ParitySampler", "profileSwitcher", "ProfileSwitcher"]
        let dir = root.appendingPathComponent("Engine/Omega")
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name.hasSuffix(".swift") {
            let text = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            let code = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.components(separatedBy: "//").first ?? "" }.joined(separator: "\n")
            for token in banned {
                // `EnginePadEffects` is the one file that is given the supervisor, to tell it the mapping changed (step 5).
                if name == "EnginePadEffects.swift", token.lowercased().contains("supervisor") { continue }
                XCTAssertFalse(code.contains(token), "\(name) names \(token)")
            }
        }
    }

    func testTheEnvisionsReaderChecksTheGateAfterPresenceAndBeforeTheRouterAndThePad() throws {
        let text = try String(contentsOf: root.appendingPathComponent("Engine/GamepadHIDReader.swift"), encoding: .utf8)
        let presence = try XCTUnwrap(text.range(of: "presence.report(atNs: tC)"))
        let gate = try XCTUnwrap(text.range(of: "if let gate = driveGate, !gate.drives { return }"))
        let router = try XCTUnwrap(text.range(of: "router.step(padFrame)"))
        let submit = try XCTUnwrap(text.range(of: "core.sink.submit("))
        XCTAssertLessThan(presence.lowerBound, gate.lowerBound); XCTAssertLessThan(gate.lowerBound, router.lowerBound)
        XCTAssertLessThan(router.lowerBound, submit.lowerBound)
        // The profile edge, the shadow of the driver's output and the frame ring still see every Envision frame.
        let edge = try XCTUnwrap(text.range(of: "profileEdge.step(frame)"))
        XCTAssertLessThan(edge.lowerBound, gate.lowerBound)
    }

    func testTheServiceInstallsTheGateAndTheActivityCheckOnlyWithARival() throws {
        let text = try String(contentsOf: root.appendingPathComponent("Engine/EngineService.swift"), encoding: .utf8)
        let rivals = try XCTUnwrap(text.range(of: "if padArbiter.hasRivals {"))
        let after = String(text[rivals.upperBound...].prefix(400))
        XCTAssertTrue(after.contains("reader.driveGate"))
        XCTAssertTrue(after.contains("reader.activity"))
        XCTAssertEqual(text.components(separatedBy: "reader.driveGate =").count - 1, 1)
    }
}
