import XCTest
import AppKit
import CoreGraphics
@testable import GDHub

/// The real sink builds real `CGEvent`s; these tests collect them and post nothing (`post` is a seam).
final class CGEventSinkTests: XCTestCase {
    private var events: [CGEvent] = []
    private var location = CGPoint(x: 300, y: 200)

    private func sink() -> CGEventSink {
        events = []
        return CGEventSink(post: { [unowned self] e in events.append(e) }, location: { [unowned self] in location }, displays: { [CGRect(x: 0, y: 0, width: 1000, height: 800)] })
    }

    private func field(_ e: CGEvent, _ f: CGEventField) -> Int64 { e.getIntegerValueField(f) }

    func testEveryEventCarriesTheGDHubTag() {
        let s = sink()
        s.key(KeyChord.key(4)!, down: true)
        s.key(KeyChord.modifiersOnly(.shift)!, down: true)
        s.key(KeyChord(page: 12, usage: 0xE9)!, down: true)
        s.mouseButton(.left, down: true)
        s.movePointer(to: CGPoint(x: 1, y: 2), dx: 1, dy: 2, dragging: nil)
        s.scroll(lines: 1)
        XCTAssertGreaterThanOrEqual(events.count, 6)
        for e in events { XCTAssertEqual(field(e, .eventSourceUserData), OutputEventTag.userData) }
        XCTAssertEqual(OutputEventTag.userData, 0x47444855, "'GDHU'")
    }

    func testAKeyIsKeyDownAndKeyUpWithTheChordsFlags() throws {
        let s = sink()
        s.key(KeyChord.key(26, [.shift, .command])!, down: true)           // ⇧⌘ W
        s.key(KeyChord.key(26, [.shift, .command])!, down: false)
        // As a keyboard does it: ⇧ and ⌘ go down first, then W with both flags; W comes up, then ⌘ and ⇧ in the reverse order.
        XCTAssertEqual(events.map(\.type), [.flagsChanged, .flagsChanged, .keyDown, .keyUp, .flagsChanged, .flagsChanged])
        XCTAssertEqual(events.map { field($0, .keyboardEventKeycode) }, [0x38, 0x37, 0x0D, 0x0D, 0x37, 0x38])
        for e in [events[2], events[3]] {
            XCTAssertEqual(e.flags.intersection([.maskShift, .maskCommand, .maskControl, .maskAlternate]), [.maskShift, .maskCommand])
        }
        XCTAssertTrue(events[5].flags.intersection([.maskShift, .maskCommand, .maskControl, .maskAlternate]).isEmpty, "all up at the end")
        events = []
        s.key(KeyChord.key(4)!, down: true)
        XCTAssertEqual(events.map(\.type), [.keyDown], "no modifiers: the key alone")
        XCTAssertTrue(events[0].flags.intersection([.maskShift, .maskCommand, .maskControl, .maskAlternate]).isEmpty, "no modifiers: none set")
        events = []
        s.key(KeyChord.key(29, [.control, .option])!, down: true)
        XCTAssertEqual(events.last?.type, .keyDown)
        XCTAssertEqual(events.last?.flags.intersection([.maskShift, .maskCommand, .maskControl, .maskAlternate]), [.maskControl, .maskAlternate])
    }

    func testAModifierAloneIsFlagsChangedStepByStep() {
        let s = sink()
        s.key(KeyChord.modifiersOnly(.shift)!, down: true)
        s.key(KeyChord.modifiersOnly(.shift)!, down: false)
        XCTAssertEqual(events.map(\.type), [.flagsChanged, .flagsChanged])
        XCTAssertEqual(events.map { field($0, .keyboardEventKeycode) }, [0x38, 0x38])
        XCTAssertTrue(events[0].flags.contains(.maskShift))
        XCTAssertFalse(events[1].flags.contains(.maskShift))
        events = []
        s.key(KeyChord.modifiersOnly([.shift, .command])!, down: true)
        s.key(KeyChord.modifiersOnly([.shift, .command])!, down: false)
        XCTAssertEqual(events.map { field($0, .keyboardEventKeycode) }, [0x38, 0x37, 0x37, 0x38], "down in order, up in the reverse order")
        XCTAssertEqual(events.map { $0.flags.contains(.maskShift) }, [true, true, true, false])
        XCTAssertEqual(events.map { $0.flags.contains(.maskCommand) }, [false, true, false, false])
    }

    func testKeyCodesForABritishIsoKeyboard() {
        // letters, digits, the keys around the ISO oddities
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 4), 0x00)     // A
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 26), 0x0D)    // W
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 22), 0x01)    // S
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 7), 0x02)     // D
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 29), 0x06)    // Z
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 30), 0x12)    // 1
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 39), 0x1D)    // 0
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 53), 0x0A, "the key left of 1 is § (kVK_ISO_Section)")
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 100), 0x32, "the ISO extra key is ` (kVK_ANSI_Grave)")
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 50), 0x2A, "the # key next to Return")
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 40), 0x24)    // Return
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 43), 0x30)    // Tab
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 44), 0x31)    // Space
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 42), 0x33)    // Delete
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 41), 0x35)    // Esc
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 76), 0x75)    // forward delete
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 79), 0x7C)    // right
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 80), 0x7B)    // left
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 81), 0x7D)    // down
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 82), 0x7E)    // up
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 58), 0x7A)    // F1
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 69), 0x6F)    // F12
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 104), 0x69)   // F13
        XCTAssertEqual(KeyCodes.virtualKeyCode(usage: 110), 0x50)   // F19
        let codes = KeyTable.keyboardNames.keys.compactMap { KeyCodes.virtualKeyCode(usage: $0) }
        XCTAssertEqual(codes.count, KeyTable.keyboardNames.count)
        XCTAssertEqual(Set(codes).count, codes.count - 1, "only the two backslash usages (49 and 50) share a key")
    }

    func testMouseButtonsDownAndUpAtTheCurrentPlace() {
        let s = sink()
        for (b, down, up, number) in [(MouseButton.left, CGEventType.leftMouseDown, CGEventType.leftMouseUp, 0),
                                      (.right, .rightMouseDown, .rightMouseUp, 1),
                                      (.middle, .otherMouseDown, .otherMouseUp, 2),
                                      (.back, .otherMouseDown, .otherMouseUp, 3),
                                      (.forward, .otherMouseDown, .otherMouseUp, 4)] {
            events = []
            s.mouseButton(b, down: true); s.mouseButton(b, down: false)
            XCTAssertEqual(events.map(\.type), [down, up], b.rawValue)
            for e in events {
                XCTAssertEqual(field(e, .mouseEventButtonNumber), Int64(number), b.rawValue)
                XCTAssertEqual(e.location, location)
            }
        }
    }

    func testMovesCarryTheirDeltasAndAHeldButtonMakesThemDrags() {
        let s = sink()
        s.movePointer(to: CGPoint(x: 310, y: 195), dx: 10, dy: -5, dragging: nil)
        s.movePointer(to: CGPoint(x: 320, y: 190), dx: 10, dy: -5, dragging: .left)
        s.movePointer(to: CGPoint(x: 330, y: 185), dx: 10, dy: -5, dragging: .right)
        s.movePointer(to: CGPoint(x: 340, y: 180), dx: 10, dy: -5, dragging: .back)
        XCTAssertEqual(events.map(\.type), [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged])
        XCTAssertEqual(events.map(\.location), [CGPoint(x: 310, y: 195), CGPoint(x: 320, y: 190), CGPoint(x: 330, y: 185), CGPoint(x: 340, y: 180)])
        for e in events {
            XCTAssertEqual(field(e, .mouseEventDeltaX), 10)
            XCTAssertEqual(field(e, .mouseEventDeltaY), -5)
        }
        XCTAssertEqual(field(events[3], .mouseEventButtonNumber), 3)
    }

    func testTheWheelIsOneLineUpOrDown() {
        let s = sink()
        s.scroll(lines: 1); s.scroll(lines: -1)
        XCTAssertEqual(events.map(\.type), [.scrollWheel, .scrollWheel])
        XCTAssertEqual(events.map { field($0, .scrollWheelEventDeltaAxis1) }, [1, -1])
        XCTAssertEqual(field(events[0], .scrollWheelEventIsContinuous), 0, "lines, not pixels")
    }

    func testTheDisplayListIsTheRealOnesBounds() {
        let rects = CGEventSink.systemDisplayBounds()
        XCTAssertFalse(rects.isEmpty)
        XCTAssertTrue(rects.contains { $0.contains(CGPoint(x: $0.minX + 1, y: $0.minY + 1)) })
    }

    // MARK: Media keys: the same event as NSEvent makes

    func testMediaKeysAreTheSystemEventsAKeyboardMakes() throws {
        let table: [(usage: UInt16, nxType: Int)] = [(0xE9, 0), (0xEA, 1), (0xE2, 7), (0xCD, 16), (0xB5, 17), (0xB6, 18)]
        let s = sink()
        for (usage, nxType) in table {
            for down in [true, false] {
                events = []
                s.key(KeyChord(page: 12, usage: usage)!, down: down)
                let mine = try XCTUnwrap(events.first, "usage \(usage)")
                XCTAssertEqual(events.count, 1)
                // what `NSEvent` makes for the same key press
                let data1 = (nxType << 16) | ((down ? 0xA : 0xB) << 8)
                let ns = try XCTUnwrap(NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                                          modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00), timestamp: 0,
                                                          windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1))
                let theirs = try XCTUnwrap(ns.cgEvent)
                XCTAssertEqual(mine.type.rawValue, 14, "NX_SYSDEFINED")
                XCTAssertEqual(mine.type, theirs.type)
                XCTAssertEqual(mine.flags, theirs.flags, "usage \(usage) down \(down)")
                // the three fields we set are the ones NSEvent filled
                for f in [KeyCodes.Media.subtypeField, KeyCodes.Media.data1Field, KeyCodes.Media.data2Field] {
                    let field = CGEventField(rawValue: f)!
                    XCTAssertEqual(mine.getIntegerValueField(field), theirs.getIntegerValueField(field), "field \(f), usage \(usage) down \(down)")
                }
                // and AppKit reads ours as it reads theirs: subtype 8, data1 = key type << 16 | state << 8, data2 -1
                let back = try XCTUnwrap(NSEvent(cgEvent: mine))
                XCTAssertEqual(back.type, .systemDefined)
                XCTAssertEqual(back.subtype.rawValue, 8)
                XCTAssertEqual(back.data1, data1)
                XCTAssertEqual(back.data2, -1)
                XCTAssertEqual(back.data1 >> 16, nxType)
                XCTAssertEqual((back.data1 >> 8) & 0xFF, down ? 0xA : 0xB)
                XCTAssertEqual(mine.getIntegerValueField(.eventSourceUserData), OutputEventTag.userData)
            }
        }
    }

    func testTheMediaFieldNumbersAreWhereNSEventPutsThem() throws {
        // If a macOS moves them, this fails and the numbers in `KeyCodes.Media` are read again (the probe is: set data1 and subtype on an NSEvent, find the fields).
        let ns = try XCTUnwrap(NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                  context: nil, subtype: 8, data1: 0x123400, data2: 0x55))
        let cg = try XCTUnwrap(ns.cgEvent)
        XCTAssertEqual(cg.getIntegerValueField(CGEventField(rawValue: KeyCodes.Media.subtypeField)!), 8)
        XCTAssertEqual(cg.getIntegerValueField(CGEventField(rawValue: KeyCodes.Media.data1Field)!), 0x123400)
        XCTAssertEqual(cg.getIntegerValueField(CGEventField(rawValue: KeyCodes.Media.data2Field)!), 0x55)
    }

    func testTheEngineSourcesNeverImportAppKitOrNSEvent() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Engine/Keys")
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThanOrEqual(files.count, 6)
        for f in files {
            let code = try String(contentsOf: f, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).map { $0.components(separatedBy: "//").first ?? "" }
            for token in ["AppKit", "NSEvent", "NSWorkspace", "NSApplication", "SwiftUI", "GameController", "@MainActor"] {
                XCTAssertFalse(code.contains { $0.contains(token) }, "\(f.lastPathComponent) uses \(token)")
            }
        }
    }
}
