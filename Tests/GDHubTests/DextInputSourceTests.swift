import XCTest
import GDHubDextCore
@testable import GDHub

/// D8a rules of the keyboard and mouse in the dext's own source (no device needed): the one class and what it must and must not
/// do, the order of the user client's create and destroy, the per-slot watchdog loop, hello's capability bits, and the project
/// file, the generated plist and the build script's check. The dext itself can only be built with Xcode (`scripts/build-xcode.sh --check`).
final class DextInputSourceTests: XCTestCase {
    private var repo: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    private func text(_ rel: String) throws -> String { try String(contentsOf: repo.appendingPathComponent(rel), encoding: .utf8) }
    private func dext(_ rel: String) throws -> String { try text("Dext/GDHubVirtualHID/" + rel) }
    private func body(_ src: String, from start: String, to end: String? = nil, max: Int = 12000) throws -> String {
        let s = try XCTUnwrap(src.range(of: start), start)
        let rest = src[s.lowerBound...]
        if let end, let e = rest.dropFirst(start.count).range(of: end) { return String(rest[..<e.lowerBound]) }
        return String(rest.prefix(max))
    }
    private func at(_ s: String, _ needle: String, after: String.Index? = nil) throws -> String.Index {
        try XCTUnwrap(s.range(of: needle, range: (after ?? s.startIndex)..<s.endIndex), needle).lowerBound
    }
    /// Code only: the line comments of C++ removed (the rules are about what the code does, not what its comments say).
    private func code(_ s: String) -> String { s.replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression) }

    // MARK: the class

    func testOneClassForBothDevicesWithTheRightMethods() throws {
        let iig = try dext("GDHubVirtualInput.iig"), cpp = try dext("GDHubVirtualInput.cpp")
        XCTAssertTrue(iig.contains("class GDHubVirtualInput : public IOUserHIDDevice"))
        for m in ["handleStart(IOService * provider) override", "Stop(IOService * provider) override", "SetPowerState(uint32_t powerFlags) override",
                  "newDeviceDescription(void) override", "newReportDescriptor(void) override", "setReport(", "getReport(",
                  "postInput(IOMemoryDescriptor * report, uint32_t length)", "postInputNeutral(uint32_t reason)"] {
            XCTAssertTrue(iig.contains(m), m)
        }
        XCTAssertFalse(iig.contains("virtual kern_return_t Start("), "Start is not overridden (as for the pad)")
        // a plain device: none of the pad's arbitration, the tap's words or the pinning
        let c = code(cpp)
        for banned in ["gdhr_pad_", "GDHUB_PADSRC", "gdhr_hold", "gdhr_tap_token", "GDHubCopyPad", "GDHubCopyOwner", "GDHubProbeStart", "GDHubProbeFirst",
                       "orphan", "IOSleep", "JoinPMTree", "gdh_meter"] {
            XCTAssertFalse(c.contains(banned), "GDHubVirtualInput.cpp contains \(banned)")
        }
        XCTAssertEqual(c.components(separatedBy: "handleReport(").count - 1, 2, "postInput and sendNeutral are the only callers")
    }

    func testItStartsOnlyFromTheRootAndRegistersLast() throws {
        let cpp = try dext("GDHubVirtualInput.cpp")
        let f = try body(cpp, from: "bool GDHubVirtualInput::handleStart", to: "kern_return_t IMPL(GDHubVirtualInput, Stop)")
        let root = try at(f, "OSDynamicCast(GDHubVirtualHID, provider)"), own = try at(f, "CopyProperties(&props)"),
            valid = try at(f, "ivars->slot != GDHUB_SLOT_KEYBOARD && ivars->slot != GDHUB_SLOT_POINTER"), spec = try at(f, "GDHubCopyInputSpec(ivars->slot)"),
            neutrals = try at(f, "buildNeutrals(ivars)"), sup = try at(f, "super::handleStart(provider)"), reg = try at(f, "gdhr_input_started(GDHubReg(), ivars->slot, ")
        XCTAssertTrue(root < own && own < valid && valid < spec && spec < neutrals && neutrals < sup && sup < reg,
                      "root check, own slot (GDHubSlot), valid 1 or 2, THAT slot's spec, neutral buffers, super, THAT slot registered LAST")
        XCTAssertTrue(f.contains(#"OSDictionaryGetUInt64Value(props, "GDHubSlot")"#))
        XCTAssertTrue(try body(f, from: "ivars->slot != GDHUB_SLOT_KEYBOARD", to: "ivars->spec = ").contains("return false"), "no valid slot, no start")
        XCTAssertFalse(f.contains("GDHubCopyInputSpec(&"), "the slot is never inferred from the registry")
    }

    func testItSendsAllUpBeforeItStopsAndBeforeTheMacSleeps() throws {
        let cpp = try dext("GDHubVirtualInput.cpp")
        let stop = try body(cpp, from: "kern_return_t IMPL(GDHubVirtualInput, Stop)", to: "kern_return_t IMPL(GDHubVirtualInput, SetPowerState)")
        let neutral = try at(stop, "sendNeutral(this, ivars)"), flag = try at(stop, "__atomic_store_n(&ivars->stopping, true"),
            registry = try at(stop, "gdhr_input_stopped("), sup = try at(stop, "Stop(provider, SUPERDISPATCH)")
        XCTAssertTrue(neutral < flag && flag < registry && registry < sup, "all-up, then no more posts, then the registry, then super")
        let power = try body(cpp, from: "kern_return_t IMPL(GDHubVirtualInput, SetPowerState)", to: "OSDictionary * GDHubVirtualInput::newDeviceDescription")
        let off = try at(power, "powerFlags == kIOServicePowerCapabilityOff"), send = try at(power, "sendNeutral(this, ivars)"), sup2 = try at(power, "SetPowerState(powerFlags, SUPERDISPATCH)")
        XCTAssertTrue(off < send && send < sup2, "make the device safe, then pass the call to super")
        XCTAssertTrue(try body(cpp, from: "static kern_return_t sendNeutral", to: "bool GDHubVirtualInput::handleStart").contains("iv->neutral[i]"), "from the prefilled buffers: no allocation at stop")
    }

    func testOutputReportsCompleteAtOnceAndGetReportAnswers() throws {
        let cpp = try dext("GDHubVirtualInput.cpp")
        let set = try body(cpp, from: "kern_return_t GDHubVirtualInput::setReport", to: "kern_return_t GDHubVirtualInput::getReport")
        XCTAssertTrue(set.contains("CompleteReport(action, kIOReturnSuccess, 0)") && set.contains("return kIOReturnSuccess"), "the LED report completes at once")
        XCTAssertFalse(set.contains("GDHubCopyOwner"), "never forwarded to the engine")
        let get = try body(cpp, from: "kern_return_t GDHubVirtualInput::getReport")
        XCTAssertTrue(get.contains("CompleteReport(action, kIOReturnUnsupported, 0)") && get.contains("return kIOReturnUnsupported"))
    }

    // MARK: the registry, the root and the queue rank

    func testItHasItsOwnRankInTheCoreAndTheRegistryNeverNamesAPadWordForIt() throws {
        let core = try dext("Core/GDHubDextCore.h")
        XCTAssertTrue(core.contains("#define GDHR_RANK_INPUT 5"))
        XCTAssertTrue(core.contains("#define GDHR_RANK_PAD   4"), "above the pad's rank, below nothing: a leaf like it")
        // the core's slot numbers are the protocol's
        let proto = try dext("GDHubProtocol.h")
        XCTAssertTrue(proto.contains("#define GDHUB_SLOT_KEYBOARD             1") && proto.contains("#define GDHUB_SLOT_POINTER              2"))
        XCTAssertEqual(GDHR_SLOT_KEYBOARD, 1); XCTAssertEqual(GDHR_SLOT_POINTER, 2); XCTAssertEqual(GDHR_INPUT_SLOTS, 2)
        // the input functions of the core read and write no pad word
        let c = try dext("Core/GDHubRegistryCore.c")
        let section = try body(c, from: "/* Keyboard and mouse slots (D8).", to: "/* Atomic words */")
        for banned in ["padState", "padSource", "padGen", "padSpec", "r->pad", "orphaned", "desiredState", "map_clear", "padEpoch", "holdNeutral"] {
            XCTAssertFalse(code(section).contains(banned), "the keyboard/mouse slots touch \(banned)")
        }
    }

    func testTheRootCreatesBothFromTheirOwnPropertyTablesAndRetiresThemNeutralFirst() throws {
        let root = try dext("GDHubVirtualHID.cpp"), iig = try dext("GDHubVirtualHID.iig")
        XCTAssertTrue(iig.contains("CreateInput(uint32_t slot, uint64_t ownerGen)") && iig.contains("DestroyInput(uint32_t slot, uint64_t ownerGen)"))
        let create = try body(root, from: "kern_return_t IMPL(GDHubVirtualHID, CreateInput)", to: "kern_return_t IMPL(GDHubVirtualHID, DestroyInput)")
        XCTAssertTrue(create.contains(#""GDHubKeyboardProperties""#) && create.contains(#""GDHubPointerProperties""#) && create.contains("Create(this, name, &child)"))
        let begin = try at(create, "gdhr_input_begin_create("), made = try at(create, "Create(this, name, &child)"), cls = try at(create, "gdhr_input_classify(")
        XCTAssertTrue(begin < made && made < cls)
        XCTAssertTrue(create.contains("gdhr_input_take(reg, slot, ownerGen, &rc)"), "a failed create empties the slot")
        let retire = try body(root, from: "static void retireInput", to: "kern_return_t IMPL(GDHubVirtualHID, Stop)")
        let neutral = try at(retire, "postInputNeutral("), term = try at(retire, "GDHubTerminateAndRelease(obj)")
        XCTAssertLessThan(neutral, term, "all-up, then terminate")
        XCTAssertTrue(retire.contains("GDH_SYNC(GDHR_RANK_ROOT, GDHR_RANK_INPUT"))
        let destroy = try body(root, from: "kern_return_t IMPL(GDHubVirtualHID, DestroyInput)")
        XCTAssertTrue(destroy.contains("gdhr_input_take(GDHubReg(), slot, ownerGen, &rc)") && destroy.contains("retireInput(dev)"))
        // Stop takes every live slot, before the pad
        let stop = try body(root, from: "kern_return_t IMPL(GDHubVirtualHID, Stop)", to: "// Arms (or re-arms)")
        let loop = try at(stop, "gdhr_input_take(GDHubReg(), slot, 0, &rc)"), padTake = try at(stop, "gdhr_pad_take(GDHubReg(), 0, &rc)")
        XCTAssertTrue(stop.contains("slot <= GDHUB_SLOT_POINTER") && stop.contains("retireInput(dev)") && loop < padTake)
    }

    // MARK: the user client

    func testCreateDeviceHandlesSlots1And2BeforeThePadsOrphanPath() throws {
        let uc = try dext("GDHubVirtualHIDUserClient.cpp")
        let c = try body(uc, from: "static kern_return_t createCommon", to: "static kern_return_t sCreateDevice(")
        let branch = try at(c, "if (isInputSlot(slot))"), orphan = try at(c, "gdhr_pad_orphaned(reg)"), force = try at(c, "GDHubOrphanForceDestroy(")
        XCTAssertTrue(branch < orphan && branch < force, "the keyboard/mouse create returns before any orphan code")
        let branchBody = try body(c, from: "if (isInputSlot(slot))", to: "if (slot != GDHUB_SLOT_PAD)")
        XCTAssertTrue(branchBody.contains("return kr;") && branchBody.contains("createInputSlot(uc, slot, bytes, len)"))
        // and nothing the input path calls knows the pad or its orphan
        for fn in [("static kern_return_t createInputSlot", "static kern_return_t postToInput"), ("static kern_return_t postToInput", "// Selectors 1 (createDevice)"),
                   ("static kern_return_t postNeutralToInput", "static void destroyInputSlot"), ("static void destroyInputSlot", "static kern_return_t createInputSlot")] {
            let f = code(try body(uc, from: fn.0, to: fn.1))
            for banned in ["GDHubOrphan", "gdhr_pad_", "padCreated", "GDHubCopyPad", "gdhr_orphan", "CreatePad", "DestroyPad", "postNeutralToPad", "leaveLive", "destroyPad", "gdhr_set_desired", "GDHubPokeTap"] {
                XCTAssertFalse(f.contains(banned), "\(fn.0) contains \(banned)")
            }
        }
        let create = try body(uc, from: "static kern_return_t createInputSlot", to: "static kern_return_t postToInput")
        let bufs = try at(create, "buildSlotBuffers("), stage = try at(create, "gdhr_input_stage("), make = try at(create, "CreateInput(slot, iv->ownerGen)")
        XCTAssertTrue(bufs < stage && stage < make, "buffers first (a failure leaves the registry untouched), stage, then the root")
        XCTAssertTrue(create.contains("gdhr_input_take(reg, slot, iv->ownerGen, &rc)"), "a failed create empties the slot")
    }

    func testDestroyPostsNeutralBeforeDestroyingAndStopAndDevTerminateTakeEverySlot() throws {
        let uc = try dext("GDHubVirtualHIDUserClient.cpp")
        let d = try body(uc, from: "static void destroyInputSlot", to: "static kern_return_t createInputSlot")
        XCTAssertLessThan(try at(d, "postNeutralToInput(uc, slot, GDHUB_NEUTRAL_RETIRE)"), try at(d, "->DestroyInput("))
        XCTAssertFalse(d.contains("IOSleep"))
        let stop = try body(uc, from: "kern_return_t IMPL(GDHubVirtualHIDUserClient, Stop)", to: "kern_return_t GDHubVirtualHIDUserClient::ExternalMethod")
        let pad = try at(stop, "destroyPad(this)"), inputs = try at(stop, "destroyInputSlot(this, s)"), release = try at(stop, "GDHubReleaseOwner(this)")
        XCTAssertTrue(pad < inputs && inputs < release, "every live slot gets neutral then destroy, before the owner is released")
        let loop = try body(stop, from: "for (uint32_t s = GDHUB_SLOT_KEYBOARD", to: "GDHubReleaseOwner(this)")
        XCTAssertFalse(loop.contains("pinnedLive"), "no pinning for the keyboard and mouse: whatever drives the pad")
        let dev = try body(uc, from: "static kern_return_t sDevTerminate", to: "static kern_return_t sHeartbeat")
        XCTAssertTrue(dev.contains("destroyInputSlot(uc, s)"), "devTerminate takes them too")
        XCTAssertLessThan(try at(dev, "destroyPad(uc)"), try at(dev, "->Terminate(0)"))
        XCTAssertLessThan(try at(dev, "destroyInputSlot(uc, s)"), try at(dev, "->Terminate(0)"))
    }

    func testPostAndNeutralAndDestroyRouteSlots1And2AndGetStatusSetsTheirBits() throws {
        let uc = try dext("GDHubVirtualHIDUserClient.cpp")
        XCTAssertTrue(try body(uc, from: "static kern_return_t sPostReport", to: "static kern_return_t sPostNeutral").contains("postToInput(uc, (uint32_t)slot, a)"))
        let n = try body(uc, from: "static kern_return_t sPostNeutral", to: "// DEBUG-ONLY dev experiment")
        XCTAssertLessThan(try at(n, "postNeutralToInput(uc, (uint32_t)slot, GDHUB_NEUTRAL_UC_REQUEST)"), try at(n, "gdhr_pad_source(reg)"), "slots 1 and 2 leave before any pad code")
        XCTAssertTrue(try body(uc, from: "static kern_return_t sDestroyDevice", to: "static kern_return_t sPostReport").contains("destroyInputSlot(uc, (uint32_t)slot)"))
        let st = try body(uc, from: "static kern_return_t sGetStatus(", to: "// Selector 9 (T3")
        XCTAssertTrue(st.contains("gdhr_input_state(GDHubReg(), s) == GDHR_IN_LIVE") && st.contains("mask |= (1ull << s)"))
        // a post and the creation clear that slot's watchdog flag
        let post = try body(uc, from: "static kern_return_t postToInput", to: "// Selectors 1 (createDevice)")
        XCTAssertTrue(post.contains("gdh_wd_posted(&iv->wd, slot)") && post.contains("lastActivity"))
        XCTAssertTrue(try body(uc, from: "static kern_return_t sPostReport", to: "static kern_return_t sPostNeutral").contains("gdh_wd_posted(&iv->wd, GDHUB_SLOT_PAD)"))
        // per-slot buffers, per-slot created flags
        let iv = try body(uc, from: "struct GDHubVirtualHIDUserClient_IVars", to: "// ---------")
        XCTAssertTrue(iv.contains("bool inCreated[GDHUB_SLOT_COUNT]") && iv.contains("slotBuf[GDHUB_SLOT_COUNT]") && iv.contains("gdh_watchdog wd"))
        XCTAssertFalse(iv.contains("neutralised"), "one flag per slot (gdh_watchdog), not one for all")
    }

    func testTheWatchdogLoopsOverTheKeyboardAndMouseWithoutAPadGate() throws {
        let uc = try dext("GDHubVirtualHIDUserClient.cpp")
        let w = try body(uc, from: "void IMPL(GDHubVirtualHIDUserClient, WatchdogFired)")
        let pad = try at(w, "gdh_wd_due(&ivars->wd, GDHUB_SLOT_PAD,"), loop = try at(w, "for (uint32_t s = GDHUB_SLOT_KEYBOARD; s <= GDHUB_SLOT_POINTER; s++)")
        XCTAssertLessThan(pad, loop)
        let inputs = try body(w, from: "for (uint32_t s = GDHUB_SLOT_KEYBOARD", to: "ivars->timer->WakeAtTime")
        XCTAssertTrue(inputs.contains("gdh_wd_due(&ivars->wd, s, ALOAD(ivars->inCreated[s]), last, now, ivars->timeoutTicks, 0)"), "padSource is not an argument that matters: 0")
        XCTAssertFalse(inputs.contains("gdhr_pad_source") || inputs.contains("GDHUB_PADSRC_TAP"), "whatever drives the pad")
        XCTAssertTrue(inputs.contains("postNeutralToInput(this, s, GDHUB_NEUTRAL_WATCHDOG)"))
        // the pad's own post is still guarded by the same core call and the same reason
        XCTAssertTrue(try body(w, from: "gdh_wd_due(&ivars->wd, GDHUB_SLOT_PAD,", to: "for (uint32_t s").contains("postNeutralToPad(this, GDHUB_NEUTRAL_WATCHDOG)"))
    }

    func testHelloAdvertisesTheKeyboardAndMouseInBothBuilds() throws {
        let uc = try dext("GDHubVirtualHIDUserClient.cpp")
        let hello = try body(uc, from: "static kern_return_t sHello", to: "// D3: device handlers")
        let decline = try body(hello, from: "#if GDHUB_TAP_DECLINE", to: "#else"), full = try body(hello, from: "#else", to: "#endif")
        for h in [decline, full] { XCTAssertTrue(h.contains("GDHUB_CAP_KEYBOARD | GDHUB_CAP_POINTER")) }
        XCTAssertFalse(decline.contains("GDHUB_CAP_TAP"))
        XCTAssertTrue(hello.contains("gdh_wd_reset(&iv->wd)"))
        XCTAssertEqual(DextProtocol.Capability.keyboard, 2); XCTAssertEqual(DextProtocol.Capability.pointer, 4)
    }

    // MARK: project file, generated plist, build check

    func testBothPropertyTablesSitAtRootLevelAndAreInTheGeneratedPlist() throws {
        let yml = try text("project.yml"), lines = yml.components(separatedBy: "\n")
        func indent(_ l: String) -> Int { l.prefix { $0 == " " }.count }
        let uc = try XCTUnwrap(lines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == "UserClientProperties:" })
        for key in ["GDHubKeyboardProperties", "GDHubPointerProperties"] {
            let i = try XCTUnwrap(lines.firstIndex { $0.contains("\(key):") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }, key)
            XCTAssertEqual(indent(lines[i]), indent(lines[uc]), "\(key): same level as UserClientProperties and GDHubPadProperties")
            let slot = key == "GDHubKeyboardProperties" ? 1 : 2
            XCTAssertTrue(lines[i].contains("{IOClass: AppleUserHIDDevice, IOUserClass: GDHubVirtualInput, GDHubSlot: \(slot)}"), lines[i])
        }
        let plist = try text("Dext/GDHubVirtualHID/Info.plist")
        let data = try XCTUnwrap(plist.data(using: .utf8))
        let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let personalities = try XCTUnwrap(root["IOKitPersonalities"] as? [String: Any])
        let vhid = try XCTUnwrap(personalities["GDHubVirtualHID"] as? [String: Any])
        for (key, cls) in [("GDHubPadProperties", "GDHubVirtualPad"), ("GDHubKeyboardProperties", "GDHubVirtualInput"), ("GDHubPointerProperties", "GDHubVirtualInput")] {
            let t = try XCTUnwrap(vhid[key] as? [String: Any], key)
            XCTAssertEqual(t["IOClass"] as? String, "AppleUserHIDDevice", key); XCTAssertEqual(t["IOUserClass"] as? String, cls, key)
            XCTAssertEqual(t.count, key == "GDHubPadProperties" ? 2 : 3, "\(key): the pad's table is unchanged, the others add only GDHubSlot")
        }
        // the slot is an INTEGER 1 or 2 (a string would not read back as a number)
        XCTAssertEqual((vhid["GDHubKeyboardProperties"] as? [String: Any])?["GDHubSlot"] as? Int, 1)
        XCTAssertEqual((vhid["GDHubPointerProperties"] as? [String: Any])?["GDHubSlot"] as? Int, 2)
        XCTAssertEqual(Set(personalities.keys), ["GDHubVirtualHID", "GDHubReceiverTap", "GDHubKeysRoot", "GDHubReceiverKeysIf1", "GDHubReceiverKeysIf5"], "D8 added no personality; K1b added the three of the keys driver")
    }

    func testTheBuildScriptChecksBothKeysInTheBuiltPlist() throws {
        let sh = try text("scripts/build-xcode.sh")
        XCTAssertTrue(sh.contains("for k in GDHubPadProperties GDHubKeyboardProperties GDHubPointerProperties; do"))
        XCTAssertTrue(sh.contains(#"plutil -extract "IOKitPersonalities.GDHubVirtualHID.$k" xml1"#))
        XCTAssertTrue(sh.contains("IOUserClass\" raw") && sh.contains("== GDHubVirtualInput"))
        XCTAssertTrue(sh.contains("GDHubKeyboardProperties.GDHubSlot") && sh.contains("<integer>1</integer>") && sh.contains("GDHubPointerProperties.GDHubSlot") && sh.contains("<integer>2</integer>"))
        // inside the post-build checks, so a --check build runs it too
        let verify = try at(sh, "verify_build() {"), check = try at(sh, "IOKitPersonalities.GDHubVirtualHID.$k"), end = try at(sh, "if [[ $SKIP_VERIFY != 1 ]]; then verify_build; fi")
        XCTAssertTrue(verify < check && check < end)
    }
}
