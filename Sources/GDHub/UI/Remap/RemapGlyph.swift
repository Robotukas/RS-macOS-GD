import Foundation

/// What a label or a menu row shows for a key, mouse or media pick, instead of words (mockup v6-v8): text symbols ("⇧W", "WASD"), an SF
/// Symbol (the media keys), a small mouse with the pressed part filled (Left, Right, Middle, Back, Forward, the wheel), or a pointer arrow
/// with ●○○ to ●●● for the speed. Pure: `RemapGlyphImage` draws the pictures, `RemapGlyphView` and the menu builder show them.
enum RemapGlyph: Equatable {
    case text(String)
    /// An SF Symbol name.
    case symbol(String)
    case mouse(MouseButton)
    case wheel(WheelStep)
    case pointer(PointerSpeed)

    /// Grey "⊘": a G key set to Nothing.
    static let nothing = RemapGlyph.text("⊘")

    /// The glyph of an output that has one (a key, a media key, a mouse button, a wheel step, a stick's pointer or keys). The pad's
    /// outputs, Nothing and the built-in function have none (they are shown as words).
    init?(output: ControlOutput) {
        switch output {
        case .key(let chord):
            if chord.isMedia, let name = Self.mediaSymbols[chord.usage] { self = .symbol(name) }
            else { self = .text(chord.symbolText) }
        case .mouse(let b): self = .mouse(b)
        case .wheel(let w): self = .wheel(w)
        case .pointer(let s): self = .pointer(s)
        case .stickKeys(let k): self = .text(k == .wasd ? "WASD" : "↑↓←→")
        case .shifter(let n): self = .text(Self.shifterSymbol(n))
        case .trackpadShifter: self = .text(Self.trackpadShifterSymbol)
        case .pad, .nothing, .builtIn: return nil
        }
    }

    /// "⇧3": the symbol of Button Shifter 3, on its label and in the Layer chip's note (the words go in the tooltip).
    static func shifterSymbol(_ n: Int) -> String { "⇧\(n)" }

    /// "⇧▭": the symbol of a TrackPad Shifter (the words, with its zone count, go in the tooltip).
    static let trackpadShifterSymbol = "⇧▭"

    /// The SF Symbol of each media key (page 12 usage).
    static let mediaSymbols: [UInt16: String] = [
        0xE9: "speaker.plus", 0xEA: "speaker.minus", 0xE2: "speaker.slash", 0xCD: "playpause", 0xB5: "forward.end", 0xB6: "backward.end",
    ]

    /// The text after a picture: "●○○" for the pointer's speed.
    var trailingText: String? {
        if case .pointer(let s) = self { return s.dots }
        return nil
    }
}

extension PointerSpeed {
    /// "●○○", "●●○", "●●●".
    var dots: String {
        switch self {
        case .slow: return "●○○"
        case .medium: return "●●○"
        case .fast: return "●●●"
        }
    }

    /// "slow", "medium", "fast": the speed in a tooltip and on the stick menu's row.
    var word: String { rawValue }

    /// "Slow", "Medium", "Fast": the stick menu's submenu entries.
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// What a small mouse picture shows: which parts are filled, an arrow for the wheel's direction, a triangle for Back or Forward. The
/// numbers are the mockup's SVG (viewBox 0 0 12 or 18 by 16) in units; `RemapGlyphImage` draws them.
struct MouseGlyphSpec: Equatable {
    enum Side: Equatable { case back, forward }
    var leftFilled = false
    var rightFilled = false
    var wheelFilled = false
    /// `.up` / `.down` for Wheel up / down; nil otherwise.
    var wheelDirection: WheelStep?
    var side: Side?

    init(button: MouseButton) {
        switch button {
        case .left: leftFilled = true
        case .right: rightFilled = true
        case .middle: wheelFilled = true
        case .back: side = .back
        case .forward: side = .forward
        }
    }

    init(wheel step: WheelStep) {
        wheelFilled = true
        wheelDirection = step
    }

    /// Width of the picture in units (its height is 16): the plain mouse is 12 wide, an arrow or a side triangle makes it 18.
    var unitsWide: Double { (wheelDirection != nil || side != nil) ? 18 : 12 }
    /// Where the mouse's body starts (Back puts its triangle on the left of it).
    var bodyOffset: Double { side == .back ? 6 : 1 }
    static let unitsHigh = 16.0

    init(glyph: RemapGlyph) {
        switch glyph {
        case .mouse(let b): self.init(button: b)
        case .wheel(let w): self.init(wheel: w)
        default: self.init(button: .left)
        }
    }
}
