import XCTest
@testable import GDHub

// Phase K1 of docs/plans/controller-tests-plan.md: the takeover guard on a fake controller. Every operation's bytes, consent,
// the key-table copy, the converging restore from each state, the in-flight file, the triggers (power cycle, launch, the other
// copy), the keep-alive and quiet. A fake clock and a throw-away folder; no hardware, nothing real is touched.

@MainActor
final class ControllerTakeoverTests: ControllerTakeoverTestCase {

    // MARK: consent

    func testWritesAreRefusedUntilTheOwnerSaidYes() async throws {
        await activate()
        let lease = try beginLease(consent: false)
        let copyFirst = await lease.perform(.readKeyTable)
        XCTAssertTrue(copyFirst.isOK, "reads need no consent")
        device.clearLog()
        for op in [ControllerOp.softwareMode, .lights(allColours), .keysToApp(["profile"]), .keysToController(["g2"])] {
            let r = await lease.perform(op)
            XCTAssertEqual(r.status, ControllerOpStatus.noConsent, op.name)
            XCTAssertEqual(r.sent, "")
        }
        XCTAssertEqual(device.frames, [], "nothing was sent")
        XCTAssertFalse(takeover.isChanged)
        XCTAssertFalse(store.exists)
        lease.grantConsent()
        let ok = await lease.perform(.softwareMode)
        XCTAssertTrue(ok.isOK)
        XCTAssertEqual(device.trace, ["set mode 2"])
    }

    func testReadsNeedNoConsent() async throws {
        await activate()
        let lease = try beginLease(consent: false)
        let mode = await lease.perform(.readMode)
        XCTAssertEqual(mode.value, 1)
        let profile = await lease.perform(.readProfile)
        XCTAssertEqual(profile.value, 1)
        let slot = await control.profileSlot
        XCTAssertEqual(slot, 1, "a profile reading of the takeover reaches the app's own value too")
        XCTAssertFalse(takeover.isChanged)
    }

    func testRestoreNeedsNoConsent() async throws {
        await activate()
        let lease = try beginLease(consent: true)
        _ = await lease.perform(.softwareMode)
        let other = try XCTUnwrap(takeover.lease)
        XCTAssertTrue(other === lease)
        // A lease without consent could never have changed anything, but its restore is always allowed.
        let r = await lease.restore()
        XCTAssertTrue(r.ok)
    }

    // MARK: software mode and the in-flight file

    func testSoftwareModeSetsTheModePropertyFromTheDescription() async throws {
        await activate()
        let lease = try beginLease()
        let r = await lease.perform(.softwareMode)
        XCTAssertEqual(r.op, "softwareMode")
        XCTAssertEqual(r.status, 0)
        XCTAssertEqual(r.sent, "09 01 03 00 02 00 00 00")
        XCTAssertEqual(device.frames, [[9, 1, 3, 0, 2]], "the fake shows frames without their zero padding")
        XCTAssertEqual(device.mode, 2)
        XCTAssertTrue(takeover.isChanged)
        XCTAssertTrue(takeover.sleepControlHidden)
        XCTAssertTrue(takeover.showsGiveBack)
    }

    func testInflightFileIsWrittenBeforeTheFirstChangeAndHasTheFields() async throws {
        await activate()
        let lease = try beginLease()
        XCTAssertFalse(store.exists, "a lease that changed nothing leaves no file")
        // The file is there before the controller answers the first changing frame.
        let seenBeforeReply = Flag()
        let original = control.send
        let store = try XCTUnwrap(store)
        control.send = { packet in
            if packet[2] == BragiPacket.cmdSet, store.exists { seenBeforeReply.set() }
            return original?(packet) ?? false
        }
        _ = await lease.perform(.softwareMode)
        XCTAssertTrue(seenBeforeReply.value)
        let file = try XCTUnwrap(store.read())
        XCTAssertEqual(file.pid, ownPid)
        XCTAssertEqual(file.processStart, 1_000)
        XCTAssertTrue(file.softwareMode)
        XCTAssertFalse(file.keyTableWritten)
        XCTAssertEqual(file.opened, [])
        let json = try XCTUnwrap(String(data: Data(contentsOf: store.url), encoding: .utf8))
        for key in ["pid", "processStart", "keyTableCopy", "keyTableWritten", "softwareMode", "opened"] where key != "keyTableCopy" {
            XCTAssertTrue(json.contains("\"\(key)\""), key)
        }
        _ = await lease.restore()
        XCTAssertFalse(store.exists, "deleted after a good read-back")
    }

    func testRefusedSoftwareModeLeavesNothingChanged() async throws {
        await activate()
        device.refuseSoftwareMode = true
        let lease = try beginLease()
        let r = await lease.perform(.softwareMode)
        XCTAssertEqual(r.status, 9)
        XCTAssertFalse(takeover.isChanged)
        XCTAssertFalse(store.exists)
        XCTAssertFalse(takeover.sleepControlHidden)
    }

    // MARK: lights

    func testFirstLightsOpensCloseThenOpenAndKeepsTheHandleOpen() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        device.clearLog()
        var colours = allColours
        colours[3] = LEDColor(r: 1, g: 2, b: 3)
        let r = await lease.perform(.lights(colours))
        XCTAssertEqual(r.status, 0)
        XCTAssertEqual(device.trace, ["close 0", "open 0 1", "write 0"])
        XCTAssertEqual(r.frames.map(\.step), ["close", "open", "write"])
        XCTAssertEqual(r.frames[0].sentHex, "09 05 01 00")
        XCTAssertEqual(r.frames[1].sentHex, "09 0D 00 01")
        XCTAssertTrue(r.frames[2].sentHex.hasPrefix("09 06 00 1B 00 00 00 "))
        XCTAssertEqual(r.frames[0].status, 3, "the close of a handle that was not open is noted, not judged")
        // red of every LED, then green, then blue
        XCTAssertEqual(Array(device.lighting[0..<9]), [255, 255, 255, 1, 255, 255, 255, 255, 255])
        XCTAssertEqual(Array(device.lighting[9..<18]), [1, 1, 1, 2, 1, 1, 1, 1, 1], "a 0 is raised to the description's minimum")
        XCTAssertEqual(Array(device.lighting[18..<27]), [255, 255, 255, 3, 255, 255, 255, 255, 255])
        XCTAssertEqual(try XCTUnwrap(store.read()).opened, [0], "recorded as opened")
        device.clearLog()
        let again = await lease.perform(.lights(allColours))
        XCTAssertEqual(again.status, 0)
        XCTAssertEqual(device.trace, ["write 0"], "the handle stays open: only the write")
    }

    func testLightsNeedTheRightNumberOfColours() async throws {
        await activate()
        let lease = try beginLease()
        let r = await lease.perform(.lights([LEDColor.white]))
        XCTAssertEqual(r.status, ControllerOpStatus.invalid)
        XCTAssertEqual(device.frames, [])
        XCTAssertFalse(takeover.isChanged)
    }

    func testRefusedLightsOpenIsNotRecordedAsOpen() async throws {
        await activate()
        device.refuseHandlesInHardwareMode = true
        let lease = try beginLease()
        let r = await lease.perform(.lights(allColours))
        XCTAssertEqual(r.status, 9, "the refusal is the caller's to judge")
        XCTAssertEqual(device.trace, ["close 0", "open 0 1"])
        XCTAssertFalse(takeover.isChanged)
        XCTAssertFalse(store.exists)
        // after software mode the open is tried again from the start
        _ = await lease.perform(.softwareMode)
        device.clearLog()
        let ok = await lease.perform(.lights(allColours))
        XCTAssertEqual(ok.status, 0)
        XCTAssertEqual(device.trace, ["close 0", "open 0 1", "write 0"])
    }

    // MARK: key table: reading and acceptance

    func testReadKeyTableSequenceAndRawReplies() async throws {
        await activate()
        device.keyTable[30] = 0
        let lease = try beginLease(consent: false)
        let r = await lease.perform(.readKeyTable)
        XCTAssertEqual(device.trace, ["close 1", "open 1 2", "probe 1", "read 1", "close 1"])
        XCTAssertEqual(r.status, 0)
        XCTAssertEqual(r.accepted, true)
        XCTAssertEqual(r.table, device.keyTable)
        XCTAssertEqual(r.raw.count, 2, "the probe's and the read's raw replies")
        XCTAssertTrue(r.raw[1].hasPrefix("01 01 08 00 01 01"), r.raw[1])
        XCTAssertEqual(r.frames.map(\.sentHex), ["09 05 01 01", "09 0D 01 02", "09 09 01", "09 08 01", "09 05 01 01"])
        XCTAssertEqual(r.sent, "09 05 01 01 | 09 0D 01 02 | 09 09 01 | 09 08 01 | 09 05 01 01")
        XCTAssertFalse(takeover.isChanged, "a read changes nothing")
        XCTAssertFalse(store.exists)
    }

    func testReadingIsRejectedUnlessItIsAKeyTable() async throws {
        await activate()
        let lease = try beginLease(consent: false)
        // Only the length and "every byte is 0 or 1" count: no byte has a value of its own that is demanded.
        let bad: [(String, [UInt8])] = [
            ("a byte other than 0 or 1", [1, 1, 1, 2] + [UInt8](repeating: 1, count: 28)),
            ("a byte of 255", [UInt8](repeating: 1, count: 31) + [255]),
        ]
        for (why, payload) in bad {
            device.readOverride = payload
            let r = await lease.perform(.readKeyTable)
            XCTAssertEqual(r.accepted, false, why)
            XCTAssertNil(r.table, why)
            XCTAssertEqual(r.status, 0, "the controller answered; the reading is what was not accepted")
            XCTAssertNotNil(r.note, why)
        }
    }

    func testTheOwnersTableIsAcceptedAsRead() async throws {
        await activate()
        device.keyTable = ownerTable
        XCTAssertEqual(ownerTable.count, 32)
        let lease = try beginLease(consent: false)
        let r = await lease.perform(.readKeyTable)
        XCTAssertEqual(r.accepted, true, r.note ?? "")
        XCTAssertEqual(r.table, ownerTable)
        XCTAssertNil(r.note)
        XCTAssertEqual(lease.keyTableCopy, ownerTable, "byte 0 = 0 is the controller's own value, not a misread")
        XCTAssertEqual(lease.keyTableCopyWasRead, true)
        // Any table of zeros and ones is a table (the bytes of one controller are not another's rule).
        let kt = try XCTUnwrap(HardwareDescription.bundled.keyTable)
        XCTAssertNotNil(ControllerTakeover.acceptKeyTable([UInt8](repeating: 0, count: 32), keyTable: kt).table)
        XCTAssertNotNil(ControllerTakeover.acceptKeyTable([0] + [UInt8](repeating: 1, count: 31), keyTable: kt).table)
    }

    func testAcceptanceRuleOnShortAndPaddedPayloads() throws {
        let kt = try XCTUnwrap(HardwareDescription.bundled.keyTable)
        XCTAssertNil(ControllerTakeover.acceptKeyTable([UInt8](repeating: 1, count: 31), keyTable: kt).table)
        XCTAssertNotNil(ControllerTakeover.acceptKeyTable([UInt8](repeating: 1, count: 60), keyTable: kt).table)
        // the report is zero padded after the table: only the table's own 32 bytes count
        XCTAssertEqual(ControllerTakeover.acceptKeyTable([UInt8](repeating: 1, count: 32) + [0, 0, 7], keyTable: kt).table?.count, 32)
    }

    func testRefusedReadIsTheAnswerAndLeavesNoCopy() async throws {
        await activate()
        device.refuseHandlesInHardwareMode = true
        let lease = try beginLease(consent: false)
        let r = await lease.perform(.readKeyTable)
        XCTAssertEqual(r.status, 9)
        XCTAssertNil(r.table)
        XCTAssertEqual(device.trace, ["close 1", "open 1 2"], "no probe or read after a refused open")
        XCTAssertNil(lease.keyTableCopy, "no reading, no copy, and no default table in its place")
        XCTAssertEqual(lease.keyTableCopyWasRead, false)
    }

    func testTheFirstReadSetsTheCopyAndLaterReadsNeverReplaceIt() async throws {
        await activate()
        let lease = try beginLease(consent: false)
        XCTAssertNil(lease.keyTableCopy)
        device.keyTable[30] = 0
        let first = await lease.perform(.readKeyTable)
        XCTAssertEqual(lease.keyTableCopy, first.table)
        XCTAssertEqual(lease.keyTableCopyWasRead, true)
        let original = device.keyTable
        device.keyTable[27] = 0
        let second = await lease.perform(.readKeyTable)
        XCTAssertEqual(second.table, device.keyTable, "returned")
        XCTAssertEqual(lease.keyTableCopy, original, "but not adopted")
    }

    func testAFailedFirstReadLeavesNoCopyForGoodAndNothingIsHandedOver() async throws {
        await activate()
        device.readOverride = [UInt8](repeating: 9, count: 32)
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        XCTAssertNil(lease.keyTableCopy)
        XCTAssertEqual(lease.keyTableCopyWasRead, false)
        device.readOverride = nil
        device.keyTable[30] = 0
        let good = await lease.perform(.readKeyTable)
        XCTAssertEqual(good.accepted, true)
        XCTAssertNil(lease.keyTableCopy, "the later good read is not adopted")
        XCTAssertEqual(lease.keyTableCopyWasRead, false)
        _ = await lease.perform(.softwareMode)
        device.clearLog()
        for op in [ControllerOp.keysToApp(["profile"]), .keysToController(["g2"])] {
            let r = await lease.perform(op)
            XCTAssertEqual(r.status, ControllerOpStatus.invalid, op.name)
            XCTAssertEqual(r.note, "the key table could not be read, so nothing is handed over", op.name)
        }
        XCTAssertEqual(device.frames, [], "nothing went to the controller")
        let restore = await lease.restore()
        XCTAssertTrue(restore.ok, restore.note)
        XCTAssertFalse(restore.wroteKeyTable)
        XCTAssertEqual(device.count("write 1"), 0, "the table was never written, so none is put back")
    }

    func testUnsentReadDoesNotSetTheCopy() async throws {
        let lease = try beginLease(consent: false)       // the controller is not active
        let r = await lease.perform(.readKeyTable)
        XCTAssertEqual(r.status, ControllerOpStatus.notSent)
        XCTAssertNil(lease.keyTableCopy)
    }

    // MARK: key table: handing keys to the app

    func testKeysToAppChangesOnlyTheNamedBytesOfTheCopy() async throws {
        await activate()
        device.keyTable[30] = 0                          // G5 already goes to the app on this controller
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        let copy = try XCTUnwrap(lease.keyTableCopy)
        _ = await lease.perform(.softwareMode)
        device.clearLog()
        let r = await lease.perform(.keysToApp(["g2", "g3"]))
        XCTAssertEqual(r.status, 0)
        var expected = copy
        expected[27] = 0; expected[28] = 0
        XCTAssertEqual(device.keyTable, expected)
        XCTAssertEqual(device.keyTable[30], 0, "a byte that was not named stays as it was")
        XCTAssertEqual(lease.keyTableCopy, copy, "the copy itself is never changed")
        XCTAssertEqual(device.trace, ["close 1", "open 1 2", "write 1", "close 1"])
        XCTAssertEqual(r.frames[2].sentHex, "09 06 01 20 00 00 00 " + ControllerTakeover.hex(expected))
        // another call adds to what was handed over; the copy is still the base
        _ = await lease.perform(.keysToApp(["g4"]))
        expected[29] = 0
        XCTAssertEqual(device.keyTable, expected)
        XCTAssertEqual(device.keyTable[0], 1, "byte 0 stays as it was read")
        let file = try XCTUnwrap(store.read())
        XCTAssertTrue(file.keyTableWritten)
        XCTAssertEqual(file.keyTableCopy, copy)
        XCTAssertEqual(file.opened, [], "closed again")
    }

    func testOwnersTableRoundTripsAndAChangedTableDiffersOnlyInTheNamedBytes() async throws {
        await activate()
        device.keyTable = ownerTable
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        _ = await lease.perform(.softwareMode)
        let r = await lease.perform(.keysToApp(["profile"]))
        XCTAssertEqual(r.status, 0)
        var expected = ownerTable
        expected[31] = 0
        XCTAssertEqual(device.keyTable, expected, "only Profile's byte changed")
        XCTAssertEqual(device.keyTable[0], 0, "byte 0 stays 0")
        XCTAssertEqual(device.keyTable[15], 0); XCTAssertEqual(device.keyTable[25], 0); XCTAssertEqual(device.keyTable[24], 0)
        XCTAssertEqual(r.frames[2].sentHex, "09 06 01 20 00 00 00 " + ControllerTakeover.hex(expected))
        // The other way, on keys that are already 0 here: G2, G3 and G4 get the `keep` value, and the Profile change stays.
        let back = await lease.perform(.keysToController(["g2", "g3", "g4"]))
        XCTAssertEqual(back.status, 0)
        expected[27] = 1; expected[28] = 1; expected[29] = 1
        XCTAssertEqual(device.keyTable, expected)
        XCTAssertEqual(lease.keyTableCopy, ownerTable, "the copy itself is never changed")
        XCTAssertEqual(try XCTUnwrap(store.read()).keyTableCopy, ownerTable)
        // The restore puts back exactly what was read.
        device.clearLog()
        let restore = await lease.restore()
        XCTAssertTrue(restore.ok, restore.note)
        XCTAssertTrue(restore.wroteKeyTable)
        XCTAssertEqual(device.keyTable, ownerTable)
        XCTAssertTrue(restore.readBack.contains("key table: as it was"), restore.readBack)
        XCTAssertFalse(store.exists)
    }

    func testKeysToControllerNeedsConsentLikeKeysToApp() async throws {
        await activate()
        device.keyTable = ownerTable
        let lease = try beginLease(consent: false)
        _ = await lease.perform(.readKeyTable)
        device.clearLog()
        let r = await lease.perform(.keysToController(["g2"]))
        XCTAssertEqual(r.status, ControllerOpStatus.noConsent)
        XCTAssertEqual(device.frames, [])
        XCTAssertTrue(ControllerOp.keysToController(["g2"]).changesController)
        XCTAssertEqual(ControllerOp.keysToController(["g2"]).name, "keysToController")
    }

    func testRestoreNeverWritesATableThatWasNotReadFromAnOldFile() async throws {
        // An in-flight file of an earlier build: the table was written from the all-keep fallback, which was never a reading.
        let fallback = [UInt8](repeating: 1, count: 32)
        try writeFile(pid: 777, state: ControllerChangeState(keyTableCopy: fallback, keyTableCopyRead: false, keyTableWritten: true,
                                                             softwareMode: true, opened: []))
        device.mode = 2
        device.keyTable = ownerTable
        takeover = makeTakeover()
        await control.statusChanged(.active)
        await settle(2)
        XCTAssertEqual(device.keyTable, ownerTable, "the fallback is not written over the controller's table")
        XCTAssertEqual(device.count("write 1"), 0)
        XCTAssertEqual(device.mode, 1)
    }

    func testKeysToAppRefusals() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        device.clearLog()
        let noCopy = await lease.perform(.keysToApp(["profile"]))
        XCTAssertEqual(noCopy.status, ControllerOpStatus.invalid, "needs the run's key-table copy")
        XCTAssertEqual(noCopy.note, "the key table could not be read, so nothing is handed over")
        let noCopyBack = await lease.perform(.keysToController(["profile"]))
        XCTAssertEqual(noCopyBack.status, ControllerOpStatus.invalid)
        XCTAssertEqual(device.frames, [], "no frame for a refused op")
        _ = await lease.perform(.readKeyTable)
        device.clearLog()
        let unknown = await lease.perform(.keysToApp(["profile", "nonsense"]))
        XCTAssertEqual(unknown.status, ControllerOpStatus.invalid)
        let none = await lease.perform(.keysToApp([]))
        XCTAssertEqual(none.status, ControllerOpStatus.invalid)
        XCTAssertEqual(device.frames, [])
        XCTAssertFalse(try XCTUnwrap(store.read()).keyTableWritten)
    }

    func testRefusedKeyTableWriteOpenLeavesTheTableUnwritten() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        device.refuseHandlesInHardwareMode = true         // still in hardware mode
        let r = await lease.perform(.keysToApp(["profile"]))
        XCTAssertEqual(r.status, 9)
        XCTAssertFalse(takeover.isChanged)
        XCTAssertFalse(store.exists)
    }

    // MARK: restore: from each state

    func testRestoreFromALightsOnlyLeaseWritesNoTable() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights(allColours))
        device.clearLog()
        let r = await lease.restore()
        XCTAssertTrue(r.ok, r.note)
        XCTAssertEqual(device.trace, ["get mode", "close 0", "set mode 1", "get mode"])
        XCTAssertEqual(device.mode, 1)
        XCTAssertEqual(device.openHandles.count, 0)
        XCTAssertFalse(takeover.isChanged)
        XCTAssertFalse(store.exists)
        XCTAssertFalse(takeover.sleepControlHidden)
        XCTAssertFalse(lease.isEnded, "an owner's own restore does not end the lease")
    }

    func testRestoreOrderWhenTheTableWasWrittenAndDiffers() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights(allColours))
        _ = await lease.perform(.keysToApp(["profile"]))
        device.clearLog()
        let r = await lease.restore()
        XCTAssertTrue(r.ok, r.note)
        XCTAssertTrue(r.wroteKeyTable)
        XCTAssertEqual(device.trace, [
            "get mode",                                                       // the mode first
            "close 1", "open 1 2", "probe 1", "read 1", "close 1",           // then the table
            "close 1", "open 1 2", "write 1", "close 1",                     // the copy back (already software mode)
            "close 0",                                                        // the handle this lease opened
            "set mode 1",                                                     // hardware mode
            "get mode",                                                       // read back
            "close 1", "open 1 2", "probe 1", "read 1", "close 1",           // read back the table
        ])
        XCTAssertEqual(device.keyTable, [UInt8](repeating: 1, count: 32))
        XCTAssertTrue(r.readBack.contains("key table: as it was"), r.readBack)
        XCTAssertTrue(r.readBack.contains("mode: the controller's own"), r.readBack)
        XCTAssertFalse(store.exists)
    }

    func testRestoreDoesNotWriteATableThatAlreadyMatches() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.keysToApp(["profile"]))
        device.keyTable = [UInt8](repeating: 1, count: 32)                // the controller reverted it
        device.clearLog()
        let r = await lease.restore()
        XCTAssertTrue(r.ok, r.note)
        XCTAssertFalse(r.wroteKeyTable)
        XCTAssertEqual(device.count("write 1"), 0)
        XCTAssertEqual(device.count("set mode 2"), 0, "software mode is only entered for a write")
    }

    func testRestoreFromHardwareModeEntersSoftwareModeOnlyToWriteTheTable() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.keysToApp(["profile"]))
        device.mode = 1                                                   // the controller is back in hardware mode
        device.openHandles = [:]
        device.clearLog()
        let r = await lease.restore()
        XCTAssertTrue(r.ok, r.note)
        XCTAssertEqual(device.trace, [
            "get mode",
            "close 1", "open 1 2", "probe 1", "read 1", "close 1",
            "set mode 2",
            "close 1", "open 1 2", "write 1", "close 1",
            "set mode 1", "get mode",
            "close 1", "open 1 2", "probe 1", "read 1", "close 1",
        ])
        XCTAssertEqual(device.keyTable, [UInt8](repeating: 1, count: 32))
    }

    func testRestoreWritesTheCopyWhenTheTableCannotBeReadAndSaysSo() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.keysToApp(["profile"]))
        device.mode = 1
        device.openHandles = [:]
        device.refuseHandlesInHardwareMode = true
        device.clearLog()
        let r = await lease.restore()
        XCTAssertTrue(r.wroteKeyTable)
        XCTAssertTrue(r.note.contains("could not be read first"), r.note)
        XCTAssertEqual(device.keyTable, [UInt8](repeating: 1, count: 32))
        XCTAssertTrue(r.ok, "the mode is back, and the table cannot be compared where it cannot be read")
        XCTAssertTrue(r.readBack.contains("could not be read back"), r.readBack)
    }

    func testRestoreWhenTheHandleIsGoneAfterAPowerCycle() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights(allColours))
        device.powerCycle(keyTableSurvives: true)
        device.clearLog()
        let r = await lease.restore()
        XCTAssertTrue(r.ok, r.note)
        XCTAssertTrue(r.note.contains("closing handle 0"), "a refused close is noted: \(r.note)")
        XCTAssertEqual(device.mode, 1)
        XCTAssertFalse(store.exists)
    }

    func testRestoreNoteMentionsTheRainbowWhenTheLightsWereChanged() async throws {
        let rainbow = "The lights show the controller's own rainbow until Profile is pressed once round (3 presses)."
        await activate()
        let lit = try beginLease()
        _ = await lit.perform(.softwareMode)
        _ = await lit.perform(.lights(allColours))
        let r1 = await lit.restore()
        XCTAssertTrue(r1.ok, r1.note)
        XCTAssertTrue(r1.note.contains(rainbow), r1.note)
    }

    func testRestoreNoteHasNoRainbowWhenTheLightsWereNotChanged() async throws {
        await activate()
        let plain = try beginLease()
        _ = await plain.perform(.softwareMode)
        let r2 = await plain.restore()
        XCTAssertTrue(r2.ok, r2.note)
        XCTAssertFalse(r2.note.contains("rainbow"), r2.note)
    }

    func testRestoreWhenTheControllerIsAlreadyInHardwareModeAndNothingChanged() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        device.clearLog()
        let r = await lease.restore()
        XCTAssertTrue(r.ok)
        XCTAssertEqual(device.trace, ["get mode", "get mode"], "nothing to put back: no write at all")
    }

    func testRestoreWhenTheTableWasNeverRead() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        XCTAssertNil(lease.keyTableCopy)
        device.clearLog()
        let r = await lease.restore()
        XCTAssertTrue(r.ok)
        XCTAssertEqual(device.trace, ["get mode", "set mode 1", "get mode"])
    }

    func testRestoreRetriesHardwareModeOnce() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        device.refuseHardwareSets = 1
        device.clearLog()
        let r = await lease.restore()
        XCTAssertTrue(r.ok, r.note)
        XCTAssertEqual(device.trace, ["get mode", "set mode 1", "set mode 1", "get mode"])
    }

    func testReadBackMismatchKeepsTheFileAndTheStateAndSaysWhatToDo() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        device.ignoresHardwareMode = true
        let r = await lease.restore()
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.readBack.contains("expected 1"), r.readBack)
        XCTAssertTrue(r.note.contains("Switch it off and on"), r.note)
        XCTAssertTrue(store.exists, "the file stays")
        XCTAssertTrue(takeover.isChanged)
        XCTAssertTrue(takeover.showsGiveBack)
        XCTAssertTrue(takeover.sleepControlHidden)
    }

    func testAFailedRestoreIsTriedAgainWhenTheControllerIsNextActive() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        device.ignoresHardwareMode = true
        let r = await lease.restore()
        XCTAssertFalse(r.ok)
        device.ignoresHardwareMode = false
        device.powerCycle(keyTableSurvives: true)
        var early: ControllerRestoreResult?
        lease.onRestoredEarly = { _, result in early = result }
        await control.statusChanged(.disconnected)
        await control.statusChanged(.active)
        await settle()
        XCTAssertEqual(device.mode, 1)
        XCTAssertFalse(store.exists)
        XCTAssertFalse(takeover.isChanged)
        XCTAssertEqual(early?.ok, true)
    }

    func testRestoreWhileTheControllerIsOffSendsNothingAndKeepsTheFile() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        await control.statusChanged(.disconnected)
        device.clearLog()
        let r = await lease.restore()
        XCTAssertFalse(r.ok)
        XCTAssertEqual(device.frames, [])
        XCTAssertTrue(store.exists)
        XCTAssertTrue(takeover.isChanged)
    }

    // MARK: triggers

    func testPowerCycleRestoresAndTellsTheRunItWasRestoredEarly() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights(allColours))
        var early: [(ControllerRestoreReason, ControllerRestoreResult)] = []
        lease.onRestoredEarly = { early.append(($0, $1)) }
        device.powerCycle(keyTableSurvives: true)
        await control.statusChanged(.disconnected)
        device.clearLog()
        await control.statusChanged(.active)
        await settle()
        XCTAssertEqual(early.count, 1)
        XCTAssertEqual(early.first?.0, .powerCycle)
        XCTAssertEqual(early.first?.1.ok, true)
        XCTAssertTrue(lease.isEnded, "the run is over")
        XCTAssertNil(takeover.lease)
        XCTAssertFalse(store.exists)
        let after = await lease.perform(.readMode)
        XCTAssertEqual(after.status, ControllerOpStatus.leaseEnded)
        XCTAssertNotNil(takeover.begin(owner: "next"), "the controller is free again")
    }

    func testNoRestoreOnAPowerCycleWhenNothingIsChanged() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.readMode)
        await control.statusChanged(.disconnected)
        await control.statusChanged(.active)
        await settle()
        XCTAssertFalse(lease.isEnded)
        XCTAssertEqual(device.count("set mode 1"), 0)
    }

    func testPowerStepSuspendsTheRestoreAndLeavesNothingQueued() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.keysToApp(["profile"]))
        lease.suspendPowerCycleRestore(true)
        var early = 0
        lease.onRestoredEarly = { _, _ in early += 1 }
        device.powerCycle(keyTableSurvives: true)
        await control.statusChanged(.disconnected)
        await control.statusChanged(.active)
        await settle(2)
        XCTAssertEqual(early, 0)
        XCTAssertFalse(lease.isEnded)
        XCTAssertEqual(device.count("set mode 1"), 0, "no restore during the owner's power step")
        device.clearLog()
        lease.suspendPowerCycleRestore(false)
        await settle(5)
        XCTAssertEqual(device.frames, [], "turning it off again queues nothing")
        XCTAssertEqual(early, 0)
        // what survived is still readable by the run, and a later restore puts everything back
        let seen = await lease.perform(.readKeyTable)
        XCTAssertEqual(seen.table, table(app: [31]), "the table survived the power cycle")
        let r = await lease.restore()
        XCTAssertTrue(r.ok)
        XCTAssertEqual(device.keyTable, [UInt8](repeating: 1, count: 32))
    }

    /// H6's first run: the run hears that the controller is back before this channel does, so its power step ends while the
    /// channel still has the controller off. That "active" still belongs to the owner's power step; a later cycle restores.
    func testPowerStepThatEndsBeforeTheChannelHearsTheControllerIsBackDoesNotRestore() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.keysToApp(["profile"]))
        lease.suspendPowerCycleRestore(true)
        var early: [ControllerRestoreReason] = []
        lease.onRestoredEarly = { r, _ in early.append(r) }
        device.powerCycle(keyTableSurvives: true)
        await control.statusChanged(.disconnected)
        lease.suspendPowerCycleRestore(false)
        device.clearLog()
        await control.statusChanged(.active)
        await settle(5)
        XCTAssertEqual(early, [], "the owner's own power cycle")
        XCTAssertFalse(lease.isEnded)
        XCTAssertEqual(device.count("set mode 1"), 0)
        let seen = await lease.perform(.readKeyTable)
        XCTAssertEqual(seen.table, table(app: [31]), "the run can still read what survived")

        device.powerCycle(keyTableSurvives: true)
        await control.statusChanged(.disconnected)
        await control.statusChanged(.active)
        await settle()
        XCTAssertEqual(early, [.powerCycle], "a cycle outside the power step restores as before")
        XCTAssertTrue(lease.isEnded)
        XCTAssertEqual(device.mode, 1)
    }

    /// A power step that ends with the controller on (it never went off: the step timed out) leaves nothing behind.
    func testPowerStepThatEndsWithTheControllerOnLeavesTheNextCycleToRestore() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        lease.suspendPowerCycleRestore(true)
        lease.suspendPowerCycleRestore(false)
        var early: [ControllerRestoreReason] = []
        lease.onRestoredEarly = { r, _ in early.append(r) }
        device.powerCycle(keyTableSurvives: true)
        await control.statusChanged(.disconnected)
        await control.statusChanged(.active)
        await settle()
        XCTAssertEqual(early, [.powerCycle])
    }

    func testMacSleepRestoresWhenTheControllerIsReachable() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        var reason: ControllerRestoreReason?
        lease.onRestoredEarly = { r, _ in reason = r }
        takeover.macWillSleep()
        await settle()
        XCTAssertEqual(reason, .macSleep)
        XCTAssertEqual(device.mode, 1)
        XCTAssertTrue(lease.isEnded)
    }

    func testMacWakeRestoresWhatSleepCouldNot() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        await control.statusChanged(.disconnected)                // the controller was off when the Mac slept
        takeover.macWillSleep()
        await settle()
        XCTAssertTrue(takeover.isChanged)
        await control.statusChanged(.active)                      // and is back on waking
        takeover.macDidWake()
        await settle()
        XCTAssertFalse(takeover.isChanged)
        XCTAssertEqual(device.mode, 1)
    }

    // MARK: launch

    func testLaunchWithTheFileOfADeadProcessRestoresOnceTheControllerIsActive() async throws {
        let copy = [UInt8](repeating: 1, count: 32)
        try writeFile(pid: 777, state: ControllerChangeState(keyTableCopy: copy, keyTableCopyRead: true, keyTableWritten: true,
                                                             softwareMode: true, opened: [0]))
        device.mode = 2
        device.keyTable = table(app: [31])
        takeover = makeTakeover()                           // the next launch
        XCTAssertTrue(takeover.isChanged)
        XCTAssertTrue(takeover.showsGiveBack)
        XCTAssertTrue(takeover.sleepControlHidden)
        XCTAssertEqual(try XCTUnwrap(store.read()).pid, ownPid, "the file is this copy's from now on")
        XCTAssertNil(takeover.begin(owner: "early"), "no new run until the controller is given back")
        XCTAssertEqual(device.frames, [], "nothing is sent while the controller is not active")
        await control.statusChanged(.active)
        await settle(2)
        XCTAssertEqual(device.mode, 1)
        XCTAssertEqual(device.keyTable, copy)
        XCTAssertFalse(store.exists)
        XCTAssertFalse(takeover.isChanged)
        XCTAssertFalse(takeover.sleepControlHidden)
    }

    func testAFileWithThisPidButAnotherStartTimeIsADeadProcessNotThisCopy() async throws {
        // The crashed copy's pid was given to this one: the start time tells them apart, so the controller is still given back.
        try writeFile(pid: ownPid, state: ControllerChangeState(softwareMode: true))   // written with start time 1, this copy's is 1 000
        device.mode = 2
        takeover = makeTakeover()
        XCTAssertTrue(takeover.isChanged, "the file's state is taken over, not ignored as this copy's own")
        await control.statusChanged(.active)
        await settle(2)
        XCTAssertEqual(device.mode, 1)
        XCTAssertFalse(store.exists)
        XCTAssertFalse(takeover.isChanged)
    }

    func testLaunchWithTheFileOfALiveProcessLeavesItAlone() async throws {
        alivePids = [777]
        try writeFile(pid: 777, state: ControllerChangeState(keyTableCopy: [UInt8](repeating: 1, count: 32), keyTableWritten: true,
                                                             softwareMode: true, opened: []))
        takeover = makeTakeover()
        XCTAssertTrue(takeover.externallyChanged)
        XCTAssertFalse(takeover.isChanged, "it is not this copy's change")
        XCTAssertTrue(takeover.sleepControlHidden)
        XCTAssertFalse(takeover.showsGiveBack, "this copy does not touch another copy's controller")
        XCTAssertNil(takeover.begin(owner: "x"))
        await control.statusChanged(.active)
        await settle(2)
        await control.refreshPeriodic()
        await control.refreshBattery()
        await control.refreshProfileSoon()
        await control.apply(.minutes(5))
        await settle(5)
        XCTAssertEqual(device.frames, [], "no read, no apply: the other copy owns the channel")
        XCTAssertEqual(try XCTUnwrap(store.read()).pid, 777, "its file is left alone")
        takeover.giveBack()
        await settle()
        XCTAssertEqual(device.frames, [])
    }

    func testTheOtherCopyFinishingLetsThisOneReadAgain() async throws {
        alivePids = [777]
        try writeFile(pid: 777, state: ControllerChangeState(softwareMode: true))
        takeover = makeTakeover()
        await control.statusChanged(.active)
        await settle()
        XCTAssertEqual(device.frames, [])
        store.remove()                                      // the other copy gave the controller back
        await control.refreshPeriodic()
        await settle()
        XCTAssertGreaterThan(device.frames.count, 0)
        XCTAssertFalse(takeover.externallyChanged)
        XCTAssertFalse(takeover.sleepControlHidden)
        XCTAssertNotNil(takeover.begin(owner: "x"))
    }

    func testTheOtherCopyDyingMakesThisOneGiveTheControllerBack() async throws {
        alivePids = [777]
        try writeFile(pid: 777, state: ControllerChangeState(softwareMode: true))
        device.mode = 2
        takeover = makeTakeover()
        await control.statusChanged(.active)
        await settle()
        XCTAssertEqual(device.mode, 2)
        alivePids = []                                      // it crashed
        await control.refreshPeriodic()
        await settle()
        XCTAssertTrue(takeover.isChanged, "its state is adopted")
        await control.statusChanged(.disconnected)
        await control.statusChanged(.active)
        await settle(2)
        XCTAssertEqual(device.mode, 1)
        XCTAssertFalse(store.exists)
    }

    func testTheIdleIdentityInterfaceIsIgnoredForTheRestore() async throws {
        try writeFile(pid: 777, state: ControllerChangeState(softwareMode: true))
        device.mode = 2
        control.setChannelLinked(false)                     // only the idle 0x3A09 interface has the control page
        takeover = makeTakeover()
        await control.statusChanged(.active)
        await settle(2)
        XCTAssertEqual(device.count("set mode 1"), 0, "nothing goes to the idle identity")
        XCTAssertEqual(device.mode, 2)
        XCTAssertTrue(store.exists)
        XCTAssertTrue(takeover.isChanged)
        let lease = takeover.begin(owner: "x")
        XCTAssertNil(lease)
        control.setChannelLinked(true)                      // the linked identity's control interface is there
        await control.statusChanged(.disconnected)
        await control.statusChanged(.active)
        await settle(2)
        XCTAssertEqual(device.mode, 1)
        XCTAssertFalse(store.exists)
    }

    func testUnreadableFileIsRemoved() throws {
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.url)
        takeover = makeTakeover()
        XCTAssertFalse(store.exists)
        XCTAssertFalse(takeover.isChanged)
    }

    func testGiveBackFromTheMenuUsesTheFilesCopy() async throws {
        let copy = table(app: [30])                         // what the controller held before: G5's eco key off
        try writeFile(pid: 777, state: ControllerChangeState(keyTableCopy: copy, keyTableCopyRead: true, keyTableWritten: true,
                                                             softwareMode: true, opened: []))
        device.mode = 2
        device.keyTable = table(app: [27, 28, 29])
        device.ignoresHardwareMode = true                   // the launch restore cannot be confirmed
        takeover = makeTakeover()
        await control.statusChanged(.active)
        await settle(2)
        XCTAssertTrue(store.exists)
        XCTAssertTrue(takeover.showsGiveBack)
        device.ignoresHardwareMode = false
        takeover.giveBack()
        await settle(2)
        XCTAssertEqual(device.keyTable, copy)
        XCTAssertEqual(device.mode, 1)
        XCTAssertFalse(store.exists)
        XCTAssertFalse(takeover.showsGiveBack)
    }

    // MARK: the sleep setting

    func testSleepIsRefusedAndHiddenWhileTheControllerIsChanged() async throws {
        await activate()
        let lease = try beginLease()
        XCTAssertFalse(takeover.sleepControlHidden)
        _ = await lease.perform(.softwareMode)
        XCTAssertTrue(takeover.sleepControlHidden)
        device.clearLog()
        await control.apply(.minutes(5))
        await settle()
        XCTAssertEqual(device.frames, [])
        _ = await lease.restore()
        XCTAssertFalse(takeover.sleepControlHidden)
        await control.apply(.minutes(5))
        await settle(2)
        XCTAssertGreaterThan(device.count("set mode 2"), 0, "the sleep setting works again")
    }

    func testAnApplyQueuedBeforeTheTakeoverIsRefusedWhenItRuns() async throws {
        await activate()
        await control.apply(.minutes(5))                          // queued, not yet run
        alivePids = [777]
        try writeFile(pid: 777, state: ControllerChangeState(softwareMode: true))   // another copy changes the controller
        await settle()
        XCTAssertEqual(device.frames, [], "runApply itself said no")
    }

    // MARK: keep-alive

    func testKeepAliveGoesToEachTargetEveryIntervalWhileSoftwareModeIsHeld() async throws {
        await activate()
        let lease = try beginLease()
        await settle(30)
        XCTAssertEqual(device.frames, [], "no keep-alive before software mode")
        _ = await lease.perform(.softwareMode)
        device.clearLog()
        let busy = StatusLog()
        control.statusSink = { busy.add($0) }
        await clock.advance(9.5)
        XCTAssertEqual(device.trace, [])
        await clock.advance(1)
        XCTAssertEqual(device.trace, ["hb 08", "hb 09"])
        XCTAssertEqual(device.frames, [[8, 0x12], [9, 0x12]])
        await clock.advance(10)
        XCTAssertEqual(device.trace, ["hb 08", "hb 09", "hb 08", "hb 09"])
        XCTAssertFalse(busy.all.contains { $0.isBusy }, "the keep-alive does not make the busy spinner flicker")
        XCTAssertEqual(takeover.heartbeatsSent, 4)
        XCTAssertEqual(takeover.heartbeatsUnanswered, 0)
    }

    func testUnansweredKeepAliveIsNeitherAFailureNorBusy() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        device.answersHeartbeat = false
        let busy = StatusLog()
        control.statusSink = { busy.add($0) }
        await clock.advance(15)
        XCTAssertEqual(takeover.heartbeatsSent, 2)
        XCTAssertEqual(takeover.heartbeatsUnanswered, 2)
        XCTAssertFalse(busy.all.contains { $0.isBusy })
        XCTAssertFalse(lease.isEnded)
        let lastError = await control.lastError
        XCTAssertNil(lastError)
        let r = await lease.perform(.readMode)
        XCTAssertTrue(r.isOK, "the lease goes on")
    }

    func testHeartbeatOffAndOn() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.heartbeat(on: false))
        device.clearLog()
        await clock.advance(35)
        XCTAssertEqual(device.frames, [])
        _ = await lease.perform(.heartbeat(on: true))
        await clock.advance(10.5)
        XCTAssertEqual(device.trace, ["hb 08", "hb 09"])
        _ = await lease.restore()
        device.clearLog()
        await clock.advance(35)
        XCTAssertEqual(device.frames, [], "the keep-alive stops with the restore")
    }

    // MARK: quiet

    func testQuietPausesThePeriodicReads() async throws {
        await activate()
        let lease = try beginLease(consent: false)
        _ = await lease.perform(.quiet(on: true))
        await control.refreshPeriodic()
        await control.refreshBattery()
        await control.refreshProfileSoon()
        await settle(3)
        XCTAssertEqual(device.frames, [])
        _ = await lease.perform(.quiet(on: false))
        await control.refreshPeriodic()
        await settle()
        XCTAssertEqual(device.trace, ["get 0f", "get 6e"])
    }

    func testQuietEndsWithTheLease() async throws {
        await activate()
        let lease = try beginLease(consent: false)
        _ = await lease.perform(.quiet(on: true))
        lease.end()
        await control.refreshPeriodic()
        await settle()
        XCTAssertEqual(device.trace, ["get 0f", "get 6e"])
    }

    // MARK: one owner, nothing sent while off

    func testSecondOwnerIsRefused() throws {
        let first = try beginLease()
        XCTAssertNil(takeover.begin(owner: "second"))
        XCTAssertNotNil(takeover.beginRefusal)
        first.end()
        XCTAssertNotNil(takeover.begin(owner: "second"))
    }

    func testEndingAChangedLeaseGivesTheControllerBack() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        lease.end()
        await settle()
        XCTAssertEqual(device.mode, 1)
        XCTAssertFalse(store.exists)
        XCTAssertNotNil(takeover.begin(owner: "next"))
    }

    func testNothingIsSentWhileTheControllerIsNotActive() async throws {
        let lease = try beginLease()
        for op in [ControllerOp.readMode, .readProfile, .readKeyTable, .softwareMode, .lights(allColours)] {
            let r = await lease.perform(op)
            XCTAssertEqual(r.status, ControllerOpStatus.notSent, op.name)
        }
        let restore = await lease.restore()
        XCTAssertFalse(restore.ok)
        XCTAssertEqual(device.frames, [])
        XCTAssertFalse(takeover.isChanged, "a change that was never sent is no change")
        XCTAssertFalse(store.exists)
    }

    func testAnOpAfterTheLeaseEndedIsRefused() async throws {
        await activate()
        let lease = try beginLease()
        lease.end()
        let r = await lease.perform(.readMode)
        XCTAssertEqual(r.status, ControllerOpStatus.leaseEnded)
        XCTAssertEqual(device.frames, [])
    }

    func testResultCarriesTheTimeSinceTheLeaseBegan() async throws {
        await activate()
        let lease = try beginLease()
        await clock.advance(2.5)
        let r = await lease.perform(.readMode)
        XCTAssertEqual(r.tMs, 2500)
    }

    func testRestoreOpReportsThroughTheOpResult() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        let r = await lease.perform(.restore)
        XCTAssertEqual(r.op, "restore")
        XCTAssertEqual(r.status, 0)
        XCTAssertFalse(takeover.isChanged)
    }

    func testADescriptionWithoutTheSectionRefusesTheOperation() async throws {
        takeover = makeTakeover(hardware: .empty)
        await activate()
        let lease = try beginLease()
        for op in [ControllerOp.readMode, .readKeyTable, .softwareMode, .lights(allColours)] {
            let r = await lease.perform(op)
            XCTAssertEqual(r.status, ControllerOpStatus.invalid, op.name)
        }
        XCTAssertEqual(device.frames, [])
    }

    // MARK: light rewrite (row 19 of docs/plans/app-profiles-plan.md)

    private var amber: [LEDColor] { [LEDColor](repeating: LEDColor(r: 255, g: 176, b: 0), count: 9) }

    /// A lease in software mode, no keep-alive (its frames would only be noise here), the amber written.
    private func leaseWithAmber() async throws -> ControllerLease {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.heartbeat(on: false))
        let r = await lease.perform(.lights(amber))
        XCTAssertEqual(r.status, 0)
        device.clearLog()
        return lease
    }

    func testLightRewriteSendsTheLastColoursAgainEveryNSeconds() async throws {
        let lease = try await leaseWithAmber()
        let busy = StatusLog()
        control.statusSink = { busy.add($0) }
        let on = await lease.perform(.lightRewrite(every: 12))
        XCTAssertEqual(on.status, 0)
        XCTAssertEqual(on.op, "lightRewrite")
        XCTAssertEqual(on.note, "every 12 s")
        XCTAssertEqual(device.trace, [], "nothing is sent by the op itself")
        await clock.advance(11.5)
        XCTAssertEqual(device.trace, [])
        await clock.advance(1)
        XCTAssertEqual(device.trace, ["write 0"])
        XCTAssertEqual(device.frames.first.map { Array($0.prefix(4)) }, [9, 6, 0, 0x1B])
        XCTAssertEqual(Array(device.lighting[0..<9]), [UInt8](repeating: 255, count: 9))
        XCTAssertEqual(Array(device.lighting[9..<18]), [UInt8](repeating: 176, count: 9))
        await clock.advance(12)
        XCTAssertEqual(device.trace, ["write 0", "write 0"])
        XCTAssertEqual(lease.lightRewritesSent, 2)
        XCTAssertEqual(lease.lightRewritesRefused, 0)
        XCTAssertFalse(busy.all.contains { $0.isBusy }, "a rewrite does not make the busy spinner flicker")
        let next = await lease.perform(.readMode)
        XCTAssertEqual(next.note, "2 rewrites, 0 refused", "the next op tells the count")
        let again = await lease.perform(.readMode)
        XCTAssertNil(again.note, "and only once")
    }

    func testLightRewriteFollowsANewColour() async throws {
        let lease = try await leaseWithAmber()
        _ = await lease.perform(.lightRewrite(every: 8))
        await clock.advance(8.5)
        XCTAssertEqual(device.lighting[9], 176)
        _ = await lease.perform(.lights(allColours))
        XCTAssertEqual(device.lighting[0], 255)
        XCTAssertEqual(device.lighting[9], 1, "magenta has no green")
        device.clearLog()
        await clock.advance(8)
        XCTAssertEqual(device.trace, ["write 0"])
        XCTAssertEqual(device.lighting[9], 1, "the new colour is what is sent again")
        XCTAssertEqual(device.lighting[18], 255)
    }

    func testLightRewriteOffStopsItAndSaysHowManyThereWere() async throws {
        let lease = try await leaseWithAmber()
        _ = await lease.perform(.lightRewrite(every: 4))
        await clock.advance(13)
        XCTAssertEqual(lease.lightRewritesSent, 3)
        device.clearLog()
        let off = await lease.perform(.lightRewrite(every: nil))
        XCTAssertEqual(off.status, 0)
        XCTAssertEqual(off.note, "off; 3 rewrites, 0 refused")
        await clock.advance(40)
        XCTAssertEqual(device.trace, [])
        // 0 is off as well, and "off" with nothing running reports nothing.
        let zero = await lease.perform(.lightRewrite(every: 0))
        XCTAssertEqual(zero.note, "off")
    }

    func testLightRewriteStopsOnRestoreAndTheRestoreReportsTheCount() async throws {
        let lease = try await leaseWithAmber()
        _ = await lease.perform(.lightRewrite(every: 5))
        await clock.advance(10.5)
        XCTAssertEqual(lease.lightRewritesSent, 2)
        let r = await lease.perform(.restore)
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(r.note?.hasSuffix("2 rewrites, 0 refused") == true, r.note ?? "nil")
        device.clearLog()
        await clock.advance(30)
        XCTAssertEqual(device.trace, [], "nothing after the restore")
        // A new software mode and colour do not bring the old rewrite back.
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.heartbeat(on: false))
        _ = await lease.perform(.lights(amber))
        device.clearLog()
        await clock.advance(30)
        XCTAssertEqual(device.trace, [])
    }

    func testLightRewriteStopsWhenTheLeaseEnds() async throws {
        let lease = try await leaseWithAmber()
        _ = await lease.perform(.lightRewrite(every: 5))
        await clock.advance(5.5)
        XCTAssertEqual(lease.lightRewritesSent, 1)
        lease.end()
        await settle(1)
        device.clearLog()
        await clock.advance(30)
        XCTAssertEqual(device.trace, [])
        XCTAssertEqual(clock.pendingCount, 0, "no timer is left")
    }

    func testLightRewriteNeedsConsent() async throws {
        await activate()
        let lease = try beginLease(consent: false)
        XCTAssertTrue(ControllerOp.lightRewrite(every: 5).changesController)
        XCTAssertEqual(ControllerOp.lightRewrite(every: 5).name, "lightRewrite")
        for every in [5.0, nil, 0.0] {
            let r = await lease.perform(.lightRewrite(every: every))
            XCTAssertEqual(r.status, ControllerOpStatus.noConsent)
        }
        XCTAssertEqual(device.frames, [])
    }

    func testLightRewriteBeforeAnyLightsDoesNothingUntilOneComes() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.heartbeat(on: false))
        let on = await lease.perform(.lightRewrite(every: 6))
        XCTAssertEqual(on.status, 0, "accepted")
        device.clearLog()
        await clock.advance(20)
        XCTAssertEqual(device.trace, [], "no colour yet, nothing to send")
        _ = await lease.perform(.lights(amber))
        device.clearLog()
        await clock.advance(6.5)
        XCTAssertEqual(device.trace, ["write 0"])
    }

    func testLightRewriteSetBeforeSoftwareModeStartsWithIt() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.lightRewrite(every: 6))
        await clock.advance(30)
        XCTAssertEqual(device.frames, [], "no software mode, no timer")
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.heartbeat(on: false))
        _ = await lease.perform(.lights(amber))
        device.clearLog()
        await clock.advance(6.5)
        XCTAssertEqual(device.trace, ["write 0"])
    }

    func testARefusedRewriteIsCountedNotFatal() async throws {
        let lease = try await leaseWithAmber()
        _ = await lease.perform(.lightRewrite(every: 5))
        device.openHandles = [:]            // the controller lost the handle: its write is now refused with status 9
        await clock.advance(10.5)
        XCTAssertEqual(lease.lightRewritesSent, 0)
        XCTAssertEqual(lease.lightRewritesRefused, 2)
        XCTAssertFalse(lease.isEnded)
        let r = await lease.perform(.lightRewrite(every: nil))
        XCTAssertEqual(r.note, "off; 0 rewrites, 2 refused")
    }

    func testLightRewriteSecondsOutsideTheRangeAreRefused() async throws {
        await activate()
        let lease = try beginLease()
        for every in [0.5, 61.0, -3.0] {
            let r = await lease.perform(.lightRewrite(every: every))
            XCTAssertEqual(r.status, ControllerOpStatus.invalid, "\(every)")
        }
        for every in [1.0, 60.0] {
            let r = await lease.perform(.lightRewrite(every: every))
            XCTAssertEqual(r.status, 0, "\(every)")
        }
        XCTAssertEqual(ControllerTakeover.secondsWords(2.5), "2.5")
    }

    // MARK: restore, lights handle left open

    func testRestoreKeepingLightsLeavesTheLightingHandleOpenAndForgetsIt() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.readKeyTable)
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.keysToController(["g1", "g2"]))
        _ = await lease.perform(.lights(allColours))
        XCTAssertEqual(device.openHandles[0], 1, "the lighting handle is open")
        device.keyTable[26] = 1
        device.clearLog()
        let r = await lease.perform(.restoreKeepingLights)
        XCTAssertEqual(r.op, "restore")
        XCTAssertEqual(r.status, 0, r.note ?? "")
        XCTAssertEqual(r.raw, ["mode: the controller's own; key table: as it was; lights handle left open"])
        XCTAssertFalse(device.trace.contains("close 0"), "the lighting handle is not closed: \(device.trace)")
        XCTAssertNotNil(device.openHandles[0], "and the controller still has it open")
        XCTAssertEqual(device.mode, 1)
        XCTAssertFalse(takeover.isChanged)
        XCTAssertFalse(lease.isChanged)
        XCTAssertFalse(store.exists, "the in-flight file is gone")
        XCTAssertFalse(takeover.sleepControlHidden)
        XCTAssertFalse(r.note?.contains("rainbow") ?? false, "nothing is claimed about the lights: \(r.note ?? "")")
        XCTAssertFalse(lease.isEnded)
    }

    func testARestoreWithoutTheOptionStillClosesTheLightingHandle() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights(allColours))
        device.clearLog()
        let r = await lease.perform(.restore)
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(device.trace.contains("close 0"))
        XCTAssertNil(device.openHandles[0])
        XCTAssertFalse(r.raw.first?.contains("left open") ?? false)
    }

    func testTheNextRestoreClosesTheHandleAKeepLightsRestoreLeftOpen() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights(allColours))
        _ = await lease.perform(.restoreKeepingLights)
        XCTAssertNotNil(device.openHandles[0])
        device.clearLog()
        let r = await lease.perform(.restore)
        XCTAssertEqual(r.status, 0, r.note ?? "")
        XCTAssertTrue(device.trace.contains("close 0"), "the second give-back closes the lights as well: \(device.trace)")
        XCTAssertNil(device.openHandles[0])
        XCTAssertTrue(r.raw.first?.contains("lights handle closed (left open before)") == true, "\(r.raw)")
        XCTAssertTrue(r.note?.contains("rainbow") == true, r.note ?? "")
        device.clearLog()
        _ = await lease.perform(.restore)
        XCTAssertFalse(device.trace.contains("close 0"), "and only once")
    }

    func testANewLightsOpenAfterKeepLightsOpensCleanlyAndTheRestoreClosesIt() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights(allColours))
        _ = await lease.perform(.restoreKeepingLights)
        _ = await lease.perform(.softwareMode)
        device.clearLog()
        let l = await lease.perform(.lights(allColours))
        XCTAssertEqual(l.status, 0)
        XCTAssertEqual(device.trace, ["close 0", "open 0 1", "write 0"], "the still-open handle is closed first, as always")
        XCTAssertTrue(takeover.isChanged)
        let r = await lease.perform(.restore)
        XCTAssertEqual(r.status, 0)
        XCTAssertEqual(device.trace.filter { $0 == "close 0" }.count, 2, "closed once more, not twice")
        XCTAssertNil(device.openHandles[0])
    }

    func testAPowerCycleMakesTheControllerForgetTheLeftOpenHandleSoNothingIsClosed() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights(allColours))
        _ = await lease.perform(.restoreKeepingLights)
        device.powerCycle(keyTableSurvives: true)
        await control.statusChanged(.disconnected)
        await control.statusChanged(.active)
        await settle()
        device.clearLog()
        let r = await lease.perform(.restore)
        XCTAssertFalse(device.trace.contains("close 0"), device.trace.joined(separator: ", "))
        XCTAssertFalse(r.raw.first?.contains("closed") ?? false)
    }

    func testRestoreKeepingLightsWithNoLightsOpenSaysSo() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        let r = await lease.perform(.restoreKeepingLights)
        XCTAssertEqual(r.status, 0)
        XCTAssertEqual(r.raw, ["mode: the controller's own; no lights handle was open"])
        XCTAssertFalse(takeover.isChanged)
    }
}
