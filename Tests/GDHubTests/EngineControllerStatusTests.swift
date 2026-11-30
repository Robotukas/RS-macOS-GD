import XCTest
import IOKit
@testable import GDHub

/// The engine's controller status file (written by the engine, watched by the app), interface 4's counting, and the menu line.
final class EngineControllerStatusTests: XCTestCase {
    private func tempStore() -> EngineControllerStatusStore {
        EngineControllerStatusStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("gdhub-ctlstatus-\(UUID().uuidString)/state/engine-controller-status.json"))
    }

    private func clean(_ store: EngineControllerStatusStore) {
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent().deletingLastPathComponent())
    }

    private func report(_ edit: (inout EngineControllerStatus) -> Void = { _ in }) -> EngineControllerStatus {
        var r = EngineControllerStatus()
        r.pid = 321; r.instanceID = "321-1700000000000"; r.linkUp = true
        r.interfaceFour.phase = .open; r.interfaceFour.openResult = 0; r.interfaceFour.openResultText = "success"
        r.interfaceFour.inputMonitoring = "granted"
        edit(&r)
        return r
    }

    // MARK: The file

    func testTheFileHoldsWhatInC2SaysAndNothingMore() throws {
        let store = tempStore(); defer { clean(store) }
        var r = report { $0.interfaceFour.replies = 4; $0.interfaceFour.softwareEvents = 2; $0.interfaceFour.consumer = 1; $0.connections = 1 }
        r.updatedAt = 1_700_000_000
        XCTAssertTrue(store.write(r))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any]
        XCTAssertEqual(json?["schema"] as? Int, 1)
        XCTAssertEqual(json?["holdsControlChannel"] as? Bool, false)
        XCTAssertEqual(json?["linkUp"] as? Bool, true)
        XCTAssertEqual(json?["protocolVersion"] as? Int, EngineIPC.version)
        XCTAssertEqual(json?["instanceID"] as? String, "321-1700000000000")
        XCTAssertEqual(json?["connections"] as? Int, 1)
        let i = json?["interfaceFour"] as? [String: Any]
        XCTAssertEqual(i?["phase"] as? String, "open")
        XCTAssertEqual(i?["openResult"] as? Int, 0)
        XCTAssertEqual(i?["openResultText"] as? String, "success")
        XCTAssertEqual(i?["inputMonitoring"] as? String, "granted")
        XCTAssertEqual(i?["replies"] as? Int, 4)
        XCTAssertEqual(i?["softwareEvents"] as? Int, 2)
        XCTAssertEqual(i?["consumer"] as? Int, 1)
        XCTAssertEqual(i?["other"] as? Int, 0)
        XCTAssertEqual(store.read(), r)
    }

    func testTheFileSitsInTheStateFolderNextToTheTapStatus() {
        XCTAssertTrue(EngineControllerStatusStore.standard.url.path.hasSuffix("/state/engine-controller-status.json"))
        XCTAssertEqual(EngineControllerStatusStore.standard.url.deletingLastPathComponent(), TapStatusStore.standard.url.deletingLastPathComponent())
    }

    func testAFileOfAnotherSchemaOrGarbageReadsAsNothing() throws {
        let store = tempStore(); defer { clean(store) }
        XCTAssertNil(store.read())
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"schema":99,"pid":1}"#.utf8).write(to: store.url)
        XCTAssertNil(store.read())
        try Data("junk".utf8).write(to: store.url)
        XCTAssertNil(store.read())
    }

    func testMissingKeysDecodeToTheirDefaults() throws {
        let r = try XCTUnwrap(EngineControllerStatus.decode(Data(#"{"schema":1,"pid":5}"#.utf8)))
        XCTAssertEqual(r.pid, 5); XCTAssertFalse(r.linkUp); XCTAssertFalse(r.holdsControlChannel)
        XCTAssertEqual(r.interfaceFour.phase, .notStarted)
    }

    func testSignificantIgnoresCountsAndTheWriteTimeButNotWhetherAKindWasSeen() {
        let a = report { $0.interfaceFour.replies = 1 }
        var b = a; b.interfaceFour.replies = 900; b.updatedAt = 55
        XCTAssertEqual(a.significant, b.significant)
        var c = a; c.interfaceFour.consumer = 1
        XCTAssertNotEqual(a.significant, c.significant, "the first consumer report is a change")
        var d = a; d.interfaceFour.openResult = Int32(bitPattern: 0xE00002E2)
        XCTAssertNotEqual(a.significant, d.significant)
        var e = a; e.linkUp = false
        XCTAssertNotEqual(a.significant, e.significant)
    }

    // MARK: The publisher

    private final class Sink: @unchecked Sendable {
        let lock = NSLock(); var written: [EngineControllerStatus] = []; var failNext = 0
        func write(_ r: EngineControllerStatus) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if failNext > 0 { failNext -= 1; return false }
            written.append(r); return true
        }
        var count: Int { lock.lock(); defer { lock.unlock() }; return written.count }
    }

    func testAChangeIsWrittenAtOnceAndAnUnchangedOneIsNot() {
        let q = DispatchQueue(label: "test.ctlpub"); let sink = Sink()
        let state = Locked(report { $0.interfaceFour.replies = 1 })
        let p = EngineControllerStatusPublisher(queue: q, now: { 77 }, build: { state.get() }, write: sink.write)
        p.changed(); q.sync {}
        XCTAssertEqual(sink.count, 1)
        XCTAssertEqual(sink.written[0].updatedAt, 77, "the publisher stamps the write")
        p.changed(); q.sync {}
        XCTAssertEqual(sink.count, 1, "nothing changed")
        state.update { $0.interfaceFour.replies = 40 }                     // counts alone (the first reply was already seen)
        p.changed(); q.sync {}
        XCTAssertEqual(sink.count, 1, "counts wait for the periodic rewrite")
        state.update { $0.connections = 1 }
        p.changed(); q.sync {}
        XCTAssertEqual(sink.count, 2)
        XCTAssertEqual(sink.written[1].interfaceFour.replies, 40, "the new write carries the latest counts")
    }

    func testThePeriodicRewriteWritesEvenWhenNothingChangedAndCarriesTheCounts() {
        let q = DispatchQueue(label: "test.ctlpub2"); let sink = Sink()
        let state = Locked(report())
        let p = EngineControllerStatusPublisher(queue: q, build: { state.get() }, write: sink.write)
        p.start(every: 0.05)
        let t0 = Date(); while sink.count < 1, Date().timeIntervalSince(t0) < 5 { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertGreaterThanOrEqual(sink.count, 1, "the file exists as soon as the publisher starts")
        state.update { $0.interfaceFour.replies = 9 }
        let t1 = Date(); while !(sink.written.last?.interfaceFour.replies == 9), Date().timeIntervalSince(t1) < 5 { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(sink.written.last?.interfaceFour.replies, 9)
        p.stop()
    }

    func testAFailedWriteIsRetried() {
        let q = DispatchQueue(label: "test.ctlpub3"); let sink = Sink(); sink.failNext = 1
        let p = EngineControllerStatusPublisher(queue: q, retryAfter: 0.05, build: { self.report() }, write: sink.write)
        p.changed(); q.sync {}
        XCTAssertEqual(sink.count, 0)
        let t0 = Date(); while sink.count < 1, Date().timeIntervalSince(t0) < 5 { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(sink.count, 1)
    }

    func testStopWritesALastReport() {
        let q = DispatchQueue(label: "test.ctlpub4"); let sink = Sink()
        let state = Locked(report())
        let p = EngineControllerStatusPublisher(queue: q, build: { state.get() }, write: sink.write)
        p.changed(); q.sync {}
        state.update { $0.linkUp = false; $0.interfaceFour.phase = .stopped }
        p.stop()
        XCTAssertEqual(sink.written.last?.interfaceFour.phase, .stopped)
        XCTAssertEqual(sink.written.last?.linkUp, false)
    }

    // MARK: The watcher

    func testTheWatcherDeliversAChangeOnceAndNotAnIdenticalRewrite() throws {
        let store = tempStore(); defer { clean(store) }
        let lock = NSLock(); var got: [EngineControllerStatus?] = []
        let w = EngineControllerStatusWatcher(store: store, debounce: 0.02) { r in lock.lock(); got.append(r); lock.unlock() }
        XCTAssertTrue(w.start()); defer { w.stop() }
        func count() -> Int { lock.lock(); defer { lock.unlock() }; return got.count }
        let t00 = Date(); while count() < 1, Date().timeIntervalSince(t00) < 5 { Thread.sleep(forTimeInterval: 0.01) }
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(count(), 1, "the first read delivers 'no file'")
        store.write(report())
        let t0 = Date(); while count() < 2, Date().timeIntervalSince(t0) < 5 { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(count(), 2); XCTAssertLessThan(Date().timeIntervalSince(t0), 1.0, "event driven")
        lock.lock(); XCTAssertEqual(got.last??.pid, 321); lock.unlock()
        store.write(report())                                               // identical content
        w.refresh(); Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(count(), 2, "an identical rewrite delivers nothing")
        store.write(report { $0.interfaceFour.replies = 3 })
        let t1 = Date(); while count() < 3, Date().timeIntervalSince(t1) < 5 { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(count(), 3)
    }

    // MARK: The menu line

    func testTheMenuLineHasAWordingForEveryState() {
        let text = EngineControllerStatusMenu.text
        XCTAssertEqual(text(.inApp, nil, nil), "Controller link: no background engine")
        XCTAssertEqual(text(.engine, nil, report()), "Controller link: engine not running")
        XCTAssertEqual(text(.engine, 999, report()), "Controller link: waiting for the engine")
        XCTAssertEqual(text(.engine, 321, nil), "Controller link: waiting for the engine")
        XCTAssertEqual(text(.engine, 321, report { $0.interfaceFour.replies = 3; $0.interfaceFour.consumer = 2 }),
                       "Controller link: link up, interface 4 open, 5 reports")
        XCTAssertEqual(text(.engine, 321, report { $0.linkUp = false; $0.interfaceFour.phase = .searching }),
                       "Controller link: link down, interface 4: receiver not found")
        XCTAssertEqual(text(.engine, 321, report { $0.interfaceFour.phase = .openFailed; $0.interfaceFour.openResultText = "not permitted" }),
                       "Controller link: link up, interface 4 refused: not permitted")
        XCTAssertEqual(text(.engine, 321, report { $0.interfaceFour.phase = .removed }), "Controller link: link up, interface 4: receiver removed")
        XCTAssertEqual(text(.engine, 321, report { $0.interfaceFour.phase = .notStarted }), "Controller link: link up, interface 4 not started")
        XCTAssertEqual(text(.engine, 321, report { $0.interfaceFour.phase = .stopped }), "Controller link: link up, interface 4 stopped")
        XCTAssertEqual(text(.displayOnly, 321, report()), "Controller link: no background engine")
    }

    // MARK: Interface 4

    func testTheCountersCountPerReportId() {
        var c = InterfaceFourCounters()
        XCTAssertTrue(c.record(reportID: 0x01)); XCTAssertFalse(c.record(reportID: 0x01))
        XCTAssertTrue(c.record(reportID: 0x03))
        XCTAssertTrue(c.record(reportID: 0x11)); XCTAssertFalse(c.record(reportID: 0x11)); c.record(reportID: 0x11)
        XCTAssertTrue(c.record(reportID: 0x7F)); XCTAssertFalse(c.record(reportID: 0x02))
        var s = InterfaceFourState(); c.fill(&s)
        XCTAssertEqual(s.replies, 2); XCTAssertEqual(s.softwareEvents, 1); XCTAssertEqual(s.consumer, 3); XCTAssertEqual(s.other, 2)
        XCTAssertEqual(s.totalReports, 8)
    }

    func testTheControlInterfaceIsTheOneWithUsagePage0xFF42() {
        XCTAssertTrue(InterfaceFourReader.hasControlPage(usagePairs: [["DeviceUsagePage": 0x0C, "DeviceUsage": 1], ["DeviceUsagePage": 0xFF42, "DeviceUsage": 2]]))
        XCTAssertFalse(InterfaceFourReader.hasControlPage(usagePairs: [["DeviceUsagePage": 0xFF58, "DeviceUsage": 1]]))
        XCTAssertFalse(InterfaceFourReader.hasControlPage(usagePairs: []))
    }

    func testTheOpenResultsHaveWordsForTheLog() {
        XCTAssertEqual(InterfaceFourReader.describe(kIOReturnSuccess), "success")
        XCTAssertTrue(InterfaceFourReader.describe(IOReturn(bitPattern: 0xE00002E2)).contains("Input Monitoring"))
        XCTAssertTrue(InterfaceFourReader.describe(IOReturn(bitPattern: 0xE00002C5)).contains("exclusive"))
        XCTAssertEqual(InterfaceFourReader.describe(IOReturn(bitPattern: 0xE0001234)), "0xe0001234")
    }

    func testAReaderThatWasNeverStartedReportsNotStarted() {
        XCTAssertEqual(InterfaceFourReader().snapshot().phase, .notStarted)
        XCTAssertEqual(InterfaceFourReader.vendorID, 0x1B1C)
        XCTAssertEqual(InterfaceFourReader.productID, 0x3A08)
        XCTAssertEqual(InterfaceFourReader.controlUsagePage, 0xFF42)
    }
}
