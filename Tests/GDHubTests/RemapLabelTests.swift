import XCTest
import AppKit
@testable import GDHub

final class RemapLabelTests: XCTestCase {
    private func label(_ text: String, _ id: String, _ m: ControlMapping, _ mode: RemapLabel.Mode = .live,
                       kind: ControlLayout.Kind? = nil) -> RemapLabel {
        RemapLabel(label: text, id: id, mapping: m, mode: mode, kind: kind)
    }

    private func chord(_ usage: UInt16, _ m: KeyModifiers = []) throws -> KeyChord { try XCTUnwrap(KeyChord.key(usage, m)) }

    func testAnUnmappedControlShowsItsPlainLabel() {
        let l = label("G1", "g1", .default)
        XCTAssertEqual(l.text, "G1")
        XCTAssertNil(l.suffix)
        XCTAssertEqual(l.fullText, "G1")
        XCTAssertFalse(l.isRemapped)
        XCTAssertFalse(l.symbolOnly)
    }

    func testVolumeKeysAtBuiltInHaveNoSuffix() {
        for (id, text) in [("g2", "G2"), ("g3", "G3"), ("g4", "G4")] {
            XCTAssertNil(label(text, id, .default).suffix)
            XCTAssertNil(label(text, id, .default, .mapping).suffix)
        }
    }

    func testAPadPickKeepsTheArrowAndTheShortName() {
        var m = ControlMapping.default
        m.setOutput(.pad(.lt), for: "a")
        m.setOutput(.pad(.y), for: "view")
        XCTAssertEqual(label("A", "a", m).suffix, RemapLabel.Suffix(text: "→ LT", style: .remapped))
        XCTAssertEqual(label("A", "a", m).fullText, "A → LT")
        XCTAssertEqual(label("View", "view", m, .mapping).fullText, "View → Y", "Mapping mode shows it too")
        XCTAssertFalse(label("A", "a", m).symbolOnly)
    }

    func testARemappedGKeyShowsOnlyThePicksSymbol() throws {
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "g1")
        m.setOutput(.pad(.dpad_up), for: "g3")
        m.setOutput(.key(try chord(43, .command)), for: "g5")
        let g1 = label("G1", "g1", m)
        XCTAssertTrue(g1.symbolOnly)
        XCTAssertEqual(g1.suffix?.glyph, .text("Y"))
        XCTAssertEqual(g1.suffix?.style, .remapped)
        XCTAssertEqual(label("G3", "g3", m).suffix?.glyph, .text("D-pad up"))
        let g5 = label("G5", "g5", m)
        XCTAssertTrue(g5.symbolOnly)
        XCTAssertEqual(g5.suffix?.glyph, .text("⌘⇥"))
        XCTAssertFalse(label("G2", "g2", m).symbolOnly, "an unchanged G key still says its name")
        XCTAssertEqual(label("G2", "g2", m).text, "G2")
    }

    func testNothingIsGreyAndOnAGKeyJustAGreyCircleWithASlash() {
        var m = ControlMapping.default
        m.setOutput(.nothing, for: "view")
        m.setOutput(.nothing, for: "g2")
        XCTAssertEqual(label("View", "view", m).suffix, RemapLabel.Suffix(text: "→ Nothing", style: .nothing))
        let g2 = label("G2", "g2", m)
        XCTAssertTrue(g2.symbolOnly)
        XCTAssertEqual(g2.suffix, RemapLabel.Suffix(text: "→", style: .nothing, glyph: .text("⊘")))
        XCTAssertEqual(g2.tooltip, "G2 sends: Nothing")
    }

    func testStartMappedAwayFromGuideAndBackToIt() {
        var m = ControlMapping.default
        m.setOutput(.pad(.x), for: "start")
        XCTAssertEqual(label("Start", "start", m).suffix?.text, "→ X")
        m.setOutput(.pad(.guide), for: "start")                 // the default again clears the remap
        XCTAssertNil(label("Start", "start", m).suffix)
    }

    func testEditLayoutAlwaysShowsThePlainLabel() throws {
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "g1")
        m.setOutput(.nothing, for: "view")
        m.setOutput(.key(try chord(26)), for: "a")
        for (text, id) in [("G1", "g1"), ("View", "view"), ("A", "a")] {
            let l = label(text, id, m, .editLayout)
            XCTAssertEqual(l.text, text)
            XCTAssertNil(l.suffix)
            XCTAssertFalse(l.symbolOnly)
            XCTAssertEqual(l.fullText, text)
            XCTAssertEqual(l.tooltip, text)
        }
    }

    func testPaddleAndSaxLabelsShowTheirPick() {
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "paddle_outer_right")
        m.setOutput(.nothing, for: "sax_left")
        m.setOutput(.pad(.dpad_up), for: "paddle_inner_right")
        XCTAssertEqual(label("Paddle outer right", "paddle_outer_right", m, .mapping).fullText, "Paddle outer right → Y")
        let sax = label("SAX left", "sax_left", m, .mapping)
        XCTAssertEqual(sax.fullText, "SAX left → Nothing")
        XCTAssertEqual(sax.suffix?.style, .nothing, "grey")
        XCTAssertEqual(label("Paddle inner right", "paddle_inner_right", m).fullText, "Paddle inner right → D-pad up")
        XCTAssertEqual(label("Paddle outer left", "paddle_outer_left", m, .mapping).fullText, "Paddle outer left")
        XCTAssertEqual(label("Paddle outer right", "paddle_outer_right", m, .editLayout).fullText, "Paddle outer right")
    }

    // MARK: Keys, media, mouse and sticks as symbols

    func testKeysAreShownAsMacKeySymbols() throws {
        var m = ControlMapping.default
        func glyph(_ chord: KeyChord) -> RemapGlyph? {
            m.setOutput(.key(chord), for: "a")
            return label("A", "a", m).suffix?.glyph
        }
        XCTAssertEqual(glyph(try chord(26, .shift)), .text("⇧W"))
        XCTAssertEqual(glyph(try chord(43, .command)), .text("⌘⇥"))
        XCTAssertEqual(glyph(try chord(44)), .text("␣"))
        XCTAssertEqual(glyph(try chord(41)), .text("⎋"))
        XCTAssertEqual(glyph(try chord(40)), .text("↩"))
        XCTAssertEqual(glyph(try chord(42)), .text("⌫"))
        XCTAssertEqual(glyph(try chord(62)), .text("F5"))
        XCTAssertEqual(glyph(try chord(82)), .text("↑"))
        XCTAssertEqual(glyph(try chord(79, [.control, .option, .shift, .command])), .text("⌃⌥⇧⌘→"))
        XCTAssertEqual(glyph(try XCTUnwrap(KeyChord.modifiersOnly(.shift))), .text("⇧"))
        let l = label("A", "a", m)
        XCTAssertEqual(l.suffix?.text, "→", "the arrow stays; the symbol follows it")
        XCTAssertEqual(l.suffix?.style, .remapped)
        XCTAssertEqual(l.text, "A")
        XCTAssertFalse(l.symbolOnly)
    }

    func testMediaKeysAreSFSymbols() throws {
        var m = ControlMapping.default
        let expected: [(UInt16, String)] = [(0xE9, "speaker.plus"), (0xEA, "speaker.minus"), (0xE2, "speaker.slash"),
                                            (0xCD, "playpause"), (0xB5, "forward.end"), (0xB6, "backward.end")]
        for (usage, symbol) in expected {
            m.setOutput(.key(try XCTUnwrap(KeyChord(page: 12, usage: usage))), for: "b")
            XCTAssertEqual(label("B", "b", m).suffix?.glyph, .symbol(symbol))
            XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), "\(symbol) exists on this macOS")
        }
    }

    func testMousePicksAreDrawnMiceAndTheStickPicksAreSymbols() {
        var m = ControlMapping.default
        m.setOutput(.mouse(.left), for: "rt")
        m.setOutput(.wheel(.down), for: "x")
        m.setOutput(.pointer(.medium), for: "right_stick")
        m.setOutput(.stickKeys(.wasd), for: "left_stick")
        XCTAssertEqual(label("RT", "rt", m).suffix?.glyph, .mouse(.left))
        XCTAssertEqual(label("X", "x", m).suffix?.glyph, .wheel(.down))
        let stick = label("Right stick", "right_stick", m)
        XCTAssertEqual(stick.suffix?.glyph, .pointer(.medium))
        XCTAssertEqual(stick.suffix?.glyph?.trailingText, "●●○")
        XCTAssertEqual(label("Left stick", "left_stick", m).suffix?.glyph, .text("WASD"))
        m.setOutput(.stickKeys(.arrows), for: "left_stick")
        XCTAssertEqual(label("Left stick", "left_stick", m).suffix?.glyph, .text("↑↓←→"))
        XCTAssertEqual(PointerSpeed.allCases.map(\.dots), ["●○○", "●●○", "●●●"])
        XCTAssertNil(label("Left stick", "left_stick", .default).suffix, "a stick at its default shows its plain label")
    }

    func testEveryGlyphHasAPictureOrIsText() {
        for g in [RemapGlyph.mouse(.left), .mouse(.right), .mouse(.middle), .mouse(.back), .mouse(.forward), .wheel(.up), .wheel(.down),
                  .pointer(.slow), .symbol("speaker.plus")] {
            let image = RemapGlyphImage.image(for: g, height: 13)
            XCTAssertNotNil(image, "\(g)")
            XCTAssertEqual(image?.isTemplate, true, "a template picture takes the text's colour: \(g)")
            XCTAssertGreaterThan(image?.size.width ?? 0, 3, "\(g)")
        }
        XCTAssertNil(RemapGlyphImage.image(for: .text("⇧W"), height: 13))
        // A coloured picture (a menu row's grey detail) is not a template.
        XCTAssertEqual(RemapGlyphImage.image(for: .mouse(.left), height: 13, color: .secondaryLabelColor)?.isTemplate, false)
    }

    func testMousePictureSpecs() {
        XCTAssertEqual(MouseGlyphSpec(button: .left).leftFilled, true)
        XCTAssertEqual(MouseGlyphSpec(button: .left).rightFilled, false)
        XCTAssertEqual(MouseGlyphSpec(button: .right).rightFilled, true)
        XCTAssertEqual(MouseGlyphSpec(button: .middle).wheelFilled, true)
        XCTAssertEqual(MouseGlyphSpec(button: .back).side, .back)
        XCTAssertEqual(MouseGlyphSpec(button: .forward).side, .forward)
        XCTAssertEqual(MouseGlyphSpec(wheel: .up).wheelDirection, .up)
        XCTAssertEqual(MouseGlyphSpec(wheel: .down).wheelDirection, .down)
        XCTAssertEqual(MouseGlyphSpec(button: .left).unitsWide, 12)
        XCTAssertEqual(MouseGlyphSpec(wheel: .up).unitsWide, 18, "room for the arrow")
        XCTAssertEqual(MouseGlyphSpec(button: .back).unitsWide, 18, "room for the triangle")
        XCTAssertEqual(MouseGlyphSpec(button: .back).bodyOffset, 6)
        XCTAssertEqual(MouseGlyphSpec(button: .forward).bodyOffset, 1)
    }

    // MARK: Tooltips

    func testTooltipsGiveTheWords() throws {
        var m = ControlMapping.default
        m.setOutput(.key(try chord(26, .shift)), for: "a")
        m.setOutput(.pointer(.medium), for: "right_stick")
        m.setOutput(.mouse(.left), for: "rt")
        m.setOutput(.key(try chord(43, [.command, .control])), for: "g1")
        m.setOutput(.key(try XCTUnwrap(KeyChord(page: 12, usage: 0xE9))), for: "g5")
        m.setOutput(.pad(.y), for: "b")
        m.setOutput(.wheel(.up), for: "x")
        m.setOutput(.stickKeys(.wasd), for: "left_stick")
        m.setOutput(.key(try XCTUnwrap(KeyChord.modifiersOnly([.shift, .option]))), for: "y")
        XCTAssertEqual(label("A", "a", m).tooltip, "A sends: ⇧ Shift + W")
        XCTAssertEqual(label("Right stick", "right_stick", m).tooltip, "Right stick sends: Mouse pointer, medium speed")
        XCTAssertEqual(label("RT", "rt", m, kind: .trigger).tooltip, "RT sends: Left click (when pulled past half)")
        XCTAssertEqual(label("G1", "g1", m).tooltip, "G1 sends: ⌃ Control + ⌘ Command + Tab")
        XCTAssertEqual(label("G5", "g5", m).tooltip, "G5 sends: Volume up")
        XCTAssertEqual(label("B", "b", m).tooltip, "B sends: Y")
        XCTAssertEqual(label("X", "x", m).tooltip, "X sends: Wheel up")
        XCTAssertEqual(label("Left stick", "left_stick", m).tooltip, "Left stick sends: W A S D keys")
        XCTAssertEqual(label("Y", "y", m).tooltip, "Y sends: ⌥ Option + ⇧ Shift")
        // Unchanged controls say "(default)".
        XCTAssertEqual(label("LB", "lb", m).tooltip, "LB sends: LB (default)")
        XCTAssertEqual(label("G2", "g2", m).tooltip, "G2 sends: Volume down, as built in (default)")
        XCTAssertEqual(label("Left stick", "right_stick", .default).tooltip, "Left stick sends: Left stick (default)")
        XCTAssertEqual(label("G3", "g3", .default).tooltip, "G3 sends: Volume up, as built in (default)")
        XCTAssertEqual(label("Paddle outer left", "paddle_outer_left", .default).tooltip,
                       "Paddle outer left sends: Controller's profile (default)")
        // A trigger on its pad output has no half-pull remark.
        XCTAssertEqual(label("LT", "lt", .default, kind: .trigger).tooltip, "LT sends: LT (default)")
        // A remapped label and the tooltip's words are what VoiceOver reads when it has a picture.
        XCTAssertEqual(label("A", "a", m).fullText, "A sends: ⇧ Shift + W")
    }

    func testKeySymbolsAndWordsOfAChord() throws {
        XCTAssertEqual(try chord(44).symbolText, "␣")
        XCTAssertEqual(try chord(44).words, "Space")
        XCTAssertEqual(try chord(4, [.control, .shift]).symbolText, "⌃⇧A")
        XCTAssertEqual(try chord(4, [.control, .shift]).words, "⌃ Control + ⇧ Shift + A")
        XCTAssertEqual(try XCTUnwrap(KeyChord.modifiersOnly([.command])).words, "⌘ Command")
        XCTAssertEqual(try XCTUnwrap(KeyChord(page: 12, usage: 0xCD)).words, "Play/Pause")
        XCTAssertEqual(KeyModifiers([.shift, .command, .control, .option]).compactSymbols, "⌃⌥⇧⌘", "macOS's order")
    }
}
