import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7d of docs/plans/omega-plan.md (mockup E v2 section 3, approved 2026-12-08 20:30 "Yes, build both"): the "Touch" label on the Omega's pad, its
/// menu (a mode; and only in Trackpad the pointer speed, tap to click, two-finger scroll and natural scrolling), where a pick is saved (the active
/// profile, never the Envision's), and the halves' wording. Stores are throw-away folders; nothing touches the real data folder.
@MainActor
final class TouchMenuTests: XCTestCase {
    private var dirs: [URL] = []
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!

    override func tearDown() {
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
    }

    private func folder() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-touchmenu-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        return dir
    }

    private func stores(_ dir: URL) -> ListedMappingStores {
        let files = DeviceFiles.device("omega").inFolder(dir)
        return ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                   profiles: ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files))
    }

    private func model(_ dir: URL? = nil) -> ListedMappingModel {
        let m = ListedMappingModel(description: omega, layout: layout, stores: stores(dir ?? folder()))
        m.beginRemapping()
        return m
    }

    private func control(_ id: String) -> ControlLayout.Control { layout.control(id: id)! }
    private func specs(_ m: ListedMappingModel, _ id: String) -> [RemapMenuItemSpec] { m.menuSpecs(for: control(id), recentKeys: [])! }
    private func titles(_ s: [RemapMenuItemSpec]) -> [String] { s.filter { $0.kind != .separator }.map(\.title) }

    // MARK: The Touch control

    func testTheLayoutHasATouchControlInTheMiddleOfThePadWhoseRoleOpensTheTouchMenu() throws {
        let touch = try XCTUnwrap(layout.control(id: "touch"))
        XCTAssertEqual(touch.label, "Touch"); XCTAssertEqual(touch.view, .front); XCTAssertTrue(touch.isPlaced)
        XCTAssertEqual(touch.labelAnchor, .center)
        let left = try XCTUnwrap(layout.control(id: "touchpad_left")), right = try XCTUnwrap(layout.control(id: "touchpad_right"))
        XCTAssertEqual(touch.x, (left.x + right.x) / 2, accuracy: 0.002, "the middle of the pad")
        XCTAssertEqual(touch.y, left.y, accuracy: 0.002)
        XCTAssertEqual(omega.touchMenuControl, "touch")
        XCTAssertEqual(ListedControlRoles(description: omega, layout: layout).role(of: "touch"), .touch)
        XCTAssertEqual(ListedControlRoles(description: omega, layout: layout).role(of: "touchpad_left"), .mappable, "the halves keep their pick menus")
        XCTAssertNil(DeviceRegistry.envision.touchMenuControl)
    }

    func testTheLabelShowsTheModeAsASymbolAndTheWordsAreInTheTooltip() {
        let m = model()
        XCTAssertEqual(m.label(for: control("touch")).text, "Touch ⌖")
        XCTAssertFalse(m.label(for: control("touch")).isRemapped, "a setting, not a pick: no orange arrow")
        XCTAssertTrue(m.label(for: control("touch")).tooltip.hasPrefix("Touch: Trackpad"))
        m.setTouch(.mode(.playstation))
        XCTAssertEqual(m.label(for: control("touch")).text, "Touch ▭")
        XCTAssertTrue(m.label(for: control("touch")).tooltip.hasPrefix("Touch: PlayStation touchpad"))
        m.setTouch(.mode(.off))
        XCTAssertEqual(m.label(for: control("touch")).text, "Touch ⊘")
        XCTAssertTrue(m.label(for: control("touch")).tooltip.hasPrefix("Touch: Off"))
    }

    // MARK: The menu

    func testTheMenuOfTrackpadHasTheModesAndTheFourSettingsAndTheNote() {
        let m = model()
        m.noteKeys(allowed: true, path: .events)                    // macOS has been told: no warning line
        let s = specs(m, "touch")
        XCTAssertEqual(s[0].title, "Touch (your fingers on the touchpad)")
        XCTAssertEqual(titles(s), ["Touch (your fingers on the touchpad)",
                                   "Trackpad (moves the Mac's pointer)", "PlayStation touchpad (for games that read it)", "Off",
                                   "Pointer speed", "Tap to click", "Two-finger scroll", "Natural scrolling",
                                   "Needs \"Mobile Settings\" on in SCUF's app. Saved in this profile (Default)."])
        let modes = s.filter { $0.pick != nil && $0.kind == .entry }.prefix(3)
        XCTAssertEqual(modes.map(\.isOn), [true, false, false])
        XCTAssertEqual(modes.compactMap(\.pick), [.touch(.mode(.trackpad)), .touch(.mode(.playstation)), .touch(.mode(.off))])
        let speed = s.first { $0.title == "Pointer speed" }!
        XCTAssertEqual(speed.kind, .submenu, "sideways")
        XCTAssertEqual(speed.children.map(\.title), ["Slow", "Medium", "Fast", "Faster"])
        XCTAssertEqual(speed.children.map(\.isOn), [false, true, false, false])
        XCTAssertEqual(speed.detail, .text("Medium"))
        XCTAssertEqual(speed.children.compactMap(\.pick), [.touch(.speed(.slow)), .touch(.speed(.medium)), .touch(.speed(.fast)), .touch(.speed(.faster))])
        let tap = s.first { $0.title == "Tap to click" }!, scroll = s.first { $0.title == "Two-finger scroll" }!
        XCTAssertTrue(tap.isOn); XCTAssertEqual(tap.pick, .touch(.tapToClick(false)), "a pick toggles")
        XCTAssertTrue(scroll.isOn); XCTAssertEqual(scroll.pick, .touch(.twoFingerScroll(false)))
        let natural = s.first { $0.title == "Natural scrolling" }!
        XCTAssertEqual(natural.kind, .submenu)
        XCTAssertEqual(natural.children.map(\.title), ["As my Mac's", "On", "Off"])
        XCTAssertEqual(natural.children.map(\.isOn), [true, false, false], "the default follows the Mac's own setting")
        XCTAssertEqual(natural.detail, .text("As my Mac's"))
    }

    func testTheSettingsAreHiddenNotGreyedOutsideTrackpad() {
        let m = model()
        for mode in [TouchSettings.Mode.playstation, .off] {
            m.setTouch(.mode(mode))
            let s = specs(m, "touch")
            XCTAssertEqual(titles(s), ["Touch (your fingers on the touchpad)",
                                       "Trackpad (moves the Mac's pointer)", "PlayStation touchpad (for games that read it)", "Off",
                                       "Needs \"Mobile Settings\" on in SCUF's app. Saved in this profile (Default)."], "\(mode)")
            XCTAssertEqual(s.filter { $0.pick != nil }.map(\.isOn), [mode == .trackpad, mode == .playstation, mode == .off])
            XCTAssertTrue(s.allSatisfy { $0.isEnabled || $0.kind == .header || $0.kind == .footer }, "nothing greyed")
        }
    }

    func testTheMenuNamesTheProfileItIsSavedIn() {
        let m = model()
        m.setTouch(.speed(.fast))                                    // makes the controller's Default in the library
        XCTAssertTrue(titles(specs(m, "touch")).last!.hasSuffix("Saved in this profile (Default)."))
        let note = ListedRemapMenuModel.touchNote(setting: "Mobile Settings", app: "SCUF's app", profile: "WoW")
        XCTAssertEqual(note, "Needs \"Mobile Settings\" on in SCUF's app. Saved in this profile (WoW).")
        XCTAssertEqual(ListedRemapMenuModel.touchNote(setting: nil, app: nil, profile: nil), "Saved in this profile.")
    }

    func testTheKeysWarningShowsOnlyInTrackpadAndOnlyWhileMacOSHasNotBeenToldItMay() {
        let m = model()
        m.noteKeys(allowed: false, path: .events)
        XCTAssertTrue(specs(m, "touch").contains { $0.kind == .warning })
        m.noteKeys(allowed: true, path: .events)
        XCTAssertFalse(specs(m, "touch").contains { $0.kind == .warning })
        m.noteKeys(allowed: false, path: .events)
        m.setTouch(.mode(.off))
        XCTAssertFalse(specs(m, "touch").contains { $0.kind == .warning })
    }

    // MARK: Picks are saved in the profile

    func testEveryPickIsSavedInTheActiveProfileAndTheMappingFollows() throws {
        let dir = folder()
        let m = model(dir)
        XCTAssertEqual(m.touchSettings, .standard)
        m.setTouch(.speed(.faster)); m.setTouch(.tapToClick(false)); m.setTouch(.twoFingerScroll(false)); m.setTouch(.natural(.off))
        XCTAssertEqual(m.mapping.touch, TouchSettings(speed: .faster, tapToClick: false, twoFingerScroll: false, naturalScrolling: false))
        let saved = try XCTUnwrap(try ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")).loadStrict())
        let mine = try XCTUnwrap(saved.view(for: "omega")?.profiles.first)
        XCTAssertEqual(mine.touch, TouchSettings(speed: .faster, tapToClick: false, twoFingerScroll: false, naturalScrolling: false))
        // A fresh page reads it back.
        XCTAssertEqual(model(dir).touchSettings, mine.touch)
        // Back to the standard settings: no field in the file.
        for c: TouchChoice in [.speed(.medium), .tapToClick(true), .twoFingerScroll(true), .natural(.mac)] { m.setTouch(c) }
        let again = try XCTUnwrap(try ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")).loadStrict())
        XCTAssertNil(again.view(for: "omega")?.profiles.first?.touch)
    }

    func testAPickIsPerProfileAndNeverTouchesTheEnvisionsProfiles() throws {
        let dir = folder()
        let envisionFile = ProfilesFile(profiles: [Profile(id: "E1", name: "Default", outputs: ["g1": .pad(.y)])], otherApps: ["E1"])
        let store = ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json"))
        store.save(envisionFile)
        let before = try Data(contentsOf: dir.appendingPathComponent("envision-pro-profiles.json"))
        let m = model(dir)
        XCTAssertNotEqual(before.count, 0)
        m.setTouch(.mode(.off))
        let saved = try XCTUnwrap(try store.loadStrict())
        XCTAssertEqual(saved.profile(id: "E1"), envisionFile.profile(id: "E1"), "the Envision's profile is as it was")
        XCTAssertNil(saved.profile(id: "E1")?.touch)
        XCTAssertEqual(saved.view(for: "omega")?.profiles.first?.touch?.mode, .off)
    }

    func testOnlyChoosingTrackpadAsksMacOSAndOnlyWhileItHasNotBeenToldItMay() {
        let m = model()
        m.noteKeys(allowed: false, path: .events)
        XCTAssertTrue(m.touchPickAsksPermission(.mode(.trackpad)))
        for c: TouchChoice in [.mode(.off), .mode(.playstation), .speed(.fast), .tapToClick(false)] { XCTAssertFalse(m.touchPickAsksPermission(c)) }
        m.noteKeys(allowed: true, path: .events)
        XCTAssertFalse(m.touchPickAsksPermission(.mode(.trackpad)))
        m.noteKeys(allowed: false, path: .driver)
        XCTAssertFalse(m.touchPickAsksPermission(.mode(.trackpad)), "the driver's mouse needs no permission")
    }

    func testAPageThatDoesNotOwnTheEngineChangesNothing() {
        let m = model()
        m.displayOnly = true
        m.setTouch(.mode(.off))
        XCTAssertEqual(m.touchSettings, .standard)
    }

    // MARK: The halves' wording

    func testTheHalvesSayLeftClickAsATrackpadInTrackpadAndTouchpadClickOtherwise() throws {
        let m = model()
        for id in ["touchpad_left", "touchpad_right"] {
            let reset = try XCTUnwrap(specs(m, id).first { $0.kind == .reset })
            XCTAssertEqual(reset.title, "As the controller sends it (left click, as a trackpad)", id)
        }
        XCTAssertTrue(m.label(for: control("touchpad_left")).tooltip.hasPrefix("Touchpad left sends: a left click, or a right click with two fingers on the pad"))
        for mode in [TouchSettings.Mode.playstation, .off] {
            m.setTouch(.mode(mode))
            XCTAssertEqual(try XCTUnwrap(specs(m, "touchpad_left").first { $0.kind == .reset }).title,
                           "As the controller sends it (touchpad click)", "\(mode)")
            XCTAssertTrue(m.label(for: control("touchpad_left")).tooltip.hasPrefix("Touchpad left sends: the touchpad click"))
        }
    }

    func testAHalfWithItsOwnPickIsTheTrackpadsNoMoreAndItsTooltipSaysThePick() {
        let m = model()
        m.setOutput(.mouse(.right), for: "touchpad_left")
        XCTAssertFalse(m.mapping.isTrackpadClick("touchpad_left"))
        XCTAssertTrue(m.mapping.isTrackpadClick("touchpad_right"))
        XCTAssertEqual(m.label(for: control("touchpad_left")).tooltip, "Touchpad left sends: Right click")
        let plan = TouchPlan(mapping: m.mapping, halves: omega.touchControls)
        XCTAssertEqual(plan.pickedHalves, [true, false])
    }

    func testTheEnvisionsMenusAndLabelsAreUnchanged() {
        let a = RemapMenuModel(controlID: "a", label: "A", kind: .button, mapping: .default)
        XCTAssertNil(ControlMapping.default.touch)
        XCTAssertFalse(a.itemSpecs().contains { $0.title.contains("Touch") })
        XCTAssertEqual(RemapLabel(label: "A", id: "a", mapping: .default, mode: .live).fullText, "A")
    }
}
