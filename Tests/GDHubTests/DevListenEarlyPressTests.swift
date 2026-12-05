import XCTest
@testable import GDHub

/// A listen step that waits for a press counts a press made during its "Starting in a moment" countdown (as a record step's own
/// control pressed before Go does), when the step has seen the pad at rest first; and a hands-still step relearns its noise mask
/// each time it runs, so a hand that touched a button in a first, abandoned attempt never hides that button later.
final class DevListenEarlyPressTests: XCTestCase {
    private typealias F = ListenFixtures

    private func hex(_ b: [UInt8]) -> String { DevRawReport.hex(b) }

    // MARK: HID layout

    func testAPressDuringTheCountdownAfterRestCountsAndOpensTheWindowOnIt() throws {
        let rig = ListenRig()
        rig.start(F.template([F.listen("p", seconds: 1, noPress: 5, ready: 2)]))
        rig.advance(600)
        XCTAssertEqual(rig.phase, .ready)
        rig.current = F.report(F.button2)
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window, "the press opens the window although Go had not been said")
        rig.advance(300)
        XCTAssertEqual(rig.liveListen?.whatMoved.hasPrefix("byte 8 bit 5 (Button 2) off → on"), true, rig.liveListen?.whatMoved ?? "")
        rig.current = F.idle
        rig.advance(1200)
        XCTAssertEqual(rig.core.state, .finished)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.earlyPress, true)
        guard case .recorded(let text) = a.verdict else { return XCTFail("not recorded") }
        XCTAssertTrue(text.hasPrefix("1 press, "), text)
        XCTAssertTrue(a.metrics.detail.hasSuffix(DevRecorder.earlyPressText), a.metrics.detail)
        XCTAssertEqual(a.windowStartNs, a.readyNs, "Go is the press")
        XCTAssertFalse(DevRunCore.noPressRecorded(rig.core.results[0][0], kind: .listen))
        let reports = try XCTUnwrap(a.deviceReports)
        let down = try XCTUnwrap(reports.first { $0.hex == hex(F.report(F.button2)) })
        XCTAssertEqual(down.t, 0, accuracy: 0.001, "the press report is time zero")
        XCTAssertTrue(reports.contains { $0.t > 0 && $0.hex == hex(F.idle) }, "and the release inside the step is kept too")
        XCTAssertTrue(reports.contains { $0.t < 0 }, "the rest before it is kept as well")
    }

    func testAPressHeldOverFromTheStepBeforeNeverCounts() throws {
        let rig = ListenRig()
        rig.current = F.report(F.button2)
        rig.start(F.template([F.listen("p", seconds: 1, noPress: 3, ready: 4)]))
        rig.advance(500)
        // Another button goes down while the old one is still held: no rest was seen in this step.
        rig.current = F.report { $0[8] |= 0x20; $0[9] |= 0x01 }
        rig.advance(200)
        XCTAssertEqual(rig.phase, .ready)
        // Everything let go, then a press: now it is this step's own.
        rig.current = F.idle
        rig.advance(200)
        rig.current = F.report(F.button2)
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window)
        rig.advance(1200)
        XCTAssertEqual(rig.attempt(0)?.earlyPress, true)
    }

    func testAHeldOverButtonThatStaysDownEndsWithNoPressSeen() throws {
        let rig = ListenRig()
        rig.current = F.report(F.button2)
        rig.start(F.template([F.listen("p", seconds: 1, noPress: 2, ready: 1), F.ask("after")]))
        rig.advance(900)
        XCTAssertEqual(rig.phase, .ready)
        rig.advance(2500)
        XCTAssertEqual(rig.core.state, .step(index: 1, phase: .ask))
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.verdict, .recorded("No press seen in 2 s"))
        XCTAssertNil(a.earlyPress)
    }

    func testAHandsStillStepAndAStepWithoutNoPressSecondsBehaveAsBefore() throws {
        // Without noPressSeconds the window opens at Go and the press is counted inside it, with no early-press word.
        let plain = ListenRig()
        plain.start(F.template([F.listen("p", seconds: 1, ready: 2)]))
        plain.advance(600)
        plain.current = F.report(F.button2)
        plain.advance(100)
        XCTAssertEqual(plain.phase, .ready, "the countdown is not cut short")
        plain.advance(1500)
        XCTAssertEqual(plain.phase, .window)
        plain.advance(1200)
        let a = try XCTUnwrap(plain.attempt(0))
        XCTAssertNil(a.earlyPress)
        XCTAssertFalse(a.metrics.detail.contains(DevRecorder.earlyPressText))
        // A hands-still step learns from its Go whatever is pressed before it.
        let still = ListenRig()
        still.start(F.template([F.listen("s", seconds: 1, learn: true, ready: 2)]))
        still.advance(600)
        still.current = F.report(F.button2)
        still.advance(100)
        XCTAssertEqual(still.phase, .ready)
        still.advance(1500)
        XCTAssertEqual(still.phase, .window)
        still.advance(1200)
        XCTAssertNil(still.attempt(0)?.earlyPress)
    }

    func testAPressAfterGoStillOpensTheWindowWithoutTheEarlyWord() throws {
        let rig = ListenRig()
        rig.start(F.template([F.listen("p", seconds: 1, noPress: 5, ready: 1)]))
        rig.advance(1300)
        XCTAssertEqual(rig.phase, .ready)
        rig.current = F.report(F.button2)
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window)
        rig.advance(1200)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertNil(a.earlyPress)
        XCTAssertFalse(a.metrics.detail.contains(DevRecorder.earlyPressText))
    }

    func testThePressNeedsTheReceiversReportsToFlow() throws {
        let rig = ListenRig()
        rig.start(F.template([F.listen("p", seconds: 1, noPress: 5, ready: 2)]))
        rig.advance(300)
        rig.current = F.report(F.button2)
        rig.streaming = false
        rig.advance(600)
        XCTAssertEqual(rig.phase, .ready, "no reports, no press")
    }

    // MARK: XInput layout

    private func xinput(_ edit: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 20)
        b[1] = 0x14
        edit(&b)
        return b
    }

    private func xinputRig(_ steps: [DevStep]) -> ListenRig {
        let rig = ListenRig()
        rig.src = 1000
        rig.id = 0
        rig.current = xinput()
        rig.start(F.template(steps), attach: false)
        rig.attach(F.interface(src: 1000, descriptor: HIDReportDescriptor.xinput(packetSize: 20), name: "XInput"))
        return rig
    }

    func testAnEarlyAOnTheXInputInterfaceCountsAndItsReleaseIsKept() throws {
        let rig = xinputRig([F.listen("cross", seconds: 1, noPress: 5, ready: 2)])
        rig.advance(500)
        rig.current = xinput { $0[3] |= 0x10 }
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window)
        XCTAssertTrue(rig.liveListen?.whatMoved.contains("A") == true, rig.liveListen?.whatMoved ?? "")
        rig.advance(300)
        rig.current = xinput()
        rig.advance(1200)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.earlyPress, true)
        guard case .recorded(let text) = a.verdict else { return XCTFail() }
        XCTAssertTrue(text.hasPrefix("1 press, "), text)
        let reports = try XCTUnwrap(a.deviceReports)
        XCTAssertTrue(reports.contains { $0.t == 0 && $0.hex == hex(xinput { $0[3] |= 0x10 }) })
        XCTAssertTrue(reports.contains { $0.t > 0 && $0.hex == hex(xinput()) }, "the A off is kept")
    }

    func testAHeldOverAOnTheXInputInterfaceNeverCounts() throws {
        let rig = xinputRig([F.listen("cross", seconds: 1, noPress: 5, ready: 3)])
        rig.current = xinput { $0[3] |= 0x10 }
        rig.advance(400)
        rig.current = xinput { $0[3] |= 0x30 }       // B goes down on top of the held A
        rig.advance(400)
        XCTAssertEqual(rig.phase, .ready)
    }

    // MARK: The noise mask

    func testAHandsStillStepRunAgainRelearnsAndALaterPressOfAButtonItTouchedFirstIsSeen() throws {
        let rig = xinputRig([F.listen("still", seconds: 1, learn: true), F.listen("cross", seconds: 1, noPress: 3)])
        rig.advance(100)
        XCTAssertEqual(rig.phase, .window)
        // A hand touches A during the first attempt.
        rig.current = xinput { $0[3] |= 0x10 }
        rig.advance(100)
        rig.current = xinput()
        rig.advance(1100)
        XCTAssertEqual(rig.core.state, .step(index: 1, phase: .ready))
        // Back to the hands-still step and run it again with nobody touching.
        rig.send(.back)
        rig.advance(100)
        XCTAssertEqual(rig.core.state, .step(index: 0, phase: .window))
        rig.advance(1200)
        XCTAssertEqual(rig.core.state, .step(index: 1, phase: .ready))
        rig.current = xinput { $0[3] |= 0x10 }
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window, "A is not noise any more")
    }
}

// MARK: - Trigger axes

final class DevListenTriggerTests: XCTestCase {
    private typealias F = ListenFixtures

    private func xinput(lt: UInt8 = 0, rt: UInt8 = 0) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 20)
        b[1] = 0x14; b[4] = lt; b[5] = rt
        return b
    }

    private func xinputRig(_ steps: [DevStep]) -> ListenRig {
        let rig = ListenRig()
        rig.src = 1000; rig.id = 0
        rig.current = xinput()
        rig.start(F.template(steps), attach: false)
        rig.attach(F.interface(src: 1000, descriptor: HIDReportDescriptor.xinput(packetSize: 20), name: "XInput"))
        return rig
    }

    func testAnXInputLTPullPastHalfOpensTheWindowAndItsReleaseIsKept() throws {
        let rig = xinputRig([F.listen("l2", seconds: 1, noPress: 5, ready: 1)])
        rig.advance(1300)
        XCTAssertEqual(rig.phase, .ready)
        rig.current = xinput(lt: 255)
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window)
        rig.advance(300)
        XCTAssertEqual(rig.liveListen?.whatMoved.contains("LT pulled past half"), true, rig.liveListen?.whatMoved ?? "")
        XCTAssertTrue(rig.liveListen?.seen.contains { $0.hasPrefix("LT pulled past half: went on 1 time") } == true, "\(rig.liveListen?.seen ?? [])")
        rig.current = xinput(lt: 10)
        rig.advance(1200)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertNil(a.earlyPress)
        guard case .recorded(let text) = a.verdict else { return XCTFail() }
        XCTAssertTrue(text.hasPrefix("1 press, "), text)
        let reports = try XCTUnwrap(a.deviceReports)
        XCTAssertTrue(reports.contains { $0.t == 0 && $0.hex == DevRawReport.hex(xinput(lt: 255)) })
        XCTAssertTrue(reports.contains { $0.t > 0 && $0.hex == DevRawReport.hex(xinput(lt: 10)) }, "the release is kept")
    }

    func testAnEarlyRTPullDuringTheCountdownCounts() throws {
        let rig = xinputRig([F.listen("r2", seconds: 1, noPress: 5, ready: 2)])
        rig.advance(400)
        rig.current = xinput(rt: 200)
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window)
        rig.advance(1300)
        XCTAssertEqual(rig.attempt(0)?.earlyPress, true)
    }

    func testASmallPullDoesNotCountAndTheReleaseNeedsToFallUnderAQuarter() throws {
        let rig = xinputRig([F.listen("l2", seconds: 1, noPress: 3, ready: 0.5)])
        rig.advance(200)
        rig.current = xinput(lt: 100)
        rig.advance(700)
        XCTAssertEqual(rig.phase, .ready, "a pull under half is no press")
        rig.current = xinput(lt: 200)
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window)
        rig.current = xinput(lt: 100)        // back under the press point but over a quarter: still down
        rig.advance(100)
        rig.current = xinput(lt: 200)
        rig.advance(100)
        rig.current = xinput(lt: 20)
        rig.advance(1100)
        let a = try XCTUnwrap(rig.attempt(0))
        guard case .recorded(let text) = a.verdict else { return XCTFail() }
        XCTAssertTrue(text.hasPrefix("1 press, "), text)
    }

    func testATriggerHeldOverFromTheStepBeforeNeverCountsAsEarly() throws {
        let rig = xinputRig([F.listen("l2", seconds: 1, noPress: 3, ready: 3)])
        rig.advance(300)
        rig.current = xinput(lt: 255)
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window)       // a first pull at rest is the press
        let held = xinputRig([F.listen("a", seconds: 1, noPress: 3, ready: 3)])
        held.current = xinput(lt: 255)
        held.advance(400)
        held.current = xinput(lt: 255, rt: 255)  // the held LT never was seen at rest here, so RT does not count early either
        held.advance(300)
        XCTAssertEqual(held.phase, .ready)
    }

    func testAnAxisThatRestsAtHalfIsAStickAndNeverAPress() throws {
        let rig = xinputRig([F.listen("s", seconds: 1, noPress: 2, ready: 0.5), F.ask("after")])
        rig.current = xinput(lt: 128)
        rig.advance(300)
        rig.current = xinput(lt: 255)
        rig.advance(2500)
        XCTAssertEqual(rig.core.state, .step(index: 1, phase: .ask))
        XCTAssertEqual(rig.attempt(0)?.verdict, .recorded("No press seen in 2 s"))
    }

    /// A DualSense-style pad's right stick is Z/Rz, usages that can be triggers. Swept to the top, to the bottom and back to the middle it
    /// must stay a stick: before this, the sweep to the bottom made it a "trigger" and its rest at half then counted as "pulled past half".
    func testAStickSweptToBothEndsAndBackStaysAStick() throws {
        let rig = xinputRig([F.listen("s", seconds: 1, noPress: 2, ready: 0.5), F.ask("after")])
        rig.current = xinput(lt: 128)
        rig.advance(300)
        for v: UInt8 in [255, 0, 128, 200, 60, 128] {
            rig.current = xinput(lt: v)
            rig.advance(200)
        }
        rig.advance(2500)
        XCTAssertEqual(rig.core.state, .step(index: 1, phase: .ask))
        XCTAssertEqual(rig.attempt(0)?.verdict, .recorded("No press seen in 2 s"))
    }

    // HID descriptors: report id 1, Rx (0x33) as an 8-bit trigger, one Button, and a stick pair that rests at half.

    private static let hidTrigger: HIDReportDescriptor = {
        let bytes: [UInt8] = [
            0x05, 0x01, 0x09, 0x05, 0xA1, 0x01, 0x85, 0x01,
            0x09, 0x30, 0x09, 0x31, 0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x02, 0x81, 0x02,   // X, Y (bytes 1-2)
            0x09, 0x33, 0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x01, 0x81, 0x02,               // Rx (byte 3)
            0x05, 0x09, 0x19, 0x01, 0x29, 0x08, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02, // buttons (byte 4)
            0xC0]
        return HIDReportDescriptor.parse(bytes)
    }()

    private func hid(rx: UInt8 = 0, buttons: UInt8 = 0) -> [UInt8] { [0x01, 0x80, 0x80, rx, buttons] }

    private func hidRig() -> ListenRig {
        let rig = ListenRig()
        rig.src = 0; rig.id = 1
        rig.current = hid()
        rig.start(F.template([F.listen("l2", seconds: 1, noPress: 3, ready: 0.5)]), attach: false)
        rig.attach(F.interface(src: 0, descriptor: Self.hidTrigger))
        return rig
    }

    func testAnHIDRxTriggerPullOpensTheWindowAndASmallPullDoesNot() throws {
        let small = hidRig()
        small.current = hid(rx: 90)
        small.advance(900)
        XCTAssertEqual(small.phase, .ready)
        let rig = hidRig()
        rig.advance(800)
        rig.current = hid(rx: 250)
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window)
        rig.advance(300)
        XCTAssertEqual(rig.liveListen?.whatMoved.contains("Rx pulled past half"), true, rig.liveListen?.whatMoved ?? "")
    }

    func testATriggerWithItsOwnDigitalBitCountsOnceNotTwice() throws {
        let rig = hidRig()
        rig.advance(800)
        rig.current = hid(rx: 20, buttons: 0x01)       // the digital bit first, as a PlayStation report does
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window)
        rig.current = hid(rx: 255, buttons: 0x01)
        rig.advance(100)
        rig.current = hid(rx: 0, buttons: 0)
        rig.advance(1200)
        let a = try XCTUnwrap(rig.attempt(0))
        guard case .recorded(let text) = a.verdict else { return XCTFail() }
        XCTAssertTrue(text.hasPrefix("1 press, "), text)
    }
}

// MARK: - A key list

/// A listen step on the keyboard interface of the Omega receiver in the PC position (keys sent as a list of usages): a key down is a
/// press, as a button is.
final class DevListenKeyListTests: XCTestCase {
    private typealias F = ListenFixtures

    private func keys(_ slots: [UInt8] = []) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 17)
        b[0] = 1
        for (i, v) in slots.enumerated() { b[2 + i] = v }
        return b
    }

    private func rig(_ steps: [DevStep]) -> ListenRig {
        let rig = ListenRig()
        rig.src = 2
        rig.id = 1
        rig.current = keys()
        rig.start(F.template(steps), attach: false)
        rig.attach(F.interface(src: 2, product: F.otherProductId, descriptor: F.descriptor("scuf-omega/captures/desc_pc_if1_keyboard.hex"),
                               name: "Keyboard", usagePage: 0x01, usage: 0x06))
        return rig
    }

    func testKey1AfterGoOpensTheWindowAndIsNamed() throws {
        let rig = rig([F.listen("g1", seconds: 1, noPress: 5, ready: 1)])
        rig.advance(1300)
        XCTAssertEqual(rig.phase, .ready)
        rig.current = keys([0x1E])
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window)
        rig.advance(300)
        XCTAssertEqual(rig.liveListen?.whatMoved.hasPrefix("key list bytes 2–16 (key 1) off → on"), true, rig.liveListen?.whatMoved ?? "")
        rig.current = keys()
        rig.advance(1200)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertNil(a.earlyPress)
        guard case .recorded(let text) = a.verdict else { return XCTFail("not recorded") }
        XCTAssertTrue(text.hasPrefix("1 press, "), text)
        XCTAssertEqual(a.deviceSummary?.isEmpty, false)
        XCTAssertFalse(DevRunCore.noPressRecorded(rig.core.results[0][0], kind: .listen))
    }

    func testAKeyDuringTheCountdownAfterRestCountsAndTheRecordNamesIt() throws {
        let rig = rig([F.listen("g1", seconds: 1, noPress: 5, ready: 2)])
        rig.advance(600)
        XCTAssertEqual(rig.phase, .ready)
        rig.current = keys([0x1E])
        rig.advance(8)
        XCTAssertEqual(rig.phase, .window, "the key opens the window although Go had not been said")
        rig.advance(300)
        rig.current = keys()
        rig.advance(1200)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.earlyPress, true)
        guard case .recorded(let text) = a.verdict else { return XCTFail("not recorded") }
        XCTAssertTrue(text.hasPrefix("1 press, "), text)
        let reports = try XCTUnwrap(a.deviceReports)
        XCTAssertTrue(reports.contains { $0.t == 0 && $0.hex == DevRawReport.hex(keys([0x1E])) }, "the key down report is time zero")
        XCTAssertTrue(reports.contains { $0.t > 0 && $0.hex == DevRawReport.hex(keys()) }, "and the release is kept")
    }

    func testTheRecordsPressedNamesKey1AndKeysSwappingSlotsAreNoPress() throws {
        var r = DevListenRun()
        r.apply(.attached(F.interface(src: 2, product: F.otherProductId, descriptor: F.descriptor("scuf-omega/captures/desc_pc_if1_keyboard.hex"),
                                       name: "Keyboard", usagePage: 0x01, usage: 0x06)), tNs: 0)
        r.beginStep(learning: false)
        let ms: UInt64 = 1_000_000
        r.report(src: 2, id: 1, bytes: keys(), tNs: 4 * ms)
        let down = r.report(src: 2, id: 1, bytes: keys([0x1E]), tNs: 8 * ms)
        XCTAssertEqual(down.presses.map(\.name), ["key 1"])
        XCTAssertFalse(down.motion, "the key bytes are press bytes, not moving bytes")
        XCTAssertTrue(r.pressHeld)
        r.report(src: 2, id: 1, bytes: keys([0x1E, 0x1F]), tNs: 12 * ms)
        let moved = r.report(src: 2, id: 1, bytes: keys([0x1F, 0x1E]), tNs: 16 * ms)
        XCTAssertEqual(moved.presses, [], "the same keys in other slots")
        r.report(src: 2, id: 1, bytes: keys(), tNs: 20 * ms)
        XCTAssertFalse(r.pressHeld)
        let rec = r.endStep(base: 4 * ms, endNs: 24 * ms)
        XCTAssertEqual(rec.pressed.map(\.name), ["key 1", "key 2"])
        XCTAssertEqual(rec.pressed[0].down, 1)
        XCTAssertEqual(rec.pressed[0].up, 1)
        XCTAssertEqual(rec.presses, 2)
        XCTAssertTrue(rec.movingBytes.isEmpty, "\(rec.movingBytes)")
    }

    func testAKeyHeldOverFromTheStepBeforeNeverCounts() throws {
        let rig = rig([F.listen("g1", seconds: 1, noPress: 2, ready: 1), F.ask("after")])
        rig.current = keys([0x1E])
        rig.advance(900)
        rig.current = keys([0x1E, 0x1F])
        rig.advance(300)
        XCTAssertEqual(rig.phase, .ready, "no rest was seen in this step")
    }
}
