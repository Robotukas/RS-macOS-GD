import XCTest
@testable import GDHub

/// A controller behind `EnvisionProControl.send` for the takeover tests: answers property GET/SET, the handle commands (open,
/// close, write, probe, read) and the keep-alive, keeps the mode, the key table and the lighting data, and notes every frame
/// in a short form (`trace`). The replies are delivered inside `send`, so nothing here needs a timer unless a test makes the
/// device silent. `send` runs on the control's actor; the test (main actor) reads and sets the fake's state only between its
/// awaits, never while a request is in flight, so the fake is not tied to either actor.
final class FakeCorsairDevice: @unchecked Sendable {
    var mode: UInt32 = 1
    var keyTable: [UInt8] = [UInt8](repeating: 1, count: 32)
    private(set) var lighting: [UInt8] = []
    var openHandles: [UInt8: UInt8] = [:]       // handle -> resource
    /// Every frame as it went out: the target, then the command bytes.
    private(set) var frames: [[UInt8]] = []
    /// A short name per frame ("get mode", "set mode 2", "open 1 2", "write 0", "hb 08"...).
    private(set) var trace: [String] = []

    // behaviour
    var silent = false
    var refuseHandlesInHardwareMode = false
    var refuseWriteInHardwareMode = false
    var keyTableReadableInHardwareMode = true
    /// SET mode = hardware is accepted but the mode does not change.
    var ignoresHardwareMode = false
    /// The next n SET mode = hardware are answered with status 9 (and not applied).
    var refuseHardwareSets = 0
    var refuseSoftwareMode = false
    var answersHeartbeat = true
    /// A key-table read answers with these bytes instead of the table.
    var readOverride: [UInt8]?
    var properties: [UInt8: UInt32] = [0x0D: 1, 0x0E: 1_800_000, 0x0F: 420, 0x6E: 1]
    private weak var control: EnvisionProControl?

    func attach(to control: EnvisionProControl) {
        self.control = control
        control.send = { [unowned self] packet in self.receive(packet) }
    }

    /// The engine's host owns `control.send` (its sender is the interface-4 reader's output call); the device only answers. The test
    /// gives the host `transmit` as that sender and binds the replies to the host's control.
    func bindReplies(to control: EnvisionProControl) { self.control = control }

    /// What the interface-4 reader's `sendOutputReport` does with a packet in the engine tests: hands it to the device.
    @ControlActor
    func transmit(_ packet: [UInt8]) -> Bool { receive(packet) }

    func clearLog() { frames = []; trace = [] }

    func count(_ name: String) -> Int { trace.filter { $0 == name }.count }

    var hardwareMode: Bool { mode == 1 }

    @ControlActor
    private func reply(target: UInt8, echo: UInt8, status: UInt8 = 0, payload: [UInt8] = []) {
        var bytes: [UInt8] = [0x01, target == 9 ? 1 : 0, echo, status] + payload
        while bytes.count < 64 { bytes.append(0) }
        _ = control?.handleInputReport(bytes)
    }

    @ControlActor
    private func receive(_ packet: [UInt8]) -> Bool {
        guard packet.count == 64, packet[0] == 0x02 else { XCTFail("bad frame"); return false }
        let target = packet[1]
        var command = Array(packet[2...])
        while command.last == 0 { command.removeLast() }
        let cmd = packet[2]
        frames.append([target] + command)
        let h = packet[3]
        switch cmd {
        case BragiPacket.cmdGet:
            trace.append(h == 3 ? "get mode" : String(format: "get %02x", h))
            if silent { return true }
            let v = h == 3 ? mode : (properties[h] ?? 0)
            reply(target: target, echo: cmd, payload: BragiPacket.le32(v))
        case BragiPacket.cmdSet:
            let value = UInt32(packet[5]) | UInt32(packet[6]) << 8 | UInt32(packet[7]) << 16 | UInt32(packet[8]) << 24
            trace.append(h == 3 ? "set mode \(value)" : String(format: "set %02x", h))
            if silent { return true }
            var status: UInt8 = 0
            if h == 3 {
                if value == 2, refuseSoftwareMode { status = 9 }
                else if value == 1, refuseHardwareSets > 0 { refuseHardwareSets -= 1; status = 9 }
                else if value == 1, ignoresHardwareMode { status = 0 }
                else { mode = value }
            }
            reply(target: target, echo: cmd, status: status)
        case BragiPacket.cmdOpen:
            let resource = packet[4]
            trace.append("open \(h) \(resource)")
            if silent { return true }
            if refuseHandlesInHardwareMode, hardwareMode { reply(target: target, echo: cmd, status: 9); return true }
            if openHandles[h] != nil { reply(target: target, echo: cmd, status: 3); return true }
            openHandles[h] = resource
            reply(target: target, echo: cmd)
        case BragiPacket.cmdClose:
            let handle = packet[4]
            trace.append("close \(handle)")
            if silent { return true }
            if openHandles.removeValue(forKey: handle) != nil { reply(target: target, echo: cmd) }
            else { reply(target: target, echo: cmd, status: 3) }
        case BragiPacket.cmdWrite:
            let length = Int(packet[4]) | Int(packet[5]) << 8
            let data = Array(packet[8..<(8 + length)])
            trace.append("write \(h)")
            if silent { return true }
            guard let resource = openHandles[h], !(refuseWriteInHardwareMode && hardwareMode) else {
                reply(target: target, echo: cmd, status: 9); return true
            }
            if resource == 1 { lighting = data } else if resource == 2 { keyTable = data }
            reply(target: target, echo: cmd)
        case BragiPacket.cmdProbe:
            trace.append("probe \(h)")
            if silent { return true }
            guard openHandles[h] != nil else { reply(target: target, echo: cmd, status: 9); return true }
            reply(target: target, echo: cmd, payload: [0x20, 0x00, 0x00, 0x00])
        case BragiPacket.cmdRead:
            trace.append("read \(h)")
            if silent { return true }
            guard openHandles[h] != nil, keyTableReadableInHardwareMode || !hardwareMode else {
                reply(target: target, echo: cmd, status: 9); return true
            }
            reply(target: target, echo: cmd, payload: readOverride ?? keyTable)
        case 0x12:
            trace.append(String(format: "hb %02x", target))
            if silent || !answersHeartbeat { return true }
            reply(target: target, echo: cmd)
        default:
            XCTFail("the fake does not know command \(cmd)")
        }
        return true
    }

    /// A power cycle: the controller comes back in its own mode with no handle open and the lights its own again. The key
    /// table is whatever the test says it survived as.
    func powerCycle(keyTableSurvives: Bool) {
        mode = 1
        openHandles = [:]
        lighting = []
        if !keyTableSurvives { keyTable = [UInt8](repeating: 1, count: 32) }
    }
}

/// A flag a closure on the control's actor sets and a test on another actor reads once the awaited work is over.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.withLock { on = true } }
    var value: Bool { lock.withLock { on } }
}

/// Which pids count as running processes: the takeover asks on the control's actor, a test sets it from its own.
final class PidSet: @unchecked Sendable {
    private let lock = NSLock()
    private var pids: Set<Int32> = []
    var value: Set<Int32> {
        get { lock.withLock { pids } }
        set { lock.withLock { pids = newValue } }
    }
}

/// The takeover on a fake controller with a fake clock and a private in-flight file. The class is not tied to an actor: a test
/// that drives the takeover itself is `@ControlActor` (it calls the takeover in plain code), one that drives Developer mode is
/// `@MainActor` and reaches the takeover with `await`. The helpers that touch the takeover are `@ControlActor`.
class ControllerTakeoverTestCase: XCTestCase {
    var clock: FakeControlClock!
    var device: FakeCorsairDevice!
    var control: EnvisionProControl!
    var takeover: ControllerTakeover!
    var store: ControllerInflightStore!
    let ownPid: Int32 = 4242
    private let pids = PidSet()
    /// Which pids count as running processes.
    var alivePids: Set<Int32> {
        get { pids.value }
        set { pids.value = newValue }
    }
    private var folder: URL!

    override func setUp() async throws {
        clock = FakeControlClock()
        device = FakeCorsairDevice()
        control = EnvisionProControl(lights: .bundled, scheduler: clock.scheduler)
        clock.watch(control)
        device.attach(to: control)
        // Never the owner's folder: a throw-away one under the unit tests' own (`MappingStore.testSupportDirectory`).
        folder = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("takeover-\(UUID().uuidString)", isDirectory: true)
        store = ControllerInflightStore(url: folder.appendingPathComponent("dev-runs/.controller-inflight"))
        XCTAssertTrue(store.url.path.hasPrefix(MappingStore.testSupportDirectory!.path))
        alivePids = []
        takeover = await makeTakeover()
    }

    override func tearDown() async throws {
        await setActive(false)
        try? FileManager.default.removeItem(at: folder)
    }

    /// A new takeover, started (it has looked at the file) when this returns.
    func makeTakeover(hardware: HardwareDescription = .bundled) async -> ControllerTakeover {
        let pids = pids
        let t = ControllerTakeover(control: control, hardware: hardware, store: store, scheduler: clock.scheduler,
                                   now: { [clock] in clock!.now }, pid: ownPid, processStart: 1_000,
                                   isProcessAlive: { pid, _ in pids.value.contains(pid) })
        clock.watch(t)
        await t.start()
        return t
    }

    /// Lets queued work and short timers finish.
    func settle(_ seconds: TimeInterval = 1) async {
        await clock.advance(seconds)
        await clock.advance(0)
    }

    /// The controller turns on; its first reads are done and forgotten.
    func activate() async {
        await setActive(true)
        await settle()
        device.clearLog()
    }

    /// The controller goes off (a power cycle's first half).
    func deactivate() async { await setActive(false) }

    /// The device's status reaches the control channel.
    @ControlActor
    func setActive(_ on: Bool) { control.statusChanged(active: on) }

    @ControlActor
    func beginLease(consent: Bool = true) throws -> ControllerLease {
        let lease = try XCTUnwrap(takeover.begin(owner: "test"))
        if consent { lease.grantConsent() }
        return lease
    }

    var allColours: [LEDColor] { [LEDColor](repeating: LEDColor(r: 255, g: 0, b: 255), count: 9) }

    func writeFile(pid: Int32, state: ControllerChangeState) throws {
        try store.write(ControllerInflightFile(pid: pid, processStart: 1, state: state))
    }

    /// A key table in which these bytes went to the app.
    func table(app bytes: [Int]) -> [UInt8] {
        var t = [UInt8](repeating: 1, count: 32)
        for b in bytes { t[b] = 0 }
        return t
    }

    /// The key table of the owner's controller, as read on 2026-11-29: byte 0 is 0, the unused bytes 15 and 25 are 0, Power (24)
    /// and G1-G5 (26-30) are 0, everything else 1.
    var ownerTable: [UInt8] {
        [0] + [UInt8](repeating: 1, count: 14) + [0] + [UInt8](repeating: 1, count: 8) + [0, 0] + [UInt8](repeating: 0, count: 5) + [1]
    }
}
