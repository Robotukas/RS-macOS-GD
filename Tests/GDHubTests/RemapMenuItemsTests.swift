import XCTest
import AppKit
@testable import GDHub

@MainActor
final class RemapMenuItemsTests: XCTestCase {
    private func specs(_ id: String, _ m: ControlMapping = .default, developer: Bool = false, allowed: Bool = true,
                       recent: [KeyChord] = []) throws -> [RemapMenuItemSpec] {
        let layout = try XCTUnwrap(ControlLayout.loadFromBundle())
        let c = try XCTUnwrap(layout.control(id: id))
        return RemapMenuModel(controlID: id, label: c.label, kind: c.kind, mapping: m, developer: developer, keysAllowed: allowed,
                              recentKeys: recent).itemSpecs()
    }

    private func kinds(_ s: [RemapMenuItemSpec]) -> [RemapMenuItemSpec.Kind] { s.map(\.kind) }
    private func submenu(_ s: [RemapMenuItemSpec], _ title: String) throws -> RemapMenuItemSpec {
        try XCTUnwrap(s.first { $0.kind == .submenu && $0.title == title }, title)
    }
    private func key(_ usage: UInt16, _ m: KeyModifiers = []) throws -> KeyChord { try XCTUnwrap(KeyChord.key(usage, m)) }

    // MARK: Order

    func testG1MenuOrder() throws {
        let s = try specs("g1")
        XCTAssertEqual(s.first, RemapMenuItemSpec(kind: .header, title: "G1 sends", isEnabled: false))
        // header, the four submenus, a separator, Nothing; no Re-learn item, no Reset (nothing is remapped), no footnote (not a developer)
        XCTAssertEqual(kinds(s), [.header, .submenu, .submenu, .submenu, .submenu, .separator, .entry])
        XCTAssertEqual(s.filter { $0.kind == .submenu }.map(\.title), ["Controller", "Media", "Keyboard", "Mouse"])
        XCTAssertEqual(s.last?.title, "Nothing")
        XCTAssertEqual(s.last?.pick, .output(.nothing))
        XCTAssertEqual(s.last?.tags, ["default"])
        XCTAssertNil(s.first { $0.title.hasPrefix("Re-learn") }, "Re-learn moved to the Developer menu")
        // Remapped: Reset to default after Nothing.
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "g1")
        let r = try specs("g1", m)
        XCTAssertEqual(Array(kinds(r).suffix(3)), [.separator, .entry, .reset])
        XCTAssertEqual(r.last?.title, "Reset to default")
        XCTAssertEqual(r.last?.pick, .reset)
    }

    func testControllerSubmenuIsTodaysPadGroupsWithSeparators() throws {
        let c = try submenu(try specs("g1"), "Controller")
        var expected: [RemapMenuItemSpec.Kind] = []
        for (i, n) in [4, 4, 4, 4, 1].enumerated() {
            if i > 0 { expected.append(.separator) }
            expected += Array(repeating: RemapMenuItemSpec.Kind.entry, count: n)
        }
        XCTAssertEqual(kinds(c.children), expected)
        XCTAssertEqual(c.children.filter { $0.kind == .entry }.map(\.title),
                       ["A", "B", "X", "Y", "LB", "RB", "LT", "RT", "View", "Menu", "L3", "R3",
                        "D-pad up", "D-pad down", "D-pad left", "D-pad right", "Guide (Xbox button)"])
        XCTAssertFalse(c.isOn, "G1 sends Nothing")
        XCTAssertNil(c.detail)
    }

    func testMediaSubmenu() throws {
        let m = try submenu(try specs("g1"), "Media")
        XCTAssertEqual(m.children.map(\.title), ["Volume up", "Volume down", "Mute", "Play/Pause", "Next track", "Previous track"])
        XCTAssertEqual(m.children.map(\.pick), [
            .output(.key(KeyChord(page: 12, usage: 0xE9)!)), .output(.key(KeyChord(page: 12, usage: 0xEA)!)),
            .output(.key(KeyChord(page: 12, usage: 0xE2)!)), .output(.key(KeyChord(page: 12, usage: 0xCD)!)),
            .output(.key(KeyChord(page: 12, usage: 0xB5)!)), .output(.key(KeyChord(page: 12, usage: 0xB6)!)),
        ])
    }

    func testMouseSubmenuHasEachButtonWithItsDrawnIcon() throws {
        let m = try submenu(try specs("g1"), "Mouse")
        XCTAssertEqual(m.children.map(\.title), ["Left click", "Right click", "Middle click", "Back", "Forward", "Wheel up", "Wheel down"])
        XCTAssertEqual(m.children.map(\.glyph), [.mouse(.left), .mouse(.right), .mouse(.middle), .mouse(.back), .mouse(.forward),
                                                 .wheel(.up), .wheel(.down)])
        XCTAssertEqual(m.children.last?.pick, .output(.wheel(.down)))
    }

    func testKeyboardSubmenuHoldsTheCurrentKeyRecentKeysAndChoose() throws {
        // Nothing picked, nothing used lately: only "Choose on the keyboard…".
        var k = try submenu(try specs("g1"), "Keyboard")
        XCTAssertEqual(k.children.map(\.title), ["Choose on the keyboard…"])
        XCTAssertEqual(k.children.first?.pick, .chooseKey)
        // Up to five recent keys, never the current one, then a separator and Choose.
        let recent = try [key(26), key(8), key(43), key(41), key(30), key(31), key(32)]
        k = try submenu(try specs("g1", recent: recent), "Keyboard")
        XCTAssertEqual(k.children.map(\.title), ["W", "E", "Tab", "Esc", "1", "", "Choose on the keyboard…"])
        XCTAssertEqual(k.children[5].kind, .separator)
        XCTAssertTrue(k.children.prefix(5).allSatisfy { !$0.isOn })
        // With a current key: it is first and ticked; the row is ticked and shows the key as symbols in grey.
        var m = ControlMapping.default
        m.setOutput(.key(try key(26, .shift)), for: "g1")
        let s = try specs("g1", m, recent: try [key(26, .shift), key(8)])
        k = try submenu(s, "Keyboard")
        XCTAssertEqual(k.children.map(\.title), ["⇧ W", "E", "", "Choose on the keyboard…"])
        XCTAssertTrue(k.children[0].isOn)
        XCTAssertEqual(k.children[0].pick, .output(.key(try key(26, .shift))))
        XCTAssertTrue(k.isOn)
        XCTAssertEqual(k.detail, .text("⇧W"))
        XCTAssertFalse(try submenu(s, "Controller").isOn)
        XCTAssertFalse(try submenu(s, "Mouse").isOn)
        // A tick is on exactly one submenu row, and Nothing is no longer ticked.
        XCTAssertEqual(s.filter { $0.kind == .submenu && $0.isOn }.count, 1)
        XCTAssertFalse(try XCTUnwrap(s.last { $0.pick == .output(.nothing) }).isOn)
    }

    func testTheSubmenuHoldingThePickIsTickedAndShowsTheSymbol() throws {
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "g1")
        var s = try specs("g1", m)
        XCTAssertTrue(try submenu(s, "Controller").isOn)
        XCTAssertEqual(try submenu(s, "Controller").detail, .text("Y"))
        XCTAssertTrue(try submenu(s, "Controller").children.first { $0.title == "Y" }?.isOn == true)
        m.setOutput(.key(try XCTUnwrap(KeyChord(page: 12, usage: 0xCD))), for: "g1")
        s = try specs("g1", m)
        XCTAssertTrue(try submenu(s, "Media").isOn)
        XCTAssertEqual(try submenu(s, "Media").detail, .symbol("playpause"))
        XCTAssertTrue(try submenu(s, "Media").children.first { $0.title == "Play/Pause" }?.isOn == true)
        XCTAssertFalse(try submenu(s, "Keyboard").isOn, "a media key is not in the Keyboard submenu")
        m.setOutput(.wheel(.up), for: "g1")
        s = try specs("g1", m)
        XCTAssertTrue(try submenu(s, "Mouse").isOn)
        XCTAssertEqual(try submenu(s, "Mouse").detail, .wheel(.up))
        m.setOutput(.mouse(.back), for: "g1")
        XCTAssertEqual(try submenu(try specs("g1", m), "Mouse").detail, .mouse(.back))
    }

    func testTriggersSayTheyFireWhenPulledPastHalf() throws {
        for id in ["lt", "rt"] {
            let s = try specs(id)
            XCTAssertEqual(kinds(s).prefix(7), [.header, .submenu, .submenu, .submenu, .submenu, .footer, .separator])
            XCTAssertEqual(s[5].title, "Keyboard, Media and Mouse: sent when pulled past half.")
            XCTAssertFalse(s[5].isEnabled)
        }
        XCTAssertNil(try specs("g1").first { $0.kind == .footer }, "only triggers")
    }

    func testPermissionWarningSitsUnderTheRowsWhileNotAllowed() throws {
        let s = try specs("a", allowed: false)
        XCTAssertEqual(kinds(s), [.header, .submenu, .submenu, .submenu, .submenu, .warning, .separator, .entry])
        XCTAssertEqual(s[5].title, "Needs your OK in System Settings → Privacy & Security → \(PostEventPermission.listName) first. Until then this does nothing.")
        XCTAssertFalse(s[5].isEnabled)
        XCTAssertNil(try specs("a", allowed: true).first { $0.kind == .warning })
        // A trigger: its line first, then the warning.
        XCTAssertEqual(kinds(try specs("lt", allowed: false)).filter { $0 == .footer || $0 == .warning }, [.footer, .warning])
    }

    func testVolumeKeyMenuStartsWithTheBuiltInEntryAndANote() throws {
        let s = try specs("g3")
        XCTAssertEqual(Array(s.prefix(4).map(\.kind)), [.header, .note, .entry, .separator])
        XCTAssertEqual(s[1].title, "Mapped: G3 no longer changes the volume.")
        XCTAssertFalse(s[1].isEnabled)
        XCTAssertEqual(s[2].title, "Volume up (built in)")
        XCTAssertEqual(s[2].tags, ["default"])
        XCTAssertTrue(s[2].isOn)
        XCTAssertEqual(s[2].pick, .output(.builtIn))
        XCTAssertEqual(Array(kinds(s)[4...]), [.submenu, .submenu, .submenu, .submenu, .separator, .entry])
    }

    func testTicksTagsAndNothingOnAPad() throws {
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "g1")
        let s = try specs("g1", m)
        let y = try XCTUnwrap(try submenu(s, "Controller").children.first { $0.title == "Y" })
        XCTAssertTrue(y.isOn)
        let nothing = try XCTUnwrap(s.last { $0.pick == .output(.nothing) })
        XCTAssertEqual(nothing.tags, ["default"], "Nothing is G1's default")
        XCTAssertFalse(nothing.isOn)
        XCTAssertNil(try specs("g1").first { $0.kind == .reset }, "nothing to reset: no item, not a greyed one")
        let reset = try XCTUnwrap(s.first { $0.kind == .reset })
        XCTAssertTrue(reset.isEnabled)
    }

    // MARK: Developer wording

    func testAppDrivesTagsAndFootnoteShowOnlyForADeveloper() throws {
        let plain = try specs("g1")
        XCTAssertNil(plain.first { $0.kind == .footnote }, "not a developer: no footnote")
        let lt = try XCTUnwrap(try submenu(plain, "Controller").children.first { $0.title == "LT" })
        XCTAssertTrue(lt.tags.isEmpty, "not a developer: no \"App drives\" tag")
        let dev = try specs("g1", developer: true)
        let devLT = try XCTUnwrap(try submenu(dev, "Controller").children.first { $0.title == "LT" })
        XCTAssertEqual(devLT.tags, [RemapMenuModel.limitTag], "a button cannot pull a trigger on the driver yet")
        let foot = try XCTUnwrap(dev.first { $0.kind == .footnote })
        XCTAssertEqual(foot.title, RemapMenuModel.footnoteText)
        XCTAssertFalse(foot.isEnabled)
        // No spec of a plain menu mentions the driver.
        func texts(_ list: [RemapMenuItemSpec]) -> [String] { list.flatMap { [$0.title] + $0.tags + texts($0.children) } }
        for id in ControlMapping.remappableIDs + ControlMapping.stickIDs {
            for t in texts(try specs(id)) {
                XCTAssertFalse(t.contains("App drives") || t.contains("driver") || t.contains("Driven"), "\(id): \(t)")
            }
        }
    }

    func testPaddleMenuIsAFullMenuWithControllersProfileFirstAndTheNote() throws {
        let paddle = try specs("paddle_outer_left", developer: true)
        XCTAssertEqual(Array(paddle.prefix(4).map(\.kind)), [.header, .note, .entry, .separator])
        XCTAssertEqual(paddle[0].title, "Paddle outer left sends")
        XCTAssertEqual(paddle[1].title, RemapMenuModel.controllersProfileNote)
        XCTAssertFalse(paddle[1].isEnabled)
        XCTAssertEqual(paddle[2].title, "Controller's profile (built in)")
        XCTAssertEqual(paddle[2].tags, ["default"])
        XCTAssertTrue(paddle[2].isOn)
        XCTAssertEqual(paddle[2].pick, .output(.builtIn))
        // The tail: Nothing (marked for a developer), then the footnote after a separator; no Reset item while the key is on Controller's profile.
        XCTAssertEqual(Array(kinds(paddle).suffix(4)), [.separator, .entry, .separator, .footnote])
        // Remapped: the tail gains Reset to default, and the second note is the remapped-key one.
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "paddle_outer_left")
        let remapped = try specs("paddle_outer_left", m, developer: true)
        XCTAssertEqual(remapped[1].title, RemapMenuModel.remappedKeyNote)
        XCTAssertEqual(remapped.last { $0.kind != .separator }?.kind, .reset, "the mapping already has its limit: no footnote")
        // Every pick but Controller's profile carries the App-drives tag at level 1 (for a developer).
        for spec in try submenu(paddle, "Controller").children where spec.kind == .entry {
            XCTAssertTrue(spec.tags.contains(RemapMenuModel.limitTag), spec.title)
        }
    }

    // MARK: A stick

    func testStickMenuOrderAndWording() throws {
        let s = try specs("right_stick")
        XCTAssertEqual(kinds(s), [.header, .entry, .separator, .section, .submenu, .entry, .entry, .footer])
        XCTAssertEqual(s[0].title, "Right stick sends")
        XCTAssertEqual(s[1].title, "Right stick")
        XCTAssertEqual(s[1].tags, ["default"])
        XCTAssertTrue(s[1].isOn)
        XCTAssertEqual(s[1].pick, .output(.nothing))
        XCTAssertEqual(s[3].title, "Keyboard and mouse")
        XCTAssertEqual(s[4].title, "Mouse pointer")
        XCTAssertEqual(s[4].children.map(\.title), ["Slow", "Medium", "Fast"])
        XCTAssertEqual(s[4].children.map(\.pick), [.output(.pointer(.slow)), .output(.pointer(.medium)), .output(.pointer(.fast))])
        XCTAssertFalse(s[4].isOn)
        XCTAssertEqual(s[5].title, "W A S D keys")
        XCTAssertEqual(s[5].pick, .output(.stickKeys(.wasd)))
        XCTAssertEqual(s[6].title, "Arrow keys")
        XCTAssertEqual(s[6].pick, .output(.stickKeys(.arrows)))
        XCTAssertEqual(s[7].title, "Pressing the stick in is R3, with its own menu.")
        XCTAssertEqual(try specs("left_stick").last?.title, "Pressing the stick in is L3, with its own menu.")
        XCTAssertNil(s.first { $0.kind == .reset }, "at its default: no Reset")
    }

    func testStickTicksTheSpeedAndOffersResetAndTheWarning() throws {
        var m = ControlMapping.default
        m.setOutput(.pointer(.medium), for: "right_stick")
        let s = try specs("right_stick", m, allowed: false)
        XCTAssertEqual(kinds(s), [.header, .entry, .separator, .section, .submenu, .entry, .entry, .warning, .footer, .separator, .reset])
        let pointer = try submenu(s, "Mouse pointer")
        XCTAssertTrue(pointer.isOn)
        XCTAssertEqual(pointer.detail, .text("medium"))
        XCTAssertEqual(pointer.children.filter(\.isOn).map(\.title), ["Medium"])
        XCTAssertFalse(s[1].isOn)
        m.setOutput(.stickKeys(.arrows), for: "right_stick")
        let k = try specs("right_stick", m)
        XCTAssertEqual(k.filter(\.isOn).map(\.title), ["Arrow keys"])
        XCTAssertFalse(try submenu(k, "Mouse pointer").isOn)
    }

    func testOtherControlsOnTheDrawingGetOnlyAHeader() throws {
        let model = RemapMenuModel(controlID: "guide", label: "Guide", kind: .button, mapping: .default)
        XCTAssertEqual(model.kind, .unsupported)
        XCTAssertEqual(kinds(model.itemSpecs()), [.header])
    }

    // MARK: The native menu

    func testNativeMenuMirrorsTheSpecs() throws {
        var picks: [RemapPick] = []
        let target = RemapMenuTarget { picks.append($0) }
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "g2")
        let list = try specs("g2", m, developer: true)
        let menu = RemapNSMenuBuilder.menu(for: list, target: target)
        XCTAssertFalse(menu.autoenablesItems, "the header, notes and Reset have their own enabled flags")
        XCTAssertEqual(menu.items.count, list.count)
        for (item, spec) in zip(menu.items, list) {
            switch spec.kind {
            case .separator:
                XCTAssertTrue(item.isSeparatorItem)
            case .header, .section:
                XCTAssertFalse(item.isEnabled, spec.title)
            case .note, .conflict, .footnote, .footer, .warning:
                XCTAssertFalse(item.isEnabled, spec.title)
                XCTAssertNotNil(item.view, "a note wraps in its own view")
            case .submenu:
                XCTAssertNotNil(item.submenu, "\(spec.title) opens a native submenu to the side")
                XCTAssertEqual(item.submenu?.items.count, spec.children.count)
                XCTAssertEqual(item.state == .on, spec.isOn, spec.title)
            case .entry, .reset:
                XCTAssertEqual(item.isEnabled, spec.isEnabled, spec.title)
                XCTAssertEqual(item.state == .on, spec.isOn, spec.title)
                XCTAssertTrue(item.target === target)
                XCTAssertEqual((item.representedObject as? RemapPickBox)?.pick, spec.pick, "each item carries its pick")
                if spec.tags.isEmpty { XCTAssertEqual(item.title, spec.title) }
                if !spec.tags.isEmpty {
                    let shown = try XCTUnwrap(item.attributedTitle?.string)
                    XCTAssertTrue(shown.hasPrefix(spec.title))
                    for tag in spec.tags { XCTAssertTrue(shown.contains(tag), shown) }
                }
            }
        }
        // Choosing an item delivers its pick to the target (Y is inside Controller ▸).
        let controller = try XCTUnwrap(menu.items.first { $0.title.hasPrefix("Controller") }?.submenu)
        let y = try XCTUnwrap(controller.items.first { ($0.representedObject as? RemapPickBox)?.pick == .output(.pad(.y)) })
        _ = target.perform(#selector(RemapMenuTarget.choose(_:)), with: y)
        let reset = try XCTUnwrap(menu.items.first { ($0.representedObject as? RemapPickBox)?.pick == .reset })
        _ = target.perform(#selector(RemapMenuTarget.choose(_:)), with: reset)
        XCTAssertEqual(picks, [.output(.pad(.y)), .reset])
        // The tick is on Y, inside the Controller submenu, whose row is ticked too.
        XCTAssertEqual(controller.items.filter { $0.state == .on }.map(\.title), ["Y"])
        XCTAssertEqual(menu.items.filter { $0.state == .on }.map { $0.title.hasPrefix("Controller") }, [true])
        XCTAssertEqual(menu.items.first { $0.title.hasPrefix("Controller") }?.attributedTitle?.string.hasSuffix("Y"), true, "the pick in grey on the row")
    }

    func testNativeMouseRowsCarryTheirDrawnIconAndTheRowShowsThePick() throws {
        var m = ControlMapping.default
        m.setOutput(.wheel(.up), for: "g1")
        let menu = RemapNSMenuBuilder.menu(for: try specs("g1", m), target: RemapMenuTarget { _ in })
        let mouseRow = try XCTUnwrap(menu.items.first { $0.title.hasPrefix("Mouse") })
        XCTAssertEqual(mouseRow.state, .on)
        XCTAssertTrue(mouseRow.attributedTitle?.string.contains("\u{FFFC}") == true, "the picture of the wheel after the title (a text attachment)")
        let items = try XCTUnwrap(mouseRow.submenu).items
        XCTAssertEqual(items.map(\.title), ["Left click", "Right click", "Middle click", "Back", "Forward", "Wheel up", "Wheel down"])
        for item in items {
            let image = try XCTUnwrap(item.image, item.title)
            XCTAssertTrue(image.isTemplate, "\(item.title): it takes the menu's text colour")
        }
        XCTAssertEqual(items.filter { $0.state == .on }.map(\.title), ["Wheel up"])
        // Keyboard: Choose on the keyboard… delivers its pick.
        var picks: [RemapPick] = []
        let target = RemapMenuTarget { picks.append($0) }
        let kb = try XCTUnwrap(RemapNSMenuBuilder.menu(for: try specs("g1"), target: target).items.first { $0.title == "Keyboard" }?.submenu)
        let choose = try XCTUnwrap(kb.items.last)
        XCTAssertEqual(choose.title, "Choose on the keyboard…")
        _ = target.perform(#selector(RemapMenuTarget.choose(_:)), with: choose)
        XCTAssertEqual(picks, [.chooseKey])
    }

    func testConflictNoteIsASecondDisabledNoteInTheWarningColour() throws {
        var m = ControlMapping.default
        m.physicalBits["dpad_right"] = 1
        m.setOutput(.pad(.y), for: "paddle_outer_right")
        let layout = try XCTUnwrap(ControlLayout.loadFromBundle())
        let c = try XCTUnwrap(layout.control(id: "paddle_outer_right"))
        let model = RemapMenuModel(controlID: c.id, label: c.label, kind: c.kind, mapping: m,
                                   labelOf: { layout.control(id: $0)?.label ?? $0 })
        let list = model.itemSpecs()
        XCTAssertEqual(Array(list.prefix(3).map(\.kind)), [.header, .note, .conflict])
        XCTAssertEqual(list[1].title, RemapMenuModel.remappedKeyNote)
        XCTAssertEqual(list[2].title, "D-pad right was learned with Paddle outer right's signal: re-learn D-pad right.")
        XCTAssertFalse(list[2].isEnabled)
        XCTAssertTrue(list[2].tags.isEmpty, "no limit tag on the conflict note")
        let menu = RemapNSMenuBuilder.menu(for: list, target: RemapMenuTarget { _ in })
        let item = menu.items[2]
        XCTAssertFalse(item.isEnabled)
        let label = try XCTUnwrap(item.view?.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(label.stringValue, list[2].title)
        XCTAssertEqual(label.textColor?.usingColorSpace(.sRGB), RemapNSMenuBuilder.warningColor.usingColorSpace(.sRGB))
        // The ordinary note keeps its own colour.
        let note = try XCTUnwrap(menu.items[1].view?.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(note.textColor, .systemOrange)
    }

    func testPresenterPopsNothingWithoutAnAnchorAndTheModeOff() throws {
        let d = EnvisionProDevice(layout: try XCTUnwrap(ControlLayout.loadFromBundle()), store: MappingStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-presenter-\(UUID().uuidString).json")))
        let presenter = RemapMenuPresenter()
        presenter.present(controlID: "g1", side: .front, at: .zero, device: d)      // not in Mapping: refused at once
        XCTAssertFalse(presenter.isOpen)
        XCTAssertNil(presenter.anchor(for: .front))
        let anchor = RemapAnchorView()
        presenter.register(anchor, side: .front)
        XCTAssertTrue(presenter.anchor(for: .front) === anchor)
        XCTAssertTrue(anchor.isFlipped)
        XCTAssertNil(anchor.hitTest(NSPoint(x: 1, y: 1)), "the anchor never takes a click")
    }

    /// The fault of 2026-11-10: a second drawing of the same side (Developer mode's) registered its anchor and went away;
    /// the first drawing's anchor was forgotten, so no menu opened afterwards.
    func testPresenterKeepsTheOlderAnchorWhenANewerOneGoesAway() {
        let presenter = RemapMenuPresenter()
        let first = RemapAnchorView()
        presenter.register(first, side: .front)
        autoreleasepool {
            let second = RemapAnchorView()
            presenter.register(second, side: .front)
            XCTAssertTrue(presenter.anchor(for: .front) === second)
        }
        XCTAssertTrue(presenter.anchor(for: .front) === first, "the older drawing's anchor is still known")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let third = RemapAnchorView()
        presenter.register(third, side: .front)
        window.contentView?.addSubview(first)
        XCTAssertTrue(presenter.anchor(for: .front) === first, "an anchor in a window wins over a newer one that is not")
    }
}
