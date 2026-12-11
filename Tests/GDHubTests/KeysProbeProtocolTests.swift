import XCTest
@testable import GDHub

/// K1b/K2a (docs/plans/omega-keys-driver-plan.md): `Dext/GDHubVirtualHID/Core/GDHubKeysProtocol.h` and `KeysProbeProtocol.swift` say the same thing (protocol
/// 2), the status structure decodes by offset, the words the CLI and the template keep are what they should be, and the client's calls and the CLI's commands
/// do what they say against a fake keys driver.
final class KeysProbeProtocolTests: XCTestCase {
    static let headerPath = "Dext/GDHubVirtualHID/Core/GDHubKeysProtocol.h"

    private func headerDefines() throws -> [String: UInt64] {
        let url = ListenFixtures.repoRoot.appendingPathComponent(Self.headerPath)
        let text = try String(contentsOf: url, encoding: .utf8)
        var out: [String: UInt64] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 3, parts[0] == "#define", parts[1].hasPrefix("GK_") || parts[1].hasPrefix("GKC_") else { continue }
            var tok = String(parts[2])
            for suffix in ["ull", "ULL", "u", "U"] where tok.hasSuffix(suffix) { tok.removeLast(suffix.count); break }
            let value: UInt64? = tok.hasPrefix("0x") ? UInt64(tok.dropFirst(2), radix: 16) : UInt64(tok)
            if let value { out[String(parts[1])] = value }
        }
        return out
    }

    private typealias P = KeysProbeProtocol

    func testEveryNumberOfTheHeaderIsMirroredInSwift() throws {
        let h = try headerDefines()
        func u(_ n: Int) -> UInt64 { UInt64(n) }
        func u(_ n: UInt32) -> UInt64 { UInt64(n) }
        func u(_ n: UInt16) -> UInt64 { UInt64(n) }
        var mirror: [String: UInt64] = [
            "GK_PROTOCOL_VERSION": P.version, "GK_USERCLIENT_TYPE": u(P.userClientType),
            "GK_SEL_HELLO": u(P.Selector.hello), "GK_SEL_ARM": u(P.Selector.arm), "GK_SEL_DISARM": u(P.Selector.disarm), "GK_SEL_STATUS": u(P.Selector.status),
            "GK_SEL_TERMINATE": u(P.Selector.terminate), "GK_SEL_REGISTER_FEED": u(P.Selector.registerFeed), "GK_SEL_SET_MASKS": u(P.Selector.setMasks),
            "GK_SEL_SNAPSHOT": u(P.Selector.snapshot), "GK_SEL_KICK": u(P.Selector.kick), "GK_SEL_COUNT": u(P.Selector.count),
            "GK_MAX_BUFFERS": u(P.maxBuffers), "GK_LEASE_MAX_MS": u(P.leaseMaxMs),
            "GK_SLOT_IF1": 0, "GK_SLOT_IF5": 1, "GK_SLOT_COUNT": 2,
            "GK_MASK_IF1": u(P.Mask.if1), "GK_MASK_IF5": u(P.Mask.if5), "GK_MASK_ALL": u(P.Mask.all),
            "GK_REPORT_IDS": u(P.reportIDs), "GK_PAYLOAD_BYTES": u(P.payloadBytes),
            "GK_EVENT_CAP": u(P.eventCap), "GK_ERR_SLOTS": 4, "GK_MAX_CONSECUTIVE_ERRORS": 8,
            "GK_IF_SIZE": u(P.ifaceSize), "GK_ST_HEADER_SIZE": u(P.headerSize), "GK_STATUS_VERSION": P.statusVersion, "GK_ST_EVENT_BYTES": 16,
            "GK_FLAG_ARMED": u(P.Flag.armed), "GK_FLAG_DECLINE_BUILD": u(P.Flag.declineBuild), "GK_FLAG_TERMINATING": u(P.Flag.terminating),
            "GK_FLAG_POWERED": u(P.Flag.powered),
            "GK_DECLINE_NONE": 0, "GK_DECLINE_BUILD": u(P.Decline.build.rawValue), "GK_DECLINE_NOT_ARMED": u(P.Decline.notArmed.rawValue),
            "GK_DECLINE_TERMINATING": u(P.Decline.terminating.rawValue), "GK_DECLINE_PROVIDER": u(P.Decline.provider.rawValue),
            "GK_DECLINE_SETUP": u(P.Decline.setup.rawValue), "GK_DECLINE_NO_ENDPOINT": u(P.Decline.noEndpoint.rawValue),
            "GK_DECLINE_OPEN": u(P.Decline.open.rawValue), "GK_DECLINE_NOT_LISTED": u(P.Decline.notListed.rawValue),
            "GK_DECLINE_LEASE": u(P.Decline.lease.rawValue), "GK_DECLINE_FIRMWARE": u(P.Decline.firmware.rawValue),
            "GK_DECLINE_DESCRIPTOR": u(P.Decline.descriptor.rawValue),
            "GK_EV_ROOT_START": u(P.EventKind.rootStart.rawValue), "GK_EV_ROOT_STOP": u(P.EventKind.rootStop.rawValue),
            "GK_EV_IF_CLAIMED": u(P.EventKind.ifClaimed.rawValue), "GK_EV_IF_DECLINED": u(P.EventKind.ifDeclined.rawValue),
            "GK_EV_IF_STOP": u(P.EventKind.ifStop.rawValue), "GK_EV_POWER": u(P.EventKind.power.rawValue),
            "GK_EV_OPEN_FAILED": u(P.EventKind.openFailed.rawValue), "GK_EV_FIRST_PACKET": u(P.EventKind.firstPacket.rawValue),
            "GK_EV_IO_ERROR": u(P.EventKind.ioError.rawValue), "GK_EV_STALLED": u(P.EventKind.stalled.rawValue),
            "GK_EV_ARMED": u(P.EventKind.armed.rawValue), "GK_EV_DISARMED": u(P.EventKind.disarmed.rawValue),
            "GK_EV_TERMINATE": u(P.EventKind.terminate.rawValue), "GK_EV_SUBMIT_FAILED": u(P.EventKind.submitFailed.rawValue),
            "GK_EV_USER_CLIENT": u(P.EventKind.userClient.rawValue), "GK_EV_LEASE_EXPIRED": u(P.EventKind.leaseExpired.rawValue),
            "GK_EV_FIRMWARE": u(P.EventKind.firmware.rawValue), "GK_EV_DESCRIPTOR": u(P.EventKind.descriptor.rawValue),
            "GK_EV_READS_CUT": u(P.EventKind.readsCut.rawValue), "GK_EV_READS_RESTARTED": u(P.EventKind.readsRestarted.rawValue),
            "GK_EV_KICK": u(P.EventKind.kick.rawValue), "GK_EV_FEED_REGISTERED": u(P.EventKind.feedRegistered.rawValue),
            "GK_EV_FEED_ENDED": u(P.EventKind.feedEnded.rawValue),
            "GK_RESTART_POWER": u(P.Restart.power), "GK_RESTART_KICK": u(P.Restart.kick),
            "GKC_PUSH_WORDS": u(P.Push.words), "GKC_PUSH_FLAG_FIRST": P.Push.flagFirst,
            // the status header
            "GK_ST_OFF_VERSION": u(P.Header.version), "GK_ST_OFF_SIZE": u(P.Header.size), "GK_ST_OFF_BUILD": u(P.Header.build),
            "GK_ST_OFF_NONCE": u(P.Header.nonce), "GK_ST_OFF_PID": u(P.Header.pid), "GK_ST_OFF_ARM_MASK": u(P.Header.armMask),
            "GK_ST_OFF_FLAGS": u(P.Header.flags), "GK_ST_OFF_ARM_BUFFERS": u(P.Header.armBuffers),
            "GK_ST_OFF_ROOT_STARTS": u(P.Header.rootStarts), "GK_ST_OFF_ROOT_STOPS": u(P.Header.rootStops),
            "GK_ST_OFF_NOW_TICKS": u(P.Header.nowTicks), "GK_ST_OFF_TB_NUMER": u(P.Header.tbNumer), "GK_ST_OFF_TB_DENOM": u(P.Header.tbDenom),
            "GK_ST_OFF_ARM_LEASE_MS": u(P.Header.armLeaseMs), "GK_ST_OFF_ARM_BCD": u(P.Header.armBcd), "GK_ST_OFF_UPTIME_NS": u(P.Header.uptimeNs),
            "GK_ST_OFF_EVENT_COUNT": u(P.Header.eventCount), "GK_ST_OFF_EVENT_CAP": u(P.Header.eventCap),
            "GK_ST_OFF_IFACE_COUNT": u(P.Header.ifaceCount), "GK_ST_OFF_IFACE_STRIDE": u(P.Header.ifaceStride),
            "GK_ST_OFF_EVENT_OFFSET": u(P.Header.eventOffset), "GK_ST_OFF_IFACE_OFFSET": u(P.Header.ifaceOffset),
            "GK_ST_OFF_ARM_DEADLINE_NS": u(P.Header.armDeadlineNs), "GK_ST_OFF_ARM_DESC_LEN": u(P.Header.armDescLen),
            "GK_ST_OFF_FEED": u(P.Header.feed), "GK_ST_OFF_ARM_NS": u(P.Header.armNs),
            // one interface slot
            "GK_IF_OFF_SLOT": u(P.IfOff.slot), "GK_IF_OFF_IF_NUMBER": u(P.IfOff.ifNumber), "GK_IF_OFF_PRESENT": u(P.IfOff.present),
            "GK_IF_OFF_PID": u(P.IfOff.pid), "GK_IF_OFF_STARTS": u(P.IfOff.starts), "GK_IF_OFF_DECLINES": u(P.IfOff.declines),
            "GK_IF_OFF_STOPS": u(P.IfOff.stops), "GK_IF_OFF_LAST_DECLINE": u(P.IfOff.lastDecline),
            "GK_IF_OFF_LAST_START_TICKS": u(P.IfOff.lastStartTicks), "GK_IF_OFF_LAST_STOP_TICKS": u(P.IfOff.lastStopTicks),
            "GK_IF_OFF_OPEN_STATUS": u(P.IfOff.openStatus), "GK_IF_OFF_COPY_PIPE_STATUS": u(P.IfOff.copyPipeStatus),
            "GK_IF_OFF_FIRST_SUBMIT": u(P.IfOff.firstSubmit), "GK_IF_OFF_LAST_SUBMIT": u(P.IfOff.lastSubmit),
            "GK_IF_OFF_CFG_TOTAL_LEN": u(P.IfOff.cfgTotalLength), "GK_IF_OFF_CFG_VALUE": u(P.IfOff.cfgValue),
            "GK_IF_OFF_IF_CLASS": u(P.IfOff.ifClass), "GK_IF_OFF_IF_SUBCLASS": u(P.IfOff.ifSubClass), "GK_IF_OFF_IF_PROTOCOL": u(P.IfOff.ifProtocol),
            "GK_IF_OFF_NUM_ENDPOINTS": u(P.IfOff.numEndpoints), "GK_IF_OFF_ALT_SETTING": u(P.IfOff.altSetting),
            "GK_IF_OFF_EP_ADDRESS": u(P.IfOff.epAddress), "GK_IF_OFF_EP_ATTRIBUTES": u(P.IfOff.epAttributes),
            "GK_IF_OFF_EP_MAX_PACKET": u(P.IfOff.epMaxPacket), "GK_IF_OFF_EP_INTERVAL": u(P.IfOff.epInterval),
            "GK_IF_OFF_BUFFERS": u(P.IfOff.buffers), "GK_IF_OFF_BUFFER_BYTES": u(P.IfOff.bufferBytes),
            "GK_IF_OFF_IN_ENDPOINTS": u(P.IfOff.inEndpoints), "GK_IF_OFF_OUT_ENDPOINTS": u(P.IfOff.outEndpoints),
            "GK_IF_OFF_OUTSTANDING": u(P.IfOff.outstanding), "GK_IF_OFF_PACKETS": u(P.IfOff.packets), "GK_IF_OFF_BYTES": u(P.IfOff.bytes),
            "GK_IF_OFF_ERRORS": u(P.IfOff.errors), "GK_IF_OFF_CUT_READS": u(P.IfOff.cutReads), "GK_IF_OFF_END_OF_LINK": u(P.IfOff.endOfLink),
            "GK_IF_OFF_RETRIED": u(P.IfOff.retried), "GK_IF_OFF_PUSHES": u(P.IfOff.pushes), "GK_IF_OFF_DEDUPE_SKIPS": u(P.IfOff.dedupeSkips),
            "GK_IF_OFF_PUSH_SEQ": u(P.IfOff.pushSeq), "GK_IF_OFF_FIRST_PACKET": u(P.IfOff.firstPacket), "GK_IF_OFF_LAST_PACKET": u(P.IfOff.lastPacket),
            "GK_IF_OFF_REPORT_COUNT": u(P.IfOff.reportCount), "GK_IF_OFF_BCD_DEVICE": u(P.IfOff.bcdDevice),
            "GK_IF_OFF_REPORT_DESC_LEN": u(P.IfOff.reportDescLen), "GK_IF_OFF_CONSEC_ERR_MAX": u(P.IfOff.consecErrMax),
            "GK_IF_OFF_STALLED": u(P.IfOff.stalled), "GK_IF_OFF_RESTARTS": u(P.IfOff.restarts), "GK_IF_OFF_KICKS": u(P.IfOff.kicks),
            "GK_IF_OFF_ERR_CODE": u(P.IfOff.errCode), "GK_IF_OFF_ERR_COUNT": u(P.IfOff.errCount), "GK_IF_OFF_ERR_OTHER": u(P.IfOff.errOther),
            "GK_IF_OFF_INFLIGHT_MASK": u(P.IfOff.inflightMask), "GK_IF_OFF_READS_IDLE": u(P.IfOff.readsIdle),
            // the snapshot
            "GK_SNAP_VERSION": u(P.Snap.version), "GK_SNAP_OFF_VERSION": u(P.Snap.offVersion), "GK_SNAP_OFF_SIZE": u(P.Snap.offSize),
            "GK_SNAP_OFF_SLOT_COUNT": u(P.Snap.offSlotCount), "GK_SNAP_OFF_SLOT_STRIDE": u(P.Snap.offSlotStride),
            "GK_SNAP_OFF_ENTRY_COUNT": u(P.Snap.offEntryCount), "GK_SNAP_OFF_ENTRY_SIZE": u(P.Snap.offEntrySize), "GK_SNAP_OFF_TORN": u(P.Snap.offTorn),
            "GK_SNAP_OFF_NONCE": u(P.Snap.offNonce), "GK_SNAP_HEADER_SIZE": u(P.Snap.headerSize), "GK_SNAP_SLOT_OFF_SEQ": u(P.Snap.slotOffSeq),
            "GK_SNAP_SLOT_HEADER": u(P.Snap.slotHeader), "GK_SNAP_ENTRY_SIZE": u(P.Snap.entrySize), "GK_SNAP_ENTRY_OFF_VALID": u(P.Snap.entryOffValid),
            "GK_SNAP_ENTRY_OFF_ID": u(P.Snap.entryOffID), "GK_SNAP_ENTRY_OFF_LEN": u(P.Snap.entryOffLen), "GK_SNAP_ENTRY_OFF_SEQ": u(P.Snap.entryOffSeq),
            "GK_SNAP_ENTRY_OFF_ARRIVAL": u(P.Snap.entryOffArrival), "GK_SNAP_ENTRY_OFF_DATA": u(P.Snap.entryOffData),
        ]
        mirror["GK_IF_OFF_REPORT_COUNT"] = u(P.IfOff.reportCount)
        for (name, value) in mirror { XCTAssertEqual(h[name], value, name) }
        // Every numeric define of the header is mirrored (the ones that are expressions are checked below).
        for name in h.keys where mirror[name] == nil { XCTFail("\(name) is in the header but not in the Swift mirror") }
        XCTAssertEqual(P.statusSize, P.headerSize + P.eventCap * 16 + 2 * P.ifaceSize)
        XCTAssertEqual(P.Snap.size, P.Snap.headerSize + 2 * P.Snap.slotSize); XCTAssertEqual(P.Snap.slotSize, P.Snap.slotHeader + P.reportIDs * P.Snap.entrySize)
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent(Self.headerPath), encoding: .utf8)
        XCTAssertTrue(text.contains("#define GK_STATUS_SIZE              (GK_ST_HEADER_SIZE + GK_EVENT_CAP * GK_ST_EVENT_BYTES + GK_SLOT_COUNT * GK_IF_SIZE)"))
        XCTAssertTrue(text.contains("#define GK_SNAP_SIZE                (GK_SNAP_HEADER_SIZE + GK_SLOT_COUNT * GK_SNAP_SLOT_SIZE)"))
        XCTAssertEqual(P.statusSize, 1664); XCTAssertEqual(P.Snap.size, 1088)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ListenFixtures.repoRoot.appendingPathComponent("Dext/GDHubVirtualHID/GDHubKeysProtocol.h").path),
                       "one contract file: it lives in Core/, where the DriverKit-free core can use its numbers")
    }

    func testTheSelectorsAreNineAndThereIsNoCrashSelector() throws {
        XCTAssertEqual([P.Selector.hello, P.Selector.arm, P.Selector.disarm, P.Selector.status, P.Selector.terminate, P.Selector.registerFeed,
                        P.Selector.setMasks, P.Selector.snapshot, P.Selector.kick], [0, 1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(P.Selector.count, 9); XCTAssertEqual(P.version, 2)
        let h = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent(Self.headerPath), encoding: .utf8)
        for line in h.split(separator: "\n") where line.contains("#define") { XCTAssertFalse(line.contains("CRASH"), String(line)) }
        XCTAssertEqual(P.EventKind(rawValue: 14)?.words, "submit failed"); XCTAssertEqual(P.EventKind(rawValue: 15)?.words, "client")
        XCTAssertEqual(P.EventKind(rawValue: 23)?.words, "feed ended"); XCTAssertNil(P.EventKind(rawValue: 24))
        XCTAssertEqual(P.Decline(rawValue: 11)?.words, "other report descriptor than armed"); XCTAssertNil(P.Decline(rawValue: 12))
    }

    // MARK: A status as the keys driver would write it

    /// Builds a status structure (version 2) with the fields a test cares about. Times are in nanoseconds on the one uptime clock.
    static func status(armed: Bool = true, nonce: UInt64 = 0x1234, pid: Int = 4242, uptimeNs: UInt64 = 10_000_000_000, deadlineNs: UInt64? = nil,
                       feed: Bool = false, events: [(kind: UInt16, iface: UInt16, arg: UInt32)] = [],
                       if5: ((inout [UInt8], Int) -> Void)? = nil, if1: ((inout [UInt8], Int) -> Void)? = nil) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: P.statusSize)
        func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
        put(P.Header.version, 2, 2); put(P.Header.size, UInt64(P.statusSize), 2); put(P.Header.build, 1, 4)
        put(P.Header.nonce, nonce, 8); put(P.Header.pid, UInt64(pid), 4)
        put(P.Header.armMask, armed ? 1 : 0, 4)
        put(P.Header.flags, armed ? UInt64(P.Flag.armed | P.Flag.powered) : UInt64(P.Flag.powered), 4)
        put(P.Header.armBuffers, 2, 4); put(P.Header.rootStarts, 1, 4)
        put(P.Header.tbNumer, 125, 4); put(P.Header.tbDenom, 3, 4)            // Apple silicon: 41.67 ns a tick
        put(P.Header.armLeaseMs, 10_000, 4); put(P.Header.armBcd, 0x0123, 4); put(P.Header.armDescLen, 452, 4)
        put(P.Header.uptimeNs, uptimeNs, 8)
        put(P.Header.armDeadlineNs, deadlineNs ?? (armed ? uptimeNs + 7_300_000_000 : 0), 8)
        put(P.Header.feed, feed ? 1 : 0, 4)
        put(P.Header.eventCount, UInt64(events.count), 4); put(P.Header.eventCap, UInt64(P.eventCap), 4)
        put(P.Header.ifaceCount, 2, 4); put(P.Header.ifaceStride, UInt64(P.ifaceSize), 4)
        put(P.Header.eventOffset, UInt64(P.headerSize), 4); put(P.Header.ifaceOffset, UInt64(P.headerSize + P.eventCap * 16), 4)
        for (i, e) in events.enumerated() {
            let o = P.headerSize + i * 16
            put(o, UInt64(1000 * (i + 1)), 8); put(o + 8, UInt64(e.kind), 2); put(o + 10, UInt64(e.iface), 2); put(o + 12, UInt64(e.arg), 4)
        }
        let at = P.headerSize + P.eventCap * 16
        b[at + P.ifaceSize + P.IfOff.slot] = 1                                  // the dext writes each block's slot number itself
        if let if1 { if1(&b, at) }
        if let if5 { if5(&b, at + P.ifaceSize) }
        return b
    }

    /// Interface 1 as K1 measured it: report 1 (17 bytes), report 2 (15) and report 3 on an interrupt IN endpoint, with what the driver passed on.
    static func fillInterface1(_ b: inout [UInt8], _ base: Int, packets: UInt64 = 1000, present: Bool = true, pushes: UInt64 = 40, skips: UInt64 = 390) {
        func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[base + o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
        put(P.IfOff.slot, 0, 4); put(P.IfOff.ifNumber, 1, 4); put(P.IfOff.present, present ? 1 : 0, 4); put(P.IfOff.pid, 4242, 4)
        put(P.IfOff.starts, 1, 4); put(P.IfOff.cfgValue, 1, 4); put(P.IfOff.ifClass, 3, 4); put(P.IfOff.numEndpoints, 1, 4)
        put(P.IfOff.epAddress, 0x82, 4); put(P.IfOff.epAttributes, 3, 4); put(P.IfOff.epMaxPacket, 32, 4); put(P.IfOff.epInterval, 1, 4)
        put(P.IfOff.buffers, 2, 4); put(P.IfOff.bufferBytes, 32, 4); put(P.IfOff.inEndpoints, 1, 4)
        put(P.IfOff.packets, packets, 8); put(P.IfOff.bytes, packets * 15, 8)
        put(P.IfOff.pushes, pushes, 8); put(P.IfOff.dedupeSkips, skips, 8); put(P.IfOff.pushSeq, pushes + 3, 8)
        put(P.IfOff.bcdDevice, 0x0123, 4); put(P.IfOff.reportDescLen, 452, 4)
        for (id, count) in [(1, UInt64(600)), (2, 390), (3, 10)] { put(P.IfOff.reportCount + 8 * id, count, 8) }
    }

    func testAStatusDecodesByOffset() throws {
        let bytes = Self.status(feed: true, events: [(11, 0xFFFF, 3), (3, 0, 1), (8, 0, 17)]) { b, at in Self.fillInterface1(&b, at) }
        XCTAssertEqual(bytes.count, 1664)
        let s = try XCTUnwrap(KeysProbeStatus(bytes: bytes))
        XCTAssertEqual(s.version, 2); XCTAssertEqual(s.pid, 4242); XCTAssertEqual(s.nonce, 0x1234)
        XCTAssertTrue(s.armed); XCTAssertTrue(s.powered); XCTAssertFalse(s.declineBuild); XCTAssertFalse(s.terminating)
        XCTAssertEqual(s.armMask, 1); XCTAssertEqual(s.armBuffers, 2); XCTAssertEqual(s.armLeaseMs, 10_000)
        XCTAssertEqual(s.armBcdDevice, 0x0123); XCTAssertEqual(s.armReportDescriptorLength, 452); XCTAssertTrue(s.feedRegistered)
        XCTAssertEqual(try XCTUnwrap(s.leaseLeftSeconds), 7.3, accuracy: 0.001)
        XCTAssertEqual(s.events.map { $0.known }, [.armed, .ifClaimed, .firstPacket])
        XCTAssertEqual(s.events[2].arg, 17); XCTAssertEqual(s.events[1].iface, 0); XCTAssertEqual(s.events[0].arg, 3)
        XCTAssertEqual(s.interfaces.count, 2)
        let i1 = try XCTUnwrap(s.interface(0))
        XCTAssertEqual(i1.interfaceNumber, 1); XCTAssertTrue(i1.present); XCTAssertEqual(i1.endpointAddress, 0x82)
        XCTAssertEqual(i1.maxPacket, 32); XCTAssertEqual(i1.interval, 1); XCTAssertEqual(i1.packets, 1000)
        XCTAssertEqual(i1.reportCounts, [0, 600, 390, 10, 0, 0, 0, 0])
        XCTAssertEqual(i1.pushes, 40); XCTAssertEqual(i1.dedupeSkips, 390); XCTAssertEqual(i1.pushSequence, 43)
        XCTAssertEqual(i1.bcdDevice, 0x0123); XCTAssertEqual(i1.reportDescriptorLength, 452)
        XCTAssertFalse(try XCTUnwrap(s.interface(1)).seen, "interface 5 never started a service")
    }

    func testEveryPerInterfaceFieldDecodesFromItsOffset() throws {
        let bytes = Self.status(if1: { b, at in
            func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[at + o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
            put(P.IfOff.ifNumber, 1, 4); put(P.IfOff.errors, 11, 8); put(P.IfOff.cutReads, 4, 8); put(P.IfOff.endOfLink, 3, 8); put(P.IfOff.retried, 2, 8)
            put(P.IfOff.firstPacket, 500, 8); put(P.IfOff.lastPacket, 900, 8); put(P.IfOff.consecErrMax, 5, 4); put(P.IfOff.stalled, 1, 4)
            put(P.IfOff.restarts, 6, 4); put(P.IfOff.kicks, 7, 4); put(P.IfOff.errCode, 0xE000_02EB, 4); put(P.IfOff.errCount, 4, 4)
            put(P.IfOff.errCode + 4, 0xE000_02BC, 4); put(P.IfOff.errCount + 4, 2, 4); put(P.IfOff.errOther, 1, 4); put(P.IfOff.inflightMask, 3, 4); put(P.IfOff.readsIdle, 1, 4)
            put(P.IfOff.outstanding, 2, 4); put(P.IfOff.lastDecline, UInt64(P.Decline.lease.rawValue), 4)
        })
        let i = try XCTUnwrap(KeysProbeStatus(bytes: bytes)?.interface(0))
        XCTAssertEqual([i.errors, i.cutReads, i.endOfLinkReads, i.retriedErrors], [11, 4, 3, 2])
        XCTAssertEqual([i.firstPacketTicks, i.lastPacketTicks], [500, 900])
        XCTAssertEqual([i.consecutiveErrorsMax, i.restarts, i.kicks, i.errorsOther, i.inflightMask, i.outstanding], [5, 6, 7, 1, 3, 2])
        XCTAssertTrue(i.stalled); XCTAssertTrue(i.readsIdle); XCTAssertEqual(i.lastDecline, .lease)
        XCTAssertEqual(i.errorCodes.map(\.code), [Int32(bitPattern: 0xE000_02EB), Int32(bitPattern: 0xE000_02BC)]); XCTAssertEqual(i.errorCodes.map(\.count), [4, 2])
    }

    func testAShortOrUnknownStatusIsNotDecoded() {
        XCTAssertNil(KeysProbeStatus(bytes: []))
        XCTAssertNil(KeysProbeStatus(bytes: [UInt8](repeating: 0, count: 100)))
        var other = Self.status()
        other[0] = 1                                          // protocol 1's status: not this build's
        XCTAssertNil(KeysProbeStatus(bytes: other))
        // A status cut short after the header still decodes, with no interfaces.
        let cut = Array(Self.status().prefix(300))
        XCTAssertEqual(KeysProbeStatus(bytes: cut)?.interfaces.count, 0)
    }

    func testTheSummaryNamesTheHolderTheCountsThePushesAndTheLease() throws {
        let s = try XCTUnwrap(KeysProbeStatus(bytes: Self.status(feed: true) { b, at in Self.fillInterface1(&b, at) }))
        let line = KeysProbeWords.summary(s)
        XCTAssertTrue(line.hasPrefix("keys driver pid 4242 armed (lease 7.3 s left), feed on | if1: held by GDHub's driver"), line)
        XCTAssertTrue(line.contains("ep 0x82 int 1 ms mps 32"), line)
        XCTAssertTrue(line.contains("1000 packets"), line)
        XCTAssertTrue(line.contains("byte0 1:600 2:390 3:10"), line)
        XCTAssertTrue(line.contains("pushes 40, skipped 390, seq 43"), line)
        XCTAssertTrue(line.contains("fw 0x0123") && line.contains("descriptor 452 B"), line)
        XCTAssertFalse(line.contains("gap us") || line.contains("len 1:") || line.contains("cpu"), "the histogram parts and the CPU are gone: \(line)")
        XCTAssertTrue(line.contains("if5: never started a service"), line)
    }

    func testTheSummaryShowsTheGrowthOfTheSameProcessOnly() throws {
        let earlier = try XCTUnwrap(KeysProbeStatus(bytes: Self.status { b, at in Self.fillInterface1(&b, at, packets: 400) }))
        let now = try XCTUnwrap(KeysProbeStatus(bytes: Self.status(uptimeNs: 11_000_000_000) { b, at in Self.fillInterface1(&b, at, packets: 1000) }))
        XCTAssertTrue(KeysProbeWords.summary(now, since: earlier).contains("1000 packets (+600)"))
        // A new process (another nonce) has no baseline.
        let reborn = try XCTUnwrap(KeysProbeStatus(bytes: Self.status(nonce: 0x9999) { b, at in Self.fillInterface1(&b, at, packets: 10) }))
        XCTAssertFalse(KeysProbeWords.summary(reborn, since: earlier).contains("(+"))
        XCTAssertEqual(try XCTUnwrap(KeysProbeWords.rate(try XCTUnwrap(now.interface(0)), since: try XCTUnwrap(earlier.interface(0)), seconds: 2)), 300, accuracy: 0.001)
    }

    func testTheLeaseIsInWordsWhetherLiveRunOutOrNeverMade() throws {
        func words(_ b: [UInt8]) throws -> String { KeysProbeWords.armWords(try XCTUnwrap(KeysProbeStatus(bytes: b))) }
        XCTAssertEqual(try words(Self.status()), "armed (lease 7.3 s left)")
        XCTAssertEqual(try words(Self.status(armed: false)), "not armed")
        // the driver's flag says the lease is no longer live (it judged at the time of the status), the deadline is behind the uptime
        var ran = Self.status(deadlineNs: 9_000_000_000)
        ran[P.Header.flags] = UInt8(P.Flag.powered)
        XCTAssertEqual(try words(ran), "armed, lease run out")
        XCTAssertEqual(KeysProbeStatus(bytes: ran)?.leaseLeftSeconds, 0)
        XCTAssertNil(KeysProbeStatus(bytes: Self.status(armed: false))?.leaseLeftSeconds)
    }

    func testADeclinedInterfaceSaysWhyAndANotArmedDriverSaysSo() throws {
        let bytes = Self.status(armed: false) { b, at in
            func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[at + o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
            put(P.IfOff.ifNumber, 1, 4); put(P.IfOff.declines, 1, 4); put(P.IfOff.lastDecline, UInt64(P.Decline.notArmed.rawValue), 4)
            put(P.IfOff.epAddress, 0x82, 4); put(P.IfOff.epInterval, 1, 4); put(P.IfOff.epMaxPacket, 32, 4)
        }
        let line = KeysProbeWords.summary(try XCTUnwrap(KeysProbeStatus(bytes: bytes)))
        XCTAssertTrue(line.contains("not armed"), line)
        XCTAssertTrue(line.contains("if1: declined (not armed)"), line)
        XCTAssertTrue(line.contains("feed off"), line)
    }

    func testCutReadsAreNotFaultsErrorsAreNamedAndAStalledReadSaysItStopped() throws {
        let bytes = Self.status { b, at in
            Self.fillInterface1(&b, at)
            func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[at + o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
            put(P.IfOff.errors, 11, 8); put(P.IfOff.cutReads, 2, 8); put(P.IfOff.endOfLink, 2, 8)
            put(P.IfOff.errCode, 0xE000_02EB, 4); put(P.IfOff.errCount, 2, 4); put(P.IfOff.errCode + 4, 0xE000_02BC, 4); put(P.IfOff.errCount + 4, 9, 4)
            put(P.IfOff.stalled, 1, 4)
        }
        let line = KeysProbeWords.summary(try XCTUnwrap(KeysProbeStatus(bytes: bytes)))
        XCTAssertTrue(line.contains("cut 2 (end of link 2)"), line)
        XCTAssertTrue(line.contains("errors 9 (aborted x2, 0xe00002bc x9)"), line)
        XCTAssertTrue(line.contains("STALLED"), line)
        // a status with only cut reads shows no fault
        let quiet = Self.status { b, at in
            Self.fillInterface1(&b, at)
            func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[at + o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
            put(P.IfOff.errors, 2, 8); put(P.IfOff.cutReads, 2, 8); put(P.IfOff.errCode, 0xE000_02D8, 4); put(P.IfOff.errCount, 2, 4)
        }
        let q = KeysProbeWords.summary(try XCTUnwrap(KeysProbeStatus(bytes: quiet)))
        XCTAssertTrue(q.contains("cut 2"), q); XCTAssertFalse(q.contains("errors"), q); XCTAssertFalse(q.contains("STALLED"), q)
    }

    func testEventsReadInWords() throws {
        let s = try XCTUnwrap(KeysProbeStatus(bytes: Self.status(events: [(11, 0xFFFF, 1), (3, 0, 1), (19, 0, 0xE000_02D8), (20, 0, 0x102), (6, 0, 0x0)])))
        let words = KeysProbeWords.events(s, last: 5)
        for w in ["armed", "interface claimed if1", "reads cut if1", "reads restarted if1", "power if1"] { XCTAssertTrue(words.contains(w), words) }
    }

    func testTheSnapshotDecodesByOffsetFromAHandMadeBuffer() throws {
        typealias S = P.Snap
        var b = [UInt8](repeating: 0, count: S.size)
        func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
        put(S.offVersion, 1, 2); put(S.offSize, UInt64(S.size), 2); put(S.offSlotCount, 2, 4); put(S.offSlotStride, UInt64(S.slotSize), 4)
        put(S.offEntryCount, 8, 4); put(S.offEntrySize, 64, 4); put(S.offTorn, 0, 4); put(S.offNonce, 0xABCD, 8)
        let slot0 = S.headerSize
        put(slot0 + S.slotOffSeq, 12, 8)
        let e = slot0 + S.slotHeader + 2 * S.entrySize
        b[e + S.entryOffValid] = 1; b[e + S.entryOffID] = 2; put(e + S.entryOffLen, 15, 2); put(e + S.entryOffSeq, 12, 8); put(e + S.entryOffArrival, 777, 8)
        for i in 0..<15 { b[e + S.entryOffData + i] = UInt8(0x30 + i) }
        let s = try XCTUnwrap(KeysSnapshot(bytes: b))
        XCTAssertEqual(s.nonce, 0xABCD); XCTAssertEqual(s.slots.count, 2); XCTAssertEqual(s.slots[0].sequence, 12)
        XCTAssertEqual(s.slots[0].entries[2], KeysSnapshot.Entry(reportID: 2, length: 15, sequence: 12, arrivalTicks: 777, payload: (0..<15).map { UInt8(0x30 + $0) }))
        XCTAssertEqual(s.slots[0].entries.compactMap { $0 }.count, 1); XCTAssertEqual(s.slots[1].sequence, 0)
        XCTAssertNil(KeysSnapshot(bytes: Array(b.prefix(20)))); b[0] = 9; XCTAssertNil(KeysSnapshot(bytes: b))
    }

    // MARK: The client against a fake keys driver

    final class FakeProbe: KeysProbeControlling, @unchecked Sendable {
        var armed = false, armBuffers = 0, terminated = 0
        var armCalls: [(interfaces: Int, buffers: Int, leaseMs: Int, bcd: Int, desc: Int)] = []
        var bytes: [UInt8] = KeysProbeProtocolTests.status { b, at in KeysProbeProtocolTests.fillInterface1(&b, at) }
        var reachable = true
        func arm(interfaces: Int, buffers: Int, leaseMs: Int, bcdDevice: Int, reportDescriptorLength: Int) -> KeysProbeReply {
            armed = true; armBuffers = buffers
            armCalls.append((interfaces, buffers, leaseMs, bcdDevice, reportDescriptorLength))
            return reachable ? KeysProbeReply(kr: 0) : .failure(-1, "the keys driver is not running")
        }
        func disarm() -> KeysProbeReply { armed = false; return reachable ? KeysProbeReply(kr: 0) : .failure(-1, "the keys driver is not running") }
        func status() -> (reply: KeysProbeReply, status: KeysProbeStatus?) {
            guard reachable else { return (.failure(-1, "the keys driver is not running"), nil) }
            return (KeysProbeReply(kr: 0, bytes: bytes), KeysProbeStatus(bytes: bytes))
        }
        func terminate() -> KeysProbeReply { terminated += 1; return KeysProbeReply(kr: 0) }
    }

    func testTheClientRefusesBadArgumentsAndCallsTheSelectorsItsDocsName() {
        var calls: [(UInt32, [UInt64])] = []
        let client = KeysProbeClient { sel, scalars, _, _ in calls.append((sel, scalars)); return KeysProbeReply(kr: 0) }
        XCTAssertFalse(client.arm(interfaces: 3, buffers: 0, leaseMs: 10_000, bcdDevice: 0, reportDescriptorLength: 0).ok)
        XCTAssertFalse(client.arm(interfaces: 3, buffers: 5, leaseMs: 10_000, bcdDevice: 0, reportDescriptorLength: 0).ok)
        XCTAssertFalse(client.arm(interfaces: 0, buffers: 2, leaseMs: 10_000, bcdDevice: 0, reportDescriptorLength: 0).ok)
        XCTAssertFalse(client.arm(interfaces: 4, buffers: 2, leaseMs: 10_000, bcdDevice: 0, reportDescriptorLength: 0).ok)
        XCTAssertFalse(client.arm(interfaces: 3, buffers: 2, leaseMs: 0, bcdDevice: 0, reportDescriptorLength: 0).ok)
        XCTAssertFalse(client.arm(interfaces: 3, buffers: 2, leaseMs: 10_001, bcdDevice: 0, reportDescriptorLength: 0).ok)
        XCTAssertFalse(client.arm(interfaces: 3, buffers: 2, leaseMs: 10_000, bcdDevice: 0x10000, reportDescriptorLength: 0).ok)
        XCTAssertFalse(client.setMasks(slot: 2, reportID: 0, mask: [UInt8](repeating: 0, count: 32)).ok)
        XCTAssertFalse(client.setMasks(slot: 0, reportID: 8, mask: [UInt8](repeating: 0, count: 32)).ok)
        XCTAssertFalse(client.setMasks(slot: 0, reportID: 2, mask: [1, 2]).ok)
        XCTAssertFalse(client.kick(slots: 0).ok); XCTAssertFalse(client.kick(slots: 4).ok)
        XCTAssertTrue(calls.isEmpty, "a bad argument never reaches the driver")
        XCTAssertTrue(client.arm(interfaces: 1, buffers: 3, leaseMs: 10_000, bcdDevice: 0x0123, reportDescriptorLength: 452).ok)
        XCTAssertEqual(calls.last?.0, P.Selector.arm); XCTAssertEqual(calls.last?.1, [1, 3, 10_000, 0x0123, 452])
        _ = client.disarm()
        XCTAssertEqual(calls.last?.0, P.Selector.disarm)
        _ = client.terminate()
        XCTAssertEqual(calls.last?.0, P.Selector.terminate)
        var mask = [UInt8](repeating: 0, count: 32); mask[1] = 0xFF; mask[8] = 0x01; mask[31] = 0x80
        XCTAssertTrue(client.setMasks(slot: 0, reportID: 2, mask: mask).ok)
        XCTAssertEqual(calls.last?.0, P.Selector.setMasks)
        XCTAssertEqual(calls.last?.1, [0, 2, 0xFF00, 0x01, 0, 0x8000_0000_0000_0000], "slot, report ID, then the 32 bytes as four little-endian words")
        XCTAssertTrue(client.kick(slots: 1).ok)
        XCTAssertEqual(calls.last?.0, P.Selector.kick); XCTAssertEqual(calls.last?.1, [1])
        XCTAssertEqual(calls.count, 5, "no other call was made")
        // the probe's own arm: both interfaces, the longest lease, nothing checked
        _ = client.armForProbe(buffers: 2)
        XCTAssertEqual(calls.last?.1, [3, 2, 10_000, 0, 0])
    }

    func testTheClientDecodesTheStatusAndTheSnapshotAndSaysWhenItCannot() throws {
        let good = KeysProbeProtocolTests.status { b, at in Self.fillInterface1(&b, at) }
        var answer = KeysProbeReply(kr: 0, bytes: good)
        var seen: [(UInt32, Int)] = []
        let client = KeysProbeClient { sel, _, _, cap in seen.append((sel, cap)); return answer }
        XCTAssertEqual(client.status().status?.pid, 4242)
        XCTAssertEqual(seen.last?.0, P.Selector.status); XCTAssertEqual(seen.last?.1, P.statusSize)
        answer = KeysProbeReply(kr: 0, bytes: [1, 2, 3])
        let bad = client.status()
        XCTAssertNil(bad.status)
        XCTAssertFalse(bad.reply.ok); XCTAssertTrue(bad.reply.note?.contains("not a structure this build understands") == true)
        let snap = client.snapshot()
        XCTAssertNil(snap.snapshot); XCTAssertEqual(seen.last?.0, P.Selector.snapshot); XCTAssertEqual(seen.last?.1, P.Snap.size)
        XCTAssertTrue(snap.reply.note?.contains("snapshot") == true)
    }

    func testTheClientFindsTheKeysRootOfTheRealDriversSecondProcess() throws {
        let src = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Output/VirtualHID/KeysProbeClient.swift"), encoding: .utf8)
        XCTAssertTrue(src.contains("\"IOUserServerName\": KeysProbeProtocol.keysServerName"))
        XCTAssertTrue(src.contains("\"IOUserClass\": KeysProbeProtocol.keysRootClass"))
        XCTAssertFalse(src.contains("crash")); XCTAssertFalse(src.contains(".second")); XCTAssertFalse(src.contains("second:"))
    }

    // MARK: The command line

    func testTheCommandLineParsesEveryCommandAndRefusesTheRest() {
        func parse(_ args: String...) -> KeysProbeCLI.Parse { KeysProbeCLI.parse(arguments: ["GDHub", "--keys-probe"] + args) }
        XCTAssertEqual(KeysProbeCLI.parse(arguments: ["GDHub"]), .notRequested)
        XCTAssertEqual(KeysProbeCLI.parse(arguments: ["GDHub", "--engine"]), .notRequested)
        XCTAssertEqual(parse("status"), .run(.status))
        XCTAssertEqual(parse("disarm"), .run(.disarm))
        XCTAssertEqual(parse("terminate"), .run(.terminate))
        XCTAssertEqual(parse("arm"), .run(.arm(buffers: 2, seconds: 60)), "renews for 60 s unless told otherwise")
        XCTAssertEqual(parse("arm", "--buffers", "4"), .run(.arm(buffers: 4, seconds: 60)))
        XCTAssertEqual(parse("arm", "--for", "20", "--buffers", "1"), .run(.arm(buffers: 1, seconds: 20)))
        XCTAssertEqual(parse("watch"), .run(.watch(seconds: nil, buffers: 2, arm: true, disarmAtEnd: false)))
        XCTAssertEqual(parse("watch", "--seconds", "30", "--buffers", "1", "--no-arm", "--disarm-at-end"),
                       .run(.watch(seconds: 30, buffers: 1, arm: false, disarmAtEnd: true)))
        for bad in [[], ["frobnicate"], ["arm", "--buffers", "0"], ["arm", "--buffers", "5"], ["arm", "--buffers"], ["arm", "--for", "0"], ["arm", "--for", "x"],
                    ["arm", "--now"], ["watch", "--seconds", "x"], ["status", "--now"], ["watch", "--bogus"], ["crash"], ["crash", "--yes-crash-the-probe"]] {
            guard case .usage = KeysProbeCLI.parse(arguments: ["GDHub", "--keys-probe"] + bad) else { return XCTFail("\(bad)") }
        }
    }

    func testArmRenewsTheLeaseEveryTwoSecondsForTheTimeAskedAndThenStops() {
        let probe = FakeProbe()
        var lines: [String] = [], slept: [TimeInterval] = []
        let code = KeysProbeCLI.execute(.arm(buffers: 3, seconds: 7), probe: probe, out: { lines.append($0) }, sleep: { slept.append($0) })
        XCTAssertEqual(code, 0)
        XCTAssertEqual(slept, [2, 2, 2, 1], "seven seconds in steps of two")
        XCTAssertEqual(probe.armCalls.count, 4, "the arm and three renewals (not one at the very end)")
        XCTAssertTrue(probe.armCalls.allSatisfy { $0.interfaces == 3 && $0.buffers == 3 && $0.leaseMs == 10_000 && $0.bcd == 0 && $0.desc == 0 }, "interfaces 1 and 5, firmware not checked")
        XCTAssertTrue(lines.first?.contains("renewing the 10 s lease every 2 s for 7 s") == true, lines.joined(separator: "\n"))
        XCTAssertTrue(lines.last?.hasPrefix("not renewing any more") == true)
        let gone = FakeProbe(); gone.reachable = false
        lines = []
        XCTAssertEqual(KeysProbeCLI.execute(.arm(buffers: 2, seconds: 60), probe: gone, out: { lines.append($0) }, sleep: { _ in }), 1)
    }

    func testWatchArmsRenewsPollsOncePerSecondAndSaysWhenTheDriverIsGone() {
        let probe = FakeProbe()
        var lines: [String] = [], slept: [TimeInterval] = []
        let code = KeysProbeCLI.execute(.watch(seconds: 4, buffers: 3, arm: true, disarmAtEnd: true), probe: probe, out: { lines.append($0) }, sleep: { slept.append($0) })
        XCTAssertEqual(code, 0)
        XCTAssertEqual(slept, [1, 1, 1, 1], "one second between polls")
        XCTAssertEqual(lines.count, 1 + 5 + 1, "armed, five status lines (0...4 s), disarmed")
        XCTAssertEqual(probe.armCalls.count, 3, "the arm, and a renewal at 2 s and at 4 s")
        XCTAssertTrue(lines[0].hasPrefix("armed with 3 buffers"), lines[0])
        XCTAssertTrue(lines[1].contains("keys driver pid 4242 armed"), lines[1])
        XCTAssertEqual(lines.last, "disarmed")
        XCTAssertFalse(probe.armed, "--disarm-at-end")
        XCTAssertEqual(probe.armBuffers, 3)

        let noArm = FakeProbe()
        _ = KeysProbeCLI.execute(.watch(seconds: 3, buffers: 2, arm: false, disarmAtEnd: false), probe: noArm, out: { _ in }, sleep: { _ in })
        XCTAssertTrue(noArm.armCalls.isEmpty, "--no-arm never arms or renews")

        let gone = FakeProbe(); gone.reachable = false
        lines = []
        XCTAssertEqual(KeysProbeCLI.execute(.watch(seconds: nil, buffers: 2, arm: true, disarmAtEnd: false), probe: gone, out: { lines.append($0) }, sleep: { _ in }), 1)
        XCTAssertTrue(lines.joined().contains("the keys driver is not running"), lines.joined())
    }

    func testStatusPrintsTheKeysProcessAndHowToSeeItIsAProcessOfItsOwn() {
        let probe = FakeProbe()
        var lines: [String] = []
        XCTAssertEqual(KeysProbeCLI.execute(.status, probe: probe, out: { lines.append($0) }, sleep: { _ in }), 0)
        XCTAssertTrue(lines.contains { $0.contains("keys process: pid 4242") && $0.contains("com.interlinked.gdhub.VirtualHID.keys") }, lines.joined(separator: "\n"))
        lines = []
        XCTAssertEqual(KeysProbeCLI.execute(.terminate, probe: probe, out: { lines.append($0) }, sleep: { _ in }), 0)
        XCTAssertEqual(probe.terminated, 1)
    }
}
