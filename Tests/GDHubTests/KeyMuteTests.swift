import XCTest
@testable import GDHub

/// A fake HID event system: every service has the four numbers a match reads, and a `UserKeyMapping`. The fake applies the SAME predicate the
/// real access does (`KeyMute.Match.accepts`), so a test that lists the owner's own keyboard and a second device of the same maker shows what
/// the real match would let through. No real HID call is made.
private final class FakeSystem: KeyServiceAccess, @unchecked Sendable {
    struct Service { var id: UInt64; var vendor: Int; var product: Int; var page: Int; var usage: Int; var property: [[String: NSNumber]]? }
    private let lock = NSLock()
    private var services: [UInt64: Service] = [:]
    private var _writes: [(id: UInt64, pairs: [[String: NSNumber]])] = []
    private var _refuse = false

    func add(_ s: Service) { lock.withLock { services[s.id] = s } }
    func remove(_ id: UInt64) { lock.withLock { services[id] = nil } }
    var writes: [(id: UInt64, pairs: [[String: NSNumber]])] { lock.withLock { _writes } }
    var refuse: Bool { get { lock.withLock { _refuse } } set { lock.withLock { _refuse = newValue } } }
    func property(of id: UInt64) -> [[String: NSNumber]]? { lock.withLock { services[id]?.property } }
    func sources(of id: UInt64) -> Set<UInt64> { Set((property(of: id) ?? []).compactMap { KeyMute.source(of: $0) }) }

    func matchingServiceIDs(_ match: KeyMute.Match) -> [UInt64] {
        lock.withLock {
            services.values.filter { match.accepts(vendorID: $0.vendor, productID: $0.product, usagePage: $0.page, usage: $0.usage) }
                .map(\.id).sorted()
        }
    }
    func userKeyMapping(of id: UInt64) -> [[String: NSNumber]]? { lock.withLock { services[id]?.property } }
    func setUserKeyMapping(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool {
        lock.withLock {
            guard services[id] != nil else { return false }
            _writes.append((id, pairs))
            if _refuse { return false }
            services[id]?.property = pairs
            return true
        }
    }
}

final class KeyMuteTests: XCTestCase {
    private let omegaKeyboard: UInt64 = 10, ownerKeyboard: UInt64 = 11, otherCorsair: UInt64 = 12, omegaConsumer: UInt64 = 13
    private let g1: UInt64 = 0x7_0000_001E, g2: UInt64 = 0x7_0000_001F, g5: UInt64 = 0x7_0000_0022
    private let g2Consumer: UInt64 = 0xC_0000_00EA, g4Consumer: UInt64 = 0xC_0000_00E9

    private var omegaDescription: DeviceDescription { DeviceRegistry.all.first { $0.id == "omega" }! }
    private var match: KeyMute.Match { KeyMute.match(for: omegaDescription)! }
    private var sources: [GKeySource] { GKeySources.derive(from: omegaDescription) }

    /// The owner's world: the Omega's receiver keyboard interface, the owner's own Apple keyboard, a second Corsair device (same maker, another
    /// product) and the Omega receiver's consumer interface.
    private func world() -> FakeSystem {
        let f = FakeSystem()
        f.add(.init(id: omegaKeyboard, vendor: 0x1b1c, product: 0x3a2a, page: 1, usage: 6, property: nil))
        f.add(.init(id: ownerKeyboard, vendor: 0x05ac, product: 0x0342, page: 1, usage: 6, property: nil))
        f.add(.init(id: otherCorsair, vendor: 0x1b1c, product: 0x1b2e, page: 1, usage: 6, property: nil))
        f.add(.init(id: omegaConsumer, vendor: 0x1b1c, product: 0x3a2a, page: 0x0C, usage: 1, property: nil))
        return f
    }

    private func make(_ f: FakeSystem) -> KeyMute { KeyMute(match: match, sources: sources, access: f, watcher: nil) }

    private func mapping(_ pairs: [(String, ControlOutput)]) -> ControlMapping {
        var m = ControlMapping.default
        for (id, o) in pairs { m.outputs[id] = o }
        return m
    }

    /// Armed and receiving with `bound` bound: what the engine does once both readers are open.
    private func running(_ f: FakeSystem, bound: Set<UInt64>) -> KeyMute {
        let k = make(f)
        k.start(bound: bound)
        k.setArmed(true)
        k.waitUntilIdle()
        return k
    }

    // MARK: The match

    func testTheMatchAlwaysCarriesVendorProductAndTheUsagePair() {
        XCTAssertEqual(match, KeyMute.Match(vendorID: 0x1b1c, productID: 0x3a2a, usagePage: 1, usage: 6))
        XCTAssertTrue(match.accepts(vendorID: 0x1b1c, productID: 0x3a2a, usagePage: 1, usage: 6))
        XCTAssertFalse(match.accepts(vendorID: 0x1b1c, productID: nil, usagePage: 1, usage: 6), "a property that cannot be read never matches")
        XCTAssertFalse(match.accepts(vendorID: 0x1b1c, productID: 0x3a2a, usagePage: nil, usage: 6))
        XCTAssertFalse(match.accepts(vendorID: 0x1b1c, productID: 0x3a2a, usagePage: 1, usage: nil))
        XCTAssertFalse(match.accepts(vendorID: 0x1b1c, productID: 0x3a2a, usagePage: 1, usage: 2))
        XCTAssertFalse(match.accepts(vendorID: 0x1b1c, productID: 0x3a29, usagePage: 1, usage: 6))
        XCTAssertFalse(match.accepts(vendorID: 0x05ac, productID: 0x3a2a, usagePage: 1, usage: 6))
        XCTAssertNil(KeyMute.match(for: DeviceRegistry.envision), "a controller the engine does not read has none")
    }

    func testTheOwnersKeyboardAndASecondCorsairDeviceAreNeverWritten() {
        let f = world()
        let k = running(f, bound: [g1])
        XCTAssertEqual(f.writes.map(\.id), [omegaKeyboard])
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1])
        XCTAssertNil(f.property(of: ownerKeyboard))
        XCTAssertNil(f.property(of: otherCorsair))
        XCTAssertNil(f.property(of: omegaConsumer))
        k.setBound([])
        k.waitUntilIdle()
        k.stop()
        XCTAssertEqual(Set(f.writes.map(\.id)), [omegaKeyboard], "set, clear and stop: the same one service, never another")
    }

    func testTheRealAccessComparesAllFourNumbers() throws {
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Engine/Omega/KeyMute.swift"), encoding: .utf8)
        let at = try XCTUnwrap(text.range(of: "private func matching(_ match: KeyMute.Match)"))
        let body = String(text[at.lowerBound...].prefix(900))
        for token in ["VendorID", "ProductID", "PrimaryUsagePage", "PrimaryUsage", "match.accepts("] { XCTAssertTrue(body.contains(token), token) }
        XCTAssertFalse(text.contains("IOHIDEventSystemClientSetProperty"))
        XCTAssertEqual(text.components(separatedBy: "IOHIDServiceClientSetProperty(").count - 1, 1)
    }

    // MARK: Which usages

    func testOnlyTheGKeysGDHubBindsAreSwitchedOff() {
        XCTAssertEqual(KeyMute.usages(for: mapping([]), sources: sources), [], "nothing bound: every digit keeps typing")
        XCTAssertEqual(KeyMute.usages(for: mapping([("g1", .key(KeyChord(page: 7, usage: 20)!))]), sources: sources), [g1])
        XCTAssertEqual(KeyMute.usages(for: mapping([("g1", .nothing)]), sources: sources), [g1], "Nothing is mapped: its digit is off")
        XCTAssertEqual(KeyMute.usages(for: mapping([("g5", .pad(.y)), ("g1", .mouse(.right))]), sources: sources), [g1, g5])
        XCTAssertEqual(KeyMute.usages(for: mapping([("a", .pad(.b)), ("lb", .nothing)]), sources: sources), [], "other controls are none of its business")
    }

    func testABoundG2AndG4AlsoSwitchOffTheirFactoryConsumerUsage() {
        XCTAssertEqual(KeyMute.usages(for: mapping([("g2", .nothing)]), sources: sources), [g2, g2Consumer])
        XCTAssertEqual(KeyMute.usages(for: mapping([("g4", .nothing)]), sources: sources), [0x7_0000_0021, g4Consumer])
        XCTAssertEqual(KeyMute.usages(for: mapping([("g3", .nothing)]), sources: sources), [0x7_0000_0020], "G3 has no factory Consumer usage")
    }

    func testTheValueIsTheOneConsumerKeyMuteWrites() {
        XCTAssertEqual(KeyMute.pairs(for: [g1, g5, g2Consumer]), ConsumerKeyMute.pairs(for: [g1, g5, g2Consumer]))
        let p = KeyMute.pairs(for: [g1])
        XCTAssertTrue(KeyMute.readBack(p, matches: p)); XCTAssertTrue(ConsumerKeyMute.readBack(p, matches: p))
        XCTAssertTrue(KeyMute.readBack(nil, matches: []))
        XCTAssertFalse(KeyMute.readBack(p, matches: KeyMute.pairs(for: [g5])))
        XCTAssertEqual(KeyMute.propertyName, ConsumerKeyMute.propertyName)
    }

    func testTheUsagesAreInConsumerKeyMutesPageShiftedForm() {
        XCTAssertEqual(g1, (UInt64(7) << 32) | 0x1E)
        let p = KeyMute.pairs(for: [g1, g5])
        XCTAssertEqual(p.map { $0["HIDKeyboardModifierMappingSrc"]?.int64Value }, [Int64(g1), Int64(g5)])
        XCTAssertTrue(p.allSatisfy { $0["HIDKeyboardModifierMappingDst"]?.int64Value == 0 })
    }

    // MARK: Armed only while both readers are open and receiving

    func testNothingIsWrittenUntilArmed() {
        let f = world()
        let k = make(f)
        k.start(bound: [g1])
        k.waitUntilIdle()
        XCTAssertTrue(f.writes.isEmpty, "bound but not armed: the owner keeps every digit")
        k.setArmed(true); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1])
        k.setArmed(false); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [], "a reader closed: cleared at once")
    }

    func testAReaderThatOpensBeforeTheSilenceHasBegunStillArmsIt() {
        let f = world()
        let k = make(f)
        k.setArmed(true); k.waitUntilIdle()                  // both readers opened first
        XCTAssertTrue(f.writes.isEmpty, "not running yet: nothing is written")
        k.start(bound: [g1])
        Thread.sleep(forTimeInterval: 0.2); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1], "the arm was not lost")
    }

    func testRebindingUpdatesTheSetAndUnbindingClearsIt() {
        let f = world()
        let k = running(f, bound: [g1])
        k.setBound([g1, g5]); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1, g5])
        k.setBound([g5]); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g5])
        k.setBound([]); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [])
        let n = f.writes.count
        k.setBound([]); k.waitUntilIdle()
        XCTAssertEqual(f.writes.count, n, "no change, no write")
    }

    // MARK: Never mid-press

    func testASetWaitsForTheKeyToBeLetGo() {
        let f = world()
        let k = make(f)
        k.start(bound: []); k.setArmed(true); k.waitUntilIdle()
        k.setHeld(true)
        k.setBound([g1]); k.waitUntilIdle()
        XCTAssertTrue(f.writes.isEmpty, "G1 held: nothing is set")
        k.setHeld(false); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1], "set when it was let go")
    }

    func testAClearWaitsForTheKeyToBeLetGoToo() {
        let f = world()
        let k = running(f, bound: [g1])
        k.setHeld(true)
        k.setArmed(false); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1], "the readers closed mid-press: the clear waits, so G1's key-up is not lost")
        k.setHeld(false); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [])
    }

    func testAWaitThatPassesTheLimitIsLoggedAndStillNeverWritesMidPress() {
        let f = world()
        let k = make(f)
        k.start(bound: []); k.setArmed(true); k.waitUntilIdle()
        k.setHeld(true); k.setBound([g1]); k.waitUntilIdle()
        Thread.sleep(forTimeInterval: KeyMute.releaseWaitLimit + 0.3)
        k.waitUntilIdle()
        XCTAssertTrue(f.writes.isEmpty, "the limit only logs: the key is still down")
        k.setHeld(false); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1])
    }

    // MARK: Cleared on every way out

    func testStopClears() {
        let f = world()
        let k = running(f, bound: [g1, g5])
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1, g5])
        k.stop()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [])
        k.setBound([g1]); k.setArmed(true); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [], "a stopped object never sets again")
    }

    func testStopWaitsForAHeldKeyBrieflyThenClearsAnyway() {
        let f = world()
        let k = running(f, bound: [g1])
        k.setHeld(true)
        let t0 = Date()
        k.stop()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [], "the engine is leaving: the silence must not outlive it")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(t0), KeyMute.stopReleaseWait - 0.05)
        XCTAssertLessThan(Date().timeIntervalSince(t0), KeyMute.stopWait + 0.2)
    }

    func testStopAfterAReleaseDoesNotWait() {
        let f = world()
        let k = running(f, bound: [g1])
        k.setHeld(true); k.setHeld(false)
        let t0 = Date()
        k.stop()
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.3)
        XCTAssertEqual(f.sources(of: omegaKeyboard), [])
    }

    func testADisabledControllerClearsALeftoverOnceWithAnEmptySet() {
        let f = world()
        f.add(.init(id: 20, vendor: 0x1b1c, product: 0x3a2a, page: 1, usage: 6,
                    property: KeyMute.pairs(for: [g1, g2Consumer]) + [["HIDKeyboardModifierMappingSrc": NSNumber(value: Int64(0x7_0000_0004)),
                                                                     "HIDKeyboardModifierMappingDst": NSNumber(value: Int64(0x7_0000_0005))]]))
        f.remove(omegaKeyboard)
        let done = expectation(description: "over")
        make(f).clearLeftover { done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(f.sources(of: 20), [0x7_0000_0004], "our usages are gone; an entry of someone else's is as it was")
        XCTAssertEqual(f.property(of: ownerKeyboard)?.count ?? 0, 0)
    }

    func testAMappingNoOneSetIsNotTouched() {
        let f = world()
        let k = make(f)
        k.start(bound: []); k.setArmed(true); k.waitUntilIdle()
        k.stop()
        XCTAssertTrue(f.writes.isEmpty, "nothing of ours on the service: no write at all, not even an empty one")
    }

    func testEntriesThatAreNotGKeysArePreservedWhenOursChange() {
        let f = world()
        let foreign: [String: NSNumber] = ["HIDKeyboardModifierMappingSrc": NSNumber(value: Int64(0x7_0000_0039)),
                                           "HIDKeyboardModifierMappingDst": NSNumber(value: Int64(0x7_0000_00E0))]
        f.add(.init(id: omegaKeyboard, vendor: 0x1b1c, product: 0x3a2a, page: 1, usage: 6, property: [foreign]))
        let k = running(f, bound: [g1])
        XCTAssertEqual(f.sources(of: omegaKeyboard), [0x7_0000_0039, g1])
        k.stop()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [0x7_0000_0039], "Caps Lock's mapping is the owner's: it stays")
    }

    func testARefusedSetIsRetriedAtTheNextTriggerNotLooped() {
        let f = world()
        f.refuse = true
        let k = running(f, bound: [g1])
        let n = f.writes.count
        XCTAssertGreaterThanOrEqual(n, 1)
        Thread.sleep(forTimeInterval: 0.2); k.waitUntilIdle()
        f.refuse = false
        k.setBound([g1, g5]); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1, g5])
    }

    func testAServiceThatAppearsLaterGetsTheSet() {
        let f = FakeSystem()
        let k = make(f)
        k.start(bound: [g1]); k.setArmed(true); k.waitUntilIdle()
        XCTAssertTrue(f.writes.isEmpty)
        f.add(.init(id: omegaKeyboard, vendor: 0x1b1c, product: 0x3a2a, page: 1, usage: 6, property: nil))
        k.didWake()
        Thread.sleep(forTimeInterval: 1.4)
        k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1])
    }

    // MARK: A Developer check's probe

    func testAProbeSetsItsUsagesWhateverTheReadersDoAndClearsOnRequest() {
        let f = world()
        let k = make(f)
        k.start(bound: []); k.waitUntilIdle()
        k.setProbe([g1]); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1], "not armed (a listening row holds the Xbox interface): the probe still sets")
        k.setHeld(true); k.setProbe([]); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [g1], "the probe's clear waits for release too")
        k.setHeld(false); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [])
    }

    // MARK: Shape of the files

    func testOnlyTwoFilesMayCallTheSetter() throws {
        var found: [String] = []
        let root = ListenFixtures.repoRoot.appendingPathComponent("Sources")
        let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let url as URL in en where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains("IOHIDServiceClientSetProperty") || text.contains("\"UserKeyMapping\"") || text.contains("UserKeyMapping\" as") {
                found.append(url.lastPathComponent)
            }
        }
        XCTAssertEqual(Set(found), ["ConsumerKeyMute.swift", "KeyMute.swift"], "the Envision's volume keys and the Omega's key silence; nothing else sets it")
    }

    func testConsumerKeyMuteIsStillUnchangedAndKeyMuteIsABesideIt() throws {
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Engine/Omega/KeyMute.swift"), encoding: .utf8)
        XCTAssertFalse(text.contains("ConsumerServiceAccess"), "it shares no access type with ConsumerKeyMute")
        XCTAssertTrue(text.contains("KeyServiceAccess"))
    }
}

// MARK: O7b: the learned controls' keys (docs/plans/omega-plan.md; every rule above is unchanged)

extension KeyMuteTests {
    private var learnedPlan: LearnedKeyPlan {
        // The Omega's groups and a two-control group (the generic shared key; the touchpad is not learnable in the Omega's own description).
        let groups = omegaDescription.learnableGroups + [["touchpad_left", "touchpad_right"]]
        var keys = LearnedKeys()
        keys = keys.assigning(0x68, to: ["paddle_outer_left"], in: groups)                            // F13
        keys = keys.assigning(0x69, to: ["paddle_inner_left"], in: groups)                            // F14
        keys = keys.assigning(0x6B, to: ["touchpad_left", "touchpad_right"], in: groups)              // F16, both halves
        return LearnedKeyPlan(groups: groups, keys: keys)
    }
    private func learnedUsage(_ u: Int) -> UInt64 { (UInt64(7) << 32) | UInt64(u) }

    func testAMappedLearnedControlsKeyIsSwitchedOffAndAnUnmappedOnesIsNot() {
        let plan = learnedPlan
        func usages(_ pairs: [(String, ControlOutput)]) -> Set<UInt64> {
            KeyMute.usages(for: mapping(pairs), sources: sources, learned: plan.controlUsages)
        }
        XCTAssertEqual(usages([]), [], "nothing bound: every key keeps typing")
        XCTAssertEqual(usages([("paddle_outer_left", .pad(.a))]), [learnedUsage(0x68)])
        XCTAssertEqual(usages([("paddle_inner_left", .nothing)]), [learnedUsage(0x69)], "Nothing is mapped: its key is off")
        XCTAssertEqual(usages([("paddle_outer_left", .key(KeyChord.key(20)!)), ("g1", .mouse(.left))]), [learnedUsage(0x68), g1])
        XCTAssertEqual(usages([("touchpad_right", .pad(.view))]), [learnedUsage(0x6B)], "the halves share the key: a pick on either is mapped")
        XCTAssertEqual(usages([("paddle_inner_right", .pad(.b))]), [], "a paddle with no learned key has no key to switch off")
        XCTAssertEqual(usages([("a", .pad(.b)), ("sax_left", .nothing)]), [], "another control, and a side button with no key learned")
        // Without the learned list the result is as it was.
        XCTAssertEqual(KeyMute.usages(for: mapping([("paddle_outer_left", .pad(.a))]), sources: sources), [])
    }

    func testTheLearnedKeysAreWrittenAndClearedUnderEveryOldRule() {
        let plan = learnedPlan
        let f = world()
        let k = make(f)
        k.start(bound: [learnedUsage(0x68)], owning: Set(plan.usages.map(KeyMute.learnedUsage)))
        k.setArmed(true); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [learnedUsage(0x68)])
        XCTAssertEqual(f.writes.map(\.id), [omegaKeyboard], "only the receiver's keyboard service")
        XCTAssertNil(f.property(of: ownerKeyboard)); XCTAssertNil(f.property(of: otherCorsair)); XCTAssertNil(f.property(of: omegaConsumer))
        k.setHeld(true)                                                     // a key is down: never mid-press
        k.setBound([learnedUsage(0x68), g1], owning: Set(plan.usages.map(KeyMute.learnedUsage)))
        k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [learnedUsage(0x68)], "the change waits for the release")
        k.setHeld(false); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [learnedUsage(0x68), g1])
        k.setArmed(false); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [], "disarmed: cleared")
        k.setArmed(true); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [learnedUsage(0x68), g1])
        k.stop()
        XCTAssertEqual(f.sources(of: omegaKeyboard), [], "stop clears the learned key too")
    }

    func testAKeyLearnedForAnotherControlIsTakenOffAgainAndAForeignEntryIsKept() {
        let f = world()
        let foreign: [String: NSNumber] = [KeyMute.srcKey: NSNumber(value: Int64(0x7_0000_0004)), KeyMute.dstKey: NSNumber(value: Int64(0x7_0000_0005))]
        f.add(.init(id: 20, vendor: 0x1b1c, product: 0x3a2a, page: 1, usage: 6, property: [foreign]))
        f.remove(omegaKeyboard)
        let k = make(f)
        k.start(bound: [learnedUsage(0x68)], owning: [learnedUsage(0x68)])
        k.setArmed(true); k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: 20), [0x7_0000_0004, learnedUsage(0x68)])
        // F13 is learned for another control now, which is not bound: F13 is no longer written, F14 is.
        k.setBound([learnedUsage(0x69)], owning: [learnedUsage(0x69)])
        k.waitUntilIdle()
        XCTAssertEqual(f.sources(of: 20), [0x7_0000_0004, learnedUsage(0x69)], "the old learned entry is ours to take off; the foreign one stays")
        k.stop()
        XCTAssertEqual(f.sources(of: 20), [0x7_0000_0004], "stop takes off every usage it wrote, only those")
    }

    func testADisabledControllerClearsALeftoverLearnedKey() {
        let f = world()
        f.add(.init(id: 21, vendor: 0x1b1c, product: 0x3a2a, page: 1, usage: 6, property: KeyMute.pairs(for: [learnedUsage(0x68)])))
        f.remove(omegaKeyboard)
        let done = expectation(description: "cleared")
        make(f).clearLeftover(owning: [learnedUsage(0x68)]) { done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(f.sources(of: 21), [])
    }

    func testTheMatchStaysVendorProductAndUsagePairForLearnedKeysToo() {
        XCTAssertEqual(match, KeyMute.Match(vendorID: 0x1b1c, productID: 0x3a2a, usagePage: 1, usage: 6))
        let f = world()
        let k = running(f, bound: [learnedUsage(0x68)])
        XCTAssertEqual(f.writes.map(\.id), [omegaKeyboard])
        k.stop()
    }
}
