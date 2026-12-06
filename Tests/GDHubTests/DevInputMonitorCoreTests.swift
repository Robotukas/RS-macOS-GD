import XCTest
@testable import GDHub

/// The Developer input monitor's pure core (`DevInputMonitorCore`): names, lighting, held signals, the raw line, the log and its cap, learnt noise,
/// pause and clear, triggers and the Mac's volume. The reports are synthetic, built for the real report descriptors of the repository's
/// captures and the published Xbox-protocol layout; the description is the bundled one (its ids are test data here). Nothing is read from a device.
final class DevInputMonitorCoreTests: XCTestCase {
    private typealias F = ListenFixtures
    private let t0: UInt64 = 10_000_000_000

    /// A kernel time `ms` milliseconds after the first interface attached.
    private func at(_ ms: Double) -> UInt64 { t0 + UInt64(ms * 1_000_000) }

    static let omega = DeviceRegistry.listed[0]

    private func profile() throws -> DevInputMonitorProfile {
        try XCTUnwrap(DevInputMonitorProfile(description: Self.omega, layout: ControlLayout.loadBundled(forDevice: Self.omega.id)))
    }

    /// The PlayStation-position game pad (linked), the vendor channel, the PC-position Xbox-protocol interface and keys.
    private func pad(src: Int = 0, product: Int = 0x3a29) -> DevDeviceInterface { F.interface(src: src, product: product) }
    private func xinput(src: Int = 1000, product: Int = 0x3a2a) -> DevDeviceInterface { F.xinputInterface(src: src, product: product, packet: 32) }
    private func vendor(src: Int = 1) -> DevDeviceInterface {
        F.interface(src: src, descriptor: F.vendorChannel, usagePage: 0xff42, usage: 1)
    }
    private func keys(src: Int = 2) -> DevDeviceInterface {
        DevDeviceInterface(src: src, vendorId: F.vendorId, productId: 0x3a2a, productString: F.productName, primaryUsagePage: 1, primaryUsage: 6,
                           usagePairs: [DevUsagePair(usagePage: 1, usage: 6), DevUsagePair(usagePage: 0x0c, usage: 1)],
                           maxInputReportSize: 64, descriptor: F.descriptor("scuf-omega/captures/desc_pc_if1_keyboard.hex"))
    }

    /// A core with the interfaces attached at `t0` and one report of each at rest after the first second, so that nothing is learnt as noise
    /// any more and every stream has a report to compare with.
    private func ready(_ interfaces: DevDeviceInterface...) throws -> DevInputMonitorCore {
        var c = DevInputMonitorCore(profile: try profile())
        for i in interfaces { c.interface(.attached(i), tNs: t0) }
        for i in interfaces {
            if i.usbRead != nil { c.report(src: i.src, id: 0, bytes: F.xinputPacket(), tNs: at(1500)) }
            else if i.primaryUsagePage == 1, i.primaryUsage == 5 { c.report(src: i.src, id: 1, bytes: F.idle, tNs: at(1500)) }
            else if i.primaryUsage == 6 { c.report(src: i.src, id: 3, bytes: [3, 0], tNs: at(1500)) }
        }
        return c
    }

    // MARK: Names and lighting

    func testPlayStationButton2NamesItsControlAndItsCopiesAndLightsThem() throws {
        var c = try ready(pad())
        c.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: at(1504))
        var s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.log.first?.text, "Button 2 = ✕ down · or Paddle outer left, by the controller's own profile")
        XCTAssertEqual(s.log.first?.place, "byte 8 bit 5")
        XCTAssertEqual(s.log.first?.source, "pad")
        XCTAssertEqual(s.lit, ["a": .pressed, "paddle_outer_left": .same])
        XCTAssertEqual(s.held.map(\.text), ["Button 2 = ✕"])
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(1508))
        s = c.snapshot(nowNs: at(1512))
        XCTAssertEqual(s.log.first?.text, "Button 2 = ✕ up", "a release names the control and does not repeat the copies")
        XCTAssertEqual(s.log.count, 2)
        XCTAssertTrue(s.lit.isEmpty, "up clears both the filled control and the dashed one")
        XCTAssertTrue(s.held.isEmpty)
    }

    func testXInputADownNamesItsControlAndItsCopyAndUpClearsThem() throws {
        var c = try ready(xinput())
        c.report(src: 1000, id: 0, bytes: F.xinputPacket(buttons: 0x1000), tNs: at(1502))
        var s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.log.first?.text, "A = ✕ down · or Paddle outer left or Side button left, by the controller's own profile")
        XCTAssertEqual(s.log.first?.place, "byte 3 bit 4")
        XCTAssertEqual(s.log.first?.source, "XInput")
        XCTAssertEqual(s.lit, ["a": .pressed, "paddle_outer_left": .same, "sax_left": .same])
        XCTAssertEqual(s.held.map(\.text), ["A = ✕"])
        c.report(src: 1000, id: 0, bytes: F.xinputPacket(), tNs: at(1506))
        s = c.snapshot(nowNs: at(1512))
        XCTAssertEqual(s.log.first?.text, "A = ✕ up")
        XCTAssertTrue(s.lit.isEmpty)
        XCTAssertTrue(s.held.isEmpty)
    }

    func testTheHatLightsTheDirectionAndADiagonalLightsBothAndLeavingReleasesTheOldOne() throws {
        var c = try ready(pad())
        func hat(_ n: UInt8) -> [UInt8] { F.report { $0[8] = ($0[8] & 0xf0) | n } }
        c.report(src: 0, id: 1, bytes: hat(0), tNs: at(1502))
        var s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.log.first?.text, "Hat 0 (N) = D-pad up down")
        XCTAssertEqual(s.lit, ["dpad_up": .pressed])
        c.report(src: 0, id: 1, bytes: hat(1), tNs: at(1504))
        s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.lit, ["dpad_up": .pressed, "dpad_right": .pressed], "north-east lights both")
        XCTAssertEqual(s.held.map(\.text), ["Hat 0 (NE) = D-pad up, D-pad right"], "north was let go")
        XCTAssertTrue(s.log.map(\.text).contains("Hat 0 (N) = D-pad up up"))
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(1506))
        s = c.snapshot(nowNs: at(1512))
        XCTAssertTrue(s.lit.isEmpty)
        XCTAssertTrue(s.held.isEmpty)
    }

    func testButton14LightsBothTouchpadZonesDashedAndNothingFilled() throws {
        var c = try ready(pad())
        c.report(src: 0, id: 1, bytes: F.report { $0[10] |= 0x02 }, tNs: at(1502))
        let s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.lit, ["touchpad_left": .same, "touchpad_right": .same])
        XCTAssertFalse(s.lit.values.contains(.pressed))
        XCTAssertEqual(s.log.first?.text, "Button 14 down · Touchpad left, Touchpad right send the same")
        XCTAssertEqual(s.held.map(\.text), ["Button 14"])
    }

    func testConsumer0xeaIsG2AndTheKeysInterfaceHasItsOwnChip() throws {
        var c = try ready(keys())
        c.report(src: 2, id: 3, bytes: [3, 0x02], tNs: at(1502))
        let s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.log.first?.text, "consumer 0xea = G2 down")
        XCTAssertEqual(s.log.first?.source, "keys")
        XCTAssertEqual(s.lit, ["g2": .pressed])
        XCTAssertEqual(s.sources.map(\.title), ["Keys and volume"])
        c.report(src: 2, id: 3, bytes: [3, 0x01], tNs: at(1504))
        XCTAssertTrue(c.snapshot(nowNs: at(1510)).log.map(\.text).contains("consumer 0xe9 = G4 down"))
    }

    /// A keyboard report of the PC-position keys interface: id 1, the modifier byte, fifteen key slots.
    private func keyReport(_ slots: [UInt8] = []) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 17)
        b[0] = 1
        for (i, v) in slots.enumerated() { b[2 + i] = v }
        return b
    }

    func testKey1IsG1AndKeypad3IsG3AndAKeyThatMovesSlotsSaysNothing() throws {
        var c = try ready(keys())
        c.report(src: 2, id: 1, bytes: keyReport(), tNs: at(1501))
        c.report(src: 2, id: 1, bytes: keyReport([0x1E]), tNs: at(1502))
        var s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.log.first?.text, "key 1 = G1 down")
        XCTAssertEqual(s.log.first?.place, "bytes 2–16")
        XCTAssertEqual(s.log.first?.source, "keys")
        XCTAssertEqual(s.lit, ["g1": .pressed])
        XCTAssertEqual(s.held.map(\.text), ["key 1 = G1"])
        c.report(src: 2, id: 1, bytes: keyReport([0x20, 0x1E]), tNs: at(1504))
        s = c.snapshot(nowNs: at(1512))
        XCTAssertEqual(s.log.first?.text, "key 3 = G3 down")
        XCTAssertEqual(s.lit, ["g1": .pressed, "g3": .pressed])
        c.report(src: 2, id: 1, bytes: keyReport([0x1E, 0x20]), tNs: at(1506))
        XCTAssertEqual(c.snapshot(nowNs: at(1514)).log.count, 2, "the same two keys in the other slots")
        c.report(src: 2, id: 1, bytes: keyReport(), tNs: at(1508))
        s = c.snapshot(nowNs: at(1516))
        XCTAssertTrue(s.log.map(\.text).contains("key 1 = G1 up"))
        XCTAssertTrue(s.log.map(\.text).contains("key 3 = G3 up"))
        XCTAssertTrue(s.lit.isEmpty)
        XCTAssertTrue(s.held.isEmpty)
    }

    func testASignalWithNoRowIsLoggedAndHeldButNothingIsLit() throws {
        var c = try ready(xinput())
        c.report(src: 1000, id: 0, bytes: F.xinputPacket { $0[14] |= 0x01 }, tNs: at(1502))
        let s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.log.first?.text, "extra byte 14 bit 0 down")
        XCTAssertEqual(s.held.map(\.text), ["extra byte 14 bit 0"])
        XCTAssertTrue(s.lit.isEmpty)
    }

    func testTheRoleOfTheInterfaceChoosesTheTable() throws {
        // The same Button 2 on the receiver in the PC position's game pad descriptor would be another table: the role comes from the product.
        var c = try ready(pad(product: 0x3a27))
        c.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: at(1504))
        XCTAssertEqual(c.snapshot(nowNs: at(1510)).log.first?.text, "Button 2 = ✕ down · or Paddle outer left, by the controller's own profile",
                       "the controller on a cable in the PlayStation position is read like the linked receiver")
        var d = try ready(pad(product: 0x3a2a))
        d.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: at(1504))
        XCTAssertEqual(d.snapshot(nowNs: at(1510)).log.first?.text, "Button 2 down", "a PC-position table has no Button 2")
    }

    // MARK: Noise, pause, clear, cap

    func testWhatMovedByItselfInTheFirstSecondStaysOutOfTheLog() throws {
        var c = DevInputMonitorCore(profile: try profile())
        c.interface(.attached(pad()), tNs: t0)
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(10))
        c.report(src: 0, id: 1, bytes: F.report { $0[8] |= 0x40 }, tNs: at(100))     // Button 3 flickers
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(200))
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(1500))
        XCTAssertTrue(c.snapshot(nowNs: at(1500)).log.isEmpty, "nothing was pressed: a flicker in the first second is noise")
        c.report(src: 0, id: 1, bytes: F.report { $0[8] |= 0x40 }, tNs: at(1510))
        XCTAssertTrue(c.snapshot(nowNs: at(1510)).log.isEmpty, "the learnt bit stays out of the log")
        XCTAssertTrue(c.snapshot(nowNs: at(1510)).held.isEmpty)
        c.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: at(1520))
        XCTAssertEqual(c.snapshot(nowNs: at(1530)).log.map(\.text), ["Button 2 = ✕ down · or Paddle outer left, by the controller's own profile"])
    }

    func testPauseFreezesTheLogButNotHeldNowAndClearEmptiesTheLog() throws {
        var c = try ready(pad())
        c.setPaused(true)
        c.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: at(1504))
        var s = c.snapshot(nowNs: at(1510))
        XCTAssertTrue(s.paused)
        XCTAssertTrue(s.log.isEmpty, "paused: no line")
        XCTAssertEqual(s.held.map(\.text), ["Button 2 = ✕"], "held now goes on")
        XCTAssertEqual(s.lit["a"], .pressed)
        c.setPaused(false)
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(1520))
        s = c.snapshot(nowNs: at(1530))
        XCTAssertFalse(s.paused)
        XCTAssertEqual(s.log.map(\.text), ["Button 2 = ✕ up"])
        c.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: at(1540))
        c.clearLog()
        s = c.snapshot(nowNs: at(1550))
        XCTAssertTrue(s.log.isEmpty)
        XCTAssertEqual(s.held.map(\.text), ["Button 2 = ✕"], "clear does not let go of anything")
    }

    func testTheLogKeepsTheNewest500Lines() throws {
        var c = try ready(pad())
        for i in 0..<300 {
            c.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: at(1600 + Double(i) * 10))
            c.report(src: 0, id: 1, bytes: F.idle, tNs: at(1605 + Double(i) * 10))
        }
        XCTAssertEqual(DevInputMonitorCore.capacity, 500)
        XCTAssertEqual(c.logCount, 500)
        let s = c.snapshot(nowNs: at(6000))
        XCTAssertEqual(s.log.count, 500)
        XCTAssertEqual(s.log.first?.id, 599, "newest first")
        XCTAssertEqual(s.log.last?.id, 100, "the oldest 100 are gone")
        XCTAssertEqual(s.log.first?.text, "Button 2 = ✕ up")
    }

    // MARK: Triggers

    func testAnAnalogTriggerPastHalfIsHeldWithItsPercentAndLetGoUnderAQuarter() throws {
        var c = try ready(pad())
        c.report(src: 0, id: 1, bytes: F.report { $0[5] = 0xff }, tNs: at(1502))
        var s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.log.first?.text, "Rx = L2 pulled past half")
        XCTAssertEqual(s.log.first?.place, "byte 5")
        XCTAssertEqual(s.held.map(\.text), ["Rx = L2 100%"])
        XCTAssertEqual(s.lit, ["lt": .pressed])
        c.report(src: 0, id: 1, bytes: F.report { $0[5] = 0xc0 }, tNs: at(1504))
        XCTAssertEqual(c.snapshot(nowNs: at(1510)).held.map(\.text), ["Rx = L2 75%"], "the percent follows the pull")
        c.report(src: 0, id: 1, bytes: F.report { $0[5] = 0x20 }, tNs: at(1506))
        s = c.snapshot(nowNs: at(1512))
        XCTAssertEqual(s.log.first?.text, "Rx = L2 let go")
        XCTAssertTrue(s.held.isEmpty)
        XCTAssertTrue(s.lit.isEmpty)
    }

    func testTheXInputTriggerIsHeldByItsWord() throws {
        var c = try ready(xinput())
        c.report(src: 1000, id: 0, bytes: F.xinputPacket(rt: 255), tNs: at(1502))
        let s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.log.first?.text, "RT = R2 pulled past half")
        XCTAssertEqual(s.held.map(\.text), ["RT = R2 100%"])
        XCTAssertEqual(s.lit, ["rt": .pressed])
    }

    func testATriggerThatHasItsOwnBitIsOnePressNotTwo() throws {
        var c = try ready(pad())
        c.report(src: 0, id: 1, bytes: F.report { $0[9] |= 0x04; $0[5] = 0xff }, tNs: at(1502))
        let s = c.snapshot(nowNs: at(1510))
        XCTAssertEqual(s.log.map(\.text), ["Button 7 = L2 down"])
        XCTAssertEqual(s.held.map(\.text), ["Button 7 = L2"])
    }

    // MARK: The Mac's volume

    func testTheDefaultOutputsVolumeChangeIsALogLineAndTheSoundChipShowsIt() throws {
        var c = try ready(pad())
        let block = DevAudioDeviceBlock(index: 0, name: "Speakers", roles: ["default output"], inputChannels: 0, outputChannels: 2,
                                        atStart: [DevAudioReading(scope: .output, property: .volume, channel: 0, value: 0.5),
                                                  DevAudioReading(scope: .output, property: .volume, channel: 1, value: 0.5)])
        c.audio(devices: [block])
        XCTAssertEqual(c.snapshot(nowNs: at(1600)).sources.last?.title, "Sound")
        XCTAssertEqual(c.snapshot(nowNs: at(1600)).sources.last?.rate, "50%")
        c.audio(change: DevAudioEvent(device: "Speakers", scope: .output, property: .volume, channel: 1, value: 0.44, from: 0.5), tNs: at(1700))
        c.audio(change: DevAudioEvent(device: "Elsewhere", scope: .output, property: .volume, channel: 0, value: 0.1, from: 0.2), tNs: at(1701))
        c.audio(change: DevAudioEvent(device: "Speakers", scope: .output, property: .mute, channel: 0, value: 1, from: 0), tNs: at(1702))
        XCTAssertTrue(c.snapshot(nowNs: at(1710)).log.isEmpty, "a channel of the main volume, another device and a mute are not Mac volume changes")
        c.audio(change: DevAudioEvent(device: "Speakers", scope: .output, property: .volume, channel: 0, value: 0.44, from: 0.5), tNs: at(1720))
        let s = c.snapshot(nowNs: at(1730))
        XCTAssertEqual(s.log.first?.text, "Mac volume 50% → 44%")
        XCTAssertEqual(s.log.first?.source, "sound")
        XCTAssertEqual(s.log.first?.place, "CoreAudio")
        XCTAssertEqual(s.sources.last?.rate, "44%")
        XCTAssertEqual(s.sources.last?.flashing, true)
        XCTAssertEqual(c.snapshot(nowNs: at(2500)).sources.last?.flashing, false)
    }

    // MARK: The raw line

    func testTheRawLineShowsTheFirst16BytesWhichChangedAndWhichMoveByThemselves() throws {
        var c = DevInputMonitorCore(profile: try profile())
        c.interface(.attached(pad()), tNs: t0)
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(10))
        c.report(src: 0, id: 1, bytes: F.report { $0[12] = 5 }, tNs: at(100))        // byte 12 moves by itself
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(200))
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(1500))
        c.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: at(1504))
        var raw = try XCTUnwrap(c.snapshot(nowNs: at(1510)).raw)
        XCTAssertEqual(raw.label, "report 01")
        XCTAssertEqual(raw.bytes.count, 16)
        XCTAssertEqual(raw.more, 48)
        XCTAssertEqual(raw.bytes[8], F.report(F.button2)[8])
        XCTAssertEqual(raw.changed.enumerated().filter { $0.element }.map(\.offset), [8])
        XCTAssertEqual(raw.still.enumerated().filter { $0.element }.map(\.offset), [12])
        // A change far out in a long report is shown too (the line grows to it).
        c.report(src: 0, id: 1, bytes: F.report { $0[8] |= 0x20; $0[20] = 9 }, tNs: at(1508))
        raw = try XCTUnwrap(c.snapshot(nowNs: at(1510)).raw)
        XCTAssertEqual(raw.bytes.count, 21)
        XCTAssertTrue(raw.changed[20])
        XCTAssertEqual(raw.more, 43)
    }

    /// Seen on the owner's Mac (23:04): the PC-position receiver's report 2 changes bytes 11–12 by itself ~900 times a second, and it kept
    /// taking the raw line over, with byte 11 marked as a change. A stream whose only changes are learnt noise never takes the line, and a
    /// noise byte is never marked changed.
    func testAStreamThatOnlyMovesByItselfNeverTakesTheRawLineOver() throws {
        var c = DevInputMonitorCore(profile: try profile())
        c.interface(.attached(pad()), tNs: t0)
        c.interface(.attached(xinput()), tNs: t0)
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(10))
        c.report(src: 0, id: 1, bytes: F.report { $0[12] = 0xFF }, tNs: at(100))     // byte 12 moves by itself: every bit learnt
        c.report(src: 0, id: 1, bytes: F.idle, tNs: at(200))
        c.report(src: 1000, id: 0, bytes: F.xinputPacket(), tNs: at(1500))
        c.report(src: 1000, id: 0, bytes: F.xinputPacket(buttons: 0x1000), tNs: at(1502))
        c.report(src: 0, id: 1, bytes: F.report { $0[12] = 9 }, tNs: at(1503))        // only noise
        c.report(src: 0, id: 1, bytes: F.report { $0[12] = 2 }, tNs: at(1504))
        var raw = try XCTUnwrap(c.snapshot(nowNs: at(1510)).raw)
        XCTAssertEqual(raw.label, "XInput packet", "the pressed button's packet stays on the line")
        XCTAssertTrue(raw.changed[3])
        // A real change on the noisy stream does take the line, and its noise byte is dim, not marked.
        c.report(src: 0, id: 1, bytes: F.report { $0[8] |= 0x20; $0[12] = 7 }, tNs: at(1506))
        raw = try XCTUnwrap(c.snapshot(nowNs: at(1510)).raw)
        XCTAssertEqual(raw.label, "report 01")
        XCTAssertEqual(raw.changed.enumerated().filter { $0.element }.map(\.offset), [8])
        XCTAssertTrue(raw.still[12])
    }

    func testTheRawLineOfAnXInputPacketIsLabelledAPacket() throws {
        var c = try ready(xinput())
        c.report(src: 1000, id: 0, bytes: F.xinputPacket(buttons: 0x1000), tNs: at(1502))
        let raw = try XCTUnwrap(c.snapshot(nowNs: at(1510)).raw)
        XCTAssertEqual(raw.label, "XInput packet")
        XCTAssertTrue(raw.changed[3])
    }

    // MARK: Sources

    func testTheChipsSayWhatEachInterfaceIsHowFastItReportsAndWhenItIsQuiet() throws {
        var c = try ready(pad(), vendor())
        for i in 0..<300 { c.report(src: 0, id: 1, bytes: F.moving(i), tNs: at(1500 + Double(i) * 4)) }
        var s = c.snapshot(nowNs: at(2700))
        XCTAssertEqual(s.sources.map(\.title), ["Game pad", "Vendor channel"])
        XCTAssertEqual(s.sources.map(\.detail), ["HID report 01", "read only"])
        XCTAssertEqual(s.sources.map(\.short), ["pad", "vendor"])
        let perSecond = Int(s.sources[0].rate.dropLast(2)) ?? 0
        XCTAssertTrue(s.sources[0].rate.hasSuffix("/s") && (245...255).contains(perSecond), "250 a second, give or take the ends: \(s.sources[0].rate)")
        XCTAssertEqual(s.sources[1].rate, "quiet")
        XCTAssertFalse(s.sources[0].flashing)
        c.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: at(2710))
        s = c.snapshot(nowNs: at(2800))
        XCTAssertTrue(s.sources[0].flashing, "something changed on it a moment ago")
        XCTAssertFalse(s.sources[1].flashing)
        XCTAssertFalse(c.snapshot(nowNs: at(3400)).sources[0].flashing)
        XCTAssertEqual(c.snapshot(nowNs: at(4500)).sources[0].rate, "quiet", "no report for a while")
    }

    func testAnXInputChipAndTheConnectionWords() throws {
        var c = try ready(xinput())
        var s = c.snapshot(nowNs: at(1600))
        XCTAssertEqual(s.sources.map(\.title), ["Game pad"])
        XCTAssertEqual(s.sources.map(\.detail), ["Xbox protocol (XInput)"])
        XCTAssertEqual(s.connection, "PC position · 1B1C:3A2A")
        c = try ready(pad())
        s = c.snapshot(nowNs: at(1600))
        XCTAssertEqual(s.connection, "PlayStation position · 1B1C:3A29")
    }

    func testAnInterfaceThatGoesAwayTakesItsHeldSignalsAndItsRawLineWithIt() throws {
        var c = try ready(pad())
        c.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: at(1504))
        c.interface(.detached(src: 0), tNs: at(1600))
        let s = c.snapshot(nowNs: at(1610))
        XCTAssertTrue(s.held.isEmpty)
        XCTAssertTrue(s.lit.isEmpty)
        XCTAssertTrue(s.sources.isEmpty)
        XCTAssertNil(s.raw)
        XCTAssertEqual(s.log.count, 1, "the log keeps what was seen")
    }

    func testNotesFromTheTapsAreKeptOnceAndTheNewestThree() throws {
        var c = try ready(pad())
        for n in ["a", "b", "a", "c", "d"] { c.note(n) }
        XCTAssertEqual(c.snapshot(nowNs: at(1600)).notes, ["b", "c", "d"])
    }

    func testTheTimeColumnIsTheWallClockOfTheKernelTime() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let a = DevInputMonitorText.time(5_000_000_000, baseNs: 5_000_000_000, baseDate: base)
        let b = DevInputMonitorText.time(5_000_000_000 + 1_250_000_000, baseNs: 5_000_000_000, baseDate: base)
        XCTAssertEqual(a.count, 12)
        XCTAssertTrue(a.range(of: #"^\d\d:\d\d:\d\d\.\d\d\d$"#, options: .regularExpression) != nil, a)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(b.suffix(3).count, 3)
    }
}
