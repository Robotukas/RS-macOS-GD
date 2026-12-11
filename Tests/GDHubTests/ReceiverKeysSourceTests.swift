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
    private let keysFiles = ["GDHubKeys.h", "GDHubKeysProtocol.h", "GDHubKeysRoot.cpp", "GDHubKeysRoot.iig", "GDHubKeysState.cpp", "GDHubKeysUserClient.cpp",
                             "GDHubKeysUserClient.iig", "GDHubReceiverKeys.cpp", "GDHubReceiverKeys.iig"]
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

    func testTheKeysDriverIsTheseNineFilesInTheRealDriversFolder() throws {
        let present = try FileManager.default.contentsOfDirectory(atPath: repo.appendingPathComponent(dir).path)
        for f in keysFiles { XCTAssertTrue(present.contains(f), f) }
        // the class names the plan gave K2: GDHubKeysRoot, GDHubKeysUserClient, GDHubReceiverKeys, GDHubKeysProtocol.h
        let all = code(try allSource())
        for cls in ["GDHubKeysRoot", "GDHubKeysUserClient", "GDHubReceiverKeys"] { XCTAssertTrue(all.contains("class \(cls) : public"), cls) }
    }

    // MARK: It only reads

    func testNothingIsEverSentToTheDevice() throws {
        let all = code(try allSource())
        for forbidden in ["DeviceRequest", "AsyncDeviceRequest", "AbortDeviceRequests", "ClearStall", "SelectAlternateSetting", "kOpenOptionsSelectAlternateInterface",
                          "CopyStringDescriptor", "CopyDescriptor", "IsochIO", "AsyncIOBundled", "SetIdlePolicy", "AdjustPipe", "CopyDevice", "IOUSBHostDevice",
                          "kIOUSBEndpointDescriptorDirectionOut", "kIOMemoryDirectionOut", "SET_IDLE", "SET_PROTOCOL", "GET_DESCRIPTOR", "USBmakebmRequestType", "->IO(",
                          "WritePipe", "GetFrameNumber"] {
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
        let files = try FileManager.default.contentsOfDirectory(atPath: repo.appendingPathComponent(dir).path).filter { $0.hasSuffix(".cpp") || $0.hasSuffix(".h") }
        XCTAssertFalse(files.isEmpty)
        for f in files {
            let c = code(try source(f))
            for forbidden in ["clock_gettime", "getrusage", "CLOCK_PROCESS_CPUTIME_ID", "CLOCK_THREAD_CPUTIME_ID", "proc_pid", "task_info(", "thread_info(", "sysctl"] {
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

    // MARK: The gate

    func testTheStartGateDeclinesBeforeAnythingIsOpened() throws {
        let impl = try source("GDHubReceiverKeys.cpp")
        let start = try body(impl, from: "kern_return_t IMPL(GDHubReceiverKeys, Start)")
        let gate = try XCTUnwrap(start.range(of: "uint32_t why = gk_gate();"))
        let open = try XCTUnwrap(start.range(of: "->Open(this, 0, nullptr)"))
        XCTAssertLessThan(gate.lowerBound, open.lowerBound, "the gate runs before Open")
        XCTAssertTrue(start.contains("if (why != GK_DECLINE_NONE) { declined(s, slot, why, kIOReturnUnsupported); GK_FAIL_START(kIOReturnUnsupported); }"),
                      "a declined Start returns kIOReturnUnsupported after undoing the super Start")
        // the tap's pattern (GDHubReceiverTap's TAP_FAIL_START): the super Stop, then the error
        XCTAssertTrue(impl.contains("#define GK_FAIL_START(kr) do { teardown(this, ivars); ivars->superStopped = true; Stop(provider, SUPERDISPATCH); return (kr); } while (0)"))
        XCTAssertTrue(try source("GDHubReceiverTap.cpp").contains("#define TAP_FAIL_START(kr) do { ivars->superStopped = true; Stop(provider, SUPERDISPATCH); return (kr); } while (0)"))
        let state = try source("GDHubKeysState.cpp")
        let gateBody = try body(state, from: "uint32_t gk_gate(void)")
        XCTAssertTrue(gateBody.contains("#if GDHUB_KEYS_DECLINE\n    return GK_DECLINE_BUILD;"), "a decline build declines always")
        XCTAssertTrue(gateBody.contains("if (!GK_ALOAD(gGK.armed)) return GK_DECLINE_NOT_ARMED;"))
        XCTAssertTrue(gateBody.contains("if (GK_ALOAD(gGK.terminating)) return GK_DECLINE_TERMINATING;"))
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
        XCTAssertFalse(c.contains("gGK.armed = 1"))
        XCTAssertFalse(c.contains("GK_ASTORE(gGK.armed, 1"), "only the arm selector arms")
        let uc = code(try source("GDHubKeysUserClient.cpp"))
        XCTAssertEqual(uc.components(separatedBy: "GK_ASTORE(gGK.armed, 1u)").count - 1, 1)
        for f in keysFiles where f != "GDHubKeysUserClient.cpp" { XCTAssertFalse(code(try source(f)).contains("GK_ASTORE(gGK.armed, 1"), f) }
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
        XCTAssertEqual(rows.count, 5, "hello, arm, disarm, status, terminate")
        XCTAssertEqual(rows.map { String($0.split(separator: "*/")[0].split(separator: "/*")[1]).trimmingCharacters(in: .whitespaces) },
                       ["0 hello", "1 arm", "2 disarm", "3 status", "4 terminate"])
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

    func testNothingIsAllocatedLockedOrLoggedOnTheCompletionPath() throws {
        let impl = try source("GDHubReceiverKeys.cpp")
        let path = code(try body(impl, from: "void IMPL(GDHubReceiverKeys, ReadComplete)")) + "\n" + code(try body(impl, from: "static void submit("))
            + "\n" + code(try body(try source("GDHubKeysState.cpp"), from: "void gk_event_add("))
            + "\n" + code(try body(try source("GDHubKeysState.cpp"), from: "void gk_slot_write_begin("))
            + "\n" + code(try body(try source("GDHubKeysState.cpp"), from: "void gk_slot_write_end("))
        for forbidden in ["GKLog", "GDLog", "os_log", "IOMalloc", "IONew", "IOFree", "OSData", "OSDictionary", "OSString", "OSArray", "OSNumber", "->release()", "->retain()",
                          "IOLock", "IOBufferMemoryDescriptor::Create", "CreateIOBuffer", "CreateAction", "SetLength", "GetAddressRange", "CopyPipe", "Create(", "new ", "malloc",
                          "IOSleep", "Terminate"] {
            XCTAssertFalse(path.contains(forbidden), "the packet path must not use \(forbidden)")
        }
        XCTAssertTrue(path.contains("AsyncIO("), "it does resubmit")
    }

    func testTheReadsStopAfterTooManyErrorsInsteadOfClearingAStall() throws {
        let impl = code(try source("GDHubReceiverKeys.cpp"))
        XCTAssertTrue(impl.contains("if (status == kIOReturnAborted) again = false;"))
        XCTAssertTrue(impl.contains("iv->consec >= GK_MAX_CONSECUTIVE_ERRORS"))
        XCTAssertFalse(impl.contains("ClearStall"))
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
