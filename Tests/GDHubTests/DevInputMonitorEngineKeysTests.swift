import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7m of docs/plans/omega-plan.md: while the engine holds the Omega receiver's keyboard interface exclusively, the app's own read of it gets nothing, so
/// the Developer input monitor's key lines (and the touchpad's, on the same interface) come from the engine's input mirror, with one note that says so;
/// Learn reads the same mirror and works as it did. The reports and entries are synthetic; nothing is opened and the owner's data folder is not touched.
final class DevInputMonitorEngineKeysCoreTests: XCTestCase {
    private typealias F = ListenFixtures
    private let t0: UInt64 = 10_000_000_000
    private func at(_ ms: Double) -> UInt64 { t0 + UInt64(ms * 1_000_000) }
    private let omega = DeviceRegistry.listed[0]

    private func profile() throws -> DevInputMonitorProfile {
        try XCTUnwrap(DevInputMonitorProfile(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id)))
    }

    private func keysInterface(src: Int = 2) -> DevDeviceInterface {
        DevDeviceInterface(src: src, vendorId: F.vendorId, productId: 0x3a2a, productString: F.productName, primaryUsagePage: 1, primaryUsage: 6,
                           usagePairs: [DevUsagePair(usagePage: 1, usage: 6), DevUsagePair(usagePage: 0x0c, usage: 1)],
                           maxInputReportSize: 64, descriptor: F.descriptor("scuf-omega/captures/desc_pc_if1_keyboard.hex"))
    }

    private func core(engine: Bool = true) throws -> DevInputMonitorCore {
        var c = DevInputMonitorCore(profile: try profile())
        c.interface(.attached(keysInterface()), tNs: t0)
        c.setEngineKeys(engine)
        return c
    }

    func testAGKeyAndAPaddleComeFromTheEnginesMirrorAsTheirControlsAndLightTheDrawing() throws {
        var c = try core()
        let p = try profile()
        c.engineInput([.edge("g1", down: true, tNs: at(1600)), .edge("paddle_outer_left", down: true, tNs: at(1601))])
        var s = c.snapshot(nowNs: at(1610))
        XCTAssertEqual(s.log.map(\.text), ["\(p.label("paddle_outer_left")) down", "\(p.label("g1")) down"])
        XCTAssertEqual(s.log.first?.source, "keys")
        XCTAssertEqual(s.lit, ["g1": .pressed, "paddle_outer_left": .pressed])
        XCTAssertEqual(s.held.map(\.text), [p.label("g1"), p.label("paddle_outer_left")])
        c.engineInput([.edge("g1", down: false, tNs: at(1700))])
        s = c.snapshot(nowNs: at(1710))
        XCTAssertEqual(s.log.first?.text, "\(p.label("g1")) up")
        XCTAssertEqual(s.lit, ["paddle_outer_left": .pressed])
    }

    func testAKeyNoControlOwnsIsAKeyLineAndTheGamePadIsNotTheseLines() throws {
        var c = try core()
        c.engineInput([.usage(0x68, down: true, tNs: at(1600)), .usage(0x75, down: true, tNs: at(1601)), .edge("a", down: true, tNs: at(1602)),
                       .trigger("lt", down: true, value: 700, tNs: at(1603)), .stick("left_stick", x: 9000, y: 0, tNs: at(1604))])
        var s = c.snapshot(nowNs: at(1610))
        XCTAssertEqual(s.log.map(\.text), ["key 0x75 down", "key F13 down"], "other usages as `key X`; the game pad is the monitor's own XInput tap's")
        XCTAssertEqual(s.held.map(\.text), ["key F13", "key 0x75"])
        c.engineInput([.usage(0x68, down: false, tNs: at(1700))])
        s = c.snapshot(nowNs: at(1710))
        XCTAssertEqual(s.log.first?.text, "key F13 up"); XCTAssertEqual(s.held.map(\.text), ["key 0x75"])
    }

    func testTheNoteTheSourceAndTheHiddenRawKeysInterface() throws {
        var c = try core()
        c.engineInput([.edge("g1", down: true, tNs: at(1600))])
        var s = c.snapshot(nowNs: at(1610))
        XCTAssertEqual(s.notes, ["The keyboard interface is held by GDHub's engine (exclusive); keys come from the engine."])
        XCTAssertEqual(s.sources.map(\.title), ["Keys and volume"], "the app's own (silent) read of the interface is replaced by the engine's mirror")
        XCTAssertEqual(s.sources.first?.detail, "from GDHub's engine (exclusive)")
        XCTAssertEqual(s.sources.first?.id, DevInputMonitorCore.engineSource)
        XCTAssertTrue(s.sources.first?.flashing ?? false)
        // Not exclusive (shared, or no engine): the interface is read as before and there is no note.
        c.setEngineKeys(false)
        s = c.snapshot(nowNs: at(1620))
        XCTAssertEqual(s.notes, [])
        XCTAssertEqual(s.sources.map(\.id), [2], "the raw tap's interface is back")
        XCTAssertTrue(s.held.isEmpty, "what the engine held is not kept when it stops")
    }

    func testEntriesAreIgnoredUnlessTheEngineHoldsTheInterface() throws {
        var c = try core(engine: false)
        c.engineInput([.edge("g1", down: true, tNs: at(1600)), .usage(0x68, down: true, tNs: at(1601))])
        XCTAssertTrue(c.snapshot(nowNs: at(1610)).log.isEmpty)
    }

    func testTheTouchpadComesFromTheMirrorToo() throws {
        var c = try core()
        c.engineInput([.finger(1, down: true, x: 100, y: 200, tNs: at(1600)), .edge("touchpad_left", down: true, tNs: at(1601))])
        c.engineInput([.finger(1, slidTo: 600, 200, tNs: at(1900))])
        c.engineInput([.edge("touchpad_left", down: false, tNs: at(1950)), .finger(1, down: false, tNs: at(2000))])
        let texts = c.snapshot(nowNs: at(2010)).log.reversed().map(\.text)
        XCTAssertEqual(texts.count, 5)
        XCTAssertTrue(texts[0].hasPrefix("Finger 1 touches at 100, 200 ("), texts[0])
        XCTAssertEqual(texts[1], "Touchpad click down (left half)")
        XCTAssertEqual(texts[2], "Finger 1 moves right to 600, 200")
        XCTAssertEqual(texts[3], "Touchpad click up (left half)")
        XCTAssertEqual(texts[4], "Finger 1 lifts")
    }

    func testTheRecordingGetsTheEnginesLinesToo() throws {
        var c = try core()
        var lines: [String] = []
        c.onLine = { lines.append($0.text) }
        c.engineInput([.edge("g1", down: true, tNs: at(1600))])
        XCTAssertEqual(lines.count, 1)
    }
}

@MainActor
final class DevInputMonitorEngineKeysShellTests: XCTestCase {
    private typealias F = ListenFixtures
    private let omega = DeviceRegistry.listed[0]
    private var raws: [FakeRawTap] = []
    private var now: UInt64 = 50_000_000_000

    private func factories() -> DevInputMonitor.Factories {
        DevInputMonitor.Factories(
            rawTap: { [unowned self] m, f in let t = FakeRawTap(match: m, firstSource: f); raws.append(t); return t },
            usbTap: { m, f in FakeUSBInterfaceTap(match: m, firstSource: f) },
            audio: { FakeAudioWatcher() },
            nowNs: { [unowned self] in now })
    }

    private func monitor() throws -> DevInputMonitor {
        try XCTUnwrap(DevInputMonitor(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id), factories: factories()))
    }

    func testTheMonitorAsksForTheEnginesMirrorOnlyWhileItRunsAndTheEngineHoldsTheInterface() throws {
        let m = try monitor()
        var asked = 0
        m.onEngineInputWantedChange = { asked += 1 }
        m.setEngineHoldsKeys(true)
        XCTAssertFalse(m.wantsEngineInput, "not running: nothing is read")
        XCTAssertEqual(asked, 0)
        m.setPageShowing(true); m.setReceiverPresent(true)
        XCTAssertTrue(m.isRunning)
        XCTAssertTrue(m.wantsEngineInput); XCTAssertEqual(asked, 1, "it started: the page asks for the mirror")
        m.setEngineHoldsKeys(false)
        XCTAssertFalse(m.wantsEngineInput); XCTAssertEqual(asked, 2)
        m.setEngineHoldsKeys(true); XCTAssertEqual(asked, 3)
        m.setPageShowing(false)
        XCTAssertFalse(m.isRunning); XCTAssertEqual(asked, 4, "stopped: the mirror is no longer wanted")
    }

    func testTheEnginesEntriesBecomeLinesWithTheNoteAndNothingElseOpens() throws {
        let m = try monitor()
        m.setPageShowing(true); m.setReceiverPresent(true)
        m.receive(engineInput: [.edge("g1", down: true, tNs: now)])
        m.flush()
        XCTAssertTrue(m.snapshot.log.isEmpty, "the engine does not hold the interface: not these lines")
        m.setEngineHoldsKeys(true)
        m.receive(engineInput: [.edge("g1", down: true, tNs: now + 1_000_000), .usage(0x68, down: true, tNs: now + 2_000_000)])
        m.flush()
        XCTAssertEqual(m.snapshot.log.map(\.text), ["key F13 down", "\(m.profile.label("g1")) down"])
        XCTAssertEqual(m.snapshot.notes, [DevInputMonitorCore.engineKeysNote])
        XCTAssertEqual(m.snapshot.sources.first { $0.id == DevInputMonitorCore.engineSource }?.title, "Keys and volume")
        XCTAssertEqual(raws.count, 1, "the monitor's own taps are as before")
    }

    func testTheListedDeviceFollowsTheEnginesStatusAndAsksForTheMirrorWithoutThePage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-o7m-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let files = DeviceFiles.device("omega").inFolder(dir)
        let stores = ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                         profiles: ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files))
        let device = ListedDevice(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id), monitorFactories: factories(), mappingStores: stores)
        let mirror = FakeInputMirror()
        device.inputMirror = mirror
        device.setEngineLink(up: true)
        let m = try XCTUnwrap(device.inputMonitor)
        m.setPageShowing(true); m.setReceiverPresent(true)
        XCTAssertEqual(mirror.calls, [], "the page is not shown and the engine does not hold the keys: no mirror")
        device.receive(engineKeysExclusive: false)
        XCTAssertEqual(mirror.calls, [])
        device.receive(engineKeysExclusive: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(mirror.calls, ["subscribe omega"], "the monitor needs the engine's keys: the page asks the engine for its input")
        device.receive(inputChanges: [.edge("g1", down: true, tNs: now)])
        m.flush()
        XCTAssertEqual(m.snapshot.log.map(\.text), ["\(m.profile.label("g1")) down"])
        device.receive(engineKeysExclusive: nil)                                  // no engine (or an older one) says nothing: the interface is the app's own again
        XCTAssertFalse(m.engineHoldsKeys)
        XCTAssertEqual(mirror.calls, ["subscribe omega", "unsubscribe omega"])
    }

    /// "Learn its key…" reads the engine's mirror, never a tap of the app's own: it works the same while the engine holds the interface (its status
    /// says so), for a key no control owns and for a control that already has the key.
    func testLearnWorksWhileTheEngineHoldsTheKeyboardInterface() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-o7m-learn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let files = DeviceFiles.device("omega").inFolder(dir)
        let learned = LearnedKeysStore(files: files, groups: omega.learnableGroups)
        let stores = ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                         profiles: ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files),
                                         learned: learned)
        let device = ListedDevice(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id), monitorFactories: factories(), mappingStores: stores)
        device.inputMirror = FakeInputMirror()
        device.setEngineLink(up: true)
        device.setPageShown(true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        device.receive(engineKeysExclusive: true)
        let model = try XCTUnwrap(device.mapping)
        model.beginRemapping()
        model.learnKey(for: "paddle_inner_left")
        XCTAssertEqual(model.learning, "paddle_inner_left")
        device.receive(inputChanges: [.usage(0x68, down: true, tNs: now)])
        XCTAssertNil(model.learning)
        XCTAssertEqual(model.learned.keys, ["paddle_inner_left": 0x68], "the key came through the engine's mirror")
        XCTAssertEqual(learned.load().keys, ["paddle_inner_left": 0x68], "and is kept in the controller's own file")
        // The control that already has the key: its own press is the control's edge (the engine owns the usage), and Learn reads it too.
        model.learnKey(for: "paddle_inner_left")
        device.receive(inputChanges: [.edge("paddle_inner_left", down: true, tNs: now + 1)])
        XCTAssertNil(model.learning)
        XCTAssertEqual(model.learned.keys, ["paddle_inner_left": 0x68])
    }
}
