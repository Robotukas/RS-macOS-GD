import XCTest
@testable import GDHub

/// The key window's logic (`KeyChoice`, the on-screen keyboard table, typed keys) and the recent keys. No window is opened.
@MainActor
final class KeyWindowTests: XCTestCase {
    private func usage(_ name: String) -> UInt16 { KeyTable.keyboardNames.first { $0.value == name }!.key }

    // MARK: The chord

    func testNothingChosenGivesNoChordAndNoButtons() {
        let c = KeyChoice()
        XCTAssertFalse(c.hasAny, "Clear and Use show only once something is chosen")
        XCTAssertNil(c.chord)
        XCTAssertNil(c.display)
        XCTAssertNil(c.waitText)
    }

    func testModifiersToggleAndStayLit() {
        var c = KeyChoice()
        c.toggle(.shift)
        c.toggle(.command)
        XCTAssertEqual(c.modifiers, [.shift, .command])
        XCTAssertTrue(c.hasAny)
        c.choose(usage: usage("W"))
        XCTAssertEqual(c.modifiers, [.shift, .command], "choosing a key leaves them lit")
        XCTAssertEqual(c.chord, KeyChord.key(usage("W"), [.shift, .command]))
        XCTAssertEqual(c.display, "⇧ ⌘ W")
        c.toggle(.shift)
        XCTAssertEqual(c.chord, KeyChord.key(usage("W"), .command))
        c.choose(usage: usage("Tab"))
        XCTAssertEqual(c.display, "⌘ Tab", "a second key replaces the first")
    }

    func testOnlyModifiersLitIsAModifierOnlyChord() throws {
        var c = KeyChoice()
        c.toggle(.shift)
        let chord = try XCTUnwrap(c.chord)
        XCTAssertTrue(chord.isModifierOnly)
        XCTAssertEqual(chord, KeyChord.modifiersOnly(.shift))
        XCTAssertEqual(c.display, "⇧")
        XCTAssertEqual(c.waitText, "+ a key, or Use for ⇧ alone")
        c.toggle(.control)
        XCTAssertEqual(c.waitText, "+ a key, or Use for ⌃ ⇧ alone")
        c.choose(usage: 4)
        XCTAssertNil(c.waitText)
    }

    func testClearEmptiesEverything() {
        var c = KeyChoice()
        c.toggle(.option)
        c.choose(usage: 4)
        c.clear()
        XCTAssertEqual(c, KeyChoice())
        XCTAssertFalse(c.hasAny)
    }

    func testTheWindowOpensOnTheCurrentKey() throws {
        let current = try XCTUnwrap(KeyChord.key(usage("W"), .shift))
        XCTAssertEqual(KeyChoice(chord: current).chord, current)
        let only = try XCTUnwrap(KeyChord.modifiersOnly([.shift, .control]))
        XCTAssertEqual(KeyChoice(chord: only).chord, only)
        XCTAssertNil(KeyChoice(chord: try XCTUnwrap(KeyChord(page: 12, usage: 0xE9))).chord, "a media key is not a key of this window")
        XCTAssertNil(KeyChoice(chord: nil).chord)
    }

    // MARK: Typed keys

    func testATypedKeyLightsTheModifiersHeldWithIt() {
        var c = KeyChoice()
        XCTAssertNil(c.typed(virtualKeyCode: 0x0D, held: [.shift]))            // ⇧ W
        XCTAssertEqual(c.chord, KeyChord.key(usage("W"), .shift))
        // With none held the lit modifiers stay (they were clicked).
        XCTAssertNil(c.typed(virtualKeyCode: 0x30, held: []))                  // Tab
        XCTAssertEqual(c.chord, KeyChord.key(usage("Tab"), .shift))
        XCTAssertNil(c.typed(virtualKeyCode: 0x24, held: [.command]))          // ⌘ Return
        XCTAssertEqual(c.chord, KeyChord.key(usage("Return"), .command), "the held ones replace the lit ones")
    }

    func testAHeldModifierLightsAndNeverGoesDarkByItself() {
        var c = KeyChoice()
        c.modifiersPressed([.shift])
        c.modifiersPressed([.command])
        XCTAssertEqual(c.modifiers, [.shift, .command])
        c.modifiersPressed([])
        XCTAssertEqual(c.modifiers, [.shift, .command])
    }

    func testAKeyTheWindowDoesNotOfferIsSaidSo() {
        var c = KeyChoice()
        XCTAssertEqual(c.typed(virtualKeyCode: 0x39, held: []), KeyChoice.notOffered, "Caps Lock")
        XCTAssertEqual(c.typed(virtualKeyCode: 0x52, held: []), KeyChoice.notOffered, "keypad 0")
        XCTAssertFalse(c.hasAny)
    }

    func testEveryKeyOfTheTableCanBeTypedBack() throws {
        // Every key the board offers has a virtual key code, and the code leads back to a key the board offers.
        for key in KeyboardLayout.main + KeyboardLayout.more {
            guard case .key(let u) = key.action else { continue }
            let code = try XCTUnwrap(KeyCodes.virtualKeyCode(usage: u), key.cap)
            let back = try XCTUnwrap(KeyUsages.usage(forVirtualKeyCode: code), key.cap)
            XCTAssertTrue(KeyboardLayout.sendableUsages.contains(back), key.cap)
        }
        XCTAssertEqual(KeyUsages.usage(forVirtualKeyCode: 0x2A), 49, "the key next to Return: the lower of the two usages")
        XCTAssertEqual(KeyUsages.usage(forVirtualKeyCode: 0x0A), 53, "§")
        XCTAssertEqual(KeyUsages.usage(forVirtualKeyCode: 0x32), 100, "`")
    }

    // MARK: The keyboard

    func testTheBoardIsTheBritishISOKeyboardOfTheMockup() {
        let main = KeyboardLayout.main
        func row(_ y: Double) -> [KeyboardKey] { main.filter { $0.y == y }.sorted { $0.x < $1.x } }
        XCTAssertEqual(row(0).map(\.cap), ["esc"] + (1...12).map { "F\($0)" })
        XCTAssertEqual(row(1).map(\.cap), ["§", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "=", "⌫"])
        XCTAssertEqual(row(2).map(\.cap), ["tab", "Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P", "[", "]", "↩"])
        XCTAssertEqual(row(3).map(\.cap), ["caps", "A", "S", "D", "F", "G", "H", "J", "K", "L", ";", "'", "\\"])
        XCTAssertEqual(row(4).map(\.cap), ["⇧", "`", "Z", "X", "C", "V", "B", "N", "M", ",", ".", "/", "⇧"])
        XCTAssertEqual(main.filter { $0.y >= 5 }.sorted { ($0.x, $0.y) < ($1.x, $1.y) }.map(\.cap),
                       ["fn", "⌃", "⌥", "⌘", "", "⌘", "⌥", "←", "↑", "↓", "→"])
        let ret = main.first { $0.id == "return" }
        XCTAssertEqual(ret?.height, 2, "the tall ISO Return")
        XCTAssertEqual(ret?.x, 55)
        XCTAssertEqual(KeyboardLayout.more.map(\.cap),
                       ["F13", "F14", "F15", "F16", "F17", "F18", "F19", "Home", "End", "Page Up", "Page Down", "⌦", "Insert"])
    }

    func testTheRowsAreExactlyAsWideAsTheBoardAndKeysNeverOverlap() {
        for key in KeyboardLayout.main {
            XCTAssertLessThanOrEqual(key.x + key.width, KeyboardLayout.width + 0.001, key.id)
            XCTAssertLessThanOrEqual(key.y + key.height, KeyboardLayout.rows + 0.001, key.id)
        }
        // Rows 1, 2, 3, 4 and 5 fill the board edge to edge (Esc's row is shorter, as on a Mac).
        for y in [1.0, 4.0] {
            let keys = KeyboardLayout.main.filter { $0.y == y }
            XCTAssertEqual(keys.reduce(0) { $0 + $1.width }, KeyboardLayout.width, accuracy: 0.001, "row \(y)")
        }
        let main = KeyboardLayout.main
        for (i, a) in main.enumerated() {
            for b in main[(i + 1)...] {
                let apart = a.x + a.width <= b.x + 0.001 || b.x + b.width <= a.x + 0.001
                    || a.y + a.height <= b.y + 0.001 || b.y + b.height <= a.y + 0.001
                XCTAssertTrue(apart, "\(a.id) overlaps \(b.id)")
            }
        }
    }

    func testEveryKeyOfTheBoardIsSendableOrSaysWhyNot() throws {
        var ids = Set<String>()
        for key in KeyboardLayout.main + KeyboardLayout.more {
            XCTAssertTrue(ids.insert(key.id).inserted, "ids are unique: \(key.id)")
            switch key.action {
            case .key(let u): XCTAssertNotNil(KeyChord.key(u), "\(key.cap) is a key a chord can hold")
            case .modifier(let m): XCTAssertNotNil(KeyChord.modifiersOnly(m))
            case .fn, .capsLock: XCTAssertTrue(key.id == "fn" || key.id == "caps")
            }
        }
        let main = KeyboardLayout.main
        XCTAssertEqual(main.filter { if case .modifier = $0.action { return true } else { return false } }.count, 7, "⇧ ⇧ ⌃ ⌥ ⌘ ⌥ ⌘")
        XCTAssertEqual(main.filter { $0.action == .modifier(.shift) }.count, 2, "left and right the same")
    }

    func testClickingFnOrCapsLockSaysWhyAndChoosesNothing() {
        let model = KeyWindowModel(controlLabel: "G1", current: nil, keysAllowed: true)
        model.click(KeyboardLayout.main.first { $0.id == "fn" }!)
        XCTAssertEqual(model.note, "fn is not sent: on the Mac it only changes what the other keys do.")
        XCTAssertFalse(model.choice.hasAny)
        model.click(KeyboardLayout.main.first { $0.id == "caps" }!)
        XCTAssertEqual(model.note, KeyChoice.capsNote)
        model.click(KeyboardLayout.main.first { $0.id == "command-left" }!)
        XCTAssertEqual(model.note, "")
        XCTAssertEqual(model.choice.modifiers, .command)
    }

    func testTheWindowsWordsAndButtons() {
        let model = KeyWindowModel(controlLabel: "G1", current: nil, keysAllowed: false)
        XCTAssertEqual(model.title, "G1 sends a key")
        XCTAssertEqual(KeyWindowModel.instruction, "Click ⇧ ⌃ ⌥ ⌘ if you want them (they stay lit), then click the key. Or press the key, if macOS lets it through.")
        XCTAssertEqual(KeyWindowModel.keptLines, ["Keys macOS keeps for itself, like ⌘ Tab or ⌘ Space, can be clicked here.",
                                                  "When GDHub sends one, macOS acts on it as if you pressed it."])
        XCTAssertEqual(KeyWindowModel.notAllowedLine, "Until GDHub is on in \(PostEventPermission.listName), this key is not sent.")
        // Use does nothing until something is chosen, then hands over the chord.
        var used: [KeyChord] = []
        model.onUse = { used.append($0) }
        model.use()
        XCTAssertTrue(used.isEmpty)
        model.click(KeyboardLayout.main.first { $0.id == "shift-left" }!)
        model.click(KeyboardLayout.main.first { $0.cap == "W" }!)
        model.use()
        XCTAssertEqual(used, [KeyChord.key(usage("W"), .shift)!])
        model.clear()
        XCTAssertFalse(model.choice.hasAny)
    }

    // MARK: Recent keys

    func testRecentKeysAreNewestFirstWithoutRepeatsAndLimited() throws {
        var list: [KeyChord] = []
        for u in [4, 5, 6, 7, 8, 9, 10] as [UInt16] { list = RecentKeys.adding(try XCTUnwrap(KeyChord.key(u)), to: list) }
        XCTAssertEqual(list.map(\.usage), [10, 9, 8, 7, 6, 5], "six kept")
        list = RecentKeys.adding(try XCTUnwrap(KeyChord.key(7)), to: list)
        XCTAssertEqual(list.map(\.usage), [7, 10, 9, 8, 6, 5], "a key used again moves to the front")
        // The menu lists up to five besides the current key.
        XCTAssertEqual(RecentKeys.menuList(list, current: KeyChord.key(7)).map(\.usage), [10, 9, 8, 6, 5])
        XCTAssertEqual(RecentKeys.menuList(list, current: nil).map(\.usage), [7, 10, 9, 8, 6])
        // A media key is never a recent key.
        let media = try XCTUnwrap(KeyChord(page: 12, usage: 0xE9))
        XCTAssertEqual(RecentKeys.adding(media, to: list), list)
    }

    func testRecentKeysAreKeptInUserDefaultsAndNotInTheOwnersDataFolder() throws {
        let name = "gdhub-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(RecentKeys.load(from: defaults), [])
        let a = try XCTUnwrap(KeyChord.key(26, .shift)), b = try XCTUnwrap(KeyChord.key(43, .command))
        RecentKeys.remember(a, in: defaults)
        RecentKeys.remember(b, in: defaults)
        XCTAssertEqual(RecentKeys.load(from: defaults), [b, a])
        XCTAssertEqual(defaults.stringArray(forKey: RecentKeys.defaultsKey), ["7:43+command", "7:26+shift"])
        // A damaged entry is dropped, not fatal.
        defaults.set(["7:26+shift", "nonsense", "12:233"], forKey: RecentKeys.defaultsKey)
        XCTAssertEqual(RecentKeys.load(from: defaults), [a])
    }

    func testThePermissionIsAskedOnlyForKeyAndMousePicksWhileNotAllowed() throws {
        let key = ControlOutput.key(try XCTUnwrap(KeyChord.key(26)))
        let media = ControlOutput.key(try XCTUnwrap(KeyChord(page: 12, usage: 0xE9)))
        for o in [key, media, .mouse(.left), .wheel(.up), .pointer(.slow), .stickKeys(.wasd)] {
            XCTAssertTrue(PostEventPermission.shouldAsk(for: o, allowed: false), "\(o)")
            XCTAssertFalse(PostEventPermission.shouldAsk(for: o, allowed: true), "\(o)")
        }
        for o in [ControlOutput.pad(.y), .nothing, .builtIn] {
            XCTAssertFalse(PostEventPermission.shouldAsk(for: o, allowed: false), "\(o)")
        }
        XCTAssertEqual(PostEventPermission.stripText, "Keys and mouse need your OK: System Settings → Privacy & Security → \(PostEventPermission.listName) → GDHub on.")
        XCTAssertEqual(PostEventPermission.stripButton, "Open Settings")
    }

    /// macOS 27 renamed the list under Privacy & Security (the owner's screenshot, 2026-12-01: "this text is wrong. Follow 27 update").
    func testTheListIsCalledDeviceControlAndDataAccessFromMacOS27() {
        XCTAssertEqual(PostEventPermission.listName(forMacOS: 14), "Accessibility")
        XCTAssertEqual(PostEventPermission.listName(forMacOS: 26), "Accessibility")
        XCTAssertEqual(PostEventPermission.listName(forMacOS: 27), "Device Control and Data Access")
        XCTAssertEqual(PostEventPermission.listName(forMacOS: 28), "Device Control and Data Access")
        let here = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        XCTAssertEqual(PostEventPermission.listName, PostEventPermission.listName(forMacOS: here))
        XCTAssertEqual(PostEventPermission.settingsPath, "System Settings → Privacy & Security → \(PostEventPermission.listName)")
    }
}
