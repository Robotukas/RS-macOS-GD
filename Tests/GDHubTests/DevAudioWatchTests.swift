import XCTest
@testable import GDHub

/// The sound-device watch of a listening run (`watchAudio`; docs/protocol/developer-mode-files.md, "Listening runs") and the Omega's row 8
/// that uses it. The CoreAudio side is a fake backend that counts every listener it hands out and takes back; nothing here reads or
/// listens to a real sound device, and nothing here can set one (the source scans say so for the code itself).

// MARK: - Fakes

@MainActor
final class FakeAudioBackend: DevAudioBackend {
    struct Device {
        var name: String
        var inputChannels = 0
        var outputChannels = 2
        var values: [DevAudioProperty: Double] = [:]
        var order: [DevAudioProperty] = []

        mutating func set(_ p: DevAudioProperty, _ v: Double) {
            if values[p] == nil { order.append(p) }
            values[p] = v
        }
    }

    var devices: [UInt32: Device] = [:]
    var deviceOrder: [UInt32] = []
    var defaultOutput: UInt32?
    var defaultInput: UInt32?
    private var devicesHandlers: [Int: () -> Void] = [:]
    private var propertyHandlers: [Int: (UInt32, DevAudioProperty, () -> Void)] = [:]
    private var systemHandlers: [Int: (DevAudioSystemEvent, () -> Void)] = [:]
    private var next = 1
    private(set) var added = 0
    private(set) var removed = 0
    private(set) var reads = 0

    var listenerCount: Int { propertyHandlers.count + systemHandlers.count }

    static let outVolume = DevAudioProperty(scope: .output, kind: .volume, channel: 0)
    static let outMute = DevAudioProperty(scope: .output, kind: .mute, channel: 0)
    static let inVolume = DevAudioProperty(scope: .input, kind: .volume, channel: 0)
    static let inMute = DevAudioProperty(scope: .input, kind: .mute, channel: 0)

    func add(_ id: UInt32, _ d: Device) {
        devices[id] = d
        if !deviceOrder.contains(id) { deviceOrder.append(id) }
    }

    /// An output-and-input headset-like device with volume and mute on both sides.
    static func receiver(_ name: String = "TEST RECEIVER", volume: Double = 0.4) -> Device {
        var d = Device(name: name, inputChannels: 1, outputChannels: 2)
        d.set(outVolume, volume); d.set(outMute, 0); d.set(inVolume, 0.8); d.set(inMute, 0)
        d.set(DevAudioProperty(scope: .output, kind: .volume, channel: 1), volume)
        d.set(DevAudioProperty(scope: .output, kind: .volume, channel: 2), volume)
        return d
    }

    func deviceIDs() -> [UInt32] { deviceOrder }
    func name(_ device: UInt32) -> String? { devices[device]?.name }
    func channels(_ device: UInt32, _ scope: DevAudioScope) -> Int {
        scope == .output ? devices[device]?.outputChannels ?? 0 : devices[device]?.inputChannels ?? 0
    }
    func defaultDevice(_ scope: DevAudioScope) -> UInt32? { scope == .output ? defaultOutput : defaultInput }
    func properties(_ device: UInt32) -> [DevAudioProperty] { devices[device]?.order ?? [] }
    func read(_ device: UInt32, _ property: DevAudioProperty) -> Double? { reads += 1; return devices[device]?.values[property] }

    func listen(_ device: UInt32, _ property: DevAudioProperty, _ handler: @escaping @MainActor () -> Void) -> Int? {
        let t = next; next += 1; added += 1
        propertyHandlers[t] = (device, property, { MainActor.assumeIsolated { handler() } })
        return t
    }

    func listenSystem(_ event: DevAudioSystemEvent, _ handler: @escaping @MainActor () -> Void) -> Int? {
        let t = next; next += 1; added += 1
        systemHandlers[t] = (event, { MainActor.assumeIsolated { handler() } })
        return t
    }

    func removeListener(_ token: Int) {
        if propertyHandlers.removeValue(forKey: token) != nil || systemHandlers.removeValue(forKey: token) != nil { removed += 1 }
    }

    // MARK: Driving it

    /// Changes a value and tells every listener on that property of that device (a removed listener is not called).
    func change(_ device: UInt32, _ p: DevAudioProperty, to value: Double) {
        devices[device]?.set(p, value)
        notify(device, p)
    }

    func notify(_ device: UInt32, _ p: DevAudioProperty) {
        for (_, h) in propertyHandlers where h.0 == device && h.1 == p { h.2() }
    }

    func fire(_ event: DevAudioSystemEvent) {
        for (_, h) in systemHandlers where h.0 == event { h.1() }
    }

    func listeners(on device: UInt32) -> Int { propertyHandlers.values.filter { $0.0 == device }.count }
}

@MainActor
final class FakeAudioWatcher: DevAudioWatching {
    var onDevices: (([DevAudioDeviceBlock], UInt64) -> Void)?
    var onChange: ((DevAudioEvent, UInt64) -> Void)?
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var names: [String] = []
    func start() { starts += 1 }
    func stop() { stops += 1 }
    func addProductName(_ name: String) { names.append(name) }
    func devices(_ blocks: [DevAudioDeviceBlock]) { onDevices?(blocks, LatencyMeter.nowNs()) }
    func change(_ e: DevAudioEvent) { onChange?(e, LatencyMeter.nowNs()) }
}

// MARK: - The watcher

@MainActor
final class DevAudioWatcherTests: XCTestCase {
    private typealias B = FakeAudioBackend
    private var backend: B!
    private var watcher: DevAudioWatcher!
    private var blocks: [DevAudioDeviceBlock] = []
    private var events: [DevAudioEvent] = []

    override func setUp() async throws {
        try await super.setUp()
        backend = B()
        backend.add(1, B.receiver("TEST RECEIVER", volume: 0.4))
        var speakers = B.Device(name: "Speakers", inputChannels: 0, outputChannels: 2)
        speakers.set(B.outVolume, 0.25)
        backend.add(2, speakers)
        var mic = B.Device(name: "Built-in Microphone", inputChannels: 1, outputChannels: 0)
        mic.set(B.inVolume, 0.6)
        backend.add(3, mic)
        backend.add(4, B.Device(name: "Something Else Entirely", inputChannels: 0, outputChannels: 2))
        backend.defaultOutput = 2
        backend.defaultInput = 3
        watcher = DevAudioWatcher(backend: backend)
        watcher.onDevices = { [unowned self] b, _ in blocks += b }
        watcher.onChange = { [unowned self] e, _ in events.append(e) }
    }

    override func tearDown() async throws {
        watcher.stop()
        try await super.tearDown()
    }

    func testTheMatchRuleIsEqualOrContainsIgnoringCaseAndEmptyNamesMatchNothing() {
        XCTAssertTrue(DevAudioMatch.matches(device: "TEST RECEIVER", products: ["TEST RECEIVER"]))
        XCTAssertTrue(DevAudioMatch.matches(device: "Test Receiver (USB)", products: ["test receiver"]))
        XCTAssertFalse(DevAudioMatch.matches(device: "Speakers", products: ["TEST RECEIVER"]))
        XCTAssertFalse(DevAudioMatch.matches(device: "Speakers", products: [""]))
        XCTAssertFalse(DevAudioMatch.matches(device: "Speakers", products: ["  "]))
        XCTAssertFalse(DevAudioMatch.matches(device: "", products: [""]))
        XCTAssertFalse(DevAudioMatch.matches(device: "Speakers", products: []))
    }

    func testStartWatchesTheDefaultsAndRecordsTheirValuesAtTheStart() {
        watcher.start()
        XCTAssertEqual(blocks.map(\.name), ["Speakers", "Built-in Microphone"], "the defaults, output then input; nothing is matched yet")
        XCTAssertEqual(blocks.map(\.index), [0, 1])
        XCTAssertEqual(blocks[0].roles, ["default output"])
        XCTAssertEqual(blocks[1].roles, ["default input"])
        XCTAssertEqual(blocks[0].atStart, [DevAudioReading(scope: .output, property: .volume, channel: 0, value: 0.25)])
        XCTAssertEqual(blocks[0].outputChannels, 2); XCTAssertEqual(blocks[0].inputChannels, 0)
        XCTAssertEqual(blocks[1].inputChannels, 1)
        XCTAssertEqual(watcher.watchedNames, ["Speakers", "Built-in Microphone"])
        XCTAssertEqual(backend.listeners(on: 4), 0, "a device that is neither default nor matched is not watched")
    }

    func testTwoDevicesWithOneNameAreBothWatchedAndToldApartByDirection() {
        var out = B.Device(name: "SAME RECEIVER", inputChannels: 0, outputChannels: 2)
        out.set(B.outVolume, 0.4)
        var mic = B.Device(name: "SAME RECEIVER", inputChannels: 1, outputChannels: 0)
        mic.set(B.inVolume, 0.8)
        backend.add(20, out)
        backend.add(21, mic)
        watcher.addProductName("SAME RECEIVER")
        watcher.start()
        let same = blocks.filter { $0.name.hasPrefix("SAME RECEIVER") }
        XCTAssertEqual(same.map(\.name), ["SAME RECEIVER (output)", "SAME RECEIVER (input)"])
        XCTAssertEqual(same.map(\.objectId), [20, 21])
        XCTAssertEqual(same.map(\.roles), [["matched"], ["matched"]], "the match still uses the real name")
        XCTAssertEqual(backend.listeners(on: 20), 1)
        XCTAssertEqual(backend.listeners(on: 21), 1)
        backend.change(20, B.outVolume, to: 0.5)
        backend.change(21, B.inVolume, to: 0.3)
        XCTAssertEqual(events.map(\.device), ["SAME RECEIVER (output)", "SAME RECEIVER (input)"])
        XCTAssertEqual(DevAudioText.line(events[1]), "sound: SAME RECEIVER (input) input volume 0.80 → 0.30")
    }

    func testAUniqueNameIsLeftAsItIs() {
        watcher.start()
        XCTAssertEqual(blocks.map(\.name), ["Speakers", "Built-in Microphone"])
    }

    func testAProductNameAddsTheDevicesNamedLikeItWithPerChannelPropertiesAndTheStartingValues() {
        watcher.addProductName("TEST RECEIVER")          // before start: remembered
        watcher.start()
        XCTAssertEqual(blocks.map(\.name), ["Speakers", "Built-in Microphone", "TEST RECEIVER"])
        let r = blocks[2]
        XCTAssertEqual(r.roles, ["matched"])
        XCTAssertEqual(r.inputChannels, 1); XCTAssertEqual(r.outputChannels, 2)
        XCTAssertEqual(r.atStart.count, 6, "output volume (main and two channels), output mute, input volume and mute")
        XCTAssertTrue(r.atStart.contains(DevAudioReading(scope: .output, property: .volume, channel: 1, value: 0.4)))
        XCTAssertTrue(r.atStart.contains(DevAudioReading(scope: .input, property: .mute, channel: 0, value: 0)))
        XCTAssertEqual(backend.listeners(on: 1), 6)
    }

    func testAProductNameLearnedAfterTheStartAddsTheDeviceLater() {
        watcher.start()
        XCTAssertEqual(blocks.count, 2)
        watcher.addProductName("TEST RECEIVER")
        XCTAssertEqual(blocks.map(\.name).last, "TEST RECEIVER")
        watcher.addProductName("TEST RECEIVER")
        watcher.addProductName("")
        XCTAssertEqual(blocks.count, 3, "a name already known, or an empty one, changes nothing")
    }

    func testADeviceThatAppearsLaterIsPickedUpWhenTheDeviceListChanges() {
        watcher.addProductName("NEW HEADSET")
        watcher.start()
        XCTAssertFalse(blocks.contains { $0.name == "NEW HEADSET" })
        backend.add(9, B.receiver("NEW HEADSET (USB)"))
        backend.fire(.devices)
        XCTAssertEqual(blocks.last?.name, "NEW HEADSET (USB)")
        XCTAssertEqual(blocks.last?.roles, ["matched"])
    }

    func testARealChangeIsAnEventWithTheValueBeforeAndANotificationWithNothingChangedIsNot() {
        watcher.addProductName("TEST RECEIVER")
        watcher.start()
        backend.change(1, B.outVolume, to: 0.46)
        XCTAssertEqual(events, [DevAudioEvent(device: "TEST RECEIVER", scope: .output, property: .volume, channel: 0, value: 0.46, from: 0.4)])
        backend.notify(1, B.outVolume)                       // fired again, same value
        XCTAssertEqual(events.count, 1)
        backend.change(1, B.outVolume, to: 0.46 + 1e-9)       // below a float's step
        XCTAssertEqual(events.count, 1)
        backend.change(1, B.outMute, to: 1)
        XCTAssertEqual(events.last, DevAudioEvent(device: "TEST RECEIVER", scope: .output, property: .mute, channel: 0, value: 1, from: 0))
        backend.change(1, B.inVolume, to: 0.7)
        XCTAssertEqual(events.last?.scope, .input)
        XCTAssertEqual(events.last?.from, 0.8)
        backend.change(1, DevAudioProperty(scope: .output, kind: .volume, channel: 2), to: 0.5)
        XCTAssertEqual(events.last?.channel, 2)
        XCTAssertEqual(events.count, 4)
    }

    func testAChangeOnAnUnwatchedDeviceIsNeverHeard() {
        watcher.start()
        backend.change(4, B.outVolume, to: 0.9)
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(backend.listeners(on: 4), 0)
    }

    func testAChangeOfTheDefaultDeviceIsAnEventAndTheNewDefaultIsWatched() {
        watcher.start()
        var headset = B.Device(name: "Headset", inputChannels: 0, outputChannels: 2)
        headset.set(B.outVolume, 0.5)
        backend.add(5, headset)
        backend.defaultOutput = 5
        backend.fire(.defaultOutput)
        XCTAssertEqual(events, [DevAudioEvent(device: "Headset", scope: .output, property: .defaultDevice, value: 1)])
        XCTAssertEqual(blocks.last?.name, "Headset")
        XCTAssertEqual(blocks.last?.roles, ["default output"])
        backend.change(5, B.outVolume, to: 0.55)
        XCTAssertEqual(events.last?.device, "Headset")
        XCTAssertEqual(events.last?.from, 0.5, "the value it had when the watch began on it")
        backend.fire(.defaultOutput)                        // nothing changed since
        XCTAssertEqual(events.filter { $0.property == .defaultDevice }.count, 1)
        XCTAssertEqual(DevAudioText.words(events[0]), "the default output is now Headset")
    }

    func testStopTakesBackEveryListenerAndNothingIsHeardAfterwards() {
        watcher.addProductName("TEST RECEIVER")
        watcher.start()
        XCTAssertGreaterThan(backend.listenerCount, 8)
        XCTAssertEqual(backend.added, backend.listenerCount)
        watcher.stop()
        XCTAssertEqual(backend.listenerCount, 0, "no listener is left on any device or on the system")
        XCTAssertEqual(backend.removed, backend.added)
        let before = events.count
        backend.change(1, B.outVolume, to: 0.9)
        backend.fire(.defaultOutput)
        XCTAssertEqual(events.count, before)
        watcher.stop()                                       // a second stop is harmless
        XCTAssertEqual(backend.removed, backend.added)
        // And it can start again, with the same balance.
        blocks = []
        watcher.start()
        XCTAssertFalse(blocks.isEmpty)
        watcher.stop()
        XCTAssertEqual(backend.listenerCount, 0)
        XCTAssertEqual(backend.removed, backend.added)
    }

    func testAnAddedProductNameAfterStopWatchesNothing() {
        watcher.start()
        watcher.stop()
        let added = backend.added
        watcher.addProductName("TEST RECEIVER")
        XCTAssertEqual(backend.added, added)
        XCTAssertEqual(backend.listenerCount, 0)
    }

    func testNoMoreThanTheCapIsWatched() {
        for i in 20..<40 { backend.add(UInt32(i), B.receiver("TEST RECEIVER \(i)")) }
        watcher.addProductName("TEST RECEIVER")
        watcher.start()
        XCTAssertEqual(watcher.watchedNames.count, DevAudioWatcher.maxDevices)
        watcher.stop()
        XCTAssertEqual(backend.listenerCount, 0)
    }

    func testTheWordsOfAChange() {
        func e(_ p: DevAudioKind, _ scope: DevAudioScope = .output, channel: Int = 0, value: Double, from: Double?) -> DevAudioEvent {
            DevAudioEvent(device: "TEST RECEIVER", scope: scope, property: p, channel: channel, value: value, from: from)
        }
        XCTAssertEqual(DevAudioText.line(e(.volume, value: 0.46, from: 0.4)), "sound: TEST RECEIVER output volume 0.40 → 0.46")
        XCTAssertEqual(DevAudioText.line(e(.mute, .input, value: 1, from: 0)), "sound: TEST RECEIVER input mute off → on")
        XCTAssertEqual(DevAudioText.line(e(.volume, channel: 2, value: 0.5, from: nil)), "sound: TEST RECEIVER output volume (channel 2) now 0.50")
        XCTAssertEqual(DevAudioText.line(e(.dataSource, value: 2, from: 1)), "sound: TEST RECEIVER output data source 1 → 2")
    }
}

// MARK: - The run core

@MainActor
final class DevAudioRunCoreTests: XCTestCase {
    private typealias F = ListenFixtures

    private func block(_ name: String = "TEST RECEIVER") -> DevAudioDeviceBlock {
        DevAudioDeviceBlock(name: name, roles: ["matched", "default output"], inputChannels: 1, outputChannels: 2,
                            atStart: [DevAudioReading(scope: .output, property: .volume, channel: 0, value: 0.4)])
    }

    private func event(_ v: Double, from: Double? = 0.4) -> DevAudioEvent {
        DevAudioEvent(device: "TEST RECEIVER", scope: .output, property: .volume, value: v, from: from)
    }

    private func rig(watch: Bool?, _ steps: [DevStep]) -> ListenRig {
        var t = F.template(steps)
        t.watchAudio = watch
        let r = ListenRig()
        r.start(t)
        return r
    }

    private func finish(_ r: ListenRig) {
        var n = 0
        while r.core.state != .finished, n < 2000 {
            n += 1
            if r.core.currentAsk != nil { r.send(.answer("Not sure")) } else { r.advance(100, every: 20) }
        }
    }

    func testAChangeInAWindowIsOnTheAttemptWithItsTimeFromTheWindowStartAndTheHeaderHasTheDevices() throws {
        let r = rig(watch: true, [F.listen("l", seconds: 2), F.ask("q")])
        r.send(.audioDevices([block()], tNs: r.now))
        for _ in 0..<400 where r.phase != .window { r.advance(4) }
        let windowStart = r.now
        r.advance(500)
        r.send(.audioChange(event(0.46), tNs: r.now))
        let at = r.now
        r.advance(300)
        r.send(.audioChange(DevAudioEvent(device: "TEST RECEIVER", scope: .output, property: .mute, value: 1, from: 0), tNs: r.now))
        finish(r)
        let a = try XCTUnwrap(r.attempt(0))
        let events = try XCTUnwrap(a.audioEvents)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].device, "TEST RECEIVER")
        XCTAssertEqual(events[0].value, 0.46)
        XCTAssertEqual(events[0].t, Double(at - windowStart) / 1e6, accuracy: 0.001)
        XCTAssertEqual(events[0].t, 500, accuracy: 25)
        XCTAssertEqual(events[1].t, 800, accuracy: 25)
        XCTAssertNil(a.audioEventsDropped)
        XCTAssertNil(r.attempt(1)?.audioEvents, "the question after it heard none")
        let header = try XCTUnwrap(r.reports.last?.header.audioDevices)
        XCTAssertEqual(header.map(\.name), ["TEST RECEIVER"])
        XCTAssertEqual(header[0].index, 0)
        XCTAssertEqual(header[0].atStart.first?.value, 0.4)
        XCTAssertNotNil(header[0].addedMs)
        XCTAssertEqual(r.forbiddenActions, [])
    }

    func testAChangeWhileAQuestionIsOpenIsKeptOnTheQuestion() throws {
        let r = rig(watch: true, [F.ask("q"), F.ask("q2")])
        r.advance(200)
        r.send(.audioChange(event(0.5), tNs: r.now))
        finish(r)
        XCTAssertEqual(r.attempt(0)?.audioEvents?.count, 1)
        XCTAssertNil(r.attempt(1)?.audioEvents)
    }

    func testATemplateWithoutWatchAudioRecordsNothingOfTheSoundEvenIfTold() throws {
        for flag in [nil, false] as [Bool?] {
            let r = rig(watch: flag, [F.listen("l", seconds: 1), F.ask("q")])
            r.send(.audioDevices([block()], tNs: r.now))
            for _ in 0..<400 where r.phase != .window { r.advance(4) }
            r.send(.audioChange(event(0.5), tNs: r.now))
            finish(r)
            XCTAssertNil(r.attempt(0)?.audioEvents)
            XCTAssertNil(r.reports.last?.header.audioDevices)
            let json = String(decoding: try XCTUnwrap(r.reports.last).encoded(), as: UTF8.self)
            XCTAssertFalse(json.contains("audio"), "no key of the sound watch in the report")
        }
    }

    func testTheSameDeviceTwiceIsOneEntryInTheHeader() throws {
        let r = rig(watch: true, [F.ask("q")])
        r.send(.audioDevices([block()], tNs: r.now))
        r.send(.audioDevices([block(), block("Speakers")], tNs: r.now))
        finish(r)
        XCTAssertEqual(r.reports.last?.header.audioDevices?.map(\.name), ["TEST RECEIVER", "Speakers"])
        XCTAssertEqual(r.reports.last?.header.audioDevices?.map(\.index), [0, 1])
    }

    func testTwoDevicesWithOneNameKeepBothBlocksAndTheirEventsApartAndNoObjectIdIsWritten() throws {
        func dev(_ name: String, _ id: UInt32, input: Int, output: Int) -> DevAudioDeviceBlock {
            DevAudioDeviceBlock(name: name, roles: ["matched"], inputChannels: input, outputChannels: output, atStart: [], objectId: id)
        }
        let r = rig(watch: true, [F.listen("l", seconds: 2), F.ask("q")])
        r.send(.audioDevices([dev("RX (output)", 20, input: 0, output: 2), dev("RX (input)", 21, input: 1, output: 0)], tNs: r.now))
        r.send(.audioDevices([dev("RX (input)", 21, input: 1, output: 0)], tNs: r.now))
        // Blocks that come with equal names (an older watcher) are told apart by their object ids.
        r.send(.audioDevices([dev("RX", 30, input: 0, output: 2), dev("RX", 31, input: 1, output: 0), dev("RX", 31, input: 1, output: 0)], tNs: r.now))
        for _ in 0..<400 where r.phase != .window { r.advance(4) }
        r.advance(100)
        r.send(.audioChange(DevAudioEvent(device: "RX (output)", scope: .output, property: .volume, value: 0.5, from: 0.4), tNs: r.now))
        r.advance(100)
        r.send(.audioChange(DevAudioEvent(device: "RX (input)", scope: .input, property: .mute, value: 1, from: 0), tNs: r.now))
        finish(r)
        let header = try XCTUnwrap(r.reports.last?.header.audioDevices)
        XCTAssertEqual(header.map(\.name), ["RX (output)", "RX (input)", "RX", "RX"])
        XCTAssertEqual(header.map(\.index), [0, 1, 2, 3])
        XCTAssertEqual(header.map(\.inputChannels), [0, 1, 0, 1])
        XCTAssertEqual(try XCTUnwrap(r.attempt(0)?.audioEvents).map(\.device), ["RX (output)", "RX (input)"])
        let json = String(decoding: try JSONEncoder().encode(header), as: UTF8.self)
        XCTAssertFalse(json.lowercased().contains("objectid"))
    }

    func testTheLiveLineAndSeenListShowAChangeAndAreBounded() throws {
        let r = rig(watch: true, [F.listen("l", seconds: 5), F.ask("q")])
        for _ in 0..<400 where r.phase != .window { r.advance(4) }
        r.advance(300)
        r.send(.audioChange(event(0.46), tNs: r.now))
        r.advance(400)
        let one = try XCTUnwrap(r.liveListen).seen
        XCTAssertTrue(one.contains("sound: TEST RECEIVER output volume 0.40 → 0.46"), "\(one)")
        for i in 0..<10 { r.send(.audioChange(event(0.5 + Double(i) / 100, from: 0.46), tNs: r.now)); r.advance(8) }
        r.advance(400)
        let many = try XCTUnwrap(r.liveListen).seen
        XCTAssertEqual(many.filter { $0.hasPrefix("sound:") }.count, 3, "the newest three")
        XCTAssertTrue(many.contains("and 8 earlier sound changes"), "\(many)")
        XCTAssertEqual(many.last { $0.hasPrefix("sound:") }, "sound: TEST RECEIVER output volume 0.46 → 0.59")
        XCTAssertLessThanOrEqual(many.count, 6)
    }

    func testAStepKeepsAtMostFourHundredChangesAndCountsTheRest() throws {
        var run = DevListenRun()
        XCTAssertFalse(run.note(audio: event(0.5), tNs: 1), "no step is open")
        run.beginStep(learning: false)
        for i in 0..<(DevListenRun.maxAudioEvents + 7) { XCTAssertTrue(run.note(audio: event(Double(i)), tNs: UInt64(1_000_000 * (i + 1)))) }
        XCTAssertEqual(run.peek().audioEvents.count, DevListenRun.maxAudioEvents)
        let rec = run.endStep(base: 1_000_000, endNs: 500_000_000)
        XCTAssertEqual(rec.audioEvents.count, 400)
        XCTAssertEqual(rec.audioDropped, 7)
        XCTAssertEqual(rec.audioEvents[2].t, 2, accuracy: 1e-9, "ms from the step's base")
    }

    func testAChangeAfterTheRunEndedIsIgnored() {
        let r = rig(watch: true, [F.ask("q")])
        finish(r)
        let n = r.reports.count
        r.send(.audioChange(event(0.9), tNs: r.now))
        r.send(.audioDevices([block()], tNs: r.now))
        XCTAssertEqual(r.reports.count, n)
    }
}

// MARK: - The row and the template flag

@MainActor
final class DevAudioTemplateTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    private var rows: [DevTemplate] { DevBuiltins.generate(device: DevBuiltins.omegaID, layout: layout) }
    private var row: DevTemplate { rows[7] }

    func testWatchAudioIsLeftOutOfTheFileWhenNilAndRoundTripsWhenSet() throws {
        var t = ListenFixtures.template([ListenFixtures.ask()])
        XCTAssertFalse(String(decoding: try t.encoded(), as: UTF8.self).contains("watchAudio"))
        XCTAssertNil(try DevTemplate.decode(t.encoded()).watchAudio)
        t.watchAudio = true
        let text = String(decoding: try t.encoded(), as: UTF8.self)
        XCTAssertTrue(text.contains("\"watchAudio\" : true"), text)
        XCTAssertEqual(try DevTemplate.decode(t.encoded()).watchAudio, true)
        XCTAssertEqual(t.validation(layout: nil, hardware: .empty, lights: .empty).errors, [])
    }

    func testWatchAudioOnAnOrdinaryTemplateIsRefused() {
        let step = DevStep(id: "s", kind: .digital, controls: ["a"], title: "t", seconds: 3)
        var t = DevTemplate(id: "x", title: "x", steps: [step])
        XCTAssertFalse(t.validate(layout: layout).contains { $0.contains("watchAudio") })
        t.watchAudio = true
        XCTAssertTrue(t.validate(layout: layout).contains { $0.contains("watchAudio belongs to a listening template") }, "\(t.validate(layout: layout))")
    }

    func testNoBuiltInRowButTheOmegasEighthHasTheFlag() {
        for t in DevBuiltins.generate(layout: layout) { XCTAssertNil(t.watchAudio, t.id) }
        for t in rows where t.id != "omega-gkeys" { XCTAssertNil(t.watchAudio, t.id) }
        XCTAssertEqual(row.watchAudio, true)
    }

    func testTheRowIsEighthInTheOmegasListWithItsTitleAndTheSameMatch() throws {
        XCTAssertEqual(DevBuiltins.omegaRowIDs.count, 8)
        XCTAssertEqual(DevBuiltins.omegaRowIDs.last, "omega-gkeys")
        XCTAssertEqual(DevTemplates.builtInOrder(for: DevBuiltins.omegaID), DevBuiltins.omegaRowIDs)
        XCTAssertEqual(row.id, "omega-gkeys")
        XCTAssertEqual(row.title, "G-keys and Profile: what each one does (listen only)")
        XCTAssertEqual(row.device, "omega")
        XCTAssertEqual(row.match, rows[0].match)
        XCTAssertTrue(row.notes.contains("only listens"))
        XCTAssertTrue(row.notes.contains("changes nothing on the controller and nothing in the Mac's sound"))
        let none = FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)")
        let list = DevTemplates.load(device: DevBuiltins.omegaID, folder: none, layout: layout)
        let numbers = DeveloperBar.numbers(list)
        XCTAssertEqual(numbers["omega-gkeys"], 8)
        XCTAssertEqual(DeveloperBar.rowLabel(try XCTUnwrap(list.first { $0.id == "omega-gkeys" }), number: 8),
                       "8. G-keys and Profile: what each one does (listen only)")
        XCTAssertEqual(list.first { $0.id == "omega-gkeys" }?.problems, [])
    }

    func testTheStepsAreTheBriefsInOrder() {
        let ids = row.steps.map(\.id)
        XCTAssertEqual(ids, ["headset", "sound-output", "still", "light-start",
                             "g4-one", "g4-three", "after-g4", "g2-one", "g2-three", "after-g2",
                             "g3-one", "after-g3", "g3-again", "mute-back", "g3-hold", "sidetone",
                             "g1-once", "g5-once", "g1-g5", "profile-once", "after-profile", "profile-back", "light-end"])
        func step(_ id: String) -> DevStep { row.steps.first { $0.id == id }! }
        XCTAssertEqual(step("headset").title, "Is a headset plugged into the controller's 3.5 mm jack?")
        XCTAssertEqual(step("headset").expect?.choices, .list(["No", "Yes, a wired headset", "Something else", "Not sure"]))
        XCTAssertEqual(step("sound-output").expect?.choices, DevBuiltins.omegaLinked().steps.first { $0.id == "sound-output" }?.expect?.choices,
                       "the Omega 1 list")
        XCTAssertEqual(step("still").seconds, 5); XCTAssertEqual(step("still").expect?.learnNoise, true)
        XCTAssertEqual(step("light-start").expect?.choices, DevBuiltins.omegaEveryControl().steps.first { $0.id == "light-start" }?.expect?.choices)
        XCTAssertEqual(step("light-end").expect?.choices, DevBuiltins.omegaEveryControl().steps.first { $0.id == "light-end" }?.expect?.choices)
        XCTAssertEqual(step("light-end").title, "Is the light as it was at the start?")
        let windows: [String: (String, Double, [String])] = [
            "g4-one": ("Press G4 once, then let go", 6, ["g4"]), "g4-three": ("Press G4 three more times, slowly", 8, ["g4"]),
            "g2-one": ("Press G2 once, then let go", 6, ["g2"]), "g2-three": ("Press G2 three more times, slowly", 8, ["g2"]),
            "g3-one": ("Press G3 once, then let go", 6, ["g3"]), "g3-again": ("Press G3 once more", 6, ["g3"]),
            "g3-hold": ("Hold G3 for 2 seconds, let go, and do that three times", 12, ["g3"]),
            "g1-once": ("Press G1 once", 6, ["g1"]), "g5-once": ("Press G5 once", 6, ["g5"]),
            "profile-once": ("Press the Profile button once, then let go", 6, ["profile"]),
            "profile-back": ("Press the Profile button until the light is the colour it was at the start", 30, ["profile"])]
        for (id, want) in windows {
            let s = step(id)
            XCTAssertEqual(s.kind, "listen", id)
            XCTAssertEqual(s.title, want.0, id); XCTAssertEqual(s.seconds, want.1, id); XCTAssertEqual(s.shows, want.2, id)
            XCTAssertNil(s.expect?.noPressSeconds, "\(id): a plain window that runs out by itself, not one that waits for a press")
        }
        func answers(_ id: String) -> [String] { step(id).expect?.choices?.answers(lights: .bundled) ?? [] }
        XCTAssertEqual(answers("after-g4"), ["Nothing I could see", "The Mac's volume went up", "The headset got louder", "A sound in the headset",
                                              "The controller's light changed", "Something on the Mac's screen changed", "Something else", "Not sure"])
        XCTAssertEqual(answers("after-g2"), ["Nothing I could see", "The Mac's volume went down", "The headset got quieter", "A sound in the headset",
                                              "The controller's light changed", "Something on the Mac's screen changed", "Something else", "Not sure"])
        XCTAssertEqual(answers("after-g3"), ["Nothing I could see", "A mute light came on", "A mute light went off", "The mic on the Mac was muted",
                                              "A sound in the headset", "Something else", "Not sure"])
        XCTAssertEqual(answers("mute-back"), ["Yes, as at the start", "No, it is still on", "No, it is off now", "There is no mute light",
                                               "Something else", "Not sure"])
        XCTAssertEqual(answers("sidetone"), ["No headset plugged in", "Yes, it changed", "No change", "Something else", "Not sure"])
        XCTAssertEqual(answers("g1-g5"), ["Nothing", "G1 did something", "G5 did something", "Both did", "Something else", "Not sure"])
        XCTAssertEqual(answers("after-profile"), ["Nothing I could see", "The light changed colour", "The light blinked", "A sound in the headset",
                                                  "Something on the Mac's screen changed", "Something else", "Not sure"])
        XCTAssertEqual(step("after-g4").title, "What changed when you pressed G4?")
        XCTAssertEqual(step("after-g3").title, "What did G3 do?")
        XCTAssertEqual(step("after-profile").title, "What changed when you pressed Profile?")
        XCTAssertEqual(step("sidetone").title, "Did you hear your own voice in the headset change?")
        XCTAssertEqual(step("g1-g5").title, "Did G1 or G5 do anything?")
        XCTAssertEqual(step("mute-back").title, "Is the mute light as it was at the start?")
    }

    func testTheProfileButtonIsNeverAskedToBeHeldAndNoStepChangesTheController() {
        for s in row.steps {
            XCTAssertFalse(s.hasControllerOps || s.hasEngineOps, s.id)
            XCTAssertTrue(s.kind == "ask" || s.kind == "listen", s.id)
            if s.shows == ["profile"] || s.title.lowercased().contains("profile") {
                let text = (s.title + " " + s.detail).lowercased()
                XCTAssertFalse(text.contains("hold") && !text.contains("do not hold"), "\(s.id): Profile is never held (it starts the controller's own remap mode)")
                XCTAssertFalse(text.contains("keep pressing"), s.id)
            }
        }
        XCTAssertEqual(row.steps.last { $0.kind == "listen" }?.id, "profile-back", "Profile comes last, put back at the end")
        let profileAt = row.steps.firstIndex { $0.id == "profile-once" }!
        XCTAssertTrue(row.steps[..<profileAt].allSatisfy { $0.shows != ["profile"] })
    }

    func testTheRowRunsToItsEndOnTheRealCoreWithBackAndTheFlagCarriedIntoTheReport() throws {
        let r = ListenRig()
        r.perReport = { rig, n in rig.current = ListenFixtures.moving(n) }
        r.start(row)
        r.send(.audioDevices([DevAudioDeviceBlock(name: "TEST RECEIVER", roles: ["matched"], inputChannels: 1, outputChannels: 2,
                                                  atStart: [DevAudioReading(scope: .output, property: .volume, channel: 0, value: 0.4)])],
                             tNs: r.now))
        var sawBack = false
        var n = 0
        var sentChange = false
        while r.core.state != .finished, n < 4000 {
            n += 1
            if let ask = r.core.currentAsk {
                if r.core.canGoToPreviousStep { sawBack = true }
                r.send(.answer(try XCTUnwrap(ask.choices.first)))
            } else {
                r.advance(1000, every: 20)
                if !sentChange, r.core.currentStepIndex == 4 {
                    sentChange = true
                    r.send(.audioChange(DevAudioEvent(device: "TEST RECEIVER", scope: .output, property: .volume, value: 0.46, from: 0.4), tNs: r.now))
                }
            }
        }
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertTrue(sawBack)
        XCTAssertEqual(r.attempt(4)?.audioEvents?.first?.value, 0.46, "the first G4 window heard the change")
        XCTAssertEqual(r.reports.last?.header.audioDevices?.count, 1)
        XCTAssertEqual(r.forbiddenActions, [])
    }

    func testEnvisionReportsAndOmegaRowsOneToSevenKeepTheirBytes() throws {
        for t in rows.prefix(7) { XCTAssertFalse(String(decoding: try t.encoded(), as: UTF8.self).contains("watchAudio"), t.id) }
        for t in DevBuiltins.generate(layout: layout) { XCTAssertFalse(String(decoding: try t.encoded(), as: UTF8.self).contains("watchAudio"), t.id) }
        var report = DevRunReport()
        report.steps = []
        let json = String(decoding: try report.encoded(), as: UTF8.self)
        XCTAssertFalse(json.contains("audio"))
        var attempt = DevAttempt()
        attempt.verdict = .recorded("x")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(attempt), as: UTF8.self).contains("audio"))
    }
}

// MARK: - The session

@MainActor
final class DevAudioSessionTests: XCTestCase {
    private typealias F = ListenFixtures
    private var other: DeviceDescription { DeviceRegistry.listed[0] }
    private var work: URL!
    private var hosts: [ListedDevice] = []
    private var sessions: [DevSession] = []
    private var taps: [FakeRawTap] = []
    private var usb: [FakeUSBWatcher] = []
    private var audio: [FakeAudioWatcher] = []

    override func setUp() async throws {
        try await super.setUp()
        work = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("audio-session-\(UUID().uuidString)", isDirectory: true)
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

    private func session(_ steps: [DevStep], watchAudio: Bool?) throws -> DevSession {
        let dir = work.appendingPathComponent("scripts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var t = F.template(steps)
        t.watchAudio = watchAudio
        try t.encoded().write(to: dir.appendingPathComponent("\(t.id).json"))
        let host = ListedDevice(description: other)
        hosts.append(host)
        let s = DevSession(listed: host, driver: driver(), defaults: UserDefaults(suiteName: "gdhub-audio-\(UUID().uuidString)")!,
                           templateFolder: dir, reportDirectory: work.appendingPathComponent("reports", isDirectory: true),
                           pathControl: RecordingPathControl(),
                           rawTapFactory: { [unowned self] m, first in let x = FakeRawTap(match: m, firstSource: first); taps.append(x); return x },
                           usbWatcherFactory: { [unowned self] v in let x = FakeUSBWatcher(vendorId: v); usb.append(x); return x },
                           audioWatcherFactory: { [unowned self] in let x = FakeAudioWatcher(); audio.append(x); return x })
        sessions.append(s)
        s.selectedTemplateID = t.id
        return s
    }

    private func pause(_ ms: Int) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }

    private func readReport(_ s: DevSession) throws -> DevRunReport {
        try XCTUnwrap(DevRunReport.decode(try Data(contentsOf: XCTUnwrap(s.lastReportURL))))
    }

    func testWithoutTheFlagNoSoundWatcherIsEverMade() async throws {
        let s = try session([F.ask("q")], watchAudio: nil)
        s.start()
        XCTAssertTrue(s.isListeningTapOpen)
        XCTAssertFalse(s.isAudioWatchOpen)
        s.answer("Not sure")
        XCTAssertTrue(audio.isEmpty)
    }

    func testTheFlagOpensTheWatchWithTheTapNamesItTheProductsAndClosesItWhenTheRunEnds() async throws {
        let s = try session([F.listen("l", seconds: 1)], watchAudio: true)
        s.start()
        let a = try XCTUnwrap(audio.first)
        XCTAssertEqual(audio.count, 1)
        XCTAssertEqual(a.starts, 1)
        XCTAssertTrue(s.isAudioWatchOpen)
        let tap = try XCTUnwrap(taps.first)
        tap.attach(F.interface(src: 0))
        XCTAssertEqual(a.names, [F.productName], "the HID interface's product string")
        // A USB device of the template's products names itself; one that is not listed does not.
        usb[0].emit(DevUSBObservation(arrived: true, present: true, vendorId: 0x1b1c, productId: 0x3a2a, productString: "TEST RECEIVER (BOOT)"))
        usb[0].emit(DevUSBObservation(arrived: true, present: true, vendorId: 0x1b1c, productId: 0x0001, productString: "UNRELATED"))
        XCTAssertEqual(a.names, [F.productName, "TEST RECEIVER (BOOT)"])
        a.devices([DevAudioDeviceBlock(name: "TEST RECEIVER", roles: ["matched"], inputChannels: 1, outputChannels: 2,
                                       atStart: [DevAudioReading(scope: .output, property: .volume, channel: 0, value: 0.4)])])
        for n in 0..<600 {
            tap.report(F.moving(n))
            if n == 80 { a.change(DevAudioEvent(device: "TEST RECEIVER", scope: .output, property: .volume, value: 0.46, from: 0.4)) }
            await pause(4)
            if !s.isRunning { break }
        }
        XCTAssertFalse(s.isRunning, "the one-second window ended by itself")
        XCTAssertFalse(s.isAudioWatchOpen)
        XCTAssertEqual(a.stops, 1)
        XCTAssertNil(a.onChange); XCTAssertNil(a.onDevices)
        let report = try readReport(s)
        XCTAssertEqual(report.header.audioDevices?.map(\.name), ["TEST RECEIVER"])
        XCTAssertEqual(report.steps[0].attempts.last?.audioEvents?.first?.value, 0.46)
    }

    func testStopTerminationAndTheModeSwitchEachCloseTheWatch() async throws {
        var s = try session([F.ask("q1"), F.ask("q2")], watchAudio: true)
        s.start()
        s.stop()
        XCTAssertEqual(audio[0].stops, 1)
        XCTAssertFalse(s.isAudioWatchOpen)

        s = try session([F.ask("q1"), F.ask("q2")], watchAudio: true)
        s.start()
        s.finishForTermination()
        XCTAssertEqual(audio[1].stops, 1)
        XCTAssertFalse(s.isAudioWatchOpen)

        s = try session([F.ask("q1"), F.ask("q2")], watchAudio: true)
        s.start()
        s.shutDown()
        XCTAssertEqual(audio[2].stops, 1)
        XCTAssertFalse(s.isAudioWatchOpen)
    }

    func testAContinuedRunOpensAFreshWatchAndTheOldOneStaysClosed() async throws {
        let s = try session([F.ask("q1"), F.ask("q2")], watchAudio: true)
        s.start()
        s.answer("Not sure")
        s.stop()
        XCTAssertEqual(audio[0].stops, 1)
        s.continueRun()
        XCTAssertEqual(audio.count, 2)
        XCTAssertEqual(audio[1].starts, 1)
        XCTAssertEqual(audio[0].stops, 1, "the first is not stopped twice")
        s.stop()
        XCTAssertEqual(audio[1].stops, 1)
    }
}

// MARK: - Source scans

final class DevAudioSourceScanTests: XCTestCase {
    private let root = ListenFixtures.repoRoot

    private func text(_ relative: String) throws -> String { try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8) }

    private func code(_ relative: String) throws -> String {
        try text(relative).split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let r = line.range(of: "//") else { return String(line) }
            return String(line[..<r.lowerBound])
        }.joined(separator: "\n")
    }

    private func swiftFiles(_ dir: String) -> [String] {
        let base = root.appendingPathComponent(dir)
        let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
        return (e?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }.map { String($0.path.dropFirst(root.path.count + 1)) }
    }

    func testNothingInTheAppSetsAnAudioPropertyAndTheNewFileMakesOnlyReadsAndListenerCalls() throws {
        let files = swiftFiles("Sources")
        XCTAssertGreaterThan(files.count, 50)
        for f in files {
            let c = try code(f)
            for token in ["AudioObjectSetPropertyData", "AudioDeviceSetProperty", "AudioHardwareSetProperty", "AudioUnitSetProperty",
                          "AudioObjectSetProperty", "AudioStreamSetProperty"] {
                XCTAssertFalse(c.contains(token), "\(f) contains \(token)")
            }
        }
        let file = "Sources/GDHub/Developer/DevAudioWatcher.swift"
        let c = try code(file)
        let calls = try NSRegularExpression(pattern: #"\bAudio(Object|Device|Hardware|Unit|Stream|Component|Converter|Queue)[A-Za-z]*\("#)
        var found = Set<String>()
        for m in calls.matches(in: c, range: NSRange(c.startIndex..., in: c)) { found.insert(String(c[Range(m.range, in: c)!])) }
        let allowed: Set<String> = ["AudioObjectGetPropertyData(", "AudioObjectGetPropertyDataSize(", "AudioObjectHasProperty(",
                                    "AudioObjectAddPropertyListenerBlock(", "AudioObjectRemovePropertyListenerBlock(",
                                    "AudioObjectID(", "AudioObjectPropertyAddress(", "AudioObjectPropertyElement("]
        XCTAssertEqual(found.subtracting(allowed), [], "only reads, existence checks and listener adds and removes")
        XCTAssertTrue(found.contains("AudioObjectAddPropertyListenerBlock(") && found.contains("AudioObjectRemovePropertyListenerBlock("))
        // The listener block is added and taken back through one pair of functions, so the real backend cannot add one it cannot remove.
        XCTAssertEqual(c.components(separatedBy: "AudioObjectAddPropertyListenerBlock(").count - 1, 1)
        XCTAssertEqual(c.components(separatedBy: "AudioObjectRemovePropertyListenerBlock(").count - 1, 1)
        // No HID call and no unit identifier in the file either.
        let whole = try text(file)
        XCTAssertFalse(whole.localizedCaseInsensitiveContains("serial"))
        XCTAssertFalse(whole.contains("IOHID"))
        for name in ["Omega", "SCUF", "0x1b1c", "3a29", "OMEGA"] { XCTAssertFalse(whole.contains(name), "the watch names no controller: \(name)") }
    }

    func testTheSessionAndRunCoreNameNoControllerForTheSoundWatchEither() throws {
        for file in ["Sources/GDHub/Developer/DevAudioWatcher.swift", "Sources/GDHub/Developer/DevListening.swift"] {
            let whole = try text(file)
            XCTAssertFalse(whole.localizedCaseInsensitiveContains("serial"), file)
        }
    }
}
