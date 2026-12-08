import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// The Omega's Mapping menu reaches the Envision's key-pick window ("Choose on the keyboard…" → `RemapMenuPresenter.openKeyWindow` →
/// `KeyWindowController`, the one code), "Use" saves the key into the Omega's own active profile, and a click right after the switch to Mapping
/// asks the presenter for the menu (a test cannot pop a real menu, so the presenter has no anchor here and its pop only logs).
@MainActor
final class ListedMappingKeyWindowTests: XCTestCase {
    private var dir: URL!
    private var windows: [NSWindow] = []
    private var recent: [String]?
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-omega-keywin-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        recent = UserDefaults.standard.stringArray(forKey: RecentKeys.defaultsKey)      // "Use" remembers the key in this test process's defaults
    }

    override func tearDown() {
        for w in windows { w.orderOut(nil) }
        windows = []
        UserDefaults.standard.set(recent, forKey: RecentKeys.defaultsKey)
        try? FileManager.default.removeItem(at: dir)
    }

    private var files: DeviceFiles { DeviceFiles.device("omega").inFolder(dir) }
    private var library: ProfilesStore { ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")) }
    private func model() -> ListedMappingModel {
        ListedMappingModel(description: omega, layout: layout,
                           stores: ListedMappingStores(files: files, mapping: MappingStore(files: files), profiles: library, state: .forDevice(files)))
    }

    private func flatten(_ specs: [RemapMenuItemSpec]) -> [RemapMenuItemSpec] { specs.flatMap { [$0] + flatten($0.children) } }

    func testAGKeysAndAStandardControlsMenuHaveKeyboardWithChooseOnTheKeyboard() throws {
        let m = model()
        for id in ["g1", "a"] {
            let specs = try XCTUnwrap(m.menuSpecs(for: try XCTUnwrap(layout.control(id: id)), recentKeys: []))
            let keyboard = try XCTUnwrap(specs.first { $0.kind == .submenu && $0.title == "Keyboard" }, id)
            let choose = try XCTUnwrap(keyboard.children.last, id)
            XCTAssertEqual(choose.title, "Choose on the keyboard…", id)
            XCTAssertEqual(choose.pick, .chooseKey, id)
        }
    }

    func testTheOmegasKeyboardSubmenuIsTheEnvisionsOwn() throws {
        // Both menus build the submenu with the one `RemapMenuPicks.keyboard()`; with the same current key and recent keys they are the same rows.
        let m = model()
        let omegaSpecs = try XCTUnwrap(m.menuSpecs(for: try XCTUnwrap(layout.control(id: "a")), recentKeys: []))
        let envision = RemapMenuModel(controlID: "a", label: "A", kind: .button, mapping: .default, labelOf: { $0 }, developer: false,
                                      keysAllowed: true, recentKeys: []).itemSpecs()
        XCTAssertEqual(omegaSpecs.first { $0.title == "Keyboard" }, envision.first { $0.title == "Keyboard" })
    }

    func testChoosingOnTheKeyboardOpensTheSharedKeyWindowAndUseSavesIntoTheOmegasActiveProfile() throws {
        // The owner's library: the Envision's profiles and one Omega profile that is active.
        library.save(ProfilesFile(profiles: [Profile(id: "E1", name: "Default", colour: "#00FF00", outputs: ["g1": .pad(.y)]),
                                             Profile(id: "O1", name: "Default", colour: "#00FF00", device: "omega"),
                                             Profile(id: "O2", name: "Raid", colour: "#FF0000", device: "omega")], otherApps: ["E1", "O1", "O2"]))
        let m = model()
        m.noteKeys(allowed: true, path: nil)                                  // no permission dialog from the test
        m.adoptActiveProfile(id: "O2")
        let presenter = RemapMenuPresenter()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        windows.append(window)
        XCTAssertNil(presenter.keyWindowModel)
        // What the menu's target does for .chooseKey, which is `openKeyWindow` itself (one code for both controllers).
        presenter.openKeyWindow(controlID: "g1", label: "G1", device: m, over: window)
        let keyWindow = try XCTUnwrap(presenter.keyWindowModel, "the key window is open")
        XCTAssertEqual(keyWindow.title, "G1 sends a key")
        XCTAssertTrue(keyWindow.keysAllowed)
        keyWindow.typed(keyCode: 13, held: [])                                // W
        keyWindow.use()
        XCTAssertNil(presenter.keyWindowModel, "Use closes it")
        let chord = try XCTUnwrap(KeyChord.key(26))                           // HID usage of W
        let saved = try XCTUnwrap(try library.loadStrict())
        XCTAssertEqual(saved.profile(id: "O2")?.outputs["g1"], .key(chord), "into the Omega's active profile")
        XCTAssertNil(saved.profile(id: "O1")?.outputs["g1"], "not its other profile")
        XCTAssertEqual(saved.profile(id: "E1")?.outputs["g1"], .pad(.y), "and never the Envision's")
        XCTAssertEqual(m.mapping.effectiveOutput("g1"), .key(chord))
    }

    func testAClickRightAfterTheSwitchToMappingAsksThePresenterForTheMenuAndNotBefore() async throws {
        let m = model()
        let presenter = RemapMenuPresenter()
        let g1 = try XCTUnwrap(layout.control(id: "g1"))
        func drawing() -> ListedMappingDrawing {
            ListedMappingDrawing(model: m, presenter: presenter, mapping: m.mapping, isMapping: m.isRemapping, selected: m.remapMenuControl)
        }
        drawing().click(g1, side: .front, at: .zero)
        XCTAssertFalse(presenter.pending, "the live view opens nothing")
        XCTAssertTrue(m.beginRemapping())
        drawing().click(g1, side: .front, at: .zero)                          // a label's click and a button zone's click are this one call
        XCTAssertTrue(presenter.pending, "Mapping on: the menu is asked for at once")
        for _ in 0..<5 where presenter.pending { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(presenter.pending, "and the pop ran (it has no anchor in this test, so it only logs)")
        XCTAssertFalse(presenter.isOpen)
        XCTAssertNil(m.remapMenuControl)
    }
}
