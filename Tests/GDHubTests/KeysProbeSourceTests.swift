import XCTest
@testable import GDHub

/// K1 (docs/plans/omega-keys-driver-plan.md): rules of the keys probe's source, personalities and build, scanned from the files. The probe is throwaway,
/// but it touches a receiver that is in use, so what it may and may not do is pinned like the real driver's rules are.
final class KeysProbeSourceTests: XCTestCase {
    private var repo: URL { ListenFixtures.repoRoot }
    private func text(_ rel: String) throws -> String { try String(contentsOf: repo.appendingPathComponent(rel), encoding: .utf8) }
    private func plist(_ rel: String) throws -> [String: Any] {
        let d = try Data(contentsOf: repo.appendingPathComponent(rel))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any])
    }
    private let dir = "Probe/GDHubKeysProbe/"
    private func probeFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: repo.appendingPathComponent(dir).path).filter { ["cpp", "iig", "h"].contains(($0 as NSString).pathExtension) }.sorted()
    }
    private func source(_ name: String) throws -> String { try text(dir + name) }
    private func allSource() throws -> String { try probeFiles().map { try source($0) }.joined(separator: "\n") }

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

    // MARK: It only reads

    func testNothingIsEverSentToTheDevice() throws {
        let all = code(try allSource())
        for forbidden in ["DeviceRequest", "AsyncDeviceRequest", "AbortDeviceRequests", "ClearStall", "SelectAlternateSetting", "kOpenOptionsSelectAlternateInterface",
                          "CopyStringDescriptor", "CopyDescriptor", "IsochIO", "AsyncIOBundled", "SetIdlePolicy", "AdjustPipe", "CopyDevice", "IOUSBHostDevice",
                          "kIOUSBEndpointDescriptorDirectionOut", "kIOMemoryDirectionOut", "SET_IDLE", "SET_PROTOCOL", "GET_DESCRIPTOR", "USBmakebmRequestType", "->IO(",
                          "WritePipe", "GetFrameNumber"] {
            XCTAssertFalse(all.contains(forbidden), "the probe must not use \(forbidden)")
        }
    }

    func testTheOnlyPipeIsTheInterruptInEndpointTheDescriptorNamed() throws {
        let impl = try source("GDHubKeysProbeInterface.cpp")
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

    func testTheConfigurationDescriptorIsTheHostsCachedCopy() throws {
        let c = code(try source("GDHubKeysProbeInterface.cpp"))
        XCTAssertTrue(c.contains("CopyConfigurationDescriptor()"))
        XCTAssertTrue(c.contains("IOUSBHostFreeDescriptor(cfg)"), "freed")
        XCTAssertTrue(c.contains("GetInterfaceDescriptor(cfg)"))
    }

    // MARK: The gate

    func testTheStartGateDeclinesBeforeAnythingIsOpened() throws {
        let impl = try source("GDHubKeysProbeInterface.cpp")
        let start = try body(impl, from: "kern_return_t IMPL(GDHubKeysProbeInterface, Start)")
        let gate = try XCTUnwrap(start.range(of: "uint32_t why = kp_gate();"))
        let open = try XCTUnwrap(start.range(of: "->Open(this, 0, nullptr)"))
        XCTAssertLessThan(gate.lowerBound, open.lowerBound, "the gate runs before Open")
        XCTAssertTrue(start.contains("if (why != KP_DECLINE_NONE) { declined(s, slot, why, kIOReturnUnsupported); KP_FAIL_START(kIOReturnUnsupported); }"),
                      "a declined Start returns kIOReturnUnsupported after undoing the super Start")
        XCTAssertTrue(impl.contains("#define KP_FAIL_START(kr) do { teardown(this, ivars); ivars->superStopped = true; Stop(provider, SUPERDISPATCH); return (kr); } while (0)"))
        let state = try source("GDHubKeysProbeState.cpp")
        let gateBody = try body(state, from: "uint32_t kp_gate(void)")
        XCTAssertTrue(gateBody.contains("#if KEYS_PROBE_DECLINE\n    return KP_DECLINE_BUILD;"), "a decline build declines always")
        XCTAssertTrue(gateBody.contains("if (!KP_ALOAD(gKP.armed)) return KP_DECLINE_NOT_ARMED;"))
        XCTAssertTrue(gateBody.contains("if (KP_ALOAD(gKP.terminating)) return KP_DECLINE_TERMINATING;"))
        XCTAssertTrue(try source("GDHubKeysProbe.h").contains("#define KEYS_PROBE_DECLINE          0"), "the default is a claiming build")
    }

    func testTheProbeStartsDisarmedInEveryProcess() throws {
        let state = try source("GDHubKeysProbeState.cpp")
        XCTAssertTrue(state.contains("KPProcess gKP;"), "zero at load: a relaunched probe is not armed, so Apple's driver takes the interface")
        let c = code(state)
        XCTAssertFalse(c.contains("gKP.armed = 1"))
        XCTAssertFalse(c.contains("KP_ASTORE(gKP.armed, 1"), "only the arm selector arms")
        let uc = code(try source("GDHubKeysProbeUserClient.cpp"))
        XCTAssertEqual(uc.components(separatedBy: "KP_ASTORE(gKP.armed, 1u)").count - 1, 1)
    }

    // MARK: The user client

    func testTheUserClientChecksTheTeamBeforeAnySelector() throws {
        let uc = try source("GDHubKeysProbeUserClient.cpp")
        XCTAssertTrue(uc.contains("static bool callerIsGDHub("))
        XCTAssertTrue(uc.contains("CopyClientEntitlements"))
        XCTAssertTrue(uc.contains("com.apple.developer.team-identifier"))
        XCTAssertTrue(uc.contains("com.apple.application-identifier"))
        let hello = try body(uc, from: "static kern_return_t sHello(")
        XCTAssertTrue(hello.contains("if (!callerIsGDHub(uc))"))
        XCTAssertTrue(hello.contains("return kIOReturnNotPermitted;"))
        let ext = try body(uc, from: "kern_return_t GDHubKeysProbeUserClient::ExternalMethod(")
        XCTAssertTrue(ext.contains("if (selector != KP_SEL_HELLO) {\n        if (!ivars->authorized) return kIOReturnNotPermitted;"), "nothing but hello before the check")
        // the same team and application identifier as the real driver's check
        let real = try text("Dext/GDHubVirtualHID/GDHubInternal.h")
        for define in ["#define GDHUB_TEAM_ID               \"79XF6HYX8A\"", "#define GDHUB_APP_ID                GDHUB_TEAM_ID \".com.interlinked.gdhub\""] {
            XCTAssertTrue(real.contains(define), define)
        }
        let h = try source("GDHubKeysProbe.h")
        XCTAssertTrue(h.contains("#define KP_TEAM_ID                  \"79XF6HYX8A\""))
        XCTAssertTrue(h.contains("#define KP_APP_ID                   KP_TEAM_ID \".com.interlinked.gdhub\""))
    }

    func testTheOneDeliberateCrashIsBehindTheMagicAndAfterHello() throws {
        let uc = try source("GDHubKeysProbeUserClient.cpp")
        let crash = try body(uc, from: "static kern_return_t sCrashOnce(")
        let magic = try XCTUnwrap(crash.range(of: "if (a->scalarInput[0] != KP_CRASH_MAGIC) return kIOReturnBadArgument;"))
        let write = try XCTUnwrap(crash.range(of: "*(volatile uint32_t *)nullptr = 0xDEAD0001u;"))
        XCTAssertLessThan(magic.lowerBound, write.lowerBound)
        // no other null write, trap or abort anywhere in the probe
        let all = code(try allSource())
        XCTAssertEqual(all.components(separatedBy: "nullptr = ").count - 1, 1)
        for f in ["__builtin_trap", "abort()", "panic", "kill(", "raise("] { XCTAssertFalse(all.contains(f), f) }
        XCTAssertTrue(uc.contains("/* 4 crashOnce */ { sCrashOnce, 0, 1, 0, 0, 0 }"), "one scalar in: the magic")
        // and the real driver has no such selector
        let real = try text("Dext/GDHubVirtualHID/GDHubVirtualHIDUserClient.cpp") + (try text("Dext/GDHubVirtualHID/GDHubProtocol.h"))
        XCTAssertFalse(real.contains("CRASH"), "GDHub's own driver never gets a crash selector")
        XCTAssertFalse(real.lowercased().contains("crashonce"))
    }

    func testTerminateEndsTheInterfaceServicesBeforeTheRoot() throws {
        let uc = try source("GDHubKeysProbeUserClient.cpp")
        let t = try body(uc, from: "static kern_return_t sTerminate(")
        let services = try XCTUnwrap(t.range(of: "kp_terminate_services();"))
        let root = try XCTUnwrap(t.range(of: "uc->ivars->root->Terminate(0)"))
        XCTAssertLessThan(services.lowerBound, root.lowerBound)
        let state = try body(try source("GDHubKeysProbeState.cpp"), from: "void kp_terminate_services(void)")
        XCTAssertTrue(state.contains("KP_ASTORE(gKP.terminating, 1);"), "a Start from now on declines, so nothing keeps the process alive")
    }

    // MARK: The packet path

    func testNothingIsAllocatedLockedOrLoggedOnTheCompletionPath() throws {
        let impl = try source("GDHubKeysProbeInterface.cpp")
        let path = code(try body(impl, from: "void IMPL(GDHubKeysProbeInterface, ReadComplete)")) + "\n" + code(try body(impl, from: "static void submit("))
            + "\n" + code(try body(try source("GDHubKeysProbeState.cpp"), from: "void kp_event_add("))
            + "\n" + code(try body(try source("GDHubKeysProbeState.cpp"), from: "void kp_slot_write_begin("))
            + "\n" + code(try body(try source("GDHubKeysProbeState.cpp"), from: "void kp_slot_write_end("))
        for forbidden in ["KPLog", "os_log", "IOMalloc", "IONew", "IOFree", "OSData", "OSDictionary", "OSString", "OSArray", "OSNumber", "->release()", "->retain()",
                          "IOLock", "IOBufferMemoryDescriptor::Create", "CreateIOBuffer", "CreateAction", "SetLength", "GetAddressRange", "CopyPipe", "Create(", "new ", "malloc",
                          "IOSleep", "Terminate"] {
            XCTAssertFalse(path.contains(forbidden), "the packet path must not use \(forbidden)")
        }
        XCTAssertTrue(path.contains("AsyncIO("), "it does resubmit")
    }

    func testTheReadsStopAfterTooManyErrorsInsteadOfClearingAStall() throws {
        let impl = code(try source("GDHubKeysProbeInterface.cpp"))
        XCTAssertTrue(impl.contains("if (status == kIOReturnAborted) again = false;"))
        XCTAssertTrue(impl.contains("iv->consec >= KP_MAX_CONSECUTIVE_ERRORS"))
        XCTAssertFalse(impl.contains("ClearStall"))
    }

    func testTheStopOrderAbortsClosesAndCancelsTheActions() throws {
        let impl = try source("GDHubKeysProbeInterface.cpp")
        let stop = try body(impl, from: "kern_return_t IMPL(GDHubKeysProbeInterface, Stop)")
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

    func testTheUsbPersonalitiesMatchTheOmegaReceiversInterfacesOneAndFiveOnly() throws {
        let all = try personalities()
        XCTAssertEqual(Set(all.keys), ["KeysProbeIf1", "KeysProbeIf5", "KeysProbeRoot", "KeysProbeSecond"])
        for (name, iface) in [("KeysProbeIf1", 1), ("KeysProbeIf5", 5)] {
            let p = try XCTUnwrap(all[name])
            XCTAssertEqual(p["IOProviderClass"] as? String, "IOUSBHostInterface", name)
            XCTAssertEqual(p["IOClass"] as? String, "IOUserService", name)
            XCTAssertEqual(p["IOUserClass"] as? String, "GDHubKeysProbeInterface", name)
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
            XCTAssertEqual(p["IOUserServerName"] as? String, "$(PRODUCT_BUNDLE_IDENTIFIER).claim", "\(name) shares the claim root's process")
        }
        XCTAssertEqual(all["KeysProbeIf1"]?["bInterfaceNumber"] as? Int, 1)
        XCTAssertEqual(all["KeysProbeIf5"]?["bInterfaceNumber"] as? Int, 5)
    }

    func testTheTwoRootsAreOnTheirOwnServerNamesAndMatchCategories() throws {
        let all = try personalities()
        let a = try XCTUnwrap(all["KeysProbeRoot"]), b = try XCTUnwrap(all["KeysProbeSecond"])
        for p in [a, b] {
            XCTAssertEqual(p["IOProviderClass"] as? String, "IOUserResources")
            XCTAssertEqual(p["IOResourceMatch"] as? String, "IOKit")
            XCTAssertEqual(p["IOUserServerOneProcess"] as? Bool, true)
            XCTAssertNotNil(p["IOMatchCategory"], "its own category, so two roots on IOUserResources do not compete")
            let uc = try XCTUnwrap(p["UserClientProperties"] as? [String: String])
            XCTAssertEqual(uc["IOUserClass"], "GDHubKeysProbeUserClient"); XCTAssertEqual(uc["IOClass"], "IOUserUserClient")
        }
        XCTAssertEqual(a["IOUserServerName"] as? String, "$(PRODUCT_BUNDLE_IDENTIFIER).claim")
        XCTAssertEqual(b["IOUserServerName"] as? String, "$(PRODUCT_BUNDLE_IDENTIFIER).second")
        XCTAssertNotEqual(a["IOMatchCategory"] as? String, b["IOMatchCategory"] as? String)
        XCTAssertEqual(a["IOUserClass"] as? String, "GDHubKeysProbeRoot"); XCTAssertEqual(b["IOUserClass"] as? String, "GDHubKeysProbeSecond")
        XCTAssertEqual(KeysProbeProtocol.claimServerName, KeysProbeProtocol.extensionID + ".claim")
        XCTAssertEqual(KeysProbeProtocol.secondServerName, KeysProbeProtocol.extensionID + ".second")
    }

    func testTheEntitlementsAskForUsbToVendor6940OnlyAndNoHID() throws {
        let e = try plist(dir + "GDHubKeysProbe.entitlements")
        XCTAssertEqual(e["com.apple.developer.driverkit"] as? Bool, true)
        XCTAssertEqual(e["com.apple.developer.driverkit.allow-any-userclient-access"] as? Bool, true)
        let usb = try XCTUnwrap(e["com.apple.developer.driverkit.transport.usb"] as? [[String: Int]])
        XCTAssertEqual(usb, [["idVendor": 6940]], "the AMFI question: 6940 against the profile's wildcard")
        for k in e.keys { XCTAssertFalse(k.contains("hid"), "no HID entitlement in the probe: \(k)") }
        XCTAssertEqual(Set(e.keys).count, 3)
    }

    func testTheProbeIsItsOwnDextWithItsOwnVersionAndBundleId() throws {
        let spec = try text("Xcode/probe/project-probe.yml")
        XCTAssertTrue(spec.contains("include: [project.yml]"))
        XCTAssertTrue(spec.contains("PRODUCT_BUNDLE_IDENTIFIER: com.interlinked.gdhub.KeysProbe"))
        XCTAssertTrue(spec.contains("CFBundleVersion: $(KEYS_PROBE_BUILD)"), "never $(CURRENT_PROJECT_VERSION)")
        XCTAssertFalse(spec.contains("$(CURRENT_PROJECT_VERSION)\n"), "the probe does not follow the app's build number")
        XCTAssertTrue(spec.contains("sources: [Probe/GDHubKeysProbe]"), "outside Dext/ and Shared/, so the real driver's source hash does not see it")
        XCTAssertTrue(spec.contains("KEYS_PROBE_DECLINE=$(KEYS_PROBE_DECLINE)"))
        let info = try plist(dir + "Info.plist")
        XCTAssertEqual(info["CFBundleVersion"] as? String, "$(KEYS_PROBE_BUILD)")
        XCTAssertEqual(info["CFBundlePackageType"] as? String, "$(PRODUCT_BUNDLE_PACKAGE_TYPE)")
        let version = try text("Xcode/keys-probe-build").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertNotNil(Int(version)); XCTAssertTrue((1...9999).contains(Int(version) ?? 0))
        XCTAssertTrue(try text(".gitignore").contains("Xcode/build-number"))
        XCTAssertFalse(try text(".gitignore").contains("keys-probe-build"), "the probe's version is tracked: a probe build must be reproducible")
    }

    func testTheRealDriverAndItsProjectAreUntouchedByTheProbe() throws {
        XCTAssertFalse(try text("project.yml").contains("KeysProbe"), "the normal project never names the probe")
        XCTAssertFalse(try text("project.yml").contains("keys-probe"))
        XCTAssertFalse(try text("project.yml").contains("Probe/"))
        let real = try plist("Dext/GDHubVirtualHID/Info.plist")
        XCTAssertEqual(Set((real["IOKitPersonalities"] as? [String: Any] ?? [:]).keys), ["GDHubVirtualHID", "GDHubReceiverTap"])
        let ent = try plist("Dext/GDHubVirtualHID/GDHubVirtualHID.entitlements")
        XCTAssertNil(ent["com.apple.developer.driverkit.transport.usb"], "the real driver asks for no USB transport (K2 will, with the owner's word)")
        let files = try FileManager.default.subpathsOfDirectory(atPath: repo.appendingPathComponent("Dext").path)
        XCTAssertFalse(files.contains { $0.lowercased().contains("probe") }, "no probe file under Dext/")
        let shared = try FileManager.default.subpathsOfDirectory(atPath: repo.appendingPathComponent("Shared").path)
        XCTAssertFalse(shared.contains { $0.lowercased().contains("probe") }, "none under Shared/")
        XCTAssertFalse(try allSource().contains("GDHubInternal.h"), "the probe shares no header with the real driver")
        for f in try probeFiles() where f.hasSuffix(".cpp") || f.hasSuffix(".iig") { XCTAssertFalse(code(try source(f)).contains("GDHubVirtual"), f) }
    }

    func testTheBuildScriptBuildsTheProbeOnlyWithItsFlagAndChecksIt() throws {
        let sh = try text("scripts/build-xcode.sh")
        for flag in ["--probe", "--probe-decline", "--probe-downgrade"] { XCTAssertTrue(sh.contains(flag), flag) }
        XCTAssertTrue(sh.contains("PROBESPEC=Xcode/probe/project-probe.yml"))
        XCTAssertTrue(sh.contains("(( CHECK )) || SAME=1"), "a real probe build is --same-build: the production driver must stay at the activated build")
        XCTAssertTrue(sh.contains("the probe dext is embedded in a build without --probe"), "a normal build never carries the probe")
        XCTAssertTrue(sh.contains("[[ ! -e $PDEXT ]]"))
        for k in ["idVendor:6940", "idProduct:14890", "bConfigurationValue:1", "IOProbeScore:50", "KeysProbeIf1 KeysProbeIf5 KeysProbeRoot KeysProbeSecond",
                  "com.apple.developer.driverkit.transport.usb", "IOUserServerOneProcess", "<integer>"] {
            XCTAssertTrue(sh.contains(k), k)
        }
        // the probe checks sit inside verify_build, before the early exit of --no-install (the compile check runs them)
        let checks = try XCTUnwrap(sh.range(of: "probe checks passed"))
        let exit = try XCTUnwrap(sh.range(of: "[[ ${1:-} == --no-install ]] && exit 0"))
        XCTAssertLessThan(checks.lowerBound, exit.lowerBound)
        // the normal build still uses project.yml alone
        XCTAssertTrue(sh.contains("$XCODEGEN generate --spec project.yml --quiet"))
        XCTAssertTrue(sh.contains("$XCODEGEN generate --spec $PROBESPEC --project-root . --project . --quiet"))
    }

    func testNoHomePathOrIdentifierIsInTheProbeFiles() throws {
        let files = try probeFiles().map { dir + $0 } + ["Xcode/probe/project-probe.yml", "Xcode/keys-probe-build", "Sources/GDHub/Output/VirtualHID/KeysProbeProtocol.swift",
                                                           "Sources/GDHub/Output/VirtualHID/KeysProbeClient.swift", "Sources/GDHub/Output/VirtualHID/KeysProbeCLI.swift",
                                                           "Sources/GDHub/Output/VirtualHID/KeysProbeExtensionRequester.swift", "Sources/GDHub/Developer/DevKeysProbe.swift"]
        for f in files {
            let t = try text(f)
            XCTAssertFalse(t.contains("/Users/"), f)
            XCTAssertFalse(t.contains("@gmail"), f)
            XCTAssertNil(t.range(of: "[0-9A-F]{8}-[0-9A-F]{16}", options: .regularExpression), "\(f): a provisioning UDID")
            XCTAssertNil(t.range(of: "\\b[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\\b", options: .regularExpression), "\(f): a UUID")
        }
    }
}
