import Foundation

// A controller's touchpad as its receiver's keyboard interface reports it (docs/plans/omega-plan.md, O7c; docs/protocol/omega-receiver.md, "The
// touchpad with SCUF's "Mobile Settings" on"): a precision-touchpad report of up to two fingers and the pad's own click. Foundation only, pure,
// engine-safe. Nothing here names a device: where each byte is, the ranges and the controls of the click's halves are the description's
// (`DeviceEngineRead.KeyList.touch`), read once at load.

/// Where the fields of the touch report are. Byte numbers count in the report as the callback delivers it: byte 0 is the report id.
struct TouchLayout: Codable, Equatable, Sendable {
    /// The input report that carries the touch.
    var reportID: Int
    /// Bytes in the report, the id byte included: a shorter one is not decoded.
    var length: Int
    /// The fingers, in order (the first is "finger 1"): where each one's fields are.
    var fingers: [Finger]
    /// The bits of a finger's flags byte that are all set while a finger is on the pad (confidence and tip switch).
    var activeBits: [Int]
    /// The finger's contact id in its flags byte: the lowest bit and how many.
    var contactShift: Int
    var contactBits: Int
    /// The highest position on each axis (the DualSense's own: 1919 and 1079).
    var maxX: Int
    var maxY: Int
    var click: Click
    /// Bytes that change by themselves (a scan-time counter) or only repeat other fields: never a change.
    var ignore: [Int]
    /// What has to be on in the controller's own app for the receiver to send this report ("Mobile Settings"), for the words that name it; nil: none.
    var setting: String?
    /// The control of the controller's drawing that stands for what the touch does as a whole (O7d: the "Touch" label in the middle of the pad); a
    /// click on it opens the Touch menu, not a pick menu. nil: the drawing has none. It is not a half and has no signal.
    var menuControl: String?

    struct Finger: Codable, Equatable, Sendable {
        /// The flags byte; X and Y are 16 bits, little-endian, from these bytes.
        var flags: Int
        var x: Int
        var y: Int
    }

    struct Click: Codable, Equatable, Sendable {
        var byte: Int
        var bit: Int
        /// The pad output the click is "as the controller sends it" (`PadOutput.rawValue`).
        var output: String
        /// The halves of the pad from left to right: the control each one is, and the word that names it ("left"). The half a click belongs to is
        /// decided by finger 1's X at the click's down edge.
        var halves: [Half]
    }

    struct Half: Codable, Equatable, Sendable {
        var control: String
        var word: String
    }

    // MARK: Checks

    /// Why the layout cannot be used, or nil.
    var problem: String? {
        if !(1...2).contains(fingers.count) { return "the touch report has one or two fingers" }
        if length < 2 || length > 64 || !(0..<256).contains(reportID) { return "the touch report's id or length is out of range" }
        let bytes = fingers.flatMap { [$0.flags, $0.x, $0.x + 1, $0.y, $0.y + 1] } + [click.byte]
        if bytes.contains(where: { $0 < 1 || $0 >= length }) { return "a touch field lies outside the report" }
        if ignore.contains(where: { $0 < 1 || $0 >= length }) { return "an ignored touch byte lies outside the report" }
        if maxX < 1 || maxY < 1 || maxX > 0x0FFF || maxY > 0x0FFF { return "the touch ranges are out of range" }
        if activeBits.isEmpty || activeBits.contains(where: { !(0..<8).contains($0) }) { return "the touch flags have no active bits" }
        if contactBits < 0 || contactShift < 0 || contactShift + contactBits > 8 { return "the contact id does not fit its byte" }
        if !(0..<8).contains(click.bit) { return "the click bit is out of range" }
        if click.halves.isEmpty || click.halves.contains(where: { $0.control.isEmpty }) { return "the pad's halves are not named" }
        if Set(click.halves.map(\.control)).count != click.halves.count { return "a half is named twice" }
        if PadOutput(rawValue: click.output) == nil { return "the click's output is not a pad output" }
        if let menuControl, menuControl.isEmpty || halfControls.contains(menuControl) { return "the touch menu's control is empty or a half of the pad" }
        return nil
    }

    // MARK: Which bytes matter

    /// The bytes whose change can change what a sample says: every finger's flags, X and Y, and the click's byte; not the ignored ones. The
    /// reader compares only these, so the report that runs at hundreds a second with nothing touching costs a few byte compares.
    var significantBytes: [Int] {
        var out: [Int] = []
        for f in fingers { out += [f.flags, f.x, f.x + 1, f.y, f.y + 1] }
        out.append(click.byte)
        let skip = Set(ignore)
        var seen = Set<Int>()
        return out.filter { !skip.contains($0) && seen.insert($0).inserted }.sorted()
    }

    /// The controls of the pad's halves, left to right.
    var halfControls: [String] { click.halves.map(\.control) }

    /// The half (index into `click.halves`) at horizontal position `x`: the range is cut into as many equal parts as there are halves, so with two
    /// the left half is below the middle.
    func half(ofX x: Int) -> Int {
        let n = click.halves.count
        let clamped = max(0, min(maxX, x))
        return min(n - 1, clamped * n / (maxX + 1))
    }

    // MARK: Decoding

    /// What one report says, or nil when it is not the touch report or is too short. `report` is the report as delivered (byte 0 the id).
    func sample(_ report: UnsafeBufferPointer<UInt8>) -> TouchSample? {
        guard report.count >= length, Int(report[0]) == reportID else { return nil }
        var s = TouchSample()
        s.first = finger(report, fingers[0])
        if fingers.count > 1 { s.second = finger(report, fingers[1]) }
        s.click = report[click.byte] & UInt8(1 << click.bit) != 0
        return s
    }

    func sample(_ bytes: [UInt8]) -> TouchSample? { bytes.withUnsafeBufferPointer { sample($0) } }

    private func finger(_ r: UnsafeBufferPointer<UInt8>, _ f: Finger) -> TouchFinger {
        let flags = r[f.flags]
        var down = true
        for b in activeBits where flags & UInt8(1 << b) == 0 { down = false }
        let mask = contactBits >= 8 ? 0xFF : (1 << contactBits) - 1
        return TouchFinger(down: down, id: (Int(flags) >> contactShift) & mask,
                           x: Int(r[f.x]) | Int(r[f.x + 1]) << 8, y: Int(r[f.y]) | Int(r[f.y + 1]) << 8)
    }

    /// The fingers of `sample` as the pad's touch fields (positions kept inside the ranges).
    func padTouch(_ sample: TouchSample) -> PadTouch {
        func point(_ f: TouchFinger) -> PadTouchPoint? {
            f.down ? PadTouchPoint(id: UInt8(truncatingIfNeeded: f.id), x: UInt16(max(0, min(maxX, f.x))), y: UInt16(max(0, min(maxY, f.y)))) : nil
        }
        return PadTouch(first: point(sample.first), second: point(sample.second))
    }
}

/// One finger of one report.
struct TouchFinger: Equatable, Sendable {
    var down = false
    var id = 0
    var x = 0
    var y = 0
}

/// What one touch report says: the two fingers and the pad's click.
struct TouchSample: Equatable, Sendable {
    var first = TouchFinger()
    var second = TouchFinger()
    var click = false

    static let idle = TouchSample()

    /// Finger `n` (1 or 2).
    func finger(_ n: Int) -> TouchFinger { n == 2 ? second : first }

    var anyDown: Bool { first.down || second.down }
}

/// Which half of the pad a click belongs to, decided once, at the click's down edge, by finger 1's X; the release lets go of the half that was
/// pressed even when the finger has slid across meanwhile. Pure; the engine and the input monitor each run one.
struct TouchClickTracker: Equatable, Sendable {
    /// The half (index into the layout's halves) held down now; nil while the pad is not clicked.
    private(set) var half: Int?
    /// The half the last release let go of (for a line that says "up (left half)").
    private(set) var released: Int?
    /// The last X a finger was seen at (finger 1's, else finger 2's): what a click with no finger on the pad is told by.
    private var lastX = 0

    enum Change: Equatable { case none, down(half: Int), up(half: Int) }

    /// Feeds one sample and says what the click did.
    mutating func step(_ s: TouchSample, layout: TouchLayout) -> Change {
        if s.first.down { lastX = s.first.x } else if s.second.down { lastX = s.second.x }
        if s.click, half == nil {
            let h = layout.half(ofX: lastX)
            half = h
            return .down(half: h)
        }
        if !s.click, let h = half {
            half = nil
            released = h
            return .up(half: h)
        }
        return .none
    }

    mutating func reset() { half = nil; lastX = 0 }
}
