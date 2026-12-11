import XCTest
@testable import GDHub

/// K1b (docs/plans/omega-keys-driver-plan.md): `Dext/GDHubVirtualHID/GDHubKeysProtocol.h` and `KeysProbeProtocol.swift` say the same thing, the status
/// structure decodes by offset, the words the CLI and the template keep are what they should be, and the client's calls and the CLI's commands do what
/// they say against a fake keys driver.
final class KeysProbeProtocolTests: XCTestCase {
    private func headerDefines() throws -> [String: UInt64] {
        let url = ListenFixtures.repoRoot.appendingPathComponent("Dext/GDHubVirtualHID/GDHubKeysProtocol.h")
        let text = try String(contentsOf: url, encoding: .utf8)
        var out: [String: UInt64] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 3, parts[0] == "#define", parts[1].hasPrefix("GK_") else { continue }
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
        let mirror: [String: UInt64] = [
            "GK_PROTOCOL_VERSION": P.version, "GK_USERCLIENT_TYPE": UInt64(P.userClientType),
            "GK_SEL_HELLO": UInt64(P.Selector.hello), "GK_SEL_ARM": UInt64(P.Selector.arm), "GK_SEL_DISARM": UInt64(P.Selector.disarm),
            "GK_SEL_STATUS": UInt64(P.Selector.status),
            "GK_SEL_TERMINATE": UInt64(P.Selector.terminate), "GK_SEL_COUNT": UInt64(P.Selector.count),
            "GK_MAX_BUFFERS": UInt64(P.maxBuffers),
            "GK_SLOT_IF1": 0, "GK_SLOT_IF5": 1, "GK_SLOT_COUNT": 2,
            "GK_EVENT_CAP": UInt64(P.eventCap), "GK_REPORT_BUCKETS": UInt64(P.reportBuckets), "GK_HIST_BINS": UInt64(P.histBins),
            "GK_IF_SIZE": UInt64(P.ifaceSize), "GK_ST_HEADER_SIZE": UInt64(P.headerSize), "GK_STATUS_VERSION": P.version,
            "GK_FLAG_ARMED": UInt64(P.Flag.armed), "GK_FLAG_DECLINE_BUILD": UInt64(P.Flag.declineBuild),
            "GK_FLAG_TERMINATING": UInt64(P.Flag.terminating), "GK_FLAG_POWERED": UInt64(P.Flag.powered),
            "GK_DECLINE_NONE": 0, "GK_DECLINE_BUILD": UInt64(P.Decline.build.rawValue), "GK_DECLINE_NOT_ARMED": UInt64(P.Decline.notArmed.rawValue),
            "GK_DECLINE_TERMINATING": UInt64(P.Decline.terminating.rawValue), "GK_DECLINE_PROVIDER": UInt64(P.Decline.provider.rawValue),
            "GK_DECLINE_SETUP": UInt64(P.Decline.setup.rawValue), "GK_DECLINE_NO_ENDPOINT": UInt64(P.Decline.noEndpoint.rawValue),
            "GK_DECLINE_OPEN": UInt64(P.Decline.open.rawValue),
            "GK_EV_ROOT_START": UInt64(P.EventKind.rootStart.rawValue), "GK_EV_ROOT_STOP": UInt64(P.EventKind.rootStop.rawValue),
            "GK_EV_IF_CLAIMED": UInt64(P.EventKind.ifClaimed.rawValue), "GK_EV_IF_DECLINED": UInt64(P.EventKind.ifDeclined.rawValue),
            "GK_EV_IF_STOP": UInt64(P.EventKind.ifStop.rawValue), "GK_EV_POWER": UInt64(P.EventKind.power.rawValue),
            "GK_EV_OPEN_FAILED": UInt64(P.EventKind.openFailed.rawValue), "GK_EV_FIRST_PACKET": UInt64(P.EventKind.firstPacket.rawValue),
            "GK_EV_IO_ERROR": UInt64(P.EventKind.ioError.rawValue), "GK_EV_STALLED": UInt64(P.EventKind.stalled.rawValue),
            "GK_EV_ARMED": UInt64(P.EventKind.armed.rawValue), "GK_EV_DISARMED": UInt64(P.EventKind.disarmed.rawValue),
            "GK_EV_TERMINATE": UInt64(P.EventKind.terminate.rawValue),
            "GK_EV_SUBMIT_FAILED": UInt64(P.EventKind.submitFailed.rawValue), "GK_EV_USER_CLIENT": UInt64(P.EventKind.userClient.rawValue),
            // the status header
            "GK_ST_OFF_VERSION": UInt64(P.Header.version), "GK_ST_OFF_SIZE": UInt64(P.Header.size), "GK_ST_OFF_BUILD": UInt64(P.Header.build),
            "GK_ST_OFF_NONCE": UInt64(P.Header.nonce), "GK_ST_OFF_PID": UInt64(P.Header.pid), "GK_ST_OFF_RESERVED20": UInt64(P.Header.reserved20),
            "GK_ST_OFF_FLAGS": UInt64(P.Header.flags), "GK_ST_OFF_ARM_BUFFERS": UInt64(P.Header.armBuffers),
            "GK_ST_OFF_ROOT_STARTS": UInt64(P.Header.rootStarts), "GK_ST_OFF_ROOT_STOPS": UInt64(P.Header.rootStops),
            "GK_ST_OFF_NOW_TICKS": UInt64(P.Header.nowTicks), "GK_ST_OFF_TB_NUMER": UInt64(P.Header.tbNumer), "GK_ST_OFF_TB_DENOM": UInt64(P.Header.tbDenom),
            "GK_ST_OFF_CPU_NS": UInt64(P.Header.cpuNs), "GK_ST_OFF_UPTIME_NS": UInt64(P.Header.uptimeNs),
            "GK_ST_OFF_EVENT_COUNT": UInt64(P.Header.eventCount), "GK_ST_OFF_EVENT_CAP": UInt64(P.Header.eventCap),
            "GK_ST_OFF_IFACE_COUNT": UInt64(P.Header.ifaceCount), "GK_ST_OFF_IFACE_STRIDE": UInt64(P.Header.ifaceStride),
            "GK_ST_OFF_EVENT_OFFSET": UInt64(P.Header.eventOffset), "GK_ST_OFF_IFACE_OFFSET": UInt64(P.Header.ifaceOffset), "GK_ST_OFF_ARM_NS": UInt64(P.Header.armNs),
            // one interface slot
            "GK_IF_OFF_SLOT": UInt64(P.IfOff.slot), "GK_IF_OFF_IF_NUMBER": UInt64(P.IfOff.ifNumber), "GK_IF_OFF_PRESENT": UInt64(P.IfOff.present),
            "GK_IF_OFF_PID": UInt64(P.IfOff.pid), "GK_IF_OFF_STARTS": UInt64(P.IfOff.starts), "GK_IF_OFF_DECLINES": UInt64(P.IfOff.declines),
            "GK_IF_OFF_STOPS": UInt64(P.IfOff.stops), "GK_IF_OFF_LAST_DECLINE": UInt64(P.IfOff.lastDecline),
            "GK_IF_OFF_LAST_START_TICKS": UInt64(P.IfOff.lastStartTicks), "GK_IF_OFF_LAST_STOP_TICKS": UInt64(P.IfOff.lastStopTicks),
            "GK_IF_OFF_OPEN_STATUS": UInt64(P.IfOff.openStatus), "GK_IF_OFF_COPY_PIPE_STATUS": UInt64(P.IfOff.copyPipeStatus),
            "GK_IF_OFF_FIRST_SUBMIT": UInt64(P.IfOff.firstSubmit), "GK_IF_OFF_LAST_SUBMIT": UInt64(P.IfOff.lastSubmit),
            "GK_IF_OFF_CFG_TOTAL_LEN": UInt64(P.IfOff.cfgTotalLength), "GK_IF_OFF_CFG_VALUE": UInt64(P.IfOff.cfgValue),
            "GK_IF_OFF_IF_CLASS": UInt64(P.IfOff.ifClass), "GK_IF_OFF_IF_SUBCLASS": UInt64(P.IfOff.ifSubClass), "GK_IF_OFF_IF_PROTOCOL": UInt64(P.IfOff.ifProtocol),
            "GK_IF_OFF_NUM_ENDPOINTS": UInt64(P.IfOff.numEndpoints), "GK_IF_OFF_ALT_SETTING": UInt64(P.IfOff.altSetting),
            "GK_IF_OFF_EP_ADDRESS": UInt64(P.IfOff.epAddress), "GK_IF_OFF_EP_ATTRIBUTES": UInt64(P.IfOff.epAttributes),
            "GK_IF_OFF_EP_MAX_PACKET": UInt64(P.IfOff.epMaxPacket), "GK_IF_OFF_EP_INTERVAL": UInt64(P.IfOff.epInterval),
            "GK_IF_OFF_BUFFERS": UInt64(P.IfOff.buffers), "GK_IF_OFF_BUFFER_BYTES": UInt64(P.IfOff.bufferBytes),
            "GK_IF_OFF_IN_ENDPOINTS": UInt64(P.IfOff.inEndpoints), "GK_IF_OFF_OUT_ENDPOINTS": UInt64(P.IfOff.outEndpoints),
            "GK_IF_OFF_OUTSTANDING": UInt64(P.IfOff.outstanding), "GK_IF_OFF_PACKETS": UInt64(P.IfOff.packets), "GK_IF_OFF_BYTES": UInt64(P.IfOff.bytes),
            "GK_IF_OFF_ERRORS": UInt64(P.IfOff.errors), "GK_IF_OFF_ABORTED": UInt64(P.IfOff.aborted), "GK_IF_OFF_FIRST_PACKET": UInt64(P.IfOff.firstPacket),
            "GK_IF_OFF_LAST_PACKET": UInt64(P.IfOff.lastPacket), "GK_IF_OFF_DELTA_COUNT": UInt64(P.IfOff.deltaCount),
            "GK_IF_OFF_DELTA_MIN": UInt64(P.IfOff.deltaMin), "GK_IF_OFF_DELTA_MAX": UInt64(P.IfOff.deltaMax), "GK_IF_OFF_DELTA_SUM": UInt64(P.IfOff.deltaSum),
            "GK_IF_OFF_DELTA_HIST": UInt64(P.IfOff.deltaHist), "GK_IF_OFF_ERR_CODE": UInt64(P.IfOff.errCode), "GK_IF_OFF_ERR_COUNT": UInt64(P.IfOff.errCount),
            "GK_IF_OFF_ERR_OTHER": UInt64(P.IfOff.errOther), "GK_IF_OFF_CONSEC_ERR_MAX": UInt64(P.IfOff.consecErrMax),
            "GK_IF_OFF_STALLED": UInt64(P.IfOff.stalled), "GK_IF_OFF_REPORTS": UInt64(P.IfOff.reports),
            "GK_REPORT_SIZE": UInt64(P.IfOff.reportSize), "GK_REPORT_OFF_COUNT": UInt64(P.IfOff.reportCount),
            "GK_REPORT_OFF_LAST_LEN": UInt64(P.IfOff.reportLastLen), "GK_REPORT_OFF_MIN_LEN": UInt64(P.IfOff.reportMinLen),
            "GK_REPORT_OFF_MAX_LEN": UInt64(P.IfOff.reportMaxLen), "GK_REPORT_OFF_FIRST_BYTE": UInt64(P.IfOff.reportFirstByte),
            "GK_REPORT_OFF_LAST": UInt64(P.IfOff.reportLast),
        ]
        for (name, value) in mirror { XCTAssertEqual(h[name], value, name) }
        // Every numeric define of the header is mirrored (the two that are expressions, the status size and the last-bytes count, are checked below).
        for name in h.keys where mirror[name] == nil {
            XCTAssertTrue(["GK_ERR_SLOTS", "GK_LAST_BYTES", "GK_EVENT_CAP_UNUSED", "GK_ST_EVENT_BYTES"].contains(name), "\(name) is in the header but not in the Swift mirror")
        }
        XCTAssertEqual(P.statusSize, P.headerSize + P.eventCap * 16 + 2 * P.ifaceSize)
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Dext/GDHubVirtualHID/GDHubKeysProtocol.h"), encoding: .utf8)
        XCTAssertTrue(text.contains("#define GK_STATUS_SIZE              (GK_ST_HEADER_SIZE + GK_EVENT_CAP * GK_ST_EVENT_BYTES + GK_SLOT_COUNT * GK_IF_SIZE)"))
        XCTAssertEqual(h["GK_ST_EVENT_BYTES"], 16)
    }

    func testTheSelectorsAreFiveAndThereIsNoCrashSelector() throws {
        XCTAssertEqual([P.Selector.hello, P.Selector.arm, P.Selector.disarm, P.Selector.status, P.Selector.terminate], [0, 1, 2, 3, 4])
        XCTAssertEqual(P.Selector.count, 5)
        let h = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Dext/GDHubVirtualHID/GDHubKeysProtocol.h"), encoding: .utf8)
        for line in h.split(separator: "\n") where line.contains("#define") { XCTAssertFalse(line.contains("CRASH"), String(line)) }
        XCTAssertEqual(P.EventKind(rawValue: 14)?.words, "submit failed"); XCTAssertEqual(P.EventKind(rawValue: 15)?.words, "client"); XCTAssertNil(P.EventKind(rawValue: 16))
    }

    // MARK: A status as the keys driver would write it

    /// Builds a status structure with the fields a test cares about.
    static func status(armed: Bool = true, nonce: UInt64 = 0x1234, pid: Int = 4242, cpuNs: UInt64 = 1_000_000_000, uptimeNs: UInt64 = 10_000_000_000,
                       events: [(kind: UInt16, iface: UInt16, arg: UInt32)] = [],
                       if5: ((inout [UInt8], Int) -> Void)? = nil, if1: ((inout [UInt8], Int) -> Void)? = nil) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: P.statusSize)
        func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
        put(P.Header.version, 1, 2); put(P.Header.size, UInt64(P.statusSize), 2); put(P.Header.build, 1, 4)
        put(P.Header.nonce, nonce, 8); put(P.Header.pid, UInt64(pid), 4)
        put(P.Header.flags, armed ? UInt64(P.Flag.armed | P.Flag.powered) : UInt64(P.Flag.powered), 4)
        put(P.Header.armBuffers, 2, 4); put(P.Header.rootStarts, 1, 4)
        put(P.Header.tbNumer, 125, 4); put(P.Header.tbDenom, 3, 4)            // Apple silicon: 41.67 ns a tick
        put(P.Header.cpuNs, cpuNs, 8); put(P.Header.uptimeNs, uptimeNs, 8)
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

    /// Interface 1 as K0 describes it: report 1 (7 bytes), report 2 (6) and report 3 (3) on an interrupt IN endpoint.
    static func fillInterface1(_ b: inout [UInt8], _ base: Int, packets: UInt64 = 1000, present: Bool = true) {
        func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[base + o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
        put(P.IfOff.slot, 0, 4); put(P.IfOff.ifNumber, 1, 4); put(P.IfOff.present, present ? 1 : 0, 4); put(P.IfOff.pid, 4242, 4)
        put(P.IfOff.starts, 1, 4); put(P.IfOff.cfgValue, 1, 4); put(P.IfOff.ifClass, 3, 4); put(P.IfOff.numEndpoints, 1, 4)
        put(P.IfOff.epAddress, 0x82, 4); put(P.IfOff.epAttributes, 3, 4); put(P.IfOff.epMaxPacket, 16, 4); put(P.IfOff.epInterval, 1, 4)
        put(P.IfOff.buffers, 2, 4); put(P.IfOff.bufferBytes, 16, 4); put(P.IfOff.inEndpoints, 1, 4)
        put(P.IfOff.packets, packets, 8); put(P.IfOff.bytes, packets * 6, 8)
        put(P.IfOff.deltaCount, packets - 1, 8); put(P.IfOff.deltaMin, 24_000, 8); put(P.IfOff.deltaMax, 96_000, 8); put(P.IfOff.deltaSum, 24_000 * (packets - 1), 8)
        // report 1: 600 packets of 7 bytes; report 2: 390 of 6; report 3: 10 of 3
        for (id, count, len) in [(1, 600, 7), (2, 390, 6), (3, 10, 3)] {
            let o = P.IfOff.reports + id * P.IfOff.reportSize
            put(o + P.IfOff.reportCount, UInt64(count), 8); put(o + P.IfOff.reportLastLen, UInt64(len), 4)
            put(o + P.IfOff.reportMinLen, UInt64(len), 4); put(o + P.IfOff.reportMaxLen, UInt64(len), 4); put(o + P.IfOff.reportFirstByte, UInt64(id), 4)
            b[base + o + P.IfOff.reportLast] = UInt8(id)
            b[base + o + P.IfOff.reportLast + 1] = 0xAB
        }
    }

    func testAStatusDecodesByOffset() throws {
        let bytes = Self.status(events: [(11, 0xFFFF, 2), (3, 0, 1), (8, 0, 7)]) { b, at in Self.fillInterface1(&b, at) }
        XCTAssertEqual(bytes.count, 2688)
        let s = try XCTUnwrap(KeysProbeStatus(bytes: bytes))
        XCTAssertEqual(s.pid, 4242); XCTAssertEqual(s.nonce, 0x1234)
        XCTAssertTrue(s.armed); XCTAssertTrue(s.powered); XCTAssertFalse(s.declineBuild); XCTAssertFalse(s.terminating)
        XCTAssertEqual(s.armBuffers, 2)
        XCTAssertEqual(s.events.map { $0.known }, [.armed, .ifClaimed, .firstPacket])
        XCTAssertEqual(s.events[2].arg, 7); XCTAssertEqual(s.events[1].iface, 0)
        XCTAssertEqual(s.interfaces.count, 2)
        let i1 = try XCTUnwrap(s.interface(0))
        XCTAssertEqual(i1.interfaceNumber, 1); XCTAssertTrue(i1.present); XCTAssertEqual(i1.endpointAddress, 0x82)
        XCTAssertEqual(i1.maxPacket, 16); XCTAssertEqual(i1.interval, 1); XCTAssertEqual(i1.packets, 1000)
        XCTAssertEqual(i1.reports[1].count, 600); XCTAssertEqual(i1.reports[2].lastLength, 6); XCTAssertEqual(i1.reports[3].maxLength, 3)
        XCTAssertEqual(i1.lastHex(bucket: 1), "01 ab 00 00 00 00 00")
        XCTAssertEqual(i1.lastHex(bucket: 3), "03 ab 00")
        XCTAssertFalse(try XCTUnwrap(s.interface(1)).seen, "interface 5 never started a service")
    }

    func testAShortOrUnknownStatusIsNotDecoded() {
        XCTAssertNil(KeysProbeStatus(bytes: []))
        XCTAssertNil(KeysProbeStatus(bytes: [UInt8](repeating: 0, count: 100)))
        var other = Self.status()
        other[0] = 2                                          // a version this build does not know
        XCTAssertNil(KeysProbeStatus(bytes: other))
        // A status cut short after the header still decodes, with no interfaces.
        let cut = Array(Self.status().prefix(300))
        XCTAssertEqual(KeysProbeStatus(bytes: cut)?.interfaces.count, 0)
    }

    func testTheSummaryNamesTheHolderTheCountsAndTheGaps() throws {
        let s = try XCTUnwrap(KeysProbeStatus(bytes: Self.status { b, at in Self.fillInterface1(&b, at) }))
        let line = KeysProbeWords.summary(s)
        XCTAssertTrue(line.hasPrefix("keys driver pid 4242 armed | if1: held by GDHub's driver"), line)
        XCTAssertTrue(line.contains("ep 0x82 int 1 ms mps 16"), line)
        XCTAssertTrue(line.contains("1000 packets"), line)
        XCTAssertTrue(line.contains("byte0 1:600 2:390 3:10"), line)
        XCTAssertTrue(line.contains("len 1:7 2:6 3:3"), line)
        // 24 000 ticks at 125/3 ns = 1000 us; 96 000 ticks = 4000 us
        XCTAssertTrue(line.contains("gap us min/mean/max 1000/1000/4000"), line)
        XCTAssertTrue(line.contains("if5: never started a service"), line)
    }

    func testTheSummaryShowsTheGrowthAndTheCPUOfTheSameProcessOnly() throws {
        let earlier = try XCTUnwrap(KeysProbeStatus(bytes: Self.status(cpuNs: 1_000_000_000, uptimeNs: 10_000_000_000) { b, at in Self.fillInterface1(&b, at, packets: 400) }))
        let now = try XCTUnwrap(KeysProbeStatus(bytes: Self.status(cpuNs: 1_020_000_000, uptimeNs: 11_000_000_000) { b, at in Self.fillInterface1(&b, at, packets: 1000) }))
        XCTAssertEqual(try XCTUnwrap(now.cpuPercent(since: earlier)), 2.0, accuracy: 0.001, "20 ms of CPU in one second")
        let line = KeysProbeWords.summary(now, since: earlier)
        XCTAssertTrue(line.contains("cpu 2.00%"), line)
        XCTAssertTrue(line.contains("1000 packets (+600)"), line)
        // A new process (another nonce) has no baseline: no CPU and no growth.
        let reborn = try XCTUnwrap(KeysProbeStatus(bytes: Self.status(nonce: 0x9999, cpuNs: 5_000_000, uptimeNs: 500_000_000) { b, at in Self.fillInterface1(&b, at, packets: 10) }))
        XCTAssertNil(reborn.cpuPercent(since: earlier))
        // From build 27 the driver sends 0 (it may not read its own CPU time): no CPU share, and the summary does not print one.
        let unmeasured = try XCTUnwrap(KeysProbeStatus(bytes: Self.status(cpuNs: 0, uptimeNs: 12_000_000_000) { b, at in Self.fillInterface1(&b, at, packets: 1100) }))
        XCTAssertNil(unmeasured.cpuPercent(since: now))
        XCTAssertFalse(KeysProbeWords.summary(unmeasured, since: now).contains("cpu"))
        let line2 = KeysProbeWords.summary(reborn, since: earlier)
        XCTAssertFalse(line2.contains("cpu"), line2)
        XCTAssertFalse(line2.contains("(+"), line2)
    }

    func testADeclinedInterfaceSaysWhyAndANotArmedDriverSaysSo() throws {
        let bytes = Self.status(armed: false) { b, at in
            func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[at + o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
            put(P.IfOff.ifNumber, 1, 4); put(P.IfOff.declines, 1, 4); put(P.IfOff.lastDecline, UInt64(P.Decline.notArmed.rawValue), 4)
            put(P.IfOff.epAddress, 0x82, 4); put(P.IfOff.epInterval, 1, 4); put(P.IfOff.epMaxPacket, 16, 4)
        }
        let line = KeysProbeWords.summary(try XCTUnwrap(KeysProbeStatus(bytes: bytes)))
        XCTAssertTrue(line.contains("not armed"), line)
        XCTAssertTrue(line.contains("if1: declined (not armed)"), line)
    }

    func testErrorsAreNamedAndAStalledReadSaysItStopped() throws {
        let bytes = Self.status { b, at in
            Self.fillInterface1(&b, at)
            func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[at + o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
            put(P.IfOff.errors, 9, 8); put(P.IfOff.errCode, UInt64(0xE000_02D8), 4); put(P.IfOff.errCount, 9, 4); put(P.IfOff.stalled, 1, 4)
        }
        let line = KeysProbeWords.summary(try XCTUnwrap(KeysProbeStatus(bytes: bytes)))
        XCTAssertTrue(line.contains("errors 9 (aborted x9), reads stopped"), line)
    }

    func testEventsReadInWords() throws {
        let s = try XCTUnwrap(KeysProbeStatus(bytes: Self.status(events: [(11, 0xFFFF, 2), (3, 0, 1), (6, 0, 0x0)])))
        let words = KeysProbeWords.events(s)
        XCTAssertTrue(words.contains("armed"), words); XCTAssertTrue(words.contains("interface claimed if1"), words); XCTAssertTrue(words.contains("power if1"), words)
    }

    // MARK: The client against a fake keys driver

    final class FakeProbe: KeysProbeControlling, @unchecked Sendable {
        var armed = false, armBuffers = 0, terminated = 0
        var bytes: [UInt8] = KeysProbeProtocolTests.status { b, at in KeysProbeProtocolTests.fillInterface1(&b, at) }
        var reachable = true
        func arm(buffers: Int) -> KeysProbeReply { armed = true; armBuffers = buffers; return reachable ? KeysProbeReply(kr: 0) : .failure(-1, "the keys driver is not running") }
        func disarm() -> KeysProbeReply { armed = false; return reachable ? KeysProbeReply(kr: 0) : .failure(-1, "the keys driver is not running") }
        func status() -> (reply: KeysProbeReply, status: KeysProbeStatus?) {
            guard reachable else { return (.failure(-1, "the keys driver is not running"), nil) }
            return (KeysProbeReply(kr: 0, bytes: bytes), KeysProbeStatus(bytes: bytes))
        }
        func terminate() -> KeysProbeReply { terminated += 1; return KeysProbeReply(kr: 0) }
    }

    func testTheClientRefusesBadBuffersAndCallsTheSelectorsItsDocsName() {
        var calls: [(UInt32, [UInt64])] = []
        let client = KeysProbeClient { sel, scalars, _, _ in calls.append((sel, scalars)); return KeysProbeReply(kr: 0) }
        XCTAssertFalse(client.arm(buffers: 0).ok); XCTAssertFalse(client.arm(buffers: 5).ok)
        XCTAssertTrue(calls.isEmpty, "a bad buffer count never reaches the driver")
        XCTAssertTrue(client.arm(buffers: 3).ok)
        XCTAssertEqual(calls.last?.0, P.Selector.arm); XCTAssertEqual(calls.last?.1, [3])
        _ = client.disarm()
        XCTAssertEqual(calls.last?.0, P.Selector.disarm)
        _ = client.terminate()
        XCTAssertEqual(calls.last?.0, P.Selector.terminate)
        XCTAssertEqual(calls.count, 3, "no other call was made")
    }

    func testTheClientDecodesTheStatusAndSaysWhenItCannot() throws {
        let good = KeysProbeProtocolTests.status { b, at in Self.fillInterface1(&b, at) }
        var answer = KeysProbeReply(kr: 0, bytes: good)
        let client = KeysProbeClient { sel, _, _, cap in
            XCTAssertEqual(sel, P.Selector.status); XCTAssertEqual(cap, P.statusSize)
            return answer
        }
        XCTAssertEqual(client.status().status?.pid, 4242)
        answer = KeysProbeReply(kr: 0, bytes: [1, 2, 3])
        let bad = client.status()
        XCTAssertNil(bad.status)
        XCTAssertFalse(bad.reply.ok); XCTAssertTrue(bad.reply.note?.contains("not a structure this build understands") == true)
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
        XCTAssertEqual(parse("arm"), .run(.arm(buffers: 2)))
        XCTAssertEqual(parse("arm", "--buffers", "4"), .run(.arm(buffers: 4)))
        XCTAssertEqual(parse("watch"), .run(.watch(seconds: nil, buffers: 2, arm: true, disarmAtEnd: false)))
        XCTAssertEqual(parse("watch", "--seconds", "30", "--buffers", "1", "--no-arm", "--disarm-at-end"),
                       .run(.watch(seconds: 30, buffers: 1, arm: false, disarmAtEnd: true)))
        for bad in [[], ["frobnicate"], ["arm", "--buffers", "0"], ["arm", "--buffers", "5"], ["arm", "--buffers"], ["watch", "--seconds", "x"],
                    ["status", "--now"], ["watch", "--bogus"], ["crash"], ["crash", "--yes-crash-the-probe"]] {
            guard case .usage = KeysProbeCLI.parse(arguments: ["GDHub", "--keys-probe"] + bad) else { return XCTFail("\(bad)") }
        }
    }

    func testWatchArmsPollsOncePerSecondAndSaysWhenTheDriverIsGone() {
        let probe = FakeProbe()
        var lines: [String] = [], slept: [TimeInterval] = []
        let code = KeysProbeCLI.execute(.watch(seconds: 2, buffers: 3, arm: true, disarmAtEnd: true), probe: probe, out: { lines.append($0) }, sleep: { slept.append($0) })
        XCTAssertEqual(code, 0)
        XCTAssertEqual(slept, [1, 1], "one second between polls")
        XCTAssertEqual(lines.count, 1 + 3 + 1, "armed, three status lines (0, 1 and 2 s), disarmed")
        XCTAssertTrue(lines[0].hasPrefix("armed with 3 buffers"), lines[0])
        XCTAssertTrue(lines[1].contains("keys driver pid 4242 armed"), lines[1])
        XCTAssertEqual(lines.last, "disarmed")
        XCTAssertFalse(probe.armed, "--disarm-at-end")
        XCTAssertEqual(probe.armBuffers, 3)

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
