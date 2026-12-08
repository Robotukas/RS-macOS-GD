import XCTest
@testable import GDHub

/// D8b, the app's side (docs/plans/driver-keyboard-mouse-plan.md, "App"): the strip's "Keys and mouse need your OK" line, the permission warnings and
/// the ask follow the engine's `keysPath`; the Driver menu's two lines read the status file's states.
@MainActor
final class KeysPathAppTests: XCTestCase {
    private func model(_ build: (inout EngineControllerStatus) -> Void) -> ControllerStatusModel {
        let m = ControllerStatusModel(lights: .bundled, remote: nil)
        var r = EngineControllerStatus()
        r.updatedAt = 999; r.instanceID = "a"; r.keysNeeded = true
        build(&r)
        EngineControllerFeed(model: m, now: { 1000 }).receive(r)
        return m
    }

    func testTheStripLineShowsOnlyOnTheEventsPathWhenNotAllowed() {
        XCTAssertTrue(model { $0.keysPath = .events; $0.keysAllowed = false }.needsKeysPermission)
        XCTAssertFalse(model { $0.keysPath = .events; $0.keysAllowed = true }.needsKeysPermission)
        XCTAssertTrue(model { $0.keysPath = KeysPath.none; $0.keysAllowed = false }.needsKeysPermission, "nothing can be sent: the old line is all there is")
        XCTAssertFalse(model { $0.keysPath = .driver; $0.keysAllowed = true }.needsKeysPermission)
        XCTAssertFalse(model { $0.keysPath = .driver; $0.keysAllowed = false }.needsKeysPermission, "never on the driver path, permission or not")
        XCTAssertFalse(model { $0.keysPath = .waitingForDriver; $0.keysAllowed = false }.needsKeysPermission, "nor while the devices come up")
        XCTAssertTrue(model { $0.keysPath = nil; $0.keysAllowed = false }.needsKeysPermission, "an older engine says no path: as before")
        XCTAssertFalse(model { $0.keysPath = .events; $0.keysAllowed = false; $0.keysNeeded = false }.needsKeysPermission, "no control sends keys")
    }

    func testTheModelCarriesThePathAndTheDriverMenusTwoLines() {
        let m = model { $0.keysPath = .waitingForDriver; $0.keyboardDevice = .on; $0.mouseDevice = .waiting }
        XCTAssertEqual(m.keysPath, .waitingForDriver)
        XCTAssertEqual(m.keyboardDevice.menuWord, "on")
        XCTAssertEqual(m.mouseDevice.menuWord, "waiting")
        XCTAssertEqual(KeyDeviceState.off.menuWord, "off")
        // the engine stopped writing: unknown, shown as off
        let feed = EngineControllerFeed(model: m, now: { 5000 })
        feed.receive(nil)
        feed.tick()
        var r = EngineControllerStatus(); r.updatedAt = 999; r.instanceID = "b"
        feed.receive(r)                                              // too old for this clock: cleared
        XCTAssertNil(m.keysPath)
        XCTAssertEqual(m.keyboardDevice, .off)
        XCTAssertEqual(m.mouseDevice, .off)
    }

    func testThePickAndTheWarningsFollowThePathAndNothingAsksOnTheDriverPath() {
        let device = EnvisionProDevice(layout: ControlLayout.loadFromBundle()!, store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("gdhub-keyspath-\(UUID().uuidString).json")))
        XCTAssertFalse(device.keysNeedNoPermission, "before the engine says: the warning shows, as today")
        let key = ControlOutput.key(KeyChord.key(4)!)
        XCTAssertTrue(PostEventPermission.shouldAsk(for: key, allowed: device.keysNeedNoPermission))
        device.noteKeysPath(.events)
        XCTAssertFalse(device.keysNeedNoPermission)
        device.noteKeysPath(.driver)
        XCTAssertTrue(device.keysNeedNoPermission)
        XCTAssertFalse(PostEventPermission.shouldAsk(for: key, allowed: device.keysNeedNoPermission), "picking a key output never asks on the driver path")
        device.noteKeysPath(.waitingForDriver)
        XCTAssertTrue(device.keysNeedNoPermission)
        device.noteKeysPath(.events)
        device.noteKeysAllowed(true)
        XCTAssertTrue(device.keysNeedNoPermission)
        // the three screens read the same value
        let presenter = try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GDHub/UI/Remap/RemapMenuPresenter.swift"), encoding: .utf8)
        XCTAssertEqual(presenter?.components(separatedBy: "device.keysNeedNoPermission").count, 3, "the ask and the key window (the menu model reads it through the host's `menuSpecs`)")
        XCTAssertEqual(presenter?.contains("device.keysAllowed"), false)
    }
}
