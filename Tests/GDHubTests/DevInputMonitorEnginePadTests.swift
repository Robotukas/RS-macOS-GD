import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7o of docs/plans/omega-plan.md: an interface has one holder. While the engine reads the Omega's Xbox-protocol (game pad) interface the app's Input
/// monitor does not open it (its open once kept the engine from its pad for twelve minutes, 2026-12-10): the pad's lines come from the engine's input
/// mirror, with a note that says so; the monitor opens the interface itself only when the engine is not reading it, closes it first when the engine starts to,
/// and opens it again when the engine stops. The reports and entries are synthetic; nothing is opened and the owner's data folder is not touched.
final class DevInputMonitorEnginePadCoreTests: XCTestCase {
    private typealias F = ListenFixtures
    private let t0: UInt64 = 10_000_000_000
    private func at(_ ms: Double) -> UInt64 { t0 + UInt64(ms * 1_000_000) }
    private let omega = DeviceRegistry.listed[0]

    private func profile() throws -> DevInputMonitorProfile {
        try XCTUnwrap(DevInputMonitorProfile(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id)))
    }

    private func core(pad: Bool = true, keys: Bool = false) throws -> DevInputMonitorCore {
        var c = DevInputMonitorCore(profile: try profile())
        c.setEnginePad(pad)
        c.setEngineKeys(keys)
        return c
    }

    func testTheGamePadsButtonsAndTriggersComeFromTheEnginesMirrorAsLinesChipsAndLights() throws {
        var c = try core()
        let p = try profile()
        c.engineInput([.edge("a", down: true, tNs: at(1600)), .trigger("lt", down: true, value: 700, tNs: at(1601))])
        var s = c.snapshot(nowNs: at(1610))
        XCTAssertEqual(s.log.map(\.text), ["\(p.label("lt")) pulled past half", "\(p.label("a")) down"])
        XCTAssertEqual(s.log.map(\.source), ["pad", "pad"])
        XCTAssertEqual(s.lit, ["a": .pressed, "lt": .pressed])
        XCTAssertEqual(s.held.map(\.text), [p.label("a"), "\(p.label("lt")) 68%"])
        c.engineInput([.trigger("lt", down: nil, value: 1023, tNs: at(1650))])
        XCTAssertEqual(c.snapshot(nowNs: at(1660)).held.map(\.text), [p.label("a"), "\(p.label("lt")) 100%"], "the trigger's travel updates its chip")
        c.engineInput([.edge("a", down: false, tNs: at(1700)), .trigger("lt", down: false, value: 100, tNs: at(1701))])
        s = c.snapshot(nowNs: at(1710))
        XCTAssertEqual(s.log.prefix(2).map(\.text), ["\(p.label("lt")) let go", "\(p.label("a")) up"])
        XCTAssertTrue(s.held.isEmpty); XCTAssertEqual(s.lit, [:])
    }

    func testASticksPositionIsNoLineAndTheNoteAndTheSourceSayWhereThePadComesFrom() throws {
        var c = try core()
        c.engineInput([.stick("left_stick", x: 9000, y: 0, tNs: at(1600)), .edge("a", down: true, tNs: at(1601))])
        let s = c.snapshot(nowNs: at(1610))
        XCTAssertEqual(s.log.count, 1, "the tap has no stick lines either")
        XCTAssertEqual(s.notes, [DevInputMonitorCore.enginePadNote])
        let source = try XCTUnwrap(s.sources.first { $0.id == DevInputMonitorCore.enginePadSource })
        XCTAssertEqual(source.title, "Game pad"); XCTAssertEqual(source.short, "pad"); XCTAssertTrue(source.flashing)
    }

    func testTheKeysAndThePadAreSeparateAndEachNeedsItsOwnFlag() throws {
        var c = try core(pad: true, keys: false)
        c.engineInput([.edge("g1", down: true, tNs: at(1600)), .usage(0x68, down: true, tNs: at(1601)), .edge("b", down: true, tNs: at(1602))])
        XCTAssertEqual(c.snapshot(nowNs: at(1610)).log.map(\.source), ["pad"], "only the pad's control: the keys are the monitor's own read (not exclusive)")
        c = try core(pad: false, keys: true)
        c.engineInput([.edge("g1", down: true, tNs: at(1600)), .edge("b", down: true, tNs: at(1602))])
        XCTAssertEqual(c.snapshot(nowNs: at(1610)).log.map(\.source), ["keys"], "the pad is the monitor's own tap's")
        c = try core(pad: true, keys: true)
        c.engineInput([.edge("g1", down: true, tNs: at(1600)), .edge("b", down: true, tNs: at(1602))])
        let s = c.snapshot(nowNs: at(1610))
        XCTAssertEqual(Set(s.log.map(\.source)), ["keys", "pad"])
        XCTAssertEqual(s.notes, [DevInputMonitorCore.engineKeysNote, DevInputMonitorCore.enginePadNote])
        c = try core(pad: false, keys: false)
        c.engineInput([.edge("b", down: true, tNs: at(1602))])
        XCTAssertTrue(c.snapshot(nowNs: at(1610)).log.isEmpty)
    }

    func testWhatTheEngineHeldIsNotKeptWhenItStopsReadingThePad() throws {
        var c = try core()
        c.engineInput([.edge("a", down: true, tNs: at(1600))])
        c.setEnginePad(false)
        let s = c.snapshot(nowNs: at(1610))
        XCTAssertTrue(s.held.isEmpty); XCTAssertEqual(s.notes, []); XCTAssertNil(s.sources.first { $0.id == DevInputMonitorCore.enginePadSource })
        XCTAssertEqual(s.lit, [:])
    }

    func testTheRecordingGetsThePadLinesToo() throws {
        var c = try core()
        var lines: [String] = []
        c.onLine = { lines.append($0.text) }
        c.engineInput([.edge("a", down: true, tNs: at(1600))])
        XCTAssertEqual(lines.count, 1)
    }
}

@MainActor
final class DevInputMonitorEnginePadShellTests: XCTestCase {
    private typealias F = ListenFixtures
    private let omega = DeviceRegistry.listed[0]
    private var raws: [FakeRawTap] = []
    private var usbs: [FakeUSBInterfaceTap] = []
    private var now: UInt64 = 50_000_000_000

    private var liveUSB: Int { usbs.filter { $0.starts > $0.stops }.count }

    private func factories() -> DevInputMonitor.Factories {
        DevInputMonitor.Factories(
            rawTap: { [unowned self] m, f in let t = FakeRawTap(match: m, firstSource: f); raws.append(t); return t },
            usbTap: { [unowned self] m, f in let t = FakeUSBInterfaceTap(match: m, firstSource: f); usbs.append(t); return t },
            audio: { FakeAudioWatcher() },
            nowNs: { [unowned self] in now })
    }

    private func monitor() throws -> DevInputMonitor {
        try XCTUnwrap(DevInputMonitor(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id), factories: factories()))
    }

    /// The tap attaches its interface at `base`; a report of it at rest and one with `buttons` follow once the first second (noise learning) is over.
    private func pressOnTap(_ usb: FakeUSBInterfaceTap, buttons: UInt16, base: UInt64 = 60_000_000_000) {
        let src = usb.firstSource
        usb.onInterface?(.attached(F.xinputInterface(src: src)), base)
        usb.onReport?(src, 0, F.xinputPacket(), base + 1_500_000_000)
        usb.onReport?(src, 0, F.xinputPacket(buttons: buttons), base + 1_502_000_000)
    }

    func testWithTheEngineReadingThePadNoUSBTapIsEverMadeAndThePadComesFromTheMirror() throws {
        let m = try monitor()
        m.setEngineReadsPad(true)
        m.setPageShowing(true); m.setReceiverPresent(true)
        XCTAssertTrue(m.isRunning)
        XCTAssertEqual(raws.count, 1, "the HID tap is as before")
        XCTAssertTrue(usbs.isEmpty, "the Xbox-protocol interface is not opened by the monitor: no tap is even made")
        XCTAssertTrue(m.wantsEngineInput)
        m.receive(engineInput: [.edge("a", down: true, tNs: now + 1_000_000)])
        m.flush()
        XCTAssertEqual(m.snapshot.log.map(\.text), ["\(m.profile.label("a")) down"])
        XCTAssertEqual(m.snapshot.notes, [DevInputMonitorCore.enginePadNote])
        XCTAssertEqual(m.snapshot.lit, ["a": .pressed])
    }

    func testTheEngineStopsReadingTheTapStartsAndTheMirrorIsNoLongerWanted() throws {
        let m = try monitor()
        var asked = 0
        m.onEngineInputWantedChange = { asked += 1 }
        m.setEngineReadsPad(true)
        m.setPageShowing(true); m.setReceiverPresent(true)
        XCTAssertEqual(asked, 1); XCTAssertTrue(usbs.isEmpty)
        m.receive(engineInput: [.edge("a", down: true, tNs: now)])
        m.setEngineReadsPad(false)
        XCTAssertEqual(usbs.count, 1); XCTAssertEqual(liveUSB, 1, "the engine let go: the monitor reads the interface itself")
        XCTAssertEqual(usbs[0].match.usbInterfaces, [DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)])
        XCTAssertFalse(m.wantsEngineInput); XCTAssertEqual(asked, 2)
        m.flush()
        XCTAssertTrue(m.snapshot.held.isEmpty, "what the engine held is not kept"); XCTAssertEqual(m.snapshot.notes, [])
        let linesBefore = m.snapshot.log.count
        m.receive(engineInput: [.edge("b", down: true, tNs: now)])
        m.flush()
        XCTAssertEqual(m.snapshot.log.count, linesBefore, "the mirror's pad lines are ignored once the monitor reads the interface")
        pressOnTap(usbs[0], buttons: 0x1000)
        m.flush()
        XCTAssertEqual(m.snapshot.log.first?.source, "XInput", "its own tap's lines, as before O7o")
    }

    func testTheEngineStartsReadingWhileTheTapIsOpenTheTapIsClosedFirst() throws {
        let m = try monitor()
        m.setPageShowing(true); m.setReceiverPresent(true)
        XCTAssertEqual(liveUSB, 1, "no engine: the tap as today")
        let usb = usbs[0]
        pressOnTap(usb, buttons: 0x1000)
        m.flush()
        XCTAssertFalse(m.snapshot.held.isEmpty); XCTAssertTrue(m.snapshot.sources.contains { $0.short == "XInput" })
        var stopsWhenAsked: Int?
        m.onEngineInputWantedChange = { stopsWhenAsked = usb.stops }
        m.setEngineReadsPad(true)
        XCTAssertEqual(usb.stops, 1); XCTAssertEqual(liveUSB, 0, "the interface is given back")
        XCTAssertEqual(stopsWhenAsked, 1, "the tap was closed before the mirror was asked for")
        XCTAssertEqual(usbs.count, 1, "and none is made again")
        m.flush()
        XCTAssertTrue(m.snapshot.held.isEmpty, "no chip of the tap's pad stays behind")
        XCTAssertFalse(m.snapshot.sources.contains { $0.short == "XInput" })
        XCTAssertEqual(m.snapshot.notes, [DevInputMonitorCore.enginePadNote])
        usb.onReport?(usb.firstSource, 0, F.xinputPacket(buttons: 0x2000), 62_000_000_000)    // (the monitor dropped the closure: nothing is listened to)
        m.flush()
        XCTAssertTrue(m.snapshot.held.isEmpty)
        m.receive(engineInput: [.edge("a", down: true, tNs: now)])
        m.flush()
        XCTAssertEqual(m.snapshot.log.first?.source, "pad")
    }

    func testNoEngineMeansTheTapAsToday() throws {
        let m = try monitor()
        m.setEngineReadsPad(false)
        m.setPageShowing(true); m.setReceiverPresent(true)
        XCTAssertEqual(usbs.count, 1); XCTAssertEqual(liveUSB, 1)
        XCTAssertFalse(m.wantsEngineInput)
        m.setPageShowing(false)
        XCTAssertEqual(liveUSB, 0)
    }

    func testTheFlagChangingWhileNothingRunsOnlyDecidesTheNextStart() throws {
        let m = try monitor()
        m.setEngineReadsPad(true)
        XCTAssertTrue(usbs.isEmpty); XCTAssertFalse(m.wantsEngineInput)
        m.setEngineReadsPad(false)
        XCTAssertTrue(usbs.isEmpty, "stopped: the next start makes the tap")
        m.setPageShowing(true); m.setReceiverPresent(true)
        XCTAssertEqual(liveUSB, 1)
        m.setPageShowing(false)
        m.setEngineReadsPad(true)
        m.setPageShowing(true)
        XCTAssertEqual(usbs.count, 1, "started again with the engine reading: no second tap")
        XCTAssertEqual(liveUSB, 0)
    }

    func testDeveloperModeStopsTheMonitorEitherWay() throws {
        let m = try monitor()
        m.setEngineReadsPad(true)
        m.setPageShowing(true); m.setReceiverPresent(true)
        m.setDeveloperMode(true)
        XCTAssertFalse(m.isRunning); XCTAssertFalse(m.wantsEngineInput)
        XCTAssertEqual(liveUSB, 0)
        m.setEngineReadsPad(false)
        XCTAssertEqual(liveUSB, 0, "a Developer run needs the interface free: not opened while it is on")
    }

    // MARK: The listed device follows the engine's status and its link

    private func listedDevice(mirror: FakeInputMirror?) throws -> ListedDevice {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-o7o-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let files = DeviceFiles.device("omega").inFolder(dir)
        let stores = ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                         profiles: ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files))
        let device = ListedDevice(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id), monitorFactories: factories(), mappingStores: stores)
        device.inputMirror = mirror
        return device
    }

    func testTheListedDeviceLeavesThePadToTheEngineOnlyWhileItsStatusAndItsLinkAndTheMirrorAllSayYes() throws {
        let mirror = FakeInputMirror()
        let device = try listedDevice(mirror: mirror)
        let m = try XCTUnwrap(device.inputMonitor)
        m.setPageShowing(true); m.setReceiverPresent(true)
        XCTAssertEqual(liveUSB, 1, "no engine said anything: the tap")
        device.receive(enginePadWanted: true)
        XCTAssertEqual(liveUSB, 1, "the status says so but the link is down (a stale file of a dead engine): the tap stays")
        device.setEngineLink(up: true)
        XCTAssertTrue(m.engineReadsPad); XCTAssertEqual(liveUSB, 0)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(mirror.calls, ["subscribe omega"], "the page asks the engine for its input: the pad comes from there")
        device.receive(inputChanges: [.edge("a", down: true, tNs: now)])
        m.flush()
        XCTAssertEqual(m.snapshot.log.map(\.source), ["pad"])
        device.setEngineLink(up: false)                                               // the engine went away
        XCTAssertFalse(m.engineReadsPad)
        XCTAssertEqual(usbs.count, 2); XCTAssertEqual(liveUSB, 1, "the monitor reads the interface itself again at once")
        device.setEngineLink(up: true)
        XCTAssertEqual(liveUSB, 0, "the status still says it wants it")
        device.receive(enginePadWanted: false)                                        // the engine yielded to a Developer row, or lost the receiver
        XCTAssertEqual(liveUSB, 1)
        device.receive(enginePadWanted: nil)
        XCTAssertEqual(liveUSB, 1, "an older engine, or none, says nothing: the tap")
    }

    func testWithoutAMirrorToReadFromTheMonitorKeepsItsOwnTap() throws {
        let device = try listedDevice(mirror: nil)
        let m = try XCTUnwrap(device.inputMonitor)
        m.setPageShowing(true); m.setReceiverPresent(true)
        device.setEngineLink(up: true)
        device.receive(enginePadWanted: true)
        XCTAssertFalse(m.engineReadsPad); XCTAssertEqual(liveUSB, 1)
        device.inputMirror = FakeInputMirror()
        XCTAssertTrue(m.engineReadsPad); XCTAssertEqual(liveUSB, 0)
    }

    func testTheEnginesStatusCarriesPadWantedAndAnOlderEngineSaysNothing() throws {
        let s = EngineDeviceStatus(id: "omega", status: "active", driving: true, layoutKnown: true, keysExclusive: nil, padWanted: true)
        let back = try JSONDecoder().decode(EngineDeviceStatus.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s); XCTAssertEqual(back.padWanted, true)
        let old = Data(#"{"id":"omega","status":"active","driving":true,"layoutKnown":true}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(EngineDeviceStatus.self, from: old).padWanted, "an older engine says nothing")
        XCTAssertNotEqual(EngineDeviceStatus(id: "omega", status: "active", driving: true, layoutKnown: true, padWanted: false), s)
    }
}
