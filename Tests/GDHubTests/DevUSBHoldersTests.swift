import XCTest
@testable import GDHub

/// `watchUSBHolders` (docs/plans/omega-plan.md V3.5, P4; docs/protocol/developer-mode-files.md, "Listening runs"): a listening run records,
/// at the start and at the end of every step, who holds each watched USB interface of the matched devices. The registry is a fake here that
/// counts what it is asked; nothing is opened, and a record never carries a pid.

/// A registry that answers from a list and counts its reads. It has no way to open anything.
final class FakeHolderRegistry: DevUSBHolderRegistry {
    var reads: [DevUSBHolderRead] = []
    private(set) var calls: [(vendor: Int, products: [Int])] = []

    func interfaces(vendorId: Int, productIds: [Int]) -> [DevUSBHolderRead] {
        calls.append((vendorId, productIds))
        return reads.filter { productIds.contains($0.product) }
    }

    static let xbox = DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)

    static func read(product: Int = 0x3a2a, number: Int = 5, cls: Int = 255, sub: Int = 93, proto: Int = 1, _ creators: [String] = [])
        -> DevUSBHolderRead {
        DevUSBHolderRead(product: product, usb: DevUSBInterfaceClass(number: number, interfaceClass: cls, subClass: sub, interfaceProtocol: proto),
                         creators: creators)
    }
}

final class DevUSBHoldersTests: XCTestCase {
    private typealias F = ListenFixtures

    private func template(_ steps: [DevStep], watch: [DevUSBInterfaceMatch]? = [FakeHolderRegistry.xbox]) -> DevTemplate {
        var t = F.template(steps, usagePages: nil)
        t.watchUSBHolders = watch
        return t
    }

    // MARK: Names

    func testTheNamesHaveNoPidAreKeptOnceAndInOrder() {
        XCTAssertEqual(DevUSBHolders.names(["pid 612, steam_osx", "pid 9, Shadow", "pid 700, steam_osx", "pid 4,   "]), ["steam_osx", "Shadow"])
        XCTAssertEqual(DevUSBHolders.names(["GeForceNOW"]), ["GeForceNOW"], "text without the prefix is the name as it stands")
        XCTAssertEqual(DevUSBHolders.names([]), [])
        for name in DevUSBHolders.names(["pid 31337, steam_osx"]) { XCTAssertFalse(name.contains("31337")) }
    }

    func testTheSamplerKeepsOnlyTheWatchedClassesOfTheMatchedProductsInOrder() {
        let registry = FakeHolderRegistry()
        registry.reads = [FakeHolderRegistry.read(number: 5, ["pid 1, steam_osx"]),
                          FakeHolderRegistry.read(product: 0x3a28, number: 5, ["pid 2, Shadow"]),
                          FakeHolderRegistry.read(number: 3, cls: 3, sub: 1, proto: 2, ["pid 3, Karabiner"]),
                          FakeHolderRegistry.read(product: 0x0001, number: 5, ["pid 4, Other"])]
        let match = DevMatch(vendorId: 0x1b1c, productIds: [0x3a2a, 0x3a28])
        let reads = DevUSBHolders.sampler(registry: registry, match: match, watch: [FakeHolderRegistry.xbox])()
        XCTAssertEqual(reads.map(\.product), [0x3a28, 0x3a2a])
        XCTAssertEqual(reads.map(\.holders), [["Shadow"], ["steam_osx"]])
        XCTAssertEqual(reads.map(\.classText), ["255/93/1", "255/93/1"])
        XCTAssertEqual(registry.calls.count, 1)
        XCTAssertEqual(registry.calls[0].vendor, 0x1b1c)
        XCTAssertEqual(registry.calls[0].products, [0x3a2a, 0x3a28])
    }

    func testARecordIsTheProductAsHexTheClassTripleAndTheNamesAndItsJSONHasNoPid() throws {
        let records = DevUSBHolders.records([FakeHolderRegistry.read(["pid 612, steam_osx"]), FakeHolderRegistry.read(number: 6)], at: "start", t: -3.5)
        XCTAssertEqual(records, [DevUSBHolderRecord(t: -3.5, at: "start", product: "0x3a2a", interfaceNumber: 5, interface: "255/93/1",
                                                    holders: ["steam_osx"]),
                                 DevUSBHolderRecord(t: -3.5, at: "start", product: "0x3a2a", interfaceNumber: 6, interface: "255/93/1", holders: [])])
        let text = String(decoding: try JSONEncoder().encode(records), as: UTF8.self)
        XCTAssertFalse(text.contains("612")); XCTAssertFalse(text.contains("pid"))
    }

    // MARK: The template field

    func testTheFieldRoundTripsIsLeftOutWhenNilAndIsValidated() throws {
        var t = template([F.ask()])
        let back = try DevTemplate.decode(t.encoded())
        XCTAssertEqual(back.watchUSBHolders, [FakeHolderRegistry.xbox])
        XCTAssertEqual(back, t)
        XCTAssertTrue(String(decoding: try t.encoded(), as: UTF8.self).contains("\"watchUSBHolders\""))
        XCTAssertEqual(t.validation(layout: nil).errors, [])
        t.watchUSBHolders = nil
        XCTAssertFalse(String(decoding: try t.encoded(), as: UTF8.self).contains("watchUSBHolders"), "a template without it keeps its bytes")
        t.watchUSBHolders = []
        XCTAssertTrue(t.validation(layout: nil).errors.contains { $0.contains("watchUSBHolders is empty") })
        var plain = DevTemplate(id: "x", title: "x", steps: [DevStep(id: "s", kind: .rest, title: "t", seconds: 1)])
        plain.watchUSBHolders = [FakeHolderRegistry.xbox]
        XCTAssertTrue(plain.validation(layout: nil).errors.contains { $0.contains("watchUSBHolders belongs to a listening template") })
    }

    // MARK: The run core

    func testHoldersAreRecordedAtTheStartAndTheEndOfEveryStepWithTheTimesFromTheStepsBase() throws {
        let registry = FakeHolderRegistry()
        registry.reads = [FakeHolderRegistry.read([])]
        let rig = ListenRig()
        let sampler = DevUSBHolders.sampler(registry: registry, match: DevMatch(vendorId: F.vendorId, productIds: [0x3a2a]),
                                            watch: [FakeHolderRegistry.xbox])
        rig.start(template([F.ask("q1"), F.listen("l1", seconds: 1), F.ask("q2")]), usbHolders: sampler)
        XCTAssertEqual(registry.calls.count, 1, "the first step's start")
        rig.advance(500)
        registry.reads = [FakeHolderRegistry.read(["pid 612, steam_osx"])]
        rig.send(.answer("Nothing changed"))
        let first = try XCTUnwrap(rig.attempt(0)?.usbHolders)
        XCTAssertEqual(first.map(\.at), ["start", "end"])
        XCTAssertEqual(first.map(\.holders), [[], ["steam_osx"]], "nobody at the start, steam_osx at the end")
        XCTAssertEqual(first.map(\.product), ["0x3a2a", "0x3a2a"])
        XCTAssertEqual(first.map(\.interface), ["255/93/1", "255/93/1"])
        XCTAssertEqual(first.map(\.interfaceNumber), [5, 5])
        XCTAssertEqual(first[0].t, 0, accuracy: 0.001)
        XCTAssertEqual(first[1].t, 500, accuracy: 30)
        // The window step: its start is the previous step's end reading's moment, and it ends with its own reading.
        rig.advance(2500)
        let second = try XCTUnwrap(rig.attempt(1)?.usbHolders)
        XCTAssertEqual(second.map(\.at), ["start", "end"])
        XCTAssertEqual(second.map(\.holders), [["steam_osx"], ["steam_osx"]])
        XCTAssertLessThan(second[0].t, second[1].t)
        registry.reads = [FakeHolderRegistry.read([])]
        rig.send(.answer("Nothing changed"))
        XCTAssertEqual(rig.core.state, .finished)
        XCTAssertEqual(try XCTUnwrap(rig.attempt(2)?.usbHolders).map(\.holders), [["steam_osx"], []])
        // Two readings per step plus the first step's start only: the registry was not read in between.
        XCTAssertEqual(registry.calls.count, 6)
    }

    func testAStepStoppedEarlyStillGetsItsEndReadingAndTheReportCarriesBoth() throws {
        let registry = FakeHolderRegistry()
        registry.reads = [FakeHolderRegistry.read(["pid 8, Shadow"])]
        let rig = ListenRig()
        rig.start(template([F.ask("q1")]), usbHolders: DevUSBHolders.sampler(registry: registry, match: DevMatch(vendorId: F.vendorId, productIds: [0x3a2a]),
                                                                              watch: [FakeHolderRegistry.xbox]))
        rig.advance(100)
        rig.send(.stop)
        let written = try XCTUnwrap(rig.reports.last)
        let attempt = try XCTUnwrap(written.steps.first?.attempts.last)
        XCTAssertEqual(attempt.usbHolders?.map(\.at), ["start", "end"])
        let data = try JSONEncoder().encode(written)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"usbHolders\""))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("pid"))
    }

    func testNoReadingIsMadeWithoutTheFieldOrWithoutASampler() throws {
        let registry = FakeHolderRegistry()
        let sampler = DevUSBHolders.sampler(registry: registry, match: DevMatch(vendorId: F.vendorId, productIds: [0x3a2a]),
                                            watch: [FakeHolderRegistry.xbox])
        let rig = ListenRig()
        rig.start(template([F.ask("q1")], watch: nil), usbHolders: sampler)
        rig.send(.answer("Nothing changed"))
        XCTAssertEqual(registry.calls.count, 0, "a template without the field never reads the registry")
        XCTAssertNil(rig.attempt(0)?.usbHolders)
        let rig2 = ListenRig()
        rig2.start(template([F.ask("q1")]))
        rig2.send(.answer("Nothing changed"))
        XCTAssertNil(rig2.attempt(0)?.usbHolders, "the field with no sampler records nothing")
    }

    func testNothingIsRecordedWhenNoWatchedInterfaceIsThere() throws {
        let registry = FakeHolderRegistry()
        let rig = ListenRig()
        rig.start(template([F.ask("q1")]), usbHolders: DevUSBHolders.sampler(registry: registry,
                                                                               match: DevMatch(vendorId: F.vendorId, productIds: [0x3a2a]),
                                                                               watch: [FakeHolderRegistry.xbox]))
        rig.send(.answer("Nothing changed"))
        XCTAssertNil(rig.attempt(0)?.usbHolders)
    }

    func testTheRunNeverTouchesAnythingButTheRegistryReadingAndOpensNoController() throws {
        let registry = FakeHolderRegistry()
        registry.reads = [FakeHolderRegistry.read(["pid 1, steam_osx"])]
        let rig = ListenRig()
        rig.start(template([F.ask("q1"), F.listen("l1", seconds: 1)]),
                  usbHolders: DevUSBHolders.sampler(registry: registry, match: DevMatch(vendorId: F.vendorId, productIds: [0x3a2a]),
                                                    watch: [FakeHolderRegistry.xbox]))
        rig.send(.answer("Nothing changed"))
        rig.advance(2500)
        XCTAssertTrue(rig.forbiddenActions.isEmpty)
    }

    // MARK: The registry reader (read-only, and safe to call with nothing plugged in)

    func testTheRealRegistryReaderAnswersNothingForAVendorNobodyHas() {
        XCTAssertEqual(DevUSBRegistryHolders().interfaces(vendorId: 0xfffe, productIds: [1, 2]), [])
    }
}

// MARK: - The session

@MainActor
final class DevUSBHoldersSessionTests: XCTestCase {
    private typealias F = ListenFixtures
    private var work: URL!
    private var hosts: [ListedDevice] = []
    private var sessions: [DevSession] = []
    private var taps: [FakeRawTap] = []
    private var usbTaps: [FakeUSBInterfaceTap] = []

    override func setUp() async throws {
        try await super.setUp()
        work = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("holders-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for s in sessions { s.shutDown() }
        sessions = []
        hosts = []
        try? FileManager.default.removeItem(at: work)
        try await super.tearDown()
    }

    private func driver() -> DriverManager {
        let plist = work.appendingPathComponent("agent-\(UUID().uuidString).plist")
        FileManager.default.createFile(atPath: plist.path, contents: Data("x".utf8))
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        return DriverManager(mode: .inApp, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist),
                             embeddedBuild: "17", arguments: [])
    }

    private func session(_ t: DevTemplate, registry: FakeHolderRegistry) throws -> DevSession {
        let dir = work.appendingPathComponent("scripts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try t.encoded().write(to: dir.appendingPathComponent("\(t.id).json"))
        let host = ListedDevice(description: DeviceRegistry.listed[0])
        hosts.append(host)
        let s = DevSession(listed: host, driver: driver(), defaults: UserDefaults(suiteName: "gdhub-holders-\(UUID().uuidString)")!,
                           templateFolder: dir, reportDirectory: work.appendingPathComponent("reports", isDirectory: true),
                           pathControl: RecordingPathControl(),
                           rawTapFactory: { [unowned self] m, first in let x = FakeRawTap(match: m, firstSource: first); taps.append(x); return x },
                           usbWatcherFactory: { FakeUSBWatcher(vendorId: $0) },
                           usbInterfaceTapFactory: { [unowned self] m, first in let x = FakeUSBInterfaceTap(match: m, firstSource: first); usbTaps.append(x); return x },
                           audioWatcherFactory: { FakeAudioWatcher() },
                           usbHolderRegistry: registry)
        sessions.append(s)
        s.selectedTemplateID = t.id
        return s
    }

    func testARunOfATemplateWithTheFieldRecordsTheHoldersInItsReportAndOpensNoInterfaceTap() throws {
        let registry = FakeHolderRegistry()
        registry.reads = [FakeHolderRegistry.read(["pid 612, steam_osx"])]
        var t = F.template([F.ask("q1")], productIds: [0x3a2a], usagePages: nil)
        t.watchUSBHolders = [FakeHolderRegistry.xbox]
        let s = try session(t, registry: registry)
        s.start()
        XCTAssertTrue(s.isListeningTapOpen)
        XCTAssertFalse(s.isUSBInterfaceTapOpen, "the template lists no usbInterfaces: nothing opens the interface")
        XCTAssertTrue(usbTaps.isEmpty)
        s.answer("Nothing changed")
        XCTAssertFalse(s.isRunning)
        let report = try XCTUnwrap(DevRunReport.decode(try Data(contentsOf: XCTUnwrap(s.lastReportURL))))
        let holders = try XCTUnwrap(report.steps[0].attempts.last?.usbHolders)
        XCTAssertEqual(holders.map(\.holders), [["steam_osx"], ["steam_osx"]])
        XCTAssertEqual(holders.map(\.at), ["start", "end"])
        XCTAssertFalse(String(decoding: try Data(contentsOf: XCTUnwrap(s.lastReportURL)), as: UTF8.self).contains("pid 612"))
    }

    func testARunOfATemplateWithoutTheFieldNeverAsksTheRegistry() throws {
        let registry = FakeHolderRegistry()
        let s = try session(F.template([F.ask("q1")], productIds: [0x3a2a], usagePages: nil), registry: registry)
        s.start()
        s.answer("Nothing changed")
        XCTAssertEqual(registry.calls.count, 0)
    }
}
