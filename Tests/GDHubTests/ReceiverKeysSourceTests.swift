import XCTest
@testable import GDHub

/// K1b (docs/plans/omega-keys-driver-plan.md): rules of the receiver-keys driver's source, personalities, entitlement and build, scanned from the files. The
/// driver is part of GDHub's own driver (Dext/GDHubVirtualHID, a second process of the same bundle), and it touches a receiver that is in use, so what it
/// may and may not do is pinned like the rest of the driver's rules are.
final class ReceiverKeysSourceTests: XCTestCase {
    private var repo: URL { ListenFixtures.repoRoot }
    private func text(_ rel: String) throws -> String { try String(contentsOf: repo.appendingPathComponent(rel), encoding: .utf8) }
    private func plist(_ rel: String) throws -> [String: Any] {
        let d = try Data(contentsOf: repo.appendingPathComponent(rel))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any])
    }
    private let dir = "Dext/GDHubVirtualHID/"
    /// Every file of the keys driver; all of them live next to the real driver's.
    /// Core/ holds the contract header and the DriverKit-free core (K2a): they are part of the scanned set, so every rule below covers them too.
    private let keysFiles = ["GDHubKeys.h", "Core/GDHubKeysProtocol.h", "Core/GDHubKeysCore.h", "Core/GDHubKeysCore.c", "GDHubKeysRoot.cpp", "GDHubKeysRoot.iig",
                             "GDHubKeysState.cpp", "GDHubKeysUserClient.cpp", "GDHubKeysUserClient.iig", "GDHubReceiverKeys.cpp", "GDHubReceiverKeys.iig"]
    private func source(_ name: String) throws -> String { try text(dir + name) }
    private func allSource() throws -> String { try keysFiles.map { try source($0) }.joined(separator: "\n") }

    /// The body of a function from its signature to the next top-level closing brace.
    private func body(_ s: String, from start: String) throws -> String {
        let a = try XCTUnwrap(s.range(of: start), start)
        let rest = s[a.lowerBound...]
        let end = try XCTUnwrap(rest.range(of: "\n}\n"), "end of \(start)")
        return String(rest[..<end.upperBound])
    }

    /// Code with the comments taken out (the rules are about what is called, not about what is said).
    private func code(_ s: String) -> String {
        s.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let r = line.range(of: "//") else { return String(line) }
            return String(line[..<r.lowerBound])
        }.joined(separator: "\n")
    }

    func testTheKeysDriverIsTheseElevenFilesInTheRealDriversFolder() throws {
        for f in keysFiles { XCTAssertTrue(FileManager.default.fileExists(atPath: repo.appendingPathComponent(dir + f).path), f) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.appendingPathComponent(dir + "GDHubKeysProtocol.h").path), "the contract file moved to Core/")
        XCTAssertTrue(try source("GDHubKeys.h").contains("#include \"Core/GDHubKeysProtocol.h\"") && source("GDHubKeys.h").contains("#include \"Core/GDHubKeysCore.h\""))
        // the class names the plan gave K2: GDHubKeysRoot, GDHubKeysUserClient, GDHubReceiverKeys, GDHubKeysProtocol.h
        let all = code(try allSource())
        for cls in ["GDHubKeysRoot", "GDHubKeysUserClient", "GDHubReceiverKeys"] { XCTAssertTrue(all.contains("class \(cls) : public"), cls) }
    }

    // MARK: It only reads

    func testNothingIsEverSentToTheDevice() throws {
        let all = code(try allSource())
        for forbidden in ["DeviceRequest", "AsyncDeviceRequest", "AbortDeviceRequests", "ClearStall", "SelectAlternateSetting", "kOpenOptionsSelectAlternateInterface",
                          "CopyStringDescriptor", "CopyDescriptor", "IsochIO", "AsyncIOBundled", "SetIdlePolicy", "AdjustPipe", "CopyDeviceRequest",
                          "kIOUSBEndpointDescriptorDirectionOut", "kIOMemoryDirectionOut", "SET_IDLE", "SET_PROTOCOL", "GET_DESCRIPTOR", "USBmakebmRequestType", "->IO(",
                          "WritePipe", "GetFrameNumber",
                          // K2f: the firmware is read from the interface's own registry properties; the device object is never touched
                          "CopyDevice", "IOUSBHostDevice", "CopyDeviceDescriptor"] {
            XCTAssertFalse(all.contains(forbidden), "the keys driver must not use \(forbidden)")
        }
    }

    func testTheOnlyPipeIsTheInterruptInEndpointTheDescriptorNamed() throws {
        let impl = try source("GDHubReceiverKeys.cpp")
        let c = code(impl)
        XCTAssertEqual(c.components(separatedBy: "CopyPipe(").count - 1, 1, "one CopyPipe in all")
        XCTAssertEqual(c.components(separatedBy: "AsyncIO(").count - 1, 1, "one AsyncIO in all")
        XCTAssertTrue(c.contains("CopyPipe((uint8_t)epAddr, &ivars->pipe)"))
        // epAddr is only ever set inside the branch of an IN endpoint, and only for an interrupt endpoint
        let walk = try XCTUnwrap(c.range(of: "while ((ep = IOUSBGetNextEndpointDescriptor"))
        let loop = String(c[walk.lowerBound...].prefix(900))
        XCTAssertTrue(loop.contains("if (ep->bEndpointAddress & kIOUSBEndpointDescriptorDirection) {"), "the IN branch")
        XCTAssertTrue(loop.contains("epAddr = ep->bEndpointAddress;"))
        let inBranch = try XCTUnwrap(loop.range(of: "} else {"))
        XCTAssertFalse(String(loop[inBranch.lowerBound...]).contains("epAddr ="), "an OUT endpoint is only counted")
        XCTAssertTrue(loop.contains("kIOUSBEndpointDescriptorTransferTypeInterrupt"))
        XCTAssertTrue(c.contains("Open(this, 0, nullptr)"), "a plain session: no alternate-setting option")
        XCTAssertTrue(c.contains("kIOMemoryDirectionIn"))
        XCTAssertTrue(c.contains("timeoutMs") == false && c.contains("iv->bufBytes, iv->action[idx], 0)"), "completion timeout 0, as an interrupt endpoint needs")
    }

    /// Build 26 (2026-12-11): the first status call SIGKILLed the keys process in getrusage, reached through
    /// clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID). DriverKit's sandbox forbids it; no clock_gettime, rusage or proc_ call in the driver.
    func testTheDriverMakesNoCallTheDriverKitSandboxKills() throws {
        var files = try FileManager.default.contentsOfDirectory(atPath: repo.appendingPathComponent(dir).path).filter { $0.hasSuffix(".cpp") || $0.hasSuffix(".h") }
        files += ["Core/GDHubKeysCore.c", "Core/GDHubKeysCore.h", "Core/GDHubKeysProtocol.h"]
        XCTAssertFalse(files.isEmpty)
        for f in files {
            let c = code(try source(f))
            for forbidden in ["clock_gettime", "getrusage", "CLOCK_PROCESS_CPUTIME_ID", "CLOCK_THREAD_CPUTIME_ID", "proc_", "task_info(", "thread_info(", "sysctl"] {
                XCTAssertFalse(c.contains(forbidden), "\(f) must not call \(forbidden): DriverKit's sandbox kills the driver")
            }
        }
    }

    /// devTerminate ends only the first driver process; the app's driver update must end the keys root too (the reviewer's note on build 26).
    func testTheDriverUpdateEndsTheKeysRootToo() throws {
        let dm = code(try text("Sources/GDHub/Output/VirtualHID/DriverManager.swift"))
        let a = try XCTUnwrap(dm.range(of: "dext.devTerminate()"))
        let after = dm[a.upperBound...].prefix(600)
        XCTAssertTrue(after.contains("KeysProbeClient().terminate()"), "the --dev-terminate-driver path must also terminate the keys root")
    }

    func testTheConfigurationDescriptorIsTheHostsCachedCopy() throws {
        let c = code(try source("GDHubReceiverKeys.cpp"))
        XCTAssertTrue(c.contains("CopyConfigurationDescriptor()"))
        XCTAssertTrue(c.contains("IOUSBHostFreeDescriptor(cfg)"), "freed")
        XCTAssertTrue(c.contains("GetInterfaceDescriptor(cfg)"))
    }

    /// K2f: the firmware (bcdDevice) comes from the interface's own registry properties, never from the device object, and only when the arm lists the interface.
    func testTheFirmwareIsReadFromTheInterfacesRegistryPropertiesOnlyWhenTheArmListsIt() throws {
        for f in keysFiles {
            let c = code(try source(f))
            for banned in ["CopyDevice", "IOUSBHostDevice", "CopyDeviceDescriptor", "IOUSBDeviceDescriptor"] { XCTAssertFalse(c.contains(banned), "\(f) must not use \(banned)") }
        }
        let impl = try source("GDHubReceiverKeys.cpp")
        let c = code(impl)
        XCTAssertEqual(c.components(separatedBy: "CopyProperties(").count - 1, 1, "one CopyProperties, on the interface")
        XCTAssertTrue(c.contains("ivars->itf->CopyProperties(&props)") && c.contains("OSDictionaryGetUInt64Value(props, \"bcdDevice\")") && c.contains("props->release();"))
        XCTAssertTrue(c.contains("gkc_hid_report_desc_len((const uint8_t *)cfg, cfg->wTotalLength, ifNumber)"), "the report descriptor length comes from the cached configuration")
        let start = try body(impl, from: "kern_return_t IMPL(GDHubReceiverKeys, Start)")
        let listed = try XCTUnwrap(start.range(of: "if (gk_slot_listed(slot)) {")), props = try XCTUnwrap(start.range(of: "CopyProperties(&props)"))
        let recorded = try XCTUnwrap(start.range(of: "GK_ASTORE(w->bcdDevice, bcd);")), gate = try XCTUnwrap(start.range(of: "uint32_t why = gk_gate("))
        XCTAssertLessThan(listed.lowerBound, props.lowerBound, "the properties are read only inside the 'listed' branch")
        XCTAssertLessThan(props.lowerBound, recorded.lowerBound)
        XCTAssertLessThan(recorded.lowerBound, gate.lowerBound, "recorded before the gate runs (so a declined Start still shows it)")
        XCTAssertTrue(start.contains("uint32_t bcd = 0;"), "a missing property (or an unlisted interface) is 0")
        XCTAssertTrue(start.contains("GK_ASTORE(w->reportDescLen, descLen);"))
        let state = code(try body(try source("GDHubKeysState.cpp"), from: "bool gk_slot_listed("))
        XCTAssertTrue(state.contains("IOLockLock(gGK.lock);") && state.contains("(gGK.arm.mask & (1u << slot)) != 0"))
    }

    // MARK: The gate

    func testTheStartGateDeclinesBeforeAnythingIsOpened() throws {
        let impl = try source("GDHubReceiverKeys.cpp")
        let start = try body(impl, from: "kern_return_t IMPL(GDHubReceiverKeys, Start)")
        let gate = try XCTUnwrap(start.range(of: "uint32_t why = gk_gate(slot, bcd, descLen, &arm);"))
        let open = try XCTUnwrap(start.range(of: "->Open(this, 0, nullptr)"))
        XCTAssertLessThan(gate.lowerBound, open.lowerBound, "the gate runs before Open")
        XCTAssertTrue(start.contains("if (why != GK_DECLINE_NONE) { declined(s, slot, why, kIOReturnUnsupported); GK_FAIL_START(kIOReturnUnsupported); }"),
                      "a declined Start returns kIOReturnUnsupported after undoing the super Start")
        // the tap's pattern (GDHubReceiverTap's TAP_FAIL_START): the super Stop, then the error
        XCTAssertTrue(impl.contains("#define GK_FAIL_START(kr) do { teardown(this, ivars); ivars->superStopped = true; Stop(provider, SUPERDISPATCH); return (kr); } while (0)"))
        XCTAssertTrue(try source("GDHubReceiverTap.cpp").contains("#define TAP_FAIL_START(kr) do { ivars->superStopped = true; Stop(provider, SUPERDISPATCH); return (kr); } while (0)"))
        // the process gate hands the core the arm (copied under the lock), the clock, the terminating flag and the decline-build constant
        let state = try source("GDHubKeysState.cpp")
        let gateBody = code(try body(state, from: "uint32_t gk_gate("))
        XCTAssertTrue(gateBody.contains("gkc_gate(&a, slot, now, observedBcd, observedDescLen, GK_ALOAD(gGK.terminating), GDHUB_KEYS_DECLINE)"))
        XCTAssertTrue(gateBody.contains("IOLockLock(gGK.lock);") && gateBody.contains("a = gGK.arm;"), "the arm is copied under the lock: Start is not the packet path")
        // the core's order: decline build, terminating, not armed, not listed, lease, firmware, descriptor (slot 0 only)
        let core = code(try source("Core/GDHubKeysCore.c"))
        let order = ["return GK_DECLINE_BUILD;", "return GK_DECLINE_TERMINATING;", "return GK_DECLINE_NOT_ARMED;", "return GK_DECLINE_NOT_LISTED;",
                     "return GK_DECLINE_LEASE;", "return GK_DECLINE_FIRMWARE;", "return GK_DECLINE_DESCRIPTOR;"]
        let at = try order.map { try XCTUnwrap(core.range(of: $0), $0).lowerBound }
        XCTAssertEqual(at, at.sorted())
        XCTAssertTrue(core.contains("if (nowNs >= a->deadlineNs) return GK_DECLINE_LEASE;"))
        XCTAssertTrue(try source("GDHubKeys.h").contains("#define GDHUB_KEYS_DECLINE          0"), "the default is a claiming build")
    }

    func testTheDeclineBuildIsOneDefineThatProjectAndScriptWire() throws {
        let yml = try text("project.yml")
        XCTAssertTrue(yml.contains("\"GDHUB_KEYS_DECLINE=$(GDHUB_KEYS_DECLINE)\""))
        XCTAssertTrue(yml.contains("GDHUB_KEYS_DECLINE: \"0\""), "the project's default: claiming")
        let sh = try text("scripts/build-xcode.sh")
        XCTAssertTrue(sh.contains("elif [[ $a == --keys-decline ]]; then KEYS_DECLINE=1"))
        XCTAssertTrue(sh.contains("GDHUB_KEYS_DECLINE=$KEYS_DECLINE"), "passed to xcodebuild, which overrides the project's 0")
        XCTAssertTrue(sh.contains("GDHUBKEYS-DECLINE=$KEYS_DECLINE;"), "read back from the built driver")
        XCTAssertTrue(try source("GDHubKeysState.cpp").contains("\"GDHUBKEYS-DECLINE=\" GK_STR(GDHUB_KEYS_DECLINE) \";\""))
        XCTAssertTrue(sh.contains("it cannot be a --same-build"), "a decline build is a different binary: never --same-build")
    }

    func testTheKeysDriverStartsDisarmedInEveryProcess() throws {
        let state = try source("GDHubKeysState.cpp")
        XCTAssertTrue(state.contains("GKProcess gGK;"), "zero at load: a relaunched driver is not armed, so Apple's driver takes the interface")
        let c = code(state)
        XCTAssertEqual(c.components(separatedBy: "gkc_arm_set(").count - 1, 1, "the arm is set in one place (gk_arm)")
        XCTAssertFalse(c.contains("gGK.arm.mask ="), "nothing writes the arm but the core's setters")
        // only the user client's arm selector calls gk_arm; nothing else in the driver arms
        let uc = code(try source("GDHubKeysUserClient.cpp"))
        XCTAssertEqual(uc.components(separatedBy: "gk_arm(").count - 1, 1)
        for f in keysFiles where f != "GDHubKeysUserClient.cpp" && f != "GDHubKeys.h" && f != "GDHubKeysState.cpp" { XCTAssertFalse(code(try source(f)).contains("gk_arm("), f) }
        // an arm is a lease: the deadline is now + the lease, validated before it is set
        XCTAssertTrue(uc.contains("if (gkc_arm_validate(mask, buffers, lease, bcd, desc) != GKC_OK) return kIOReturnBadArgument;"))
        XCTAssertTrue(code(try source("Core/GDHubKeysCore.c")).contains("a->deadlineNs = nowNs + (uint64_t)leaseMs * 1000000ull;"))
    }

    // MARK: The user client

    func testTheUserClientChecksTheTeamBeforeAnySelector() throws {
        let uc = try source("GDHubKeysUserClient.cpp")
        XCTAssertTrue(uc.contains("static bool callerIsGDHub("))
        XCTAssertTrue(uc.contains("CopyClientEntitlements"))
        XCTAssertTrue(uc.contains("com.apple.developer.team-identifier"))
        XCTAssertTrue(uc.contains("com.apple.application-identifier"))
        XCTAssertTrue(uc.contains("GDHUB_TEAM_ID") && uc.contains("GDHUB_APP_ID"), "the real driver's own team and application identifiers")
        let hello = try body(uc, from: "static kern_return_t sHello(")
        XCTAssertTrue(hello.contains("if (!callerIsGDHub(uc))"))
        XCTAssertTrue(hello.contains("return kIOReturnNotPermitted;"))
        let ext = try body(uc, from: "kern_return_t GDHubKeysUserClient::ExternalMethod(")
        XCTAssertTrue(ext.contains("if (selector != GK_SEL_HELLO) {\n        if (!ivars->authorized) return kIOReturnNotPermitted;"), "nothing but hello before the check")
        XCTAssertFalse(ext.contains("if (!ivars->protocolOK) return"), "the protocol check is never unconditional")
        // the same team and application identifier as the real driver's check (it is the real driver's own header that defines them)
        let real = try text(dir + "GDHubInternal.h")
        for define in ["#define GDHUB_TEAM_ID               \"79XF6HYX8A\"", "#define GDHUB_APP_ID                GDHUB_TEAM_ID \".com.interlinked.gdhub\""] {
            XCTAssertTrue(real.contains(define), define)
        }
        XCTAssertTrue(try source("GDHubKeys.h").contains("#include \"GDHubInternal.h\""))
        let team = try text(dir + "GDHubVirtualHIDUserClient.cpp")
        XCTAssertTrue(team.contains("static bool callerIsGDHub("))
        // the two checks read the same two entitlements
        for key in ["com.apple.developer.team-identifier", "com.apple.application-identifier"] { XCTAssertTrue(team.contains(key), key) }
    }

    func testNothingInTheDriverCanCrashItselfOnPurpose() throws {
        // The owner allowed a crash of the throwaway probe only; the real driver never has a crash selector (Q15 stays open).
        for f in try FileManager.default.subpathsOfDirectory(atPath: repo.appendingPathComponent("Dext").path)
        where ["cpp", "c", "h", "iig"].contains((f as NSString).pathExtension) {
            let c = code(try text("Dext/" + f))
            for banned in ["crashOnce", "CRASH_ONCE", "CRASH_MAGIC", "EV_CRASH", "crashonce", "__builtin_trap", "abort()", "kill(", "raise(", "panic", ")nullptr ="] {
                XCTAssertFalse(c.contains(banned), "\(f) contains \(banned)")
            }
        }
        let uc = try source("GDHubKeysUserClient.cpp")
        XCTAssertTrue(uc.contains("static const IOUserClientMethodDispatch sMethods[GK_SEL_COUNT] = {"))
        let table = try XCTUnwrap(uc.range(of: "sMethods[GK_SEL_COUNT] = {"))
        let rows = uc[table.upperBound...].prefix(upTo: try XCTUnwrap(uc[table.upperBound...].range(of: "};")).lowerBound)
            .split(separator: "\n").filter { $0.contains("/*") }
        XCTAssertEqual(rows.count, 9, "hello, arm, disarm, status, terminate, registerFeed, setMasks, snapshot, kick")
        XCTAssertEqual(rows.map { String($0.split(separator: "*/")[0].split(separator: "/*")[1]).trimmingCharacters(in: .whitespaces) },
                       ["0 hello", "1 arm", "2 disarm", "3 status", "4 terminate", "5 registerFeed", "6 setMasks", "7 snapshot", "8 kick"])
        // argument counts as the protocol header says: registerFeed is the one asynchronous selector
        XCTAssertTrue(uc.contains("/* 1 arm          */ { sArm,          0, 5, 0, 1, 0 }"))
        XCTAssertTrue(uc.contains("/* 5 registerFeed */ { sRegisterFeed, 1, 0, 0, 0, 0 }"), "checkCompletionExists = 1")
        XCTAssertTrue(uc.contains("/* 6 setMasks     */ { sSetMasks,     0, 6, 0, 0, 0 }"))
        XCTAssertTrue(uc.contains("/* 8 kick         */ { sKick,         0, 1, 0, 1, 0 }"))
    }

    func testTerminateEndsTheInterfaceServicesBeforeTheRootAndOnlyInADevBuild() throws {
        let uc = try source("GDHubKeysUserClient.cpp")
        let t = try body(uc, from: "static kern_return_t sTerminate(")
        XCTAssertTrue(t.contains("#if GDHUB_DEV_TERMINATE"), "the main driver's devTerminate pattern: DEBUG-only")
        XCTAssertTrue(t.contains("#else\n    (void)target;\n    return kIOReturnUnsupported;"))
        let services = try XCTUnwrap(t.range(of: "gk_terminate_services();"))
        let root = try XCTUnwrap(t.range(of: "uc->ivars->root->Terminate(0)"))
        XCTAssertLessThan(services.lowerBound, root.lowerBound)
        let state = try body(try source("GDHubKeysState.cpp"), from: "void gk_terminate_services(void)")
        XCTAssertTrue(state.contains("GK_ASTORE(gGK.terminating, 1);"), "a Start from now on declines, so nothing keeps the process alive")
        // the real driver has the same pattern, which is why terminate is kept here
        XCTAssertTrue(try text(dir + "GDHubVirtualHIDUserClient.cpp").contains("#if GDHUB_DEV_TERMINATE"))
    }

    // MARK: The packet path

    private let readPathBanned = ["GKLog", "GDLog", "os_log", "IOMalloc", "IONew", "IOFree", "OSData", "OSDictionary", "OSString", "OSArray", "OSNumber", "->release()", "->retain()",
                                  "IOLock", "IOBufferMemoryDescriptor::Create", "CreateIOBuffer", "CreateAction", "SetLength", "GetAddressRange", "CopyPipe", "Create(", "new ", "malloc",
                                  "IOSleep", "Terminate", "DispatchAsync", "DispatchSync", "gk_copy_state", "gk_register_service", "mach_absolute_time", "mach_timebase_info",
                                  "clock_gettime", "getrusage", "proc_", "memcpy", "memset", "free("]

    func testNothingIsAllocatedLockedOrLoggedOnTheCompletionPathPushIncluded() throws {
        let impl = try source("GDHubReceiverKeys.cpp")
        let state = try source("GDHubKeysState.cpp")
        let path = code(try body(impl, from: "void IMPL(GDHubReceiverKeys, ReadComplete)")) + "\n" + code(try body(impl, from: "static kern_return_t submitRead("))
            + "\n" + code(try body(impl, from: "static void noteError(")) + "\n" + code(try body(impl, from: "static void noteIdle("))
            + "\n" + code(try body(impl, from: "static void noteSubmitFailed("))
            + "\n" + code(try body(state, from: "void gk_event_add("))
        // gk_event_add stamps the ring with the one clock the driver has always used on this path; nothing else on the path may read a clock
        for forbidden in readPathBanned where forbidden != "mach_absolute_time" { XCTAssertFalse(path.contains(forbidden), "the packet path must not use \(forbidden)") }
        XCTAssertEqual(path.components(separatedBy: "mach_absolute_time").count - 1, 1, "only the event ring's own timestamp")
        XCTAssertTrue(path.contains("AsyncIO("), "it does resubmit")
        // the push itself: snapshot, then the feed's completion, in the read path, with the core's packer
        let rc = code(try body(impl, from: "void IMPL(GDHubReceiverKeys, ReadComplete)"))
        let dedupe = try XCTUnwrap(rc.range(of: "gkc_dedupe_decide(&iv->dedupe, p, n)")), snap = try XCTUnwrap(rc.range(of: "gkc_snap_record(&gGK.snap[GK_SLOT_IF1]"))
        let pack = try XCTUnwrap(rc.range(of: "gkc_push_pack(")), push = try XCTUnwrap(rc.range(of: "iv->feedUC->AsyncCompletion(iv->feedAction, kIOReturnSuccess, words, GKC_PUSH_WORDS);"))
        let again = try XCTUnwrap(rc.range(of: "submitRead(iv, w, idx);"))
        XCTAssertTrue(dedupe.lowerBound < snap.lowerBound && snap.lowerBound < pack.lowerBound && pack.lowerBound < push.lowerBound && push.lowerBound < again.lowerBound,
                      "count, dedupe, snapshot, push, then the next read")
        XCTAssertTrue(rc.contains("if (iv->slot == GK_SLOT_IF1) {"), "interface 5 only counts: no dedupe, no snapshot, no push")
        XCTAssertTrue(rc.contains("if (iv->feedUC) {"), "no feed: the snapshot still updates and nothing is pushed")
        // gone from the read path (D2): gap timing, histograms, length ranges, the copy of every packet, the per-read seqlock
        for gone in ["deltaHist", "deltaMin", "log2Bin", "minLen", "maxLen", "lastLen", "gk_slot_write_begin", "gk_slot_write_end", "GK_HIST_BINS"] {
            XCTAssertFalse(try source("GDHubReceiverKeys.cpp").contains(gone) || source("GDHubKeysState.cpp").contains(gone) || source("Core/GDHubKeysProtocol.h").contains(gone), gone)
        }
    }

    /// The core is the rest of the read path (dedupe, snapshot, push packing, the error rule): plain C with no libc and nothing that blocks or allocates.
    func testTheCoreFunctionsTheReadPathCallsAreAllocationAndLockFree() throws {
        let c = code(try source("Core/GDHubKeysCore.c"))
        for name in ["uint32_t gkc_dedupe_decide(", "void gkc_push_pack(", "static void put_payload(", "static void entry_write(", "uint64_t gkc_snap_record(", "uint32_t gkc_read_outcome(", "uint32_t gkc_status_is_link_gone("] {
            let b = code(try body(try source("Core/GDHubKeysCore.c"), from: name))
            for forbidden in ["IOLock", "malloc", "memcpy", "memset", "printf", "os_log", "clock", "mach_", "getrusage", "while (1)", "usleep", "sleep("] { XCTAssertFalse(b.contains(forbidden), "\(name) uses \(forbidden)") }
        }
        XCTAssertFalse(c.contains("#include <"), "no libc header")
        XCTAssertEqual(c.components(separatedBy: "#include ").count - 1, 1)
    }

    func testTheCountersHaveOneWriterAndAreWrittenWithRelaxedAtomicStores() throws {
        let h = code(try source("GDHubKeys.h"))
        XCTAssertTrue(h.contains("#define GK_ASTORE(x, v)     __atomic_store_n(&(x), (v), __ATOMIC_RELAXED)"))
        XCTAssertTrue(h.contains("#define GK_ADD(x, n)        GK_ASTORE(x, GK_ALOAD(x) + (n))"), "load and store, no read-modify-write")
        let rc = code(try body(try source("GDHubReceiverKeys.cpp"), from: "void IMPL(GDHubReceiverKeys, ReadComplete)"))
        XCTAssertNil(rc.range(of: "w->[A-Za-z]+(\\[[^\\]]*\\])?(\\+\\+| \\+=)", options: .regularExpression), "counters go through GK_INC / GK_ADD")
        XCTAssertFalse(rc.contains("__atomic_fetch_add"), "no read-modify-write instruction on the packet path")
        let st = code(try body(try source("GDHubKeysState.cpp"), from: "void gk_build_status("))
        XCTAssertTrue(st.contains("__atomic_load_n(&src[k], __ATOMIC_RELAXED)"), "status reads the slot word by word, without a lock")
        XCTAssertFalse(st.contains("seq"), "no per-slot seqlock any more")
    }

    // MARK: The feed, the masks and the restarts

    func testTheFeedAndTheMasksAreTouchedOnlyOnTheInterfacesOwnQueue() throws {
        let impl = code(try source("GDHubReceiverKeys.cpp"))
        // the interface's copies are assigned in exactly three places: Start (its queue), the poke's block (its queue) and the teardown paths
        for field in ["feedUC", "feedAction"] {
            let writes = impl.components(separatedBy: "\n").filter { $0.contains("iv->\(field) =") || $0.contains("ivars->\(field) =") }
            XCTAssertEqual(writes.count, 2, "\(field): one in Start, one in applyPoke: \(writes)")
        }
        XCTAssertEqual(impl.components(separatedBy: "gkc_dedupe_set_masks(").count - 1, 2, "Start and applyPoke")
        let poke = try body(try source("GDHubReceiverKeys.cpp"), from: "void gk_service_poke(")
        XCTAssertTrue(code(poke).contains("q->DispatchAsync(^{") && code(poke).contains("applyPoke(self->ivars, what);"), "everything other queues want runs as a block on the service's queue")
        XCTAssertTrue(code(poke).contains("self->retain();") && code(poke).contains("self->release();"), "the block owns a reference")
        XCTAssertEqual(impl.components(separatedBy: "applyPoke(").count - 1, 2, "defined once, called from the block only")
        let apply = code(try body(try source("GDHubReceiverKeys.cpp"), from: "static void applyPoke("))
        XCTAssertTrue(apply.hasPrefix("static void applyPoke(") && apply.contains("if (__atomic_load_n(&iv->stopping, __ATOMIC_RELAXED) || !iv->claimed) return;"))
        // the process-global feed and masks change only under the lock, in State.cpp, and every change tells the services
        let state = code(try source("GDHubKeysState.cpp"))
        for w in ["gGK.feedUC =", "gGK.feedAction =", "gkc_masks_set(&gGK.masks"] { for line in state.components(separatedBy: "\n") where line.contains(w) { XCTAssertTrue(true, line) } }
        XCTAssertEqual(state.components(separatedBy: "pokeSlots(").count - 1, 1 + 4, "its definition and four callers (feed set, feed end, masks, kick)")
        for f in keysFiles where f != "GDHubKeysState.cpp" { XCTAssertFalse(code(try source(f)).contains("gGK.feedUC ="), f) }
        // a new Start picks up the current feed and masks in the same step as registering itself
        let start = try body(try source("GDHubReceiverKeys.cpp"), from: "kern_return_t IMPL(GDHubReceiverKeys, Start)")
        XCTAssertTrue(start.contains("gk_register_service(slot, this, &fc);") && start.contains("ivars->feedUC = fc.uc;"))
        // the user client's Stop ends its own feed
        let uc = try source("GDHubKeysUserClient.cpp")
        XCTAssertTrue(try body(uc, from: "kern_return_t IMPL(GDHubKeysUserClient, Stop)").contains("gk_feed_end(this)"))
    }

    func testKickAndPowerOnOnlyResubmitReadsAndNeverSendAnythingElse() throws {
        let src = try source("GDHubReceiverKeys.cpp")
        let apply = code(try body(src, from: "static void applyPoke("))
        let restart = code(try body(src, from: "static void restartReads("))
        for b in [apply, restart] {
            for forbidden in ["DeviceRequest", "ClearStall", "Open(", "Close(", "CopyPipe", "Abort(", "AsyncIO(", "SelectAlternateSetting", "SetIdle", "kIOMemoryDirectionOut", "GKLog"] {
                XCTAssertFalse(b.contains(forbidden), "a kick or a power-on must not use \(forbidden)")
            }
        }
        XCTAssertTrue(restart.contains("submitRead(iv, w, i) == kIOReturnSuccess"), "the only thing a restart does to the device is submit a read")
        XCTAssertEqual(code(src).components(separatedBy: "AsyncIO(").count - 1, 1, "every read is submitted by submitRead")
        XCTAssertTrue(apply.contains("if (what & GK_POKE_POWER) restartReads(iv, w, GK_RESTART_POWER);"), "power-on resubmits every buffer that is not in flight, even if an earlier one stalled")
        XCTAssertFalse(apply.contains("!GK_ALOAD(w->stalled)"))
        XCTAssertTrue(apply.contains("GK_ASTORE(w->stalled, 0u);") && apply.contains("restartReads(iv, w, GK_RESTART_KICK);"), "a kick clears the stall and restarts")
        // power-on comes only from SetPowerState, as a poke
        let power = code(try body(src, from: "kern_return_t IMPL(GDHubReceiverKeys, SetPowerState)"))
        XCTAssertTrue(power.contains("if (!off) gk_service_poke(this, GK_POKE_POWER);"))
        // the user client's kick is a poke too, and checks its mask
        let uc = code(try source("GDHubKeysUserClient.cpp"))
        XCTAssertTrue(uc.contains("a->scalarOutput[0] = gk_kick((uint32_t)mask);") && uc.contains("if (mask == 0 || (mask & ~(uint64_t)GK_MASK_ALL) != 0) return kIOReturnBadArgument;"))
        let kick = code(try body(try source("GDHubKeysState.cpp"), from: "uint32_t gk_kick("))
        XCTAssertTrue(kick.contains("pokeSlots(slotMask & GK_MASK_ALL, GK_POKE_KICK)"))
    }

    func testABufferIsNeverSubmittedTwice() throws {
        let src = try source("GDHubReceiverKeys.cpp")
        let submit = code(try body(src, from: "static kern_return_t submitRead("))
        let guardAt = try XCTUnwrap(submit.range(of: "if (iv->inflight & bit) return kIOReturnBusy;")), io = try XCTUnwrap(submit.range(of: "AsyncIO("))
        XCTAssertLessThan(guardAt.lowerBound, io.lowerBound, "the in-flight bit is checked before the read is submitted")
        XCTAssertTrue(submit.contains("iv->inflight |= bit;"))
        let rc = code(try body(src, from: "void IMPL(GDHubReceiverKeys, ReadComplete)"))
        XCTAssertTrue(rc.contains("iv->inflight &= ~(1u << idx);"), "a completion clears its bit before anything is submitted")
        XCTAssertLessThan(try XCTUnwrap(rc.range(of: "iv->inflight &= ~(1u << idx);")).lowerBound, try XCTUnwrap(rc.range(of: "submitRead(iv, w, idx);")).lowerBound)
    }

    // MARK: Read errors (D4)

    func testReadErrorsAreCutRetriedOrStalledByTheCoreRuleAndNeverClearedByTheDriver() throws {
        let rc = code(try body(try source("GDHubReceiverKeys.cpp"), from: "void IMPL(GDHubReceiverKeys, ReadComplete)"))
        XCTAssertTrue(rc.contains("gkc_read_outcome(status, __atomic_load_n(&iv->stopping, __ATOMIC_RELAXED) ? 1u : 0u, GK_ALOAD(gGK.powered), iv->consec, &run);"))
        XCTAssertTrue(rc.contains("if (act == GKC_READ_NONE) return;"), "the driver's own Stop ended it: nothing")
        XCTAssertTrue(rc.contains("if (act == GKC_READ_CUT) {") && rc.contains("GK_INC(w->cutReads);") && rc.contains("GK_EV_READS_CUT"))
        XCTAssertTrue(rc.contains("if (act == GKC_READ_STALL) {") && rc.contains("GK_ASTORE(w->stalled, 1u);") && rc.contains("GK_EV_STALLED"))
        XCTAssertFalse(code(try source("GDHubReceiverKeys.cpp")).contains("ClearStall"))
        // a cut read is not resubmitted by the completion: its branch returns before the submit
        let cut = try XCTUnwrap(rc.range(of: "if (act == GKC_READ_CUT) {")), stallAt = try XCTUnwrap(rc.range(of: "if (act == GKC_READ_STALL) {"))
        XCTAssertTrue(rc[cut.lowerBound..<stallAt.lowerBound].contains("return;"))
        XCTAssertEqual(try source("Core/GDHubKeysProtocol.h").contains("#define GK_MAX_CONSECUTIVE_ERRORS   8"), true)
        // at Stop the cut reads become "end of link" reads
        XCTAssertTrue(code(try body(try source("GDHubReceiverKeys.cpp"), from: "kern_return_t IMPL(GDHubReceiverKeys, Stop)")).contains("GK_ADD(s->w.endOfLinkReads, (uint64_t)ivars->cutLife);"))
    }

    func testTheStopOrderAbortsClosesAndCancelsTheActions() throws {
        let impl = try source("GDHubReceiverKeys.cpp")
        let stop = try body(impl, from: "kern_return_t IMPL(GDHubReceiverKeys, Stop)")
        let stopping = try XCTUnwrap(stop.range(of: "ivars->stopping, true"))
        let abort = try XCTUnwrap(stop.range(of: "->Abort(kIOUSBAbortAsynchronous"))
        let teardown = try XCTUnwrap(stop.range(of: "teardown(this, ivars);"))
        let superStop = try XCTUnwrap(stop.range(of: "return Stop(provider, SUPERDISPATCH);"))
        XCTAssertLessThan(stopping.lowerBound, abort.lowerBound)
        XCTAssertLessThan(abort.lowerBound, teardown.lowerBound)
        XCTAssertLessThan(teardown.lowerBound, superStop.lowerBound)
        let td = try body(impl, from: "static void teardown(")
        XCTAssertTrue(td.contains("Cancel(^{})") && td.contains("->Close(self, 0)"))
    }

    // MARK: K2f: what the pre-install review found

    /// Finding 1: an authorized caller can always end the keys process, whatever protocol it speaks; nothing else is let through without the match.
    func testTerminateIsLetThroughForAnAuthorizedCallerOfAnyProtocolAndNothingElseIs() throws {
        let uc = code(try source("GDHubKeysUserClient.cpp"))
        let ext = code(try body(try source("GDHubKeysUserClient.cpp"), from: "kern_return_t GDHubKeysUserClient::ExternalMethod("))
        let notPermitted = try XCTUnwrap(ext.range(of: "if (!ivars->authorized) return kIOReturnNotPermitted;"))
        let protocolCheck = try XCTUnwrap(ext.range(of: "if (!ivars->protocolOK && selector != GK_SEL_TERMINATE) return kIOReturnUnsupported;"))
        XCTAssertLessThan(notPermitted.lowerBound, protocolCheck.lowerBound, "authorization first: an unauthorized caller gets nothing, terminate included")
        XCTAssertEqual(ext.components(separatedBy: "GK_SEL_TERMINATE").count - 1, 1, "terminate is the one exception")
        // hello works with any version: it only records whether the version matches
        let hello = code(try body(try source("GDHubKeysUserClient.cpp"), from: "static kern_return_t sHello("))
        XCTAssertTrue(hello.contains("iv->protocolOK = (a->scalarInput[0] == GK_PROTOCOL_VERSION);") && !hello.contains("return kIOReturnUnsupported"))
        XCTAssertTrue(uc.contains("/* 4 terminate    */ { sTerminate,    0, 0, 0, 0, 0 }"))
        let h = try source("Core/GDHubKeysProtocol.h")
        XCTAssertTrue(h.contains("#define GK_SEL_TERMINATE        4") && h.contains("THE NUMBER 4 STAYS FOREVER"))
    }

    /// Finding 2: a submit that failed goes into the run like a read that failed; a read cut with nothing left in flight sets readsIdle.
    func testAFailedSubmitCountsTowardTheStallAndAnIdleInterfaceSaysSo() throws {
        let src = try source("GDHubReceiverKeys.cpp")
        let submit = code(try body(src, from: "static kern_return_t submitRead("))
        XCTAssertTrue(submit.contains("noteSubmitFailed(iv, w, kr);") && submit.contains("GK_ASTORE(w->readsIdle, 0u);"), "a failed submit is counted; a good one ends 'idle'")
        let failed = code(try body(src, from: "static void noteSubmitFailed("))
        XCTAssertTrue(failed.contains("gkc_read_outcome(status,"), "the same rule as a failed read")
        XCTAssertTrue(failed.contains("iv->consec = run;") && failed.contains("GK_INC(w->errors);") && failed.contains("noteError(w, status);"), "into the run, counted, recorded")
        XCTAssertTrue(failed.contains("if (act == GKC_READ_STALL) {") && failed.contains("GK_ASTORE(w->stalled, 1u);") && failed.contains("GK_EV_STALLED"))
        XCTAssertTrue(failed.contains("GK_EV_SUBMIT_FAILED") && failed.contains("noteIdle(iv, w);"))
        let idle = code(try body(src, from: "static void noteIdle("))
        for part in ["iv->claimed", "iv->inflight == 0", "GK_ALOAD(gGK.powered)", "!__atomic_load_n(&iv->stopping, __ATOMIC_RELAXED)", "GK_ASTORE(w->readsIdle, 1u);"] {
            XCTAssertTrue(idle.contains(part), part)
        }
        let rc = code(try body(src, from: "void IMPL(GDHubReceiverKeys, ReadComplete)"))
        let cut = try XCTUnwrap(rc.range(of: "if (act == GKC_READ_CUT) {")), stallAt = try XCTUnwrap(rc.range(of: "if (act == GKC_READ_STALL) {"))
        XCTAssertTrue(rc[cut.lowerBound..<stallAt.lowerBound].contains("noteIdle(iv, w);"), "a cut read that leaves nothing in flight")
        // Start and Stop clear it; the wire struct and the header carry it
        XCTAssertTrue(code(try body(src, from: "kern_return_t IMPL(GDHubReceiverKeys, Start)")).contains("GK_ASTORE(w->readsIdle, 0u);"))
        let h = try source("Core/GDHubKeysProtocol.h")
        XCTAssertTrue(h.contains("uint32_t readsIdle;          // 344") && h.contains("#define GK_IF_OFF_READS_IDLE        344") && h.contains("uint32_t reserved[41];"))
        XCTAssertTrue(code(try source("GDHubKeysState.cpp")).contains("offsetof(gk_iface_wire, readsIdle) == GK_IF_OFF_READS_IDLE"))
    }

    /// Finding 3: "first" is the first push after a claim Start, never after a feed change.
    func testTheFirstFlagIsSetOnlyAfterAClaimStartNeverByAFeedChange() throws {
        let src = code(try source("GDHubReceiverKeys.cpp"))
        let resets = src.components(separatedBy: "\n").filter { $0.contains("pushedLife = 0") }
        XCTAssertEqual(resets.count, 1, "one reset: \(resets)")
        let start = code(try body(try source("GDHubReceiverKeys.cpp"), from: "kern_return_t IMPL(GDHubReceiverKeys, Start)"))
        XCTAssertTrue(start.contains("ivars->pushedLife = 0;"))
        XCTAssertFalse(code(try body(try source("GDHubReceiverKeys.cpp"), from: "static void applyPoke(")).contains("pushedLife"), "a feed change does not touch it")
        XCTAssertTrue(src.contains("iv->pushedLife == 0 ? GKC_PUSH_FLAG_FIRST : 0u"))
    }

    /// Finding 6 (snapshot): the interface-1 snapshot is empty between links.
    func testTheSnapshotIsClearedWhenTheClaimedInterfaceStopsAsWellAsAtStart() throws {
        let src = try source("GDHubReceiverKeys.cpp")
        let stop = code(try body(src, from: "kern_return_t IMPL(GDHubReceiverKeys, Stop)"))
        XCTAssertTrue(stop.contains("if (ivars->slot == GK_SLOT_IF1) gkc_snap_clear(&gGK.snap[GK_SLOT_IF1]);"))
        XCTAssertTrue(code(try body(src, from: "kern_return_t IMPL(GDHubReceiverKeys, Start)")).contains("if (slot == GK_SLOT_IF1) gkc_snap_clear(&gGK.snap[GK_SLOT_IF1]);"))
        // before the interface is closed and the super Stop runs
        XCTAssertLessThan(try XCTUnwrap(stop.range(of: "gkc_snap_clear(")).lowerBound, try XCTUnwrap(stop.range(of: "teardown(this, ivars);")).lowerBound)
    }

    /// Finding 7: a good read clears `stalled`; a power-on restart resubmits every buffer that is not in flight.
    func testAGoodReadClearsTheStallAndPowerOnRestartsEveryBufferNotInFlight() throws {
        let src = try source("GDHubReceiverKeys.cpp")
        let rc = code(try body(src, from: "void IMPL(GDHubReceiverKeys, ReadComplete)"))
        let good = try XCTUnwrap(rc.range(of: "if (act == GKC_READ_RESUBMIT) {"))
        let clear = try XCTUnwrap(rc.range(of: "if (GK_ALOAD(w->stalled)) GK_ASTORE(w->stalled, 0u);"))
        let resubmit = try XCTUnwrap(rc.range(of: "submitRead(iv, w, idx);\n        return;"))
        XCTAssertTrue(good.lowerBound < clear.lowerBound && clear.lowerBound < resubmit.lowerBound, "cleared inside the success branch")
        let restart = code(try body(src, from: "static void restartReads("))
        XCTAssertTrue(restart.contains("for (uint32_t i = 0; i < iv->nBuf; i++)") && restart.contains("submitRead(iv, w, i) == kIOReturnSuccess"), "every buffer, each skipped if in flight")
        XCTAssertFalse(restart.contains("stalled"))
    }

    /// Finding 10: a late Stop of an old instance must not undo a newer claim of the same slot.
    func testALateStopOfAnOldInstanceLeavesANewerClaimAlone() throws {
        let src = try source("GDHubReceiverKeys.cpp")
        let stop = code(try body(src, from: "kern_return_t IMPL(GDHubReceiverKeys, Stop)"))
        let guardAt = try XCTUnwrap(stop.range(of: "if (gk_unregister_service(ivars->slot, this)) {"))
        for perClaim in ["GK_ASTORE(s->w.present, 0u);", "GK_INC(s->w.stops);", "GK_ASTORE(s->w.lastStopTicks", "GK_ADD(s->w.endOfLinkReads", "gkc_snap_clear(", "GK_ASTORE(s->w.readsIdle, 0u);"] {
            let r = try XCTUnwrap(stop.range(of: perClaim), perClaim)
            XCTAssertGreaterThan(r.lowerBound, guardAt.lowerBound, "\(perClaim) only inside the guard")
        }
        let teardownAt = try XCTUnwrap(stop.range(of: "teardown(this, ivars);"))
        XCTAssertLessThan(guardAt.lowerBound, teardownAt.lowerBound)
        // the guard is the slot's service identity, compared under the lock
        let state = code(try body(try source("GDHubKeysState.cpp"), from: "bool gk_unregister_service("))
        XCTAssertTrue(state.contains("IOLockLock(gGK.lock);") && state.contains("if (gGK.slot[slot].svc == svc) { gGK.slot[slot].svc = nullptr; was = true; }"))
    }

    // MARK: Personalities, entitlements, the build

    private func personalities() throws -> [String: [String: Any]] {
        let p = try plist(dir + "Info.plist")
        return try XCTUnwrap(p["IOKitPersonalities"] as? [String: [String: Any]])
    }

    func testTheDriverHasItsOldPersonalitiesUnchangedAndExactlyThreeNewOnes() throws {
        let all = try personalities()
        XCTAssertEqual(Set(all.keys), ["GDHubVirtualHID", "GDHubReceiverTap", "GDHubKeysRoot", "GDHubReceiverKeysIf1", "GDHubReceiverKeysIf5"])
        // the old two, key for key (what the pad's root and the Envision's tap were before K1b)
        let tap: [String: Any] = ["CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)", "CFBundleIdentifierKernel": "com.apple.kpi.iokit", "IOClass": "IOUserService",
                                  "IOProbeScore": 1000, "IOProviderClass": "IOHIDInterface", "IOUserClass": "GDHubReceiverTap",
                                  "IOUserServerName": "$(PRODUCT_BUNDLE_IDENTIFIER)", "IOUserServerOneProcess": true, "PrimaryUsage": 1,
                                  "PrimaryUsagePage": 65368, "ProductID": 14856, "VendorID": 6940]
        XCTAssertEqual(NSDictionary(dictionary: try XCTUnwrap(all["GDHubReceiverTap"])), NSDictionary(dictionary: tap), "the tap is unchanged")
        let root: [String: Any] = ["CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)", "CFBundleIdentifierKernel": "com.apple.kpi.iokit",
                                   "GDHubKeyboardProperties": ["GDHubSlot": 1, "IOClass": "AppleUserHIDDevice", "IOUserClass": "GDHubVirtualInput"] as [String: Any],
                                   "GDHubPadProperties": ["IOClass": "AppleUserHIDDevice", "IOUserClass": "GDHubVirtualPad"],
                                   "GDHubPointerProperties": ["GDHubSlot": 2, "IOClass": "AppleUserHIDDevice", "IOUserClass": "GDHubVirtualInput"] as [String: Any],
                                   "IOClass": "IOUserService", "IOMatchCategory": "$(PRODUCT_BUNDLE_IDENTIFIER)", "IOProviderClass": "IOUserResources",
                                   "IOResourceMatch": "IOKit", "IOUserClass": "GDHubVirtualHID", "IOUserServerName": "$(PRODUCT_BUNDLE_IDENTIFIER)",
                                   "IOUserServerOneProcess": true,
                                   "UserClientProperties": ["IOClass": "IOUserUserClient", "IOUserClass": "GDHubVirtualHIDUserClient"]]
        XCTAssertEqual(NSDictionary(dictionary: try XCTUnwrap(all["GDHubVirtualHID"])), NSDictionary(dictionary: root), "the pad's root is unchanged")
    }

    func testTheUsbPersonalitiesMatchTheOmegaReceiversInterfacesOneAndFiveOnly() throws {
        let all = try personalities()
        for (name, iface) in [("GDHubReceiverKeysIf1", 1), ("GDHubReceiverKeysIf5", 5)] {
            let p = try XCTUnwrap(all[name])
            XCTAssertEqual(p["IOProviderClass"] as? String, "IOUSBHostInterface", name)
            XCTAssertEqual(p["IOClass"] as? String, "IOUserService", name)
            XCTAssertEqual(p["IOUserClass"] as? String, "GDHubReceiverKeys", name)
            for (k, v) in [("idVendor", 6940), ("idProduct", 14890), ("bConfigurationValue", 1), ("bInterfaceNumber", iface), ("IOProbeScore", 50)] {
                let n = try XCTUnwrap(p[k] as? NSNumber, "\(name) \(k) must be a number")
                XCTAssertFalse(p[k] is String, "\(name) \(k)")
                XCTAssertEqual(n.intValue, v, "\(name) \(k)")
                XCTAssertFalse(CFGetTypeID(n) == CFBooleanGetTypeID(), "\(name) \(k) is not a boolean")
            }
            XCTAssertEqual(p["idVendor"] as? Int, 0x1B1C); XCTAssertEqual(p["idProduct"] as? Int, 0x3A2A, "3A2A only")
            XCTAssertNil(p["IOMatchCategory"], "\(name) competes in the default category, against Apple's class match of score 1")
            XCTAssertNil(p["Transport"]); XCTAssertNil(p["bInterfaceClass"], "no class match: that would be Apple's kind of match")
            XCTAssertEqual(p["IOUserServerOneProcess"] as? Bool, true, name)
            XCTAssertEqual(p["IOUserServerName"] as? String, "$(PRODUCT_BUNDLE_IDENTIFIER).keys", "\(name) runs in the keys process")
            XCTAssertEqual(p.count, 12, "\(name): no key beyond the eleven the plan names and CFBundleIdentifier")
        }
        XCTAssertEqual(all["GDHubReceiverKeysIf1"]?["bInterfaceNumber"] as? Int, 1)
        XCTAssertEqual(all["GDHubReceiverKeysIf5"]?["bInterfaceNumber"] as? Int, 5)
    }

    func testTheKeysRootIsOnItsOwnServerNameAndMatchCategory() throws {
        let all = try personalities()
        let k = try XCTUnwrap(all["GDHubKeysRoot"]), pad = try XCTUnwrap(all["GDHubVirtualHID"])
        XCTAssertEqual(k["IOProviderClass"] as? String, "IOUserResources")
        XCTAssertEqual(k["IOResourceMatch"] as? String, "IOKit")
        XCTAssertEqual(k["IOUserServerOneProcess"] as? Bool, true)
        XCTAssertEqual(k["IOUserClass"] as? String, "GDHubKeysRoot")
        XCTAssertEqual(k["IOUserServerName"] as? String, "$(PRODUCT_BUNDLE_IDENTIFIER).keys", "a second driver process, apart from the virtual pad")
        XCTAssertEqual(k["IOMatchCategory"] as? String, "$(PRODUCT_BUNDLE_IDENTIFIER).keys")
        XCTAssertNotEqual(k["IOMatchCategory"] as? String, pad["IOMatchCategory"] as? String, "its own category, so two roots on IOUserResources do not compete")
        XCTAssertNotEqual(k["IOUserServerName"] as? String, pad["IOUserServerName"] as? String)
        let uc = try XCTUnwrap(k["UserClientProperties"] as? [String: String])
        XCTAssertEqual(uc, ["IOClass": "IOUserUserClient", "IOUserClass": "GDHubKeysUserClient"])
        for name in ["GDHubReceiverKeysIf1", "GDHubReceiverKeysIf5"] {
            XCTAssertEqual(all[name]?["IOUserServerName"] as? String, k["IOUserServerName"] as? String, "the interfaces share the keys root's process")
        }
        // the old ones stay in the first process
        for name in ["GDHubVirtualHID", "GDHubReceiverTap"] { XCTAssertEqual(all[name]?["IOUserServerName"] as? String, "$(PRODUCT_BUNDLE_IDENTIFIER)", name) }
        XCTAssertEqual(KeysProbeProtocol.keysServerName, KeysProbeProtocol.extensionID + ".keys")
        XCTAssertEqual(KeysProbeProtocol.extensionID, "com.interlinked.gdhub.VirtualHID", "the app finds the keys root in GDHub's own driver's second process")
        XCTAssertEqual(KeysProbeProtocol.keysRootClass, "GDHubKeysRoot")
    }

    func testTheEntitlementsAddOnlyUsbTransportForAnyVendorString() throws {
        let e = try plist(dir + "GDHubVirtualHID.entitlements")
        for k in ["com.apple.developer.driverkit", "com.apple.developer.driverkit.family.hid.device",
                  "com.apple.developer.driverkit.allow-any-userclient-access", "com.apple.developer.driverkit.transport.hid"] {
            XCTAssertEqual(e[k] as? Bool, true, k)
        }
        let usb = try XCTUnwrap(e["com.apple.developer.driverkit.transport.usb"] as? [[String: String]])
        XCTAssertEqual(usb, [["idVendor": "*"]], "exactly the cached profile's own value: a string \"*\"")
        XCTAssertEqual(Set(e.keys), ["com.apple.developer.driverkit", "com.apple.developer.driverkit.family.hid.device",
                                     "com.apple.developer.driverkit.allow-any-userclient-access", "com.apple.developer.driverkit.transport.hid",
                                     "com.apple.developer.driverkit.transport.usb"], "nothing else changed")
        XCTAssertNil(e["com.apple.developer.hid.virtual.device"], "never in a dext (design 3.3)")
        let yml = try text("project.yml")
        XCTAssertTrue(yml.contains("com.apple.developer.driverkit.transport.usb: [{idVendor: \"*\"}]"))
        XCTAssertTrue(yml.contains("{sdk: USBDriverKit.framework}"))
    }

    func testTheBuildScriptChecksTheKeysDriverInTheBuiltDextBeforeTheEarlyExit() throws {
        let sh = try text("scripts/build-xcode.sh")
        XCTAssertTrue(sh.contains("com.apple.developer.driverkit.transport.hid com.apple.developer.driverkit.transport.usb"), "need(): the key in the signature AND the profile")
        for k in ["USBKEY=com.apple.developer.driverkit.transport.usb", "Entitlements:", ":0:idVendor", "== '*'",
                  "GDHubKeysRoot GDHubReceiverKeysIf1 GDHubReceiverKeysIf5 GDHubReceiverTap GDHubVirtualHID ",
                  "idVendor:6940", "idProduct:14890", "bConfigurationValue:1", "IOProbeScore:50", "IOUserServerOneProcess", "<integer>", "$DEXT_ID.keys",
                  "bInterfaceNumber", "IOMatchCategory Transport bInterfaceClass"] {
            XCTAssertTrue(sh.contains(k), k)
        }
        let checks = try XCTUnwrap(sh.range(of: "keys driver checks passed"))
        let exit = try XCTUnwrap(sh.range(of: "[[ ${1:-} == --no-install ]] && exit 0"))
        XCTAssertLessThan(checks.lowerBound, exit.lowerBound, "the compile check runs them")
        let verify = try XCTUnwrap(sh.range(of: "verify_build() {")), end = try XCTUnwrap(sh.range(of: "if [[ $SKIP_VERIFY != 1 ]]; then verify_build; fi"))
        XCTAssertTrue(verify.lowerBound < checks.lowerBound && checks.lowerBound < end.lowerBound)
        XCTAssertTrue(sh.contains("the app does not embed exactly one dext"), "no second bundle: the keys driver is part of the one driver")
        XCTAssertTrue(sh.contains("$XCODEGEN generate --spec project.yml --quiet"))
    }

    func testTheSeparateProbeIsGone() throws {
        let fm = FileManager.default
        for gone in ["Probe", "Xcode/probe", "Xcode/keys-probe-build", "Sources/GDHub/Output/VirtualHID/KeysProbeExtensionRequester.swift"] {
            XCTAssertFalse(fm.fileExists(atPath: repo.appendingPathComponent(gone).path), gone)
        }
        let sh = try text("scripts/build-xcode.sh")
        for old in ["--probe", "PROBESPEC", "keys-probe-build", "KeysProbe", "Probe/GDHub", "KEYS_PROBE"] { XCTAssertFalse(sh.contains(old), "build-xcode.sh still says \(old)") }
        let log = try text("scripts/dext-log.sh")
        XCTAssertFalse(log.contains("--probe")); XCTAssertFalse(log.contains("KeysProbe"))
        XCTAssertTrue(log.contains("process BEGINSWITH \"com.interlinked.gdhub.VirtualHID\""), "the .keys process's lines are shown")
        let entry = try text("Sources/GDHub/Entry.swift")
        XCTAssertFalse(entry.contains("dev-keys-probe-dext")); XCTAssertFalse(entry.contains("KeysProbeExtensionRequester"))
        XCTAssertTrue(entry.contains("KeysProbeCLI.parse"), "GDHub --keys-probe stays")
        let yml = try text("project.yml")
        XCTAssertFalse(yml.contains("KeysProbe")); XCTAssertFalse(yml.contains("keys-probe")); XCTAssertFalse(yml.contains("Probe/"))
        XCTAssertFalse(try text(".gitignore").contains("keys-probe-build"))
    }

    func testNoHomePathOrIdentifierIsInTheKeysFiles() throws {
        let files = keysFiles.map { dir + $0 } + ["Sources/GDHub/Output/VirtualHID/KeysProbeProtocol.swift", "Sources/GDHub/Output/VirtualHID/KeysProbeClient.swift",
                                                  "Sources/GDHub/Output/VirtualHID/KeysProbeCLI.swift", "Sources/GDHub/Developer/DevKeysProbe.swift"]
        for f in files {
            let t = try text(f)
            XCTAssertFalse(t.contains("/Users/"), f)
            XCTAssertFalse(t.contains("@gmail"), f)
            XCTAssertNil(t.range(of: "[0-9A-F]{8}-[0-9A-F]{16}", options: .regularExpression), "\(f): a provisioning UDID")
            XCTAssertNil(t.range(of: "\\b[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\\b", options: .regularExpression), "\(f): a UUID")
            XCTAssertFalse(t.contains("79XF6HYX8A"), "\(f): the team id lives in GDHubInternal.h and project.yml only; no new copy")
        }
    }
}
