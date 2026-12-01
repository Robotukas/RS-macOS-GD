import XCTest
@testable import GDHub

/// GDHub ▸ Developer: which menus show, what the window hides, and the Controller menu's "Turn off after ▸".
@MainActor
final class DeveloperSettingTests: XCTestCase {
    func testTheMenuBarFollowsTheTick() {
        XCTAssertEqual(DeveloperSetting.menuNames(developer: false), ["Controller"], "GDHub, Edit, Controller, Window, Help")
        XCTAssertEqual(DeveloperSetting.menuNames(developer: true), ["Controller", "Developer", "Driver", "Layout"])
        XCTAssertEqual(DeveloperSetting.menuItemTitle, "Developer")
    }

    func testTheTickIsOffAtFirst() throws {
        let name = "gdhub-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertFalse(DeveloperSetting.isOn(defaults))
        defaults.set(true, forKey: DeveloperSetting.key)
        XCTAssertTrue(DeveloperSetting.isOn(defaults))
    }

    func testEverythingForDevelopersIsHiddenWhileOff() {
        let off = DeveloperSetting.Visibility(developer: false)
        XCTAssertFalse(off.inputMonitor)
        XCTAssertFalse(off.driverWording)
        XCTAssertFalse(off.labelCheck)
        let on = DeveloperSetting.Visibility(developer: true)
        XCTAssertTrue(on.inputMonitor && on.driverWording && on.labelCheck)
    }

    // MARK: Turn off after ▸

    func testTurnOffAfterListsTodaysPresetsAndTicksTheCurrentOne() {
        let m = TurnOffAfterMenu(setting: .minutes(15), hidden: false, busy: false, canChange: true)
        XCTAssertEqual(m.items.map(\.title), ["Off", "5 min", "10 min", "15 min", "30 min", "60 min"])
        XCTAssertEqual(m.items.map(\.setting), SleepSetting.presets)
        XCTAssertEqual(m.items.filter(\.isOn).map(\.title), ["15 min"])
        XCTAssertEqual(m.rowTitle, "Turn off after: 15 min", "the row shows the current value")
        XCTAssertTrue(m.isEnabled)
        XCTAssertFalse(m.isHidden)
        XCTAssertNil(m.customLine)
        XCTAssertEqual(TurnOffAfterMenu(setting: .off, hidden: false, busy: false, canChange: true).items.filter(\.isOn).map(\.title), ["Off"])
    }

    func testTurnOffAfterKeepsTodaysHideAndEnableRules() {
        // Hidden while the controller is changed by a run or another copy.
        XCTAssertTrue(TurnOffAfterMenu(setting: .off, hidden: true, busy: false, canChange: true).isHidden)
        // Greyed while the setting is unknown, a change is under way, or this copy may not change the controller.
        XCTAssertFalse(TurnOffAfterMenu(setting: nil, hidden: false, busy: false, canChange: true).isEnabled)
        XCTAssertFalse(TurnOffAfterMenu(setting: .off, hidden: false, busy: true, canChange: true).isEnabled)
        XCTAssertFalse(TurnOffAfterMenu(setting: .off, hidden: false, busy: false, canChange: false).isEnabled)
        let unknown = TurnOffAfterMenu(setting: nil, hidden: false, busy: false, canChange: true)
        XCTAssertEqual(unknown.rowTitle, "Turn off after")
        XCTAssertTrue(unknown.items.allSatisfy { !$0.isOn })
    }

    func testACustomValueIsShownAsALineAndTicksNothing() {
        let m = TurnOffAfterMenu(setting: .minutes(7), hidden: false, busy: false, canChange: true)
        XCTAssertEqual(m.customLine, "Custom (7 min)")
        XCTAssertTrue(m.items.allSatisfy { !$0.isOn })
        XCTAssertEqual(m.rowTitle, "Turn off after: Custom (7 min)")
    }

    func testTheStripNeedsKeysOKOnlyWhileKeysAreNeededAndNotAllowed() {
        let model = ControllerStatusModel(lights: .bundled, remote: nil)
        XCTAssertFalse(model.needsKeysPermission)
        model.receive(keysNeeded: true, allowed: false)
        XCTAssertTrue(model.needsKeysPermission)
        model.receive(keysNeeded: true, allowed: true)
        XCTAssertFalse(model.needsKeysPermission)
        model.receive(keysNeeded: false, allowed: false)
        XCTAssertFalse(model.needsKeysPermission)
    }
}
