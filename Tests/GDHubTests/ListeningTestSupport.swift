import XCTest
@testable import GDHub

/// Fixtures of the listening tests (docs/plans/omega-plan.md §8): a real descriptor from the repository's capture folders, the idle report
/// that goes with it, synthetic 64-byte reports built from them (no serial, nothing read from a device), and fakes for the tap, the USB
/// watcher and the input-path control. The Omega's ids are test data here; nothing in `Sources/` names them.
enum ListenFixtures {
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func hexFile(_ relative: String) -> String {
        (try? String(contentsOf: repoRoot.appendingPathComponent(relative), encoding: .utf8)) ?? ""
    }

    /// A capture file's descriptor as one lowercase hex string without spaces.
    static func descriptorHex(_ relative: String) -> String { hexFile(relative).filter { !$0.isWhitespace }.lowercased() }

    static func descriptor(_ relative: String) -> HIDReportDescriptor {
        HIDReportDescriptor.parse(hex: hexFile(relative)) ?? HIDReportDescriptor.parse([])
    }

    /// Interface 0: the standard game pad, report id 1, 64 bytes with the id.
    static let gamepad = descriptor("scuf-omega/captures/desc_if0_gamepad.hex")
    /// Interface 1: one vendor report, no id, 64 bytes.
    static let vendorChannel = descriptor("scuf-omega/captures/desc_if1_ff42.hex")
    /// The Envision's interface 3 (vendor report 0x58, and the game pad report 0x06).
    static let envisionInterface3 = descriptor("scuf-envision/captures/desc_if3_ff58.hex")

    static let vendorId = 0x1b1c
    static let productId = 0x3a29
    static let otherProductId = 0x3a2a
    static let productName = "TEST RECEIVER"

    /// The idle report of a linked controller with nothing pressed: sticks centred, hat 8 (none), bytes 32 and 36 at 0x80.
    static let idle: [UInt8] = {
        var b = [UInt8](repeating: 0, count: 64)
        b[0] = 0x01
        for i in 1...4 { b[i] = 0x80 }
        b[8] = 0x08
        b[32] = 0x80
        b[36] = 0x80
        return b
    }()

    static func report(_ edit: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
        var b = idle
        edit(&b)
        return b
    }

    /// Button 2 (byte 8, bit 5).
    static let button2: (inout [UInt8]) -> Void = { $0[8] |= 0x20 }

    /// A report with a counter in bytes 28 to 31 and a wobble in bytes 16 to 27 (motion, like a live controller's).
    static func moving(_ n: Int, _ edit: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
        var b = idle
        for k in 0..<4 { b[28 + k] = UInt8((n >> (8 * k)) & 0xff) }
        for k in 16..<28 { b[k] = UInt8(truncatingIfNeeded: n &* (k - 10)) }
        edit(&b)
        return b
    }

    static func interface(src: Int = 0, product: Int = productId, descriptor: HIDReportDescriptor? = gamepad, name: String = productName,
                          programs: [String] = ["Some Program"], usagePage: Int = 0x01, usage: Int = 0x05,
                          descriptorHex: String = "", bcdDevice: Int = 0x0402) -> DevDeviceInterface {
        DevDeviceInterface(src: src, vendorId: vendorId, productId: product, productString: name, bcdDevice: bcdDevice,
                           primaryUsagePage: usagePage, primaryUsage: usage,
                           usagePairs: [DevUsagePair(usagePage: usagePage, usage: usage)],
                           maxInputReportSize: 64, maxOutputReportSize: 64, maxFeatureReportSize: 63,
                           descriptorSha256: String(repeating: "ab", count: 32), otherPrograms: programs, descriptor: descriptor,
                           descriptorHex: descriptorHex)
    }

    // MARK: Steps and templates

    static func ask(_ id: String = "q", seconds: Double? = nil, choices: [String] = ["Nothing changed", "Something else", "Not sure"],
                    consent: Bool = false) -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: "Question \(id)", seconds: seconds)
        var e = DevExpect(); e.choices = .list(choices); s.expect = e
        if consent { s.consent = true }
        return s
    }

    static func listen(_ id: String = "l", seconds: Double = 2, learn: Bool = false, noPress: Double? = nil, ready: Double = 0) -> DevStep {
        var s = DevStep(id: id, kind: .listen, title: "Listen \(id)", detail: "Do the thing.", seconds: seconds, readySeconds: ready)
        var e = DevExpect()
        if learn { e.learnNoise = true }
        e.noPressSeconds = noPress
        if learn || noPress != nil { s.expect = e }
        return s
    }

    static func template(_ steps: [DevStep], id: String = "listen-test", device: String? = nil, productIds: [Int] = [productId, otherProductId],
                         usagePages: [Int]? = [0x0001, 0xff42]) -> DevTemplate {
        DevTemplate(id: id, title: "Listen test", device: device ?? DeviceRegistry.listed[0].id,
                    match: DevMatch(vendorId: vendorId, productIds: productIds, usagePages: usagePages), steps: steps)
    }
}

// MARK: - A scripted world for the run core

/// The runner with a fake clock and a stream of reports that repeats `current` every `period` ms (250 a second at 4 ms).
final class ListenRig {
    var core = DevRunCore()
    var now: UInt64 = 10_000_000_000
    var log: [DevRunCore.Action] = []
    var current: [UInt8] = ListenFixtures.idle
    /// While false no report is sent (the receiver went quiet).
    var streaming = true
    var src = 0
    var id = 1
    /// Called for every report to be sent: a test makes the stream move by changing `current` here.
    var perReport: ((ListenRig, Int) -> Void)?
    private var count = 0

    @discardableResult
    func send(_ e: DevRunCore.Event) -> [DevRunCore.Action] {
        let a = core.handle(e, now: now)
        log += a
        return a
    }

    func start(_ template: DevTemplate, header: DevRunHeader = DevRunHeader(), attach: Bool = true) {
        let setup = DevRunSetup(target: .inApp, template: template, steps: DevResolvedStep.listening(template: template),
                                mapping: ControlMapping(), allControlIDs: [], header: header, startedAt: Date(), t0Ns: now, nowNs: now)
        send(.start(setup))
        if attach { self.attach(ListenFixtures.interface(src: src)) }
    }

    func attach(_ info: DevDeviceInterface) { send(.deviceInterface(.attached(info), tNs: now)) }
    func detach(_ src: Int) { send(.deviceInterface(.detached(src: src), tNs: now)) }

    func advance(_ ms: Double, every period: Double = 4) {
        var left = ms
        while left > 0 {
            let d = min(period, left)
            now += UInt64(d * 1e6)
            if streaming {
                count += 1
                perReport?(self, count)
                send(.deviceReport(src: src, id: id, bytes: current, tNs: now))
            }
            send(.tick(now))
            left -= d
        }
    }

    // MARK: Reading the run

    var instruction: (title: String, detail: String)? {
        for a in log.reversed() { if case .setInstruction(let t, let d, _, _) = a { return (t, d) } }
        return nil
    }

    var phase: DevRunCore.Phase? {
        if case .step(_, let p) = core.state { return p }
        return nil
    }

    func attempt(_ step: Int, pass: Int = 0) -> DevAttempt? { core.results[pass][step]?.attempts.last(where: { !$0.superseded }) }

    var reports: [DevRunReport] { log.compactMap { if case .writeReport(let r, _) = $0 { return r } else { return nil } } }

    /// Actions that would switch a path, take a lease or send something to a controller: a listening run has none.
    var forbiddenActions: [DevRunCore.Action] {
        log.filter {
            switch $0 {
            case .takeSnapshot, .writePath, .restorePath, .controllerOps, .grantConsent, .restoreController, .setPowerCycleSuspended: return true
            default: return false
            }
        }
    }

    var liveListen: DevListenLive? {
        for a in log.reversed() { if case .setLiveStrip(let s) = a, let l = s.listen { return l } }
        return nil
    }
}

// MARK: - Fakes for the session

@MainActor
final class FakeRawTap: DevRawTapping {
    var onInterface: ((DevInterfaceChange, UInt64) -> Void)?
    var onReport: ((Int, Int, [UInt8], UInt64) -> Void)?
    private(set) var starts = 0
    private(set) var stops = 0
    let match: DevMatch
    let firstSource: Int

    init(match: DevMatch, firstSource: Int) { self.match = match; self.firstSource = firstSource }

    func start() { starts += 1 }
    func stop() { stops += 1 }

    func attach(_ info: DevDeviceInterface) { onInterface?(.attached(info), LatencyMeter.nowNs()) }
    func detach(_ src: Int) { onInterface?(.detached(src: src), LatencyMeter.nowNs()) }
    func report(src: Int = 0, id: Int = 1, _ bytes: [UInt8]) { onReport?(src, id, bytes, LatencyMeter.nowNs()) }
}

@MainActor
final class FakeUSBWatcher: DevUSBWatching {
    var onObservation: ((DevUSBObservation, UInt64) -> Void)?
    private(set) var starts = 0
    private(set) var stops = 0
    let vendorId: Int
    init(vendorId: Int) { self.vendorId = vendorId }
    func start() { starts += 1 }
    func stop() { stops += 1 }
    func emit(_ o: DevUSBObservation) { onObservation?(o, LatencyMeter.nowNs()) }
}

/// Counts every call: a listening run must make none.
final class RecordingPathControl: DevInputPathControlling {
    private(set) var calls: [String] = []
    func snapshot() -> DevPathSnapshot { calls.append("snapshot"); return DevPathSnapshot() }
    func storedInputPath() -> String? { calls.append("storedInputPath"); return nil }
    func write(path: String) { calls.append("write") }
    func restore(_ snapshot: DevPathSnapshot) { calls.append("restore") }
    func writeMarker(_ marker: DevInflightMarker) throws { calls.append("writeMarker") }
    func readMarker() -> DevInflightMarker? { calls.append("readMarker"); return nil }
    func removeMarker() { calls.append("removeMarker") }
}
