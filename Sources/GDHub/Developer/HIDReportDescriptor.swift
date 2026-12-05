import Foundation

// A small HID report-descriptor parser for the listening tool (docs/plans/omega-plan.md §8). Pure: bytes in, fields out. It names
// no device and no id. From the input fields it classifies every bit of every input report:
//   press   a one-bit data field of any usage page (buttons, a vendor page's bits), the hat switch (usage page 1, usage 0x39) and a
//           list of usages (an array item: the key slots of a keyboard report, each holding the usage of a key that is down);
//   analog  every other data field (sticks, triggers, vendor bytes);
//   none    constant fields (padding) and bits the descriptor does not cover.
// Bit and byte numbers count in the report as the callback delivers it: when the descriptor uses report ids, byte 0 is the id.

/// What a bit of an input report is, for the listening run.
enum HIDBitClass: UInt8, Equatable {
    case none = 0, press = 1, analog = 2
}

/// One main item of the descriptor (an input, output or feature item).
struct HIDField: Equatable {
    var reportID: Int
    /// From the first byte of the report as delivered (the id byte, when the descriptor has ids, is bits 0...7).
    var bitOffset: Int
    var bitSize: Int
    var count: Int
    var usagePage: Int
    /// The usages as the descriptor declared them (a range is expanded); empty for padding.
    var usages: [Int]
    var logicalMin: Int
    var logicalMax: Int
    /// The item's data bits (bit 0 constant, 1 variable, 2 relative, 6 null state).
    var flags: Int
    /// A fixed word for the field's element(s), for layouts that do not come from a descriptor (the Xbox-protocol packet below). nil for a parsed field.
    var label: String? = nil

    var isConstant: Bool { flags & 0x01 != 0 }
    var isVariable: Bool { flags & 0x02 != 0 }
    var hasNullState: Bool { flags & 0x40 != 0 }
    var bitLength: Int { bitSize * count }

    /// The hat switch: page 1, usage 0x39.
    var isHat: Bool { usagePage == 0x01 && usages.first == 0x39 }

    /// A list of usages: an array item (data, not constant, not variable) of slots wider than one bit. Each slot holds the usage of a
    /// control that is down (a keyboard's key slots, a consumer list), 0 for an empty slot.
    var isList: Bool { !isConstant && !isVariable && bitSize > 1 }

    /// The usage a slot of a list holds when it reads `v`: `usages[v - logicalMin]` for a value inside the logical range, nil for 0 (empty),
    /// a value outside the range or one the usages do not reach.
    func listUsage(ofValue v: Int) -> Int? {
        guard v != 0, v >= logicalMin, v <= logicalMax, v - logicalMin < usages.count else { return nil }
        return usages[v - logicalMin]
    }

    /// Keyboard page error codes (ErrorRollOver, POSTFail, ErrorUndefined): a slot that holds one says nothing about the keys.
    func isListError(usage u: Int) -> Bool { usagePage == 0x07 && (1...3).contains(u) }

    /// The usages down in a list in `bytes` (each once, in slot order), and whether any slot holds an error code. A slot whose set bits are
    /// all in `noise` (a mask learned while hands were still) is left out, as a press bit in the noise is.
    func listState(in bytes: [UInt8], noise: [UInt8]? = nil) -> (down: [Int], error: Bool) {
        var down: [Int] = []
        var error = false
        for e in 0..<count {
            let off = bitOffset + e * bitSize
            let v = HIDReportDescriptor.value(of: bytes, bitOffset: off, bitSize: bitSize)
            if let noise, v & ~HIDReportDescriptor.value(of: noise, bitOffset: off, bitSize: bitSize) == 0 { continue }
            guard let u = listUsage(ofValue: v) else { continue }
            if isListError(usage: u) { error = true; continue }
            if !down.contains(u) { down.append(u) }
        }
        return (down, error)
    }

    /// "bytes 2–16" or "byte 2": where the list's slots are in the report.
    var listBytesText: String {
        let first = bitOffset / 8, last = max(first, (bitOffset + bitLength - 1) / 8)
        return first == last ? "byte \(first)" : "bytes \(first)–\(last)"
    }

    /// "key list", "consumer list", "list": what the list is, from its usage page.
    var listWord: String {
        switch usagePage {
        case 0x07: return "key list"
        case 0x0C: return "consumer list"
        default: return "list"
        }
    }

    /// The usage of element `i` (a variable item with one usage for all its elements repeats it; with fewer usages than elements the
    /// last repeats).
    func usage(ofElement i: Int) -> Int? {
        guard !usages.isEmpty else { return nil }
        return usages[min(i, usages.count - 1)]
    }

    /// The word for element `i` when it can be a pulled trigger: an unsigned analogue axis of 4 bits or more that is a trigger by its
    /// usage (Z, Rx, Ry, Rz on the generic desktop page, Accelerator and Brake on the simulation page) or by its fixed label (the
    /// Xbox-protocol packet's LT and RT). Sticks (X, Y) never; an axis that rests at half range is told apart by the run (a stick).
    /// The field stays `.analog`: this changes nothing about how the bits are classified.
    func triggerName(ofElement i: Int) -> String? {
        guard !isConstant, isVariable, !isHat, bitSize >= 4, logicalMin >= 0, logicalMax > logicalMin else { return nil }
        if let label { return label == "LT" || label == "RT" ? label : nil }
        guard let u = usage(ofElement: i) else { return nil }
        switch (usagePage, u) {
        case (0x01, 0x32), (0x01, 0x33), (0x01, 0x34), (0x01, 0x35): return HIDReportDescriptor.name(of: self, element: i)
        case (0x02, 0xC4): return "Accelerator"
        case (0x02, 0xC5): return "Brake"
        default: return nil
        }
    }

    /// How the field's bits are classified (padding and constants are `.none`).
    var bitClass: HIDBitClass {
        if isConstant { return .none }
        if bitSize == 1 || (isHat && isVariable) || isList { return .press }
        return .analog
    }
}

/// One input report of the descriptor, with the class of each of its bits.
struct HIDReportLayout: Equatable {
    var id: Int
    var fields: [HIDField]
    /// Bits in the report as delivered, the id byte included when the descriptor has ids.
    var bitCount: Int
    var byteCount: Int { (bitCount + 7) / 8 }
    /// `bitClass` of every bit, `byteCount * 8` entries.
    private(set) var classes: [UInt8]
    /// The index in `fields` that covers each bit, or -1.
    private(set) var fieldOfBit: [Int16]
    /// The press-class bits and the analog-class bits as masks over the report's bytes (`byteCount` bytes each).
    private(set) var pressMask: [UInt8]
    private(set) var analogMask: [UInt8]

    init(id: Int, fields: [HIDField], bitCount: Int) {
        self.id = id
        self.fields = fields
        self.bitCount = bitCount
        let total = ((bitCount + 7) / 8) * 8
        var classes = [UInt8](repeating: 0, count: total)
        var owner = [Int16](repeating: -1, count: total)
        for (i, f) in fields.enumerated() {
            for b in f.bitOffset..<min(f.bitOffset + f.bitLength, total) {
                classes[b] = f.bitClass.rawValue
                owner[b] = Int16(i)
            }
        }
        self.classes = classes
        self.fieldOfBit = owner
        var press = [UInt8](repeating: 0, count: total / 8)
        var analog = press
        for (bit, v) in classes.enumerated() {
            if v == HIDBitClass.press.rawValue { press[bit / 8] |= UInt8(1 << (bit % 8)) }
            if v == HIDBitClass.analog.rawValue { analog[bit / 8] |= UInt8(1 << (bit % 8)) }
        }
        self.pressMask = press
        self.analogMask = analog
    }

    func bitClass(_ bit: Int) -> HIDBitClass {
        guard classes.indices.contains(bit) else { return .none }
        return HIDBitClass(rawValue: classes[bit]) ?? .none
    }

    /// The bytes of a mask with a bit set for every bit of class `c` (`byteCount` bytes).
    func mask(of c: HIDBitClass) -> [UInt8] {
        switch c {
        case .press: return pressMask
        case .analog: return analogMask
        case .none:
            var out = [UInt8](repeating: 0, count: byteCount)
            for (bit, v) in classes.enumerated() where v == 0 { out[bit / 8] |= UInt8(1 << (bit % 8)) }
            return out
        }
    }

    func field(ofBit bit: Int) -> HIDField? {
        guard fieldOfBit.indices.contains(bit), fieldOfBit[bit] >= 0 else { return nil }
        return fields[Int(fieldOfBit[bit])]
    }
}

/// One press-class change between two reports, named from the descriptor.
struct HIDChange: Equatable {
    /// The byte the field starts in, and the lowest bit in it.
    var byte: Int
    var bit: Int
    var width: Int
    /// "Button 2", "Hat", "vendor 0x21 bit 5".
    var name: String
    var from: String
    var to: String
    /// The press went down (a button on, the hat left "none" or went to another direction).
    var down: Bool
    /// For a change in a list of usages (the key slots): "key list" and "bytes 2–16"; `byte`, `bit` and `width` are then the first slot's.
    var listWord: String? = nil
    var listBytes: String? = nil

    /// "byte 8 bit 5 (Button 2) on → off"; a multi-bit field says its nibble or bit range; a list says "key list bytes 2–16 (key 1) off → on".
    var text: String {
        let place: String
        if let listWord, let listBytes {
            place = "\(listWord) \(listBytes)"
        } else if width == 1 {
            place = "byte \(byte) bit \(bit)"
        } else if width == 4, bit == 0 {
            place = "byte \(byte) low nibble"
        } else if width == 4, bit == 4 {
            place = "byte \(byte) high nibble"
        } else if width == 8 {
            place = "byte \(byte)"
        } else {
            place = "byte \(byte) bits \(bit)–\(bit + width - 1)"
        }
        return "\(place) (\(name)) \(from) → \(to)"
    }
}

struct HIDReportDescriptor: Equatable {
    /// Input reports by id (0 when the descriptor has no ids).
    private(set) var inputs: [Int: HIDReportLayout] = [:]
    /// The descriptor has report ids: byte 0 of every report is the id.
    private(set) var usesReportIDs = false
    /// Output and feature report sizes in bits (without the id byte), by id, for the header.
    private(set) var outputBits: [Int: Int] = [:]
    private(set) var featureBits: [Int: Int] = [:]

    var reportIDs: [Int] { inputs.keys.sorted() }

    /// The layout of the input report `id`; for a descriptor without ids the one report answers to id 0 and to any id.
    func layout(forReport id: Int) -> HIDReportLayout? {
        if let l = inputs[id] { return l }
        return usesReportIDs ? nil : inputs[0]
    }

    /// Where the data starts in a report as delivered: 1 when byte 0 is the id.
    var firstDataByte: Int { usesReportIDs ? 1 : 0 }

    // MARK: Parsing

    /// Parses a descriptor given as hex (spaces and line breaks allowed); nil when it is not hex.
    static func parse(hex: String) -> HIDReportDescriptor? {
        let digits = hex.filter { !$0.isWhitespace }
        guard digits.count % 2 == 0, !digits.isEmpty else { return nil }
        var bytes: [UInt8] = []
        var i = digits.startIndex
        while i < digits.endIndex {
            let j = digits.index(i, offsetBy: 2)
            guard let b = UInt8(digits[i..<j], radix: 16) else { return nil }
            bytes.append(b)
            i = j
        }
        return parse(bytes)
    }

    private struct Globals {
        var usagePage = 0
        var logicalMin = 0
        var logicalMax = 0
        var size = 0
        var count = 0
        var reportID = 0
    }

    private struct Locals {
        var usages: [Int] = []
        var minUsage: Int?
        var maxUsage: Int?
    }

    static func parse(_ data: [UInt8]) -> HIDReportDescriptor {
        var d = HIDReportDescriptor()
        var g = Globals()
        var stack: [Globals] = []
        var local = Locals()
        // The id byte is part of every report as delivered, so a descriptor with ids starts every report at bit 8.
        let usesIDs = containsReportID(data)
        d.usesReportIDs = usesIDs
        var inputBit: [Int: Int] = [:]
        var outputBit: [Int: Int] = [:]
        var featureBit: [Int: Int] = [:]
        var fields: [Int: [HIDField]] = [:]
        var order: [Int] = []

        func unsigned(_ v: ArraySlice<UInt8>) -> Int {
            var n = 0
            for (k, b) in v.enumerated() { n |= Int(b) << (8 * k) }
            return n
        }
        func signed(_ v: ArraySlice<UInt8>) -> Int {
            let n = unsigned(v)
            let bits = v.count * 8
            guard bits > 0, bits < 63, n & (1 << (bits - 1)) != 0 else { return n }
            return n - (1 << bits)
        }

        var i = 0
        while i < data.count {
            let prefix = data[i]
            if prefix == 0xFE {
                // A long item: its length is the next byte; nothing in a descriptor of a game controller uses one.
                guard i + 1 < data.count else { break }
                i += 3 + Int(data[i + 1])
                continue
            }
            let sizeCode = Int(prefix & 0x03)
            let size = sizeCode == 3 ? 4 : sizeCode
            let type = Int((prefix >> 2) & 0x03)
            let tag = Int(prefix >> 4)
            guard i + 1 + size <= data.count else { break }
            let payload = data[(i + 1)..<(i + 1 + size)]
            i += 1 + size

            switch type {
            case 1:                                             // global
                switch tag {
                case 0: g.usagePage = unsigned(payload)
                case 1: g.logicalMin = signed(payload)
                case 2:
                    g.logicalMax = signed(payload)
                    // "25 ff" next to a minimum of 0 means 255.
                    if g.logicalMax < g.logicalMin { g.logicalMax = unsigned(payload) }
                case 7: g.size = unsigned(payload)
                case 8: g.reportID = unsigned(payload)
                case 9: g.count = unsigned(payload)
                case 0xA: stack.append(g)
                case 0xB: if let top = stack.popLast() { g = top }
                default: break                                  // physical limits, unit, exponent
                }
            case 2:                                             // local
                switch tag {
                case 0:
                    let n = unsigned(payload)
                    local.usages.append(size == 4 ? n & 0xFFFF : n)
                case 1: local.minUsage = size == 4 ? unsigned(payload) & 0xFFFF : unsigned(payload)
                case 2: local.maxUsage = size == 4 ? unsigned(payload) & 0xFFFF : unsigned(payload)
                default: break
                }
            case 0:                                             // main
                switch tag {
                case 0x8, 0x9, 0xB:
                    let flags = unsigned(payload)
                    var usages = local.usages
                    if let lo = local.minUsage, let hi = local.maxUsage, hi >= lo, hi - lo < 4096 {
                        usages += Array(lo...hi)
                    }
                    let bits = g.size * g.count
                    let id = g.reportID
                    if tag == 0x8 {
                        let start = inputBit[id] ?? (usesIDs ? 8 : 0)
                        let f = HIDField(reportID: id, bitOffset: start, bitSize: g.size, count: g.count, usagePage: g.usagePage,
                                         usages: usages, logicalMin: g.logicalMin, logicalMax: g.logicalMax, flags: flags)
                        if fields[id] == nil { fields[id] = []; order.append(id) }
                        fields[id]!.append(f)
                        inputBit[id] = start + bits
                    } else if tag == 0x9 {
                        outputBit[id, default: 0] += bits
                    } else {
                        featureBit[id, default: 0] += bits
                    }
                    local = Locals()
                case 0xA, 0xC:
                    local = Locals()
                default:
                    local = Locals()
                }
            default:
                break
            }
        }
        for id in order {
            d.inputs[id] = HIDReportLayout(id: id, fields: fields[id] ?? [], bitCount: inputBit[id] ?? 0)
        }
        d.outputBits = outputBit
        d.featureBits = featureBit
        return d
    }

    /// Whether the descriptor has a Report ID item at all (a global item with tag 8).
    private static func containsReportID(_ data: [UInt8]) -> Bool {
        var i = 0
        while i < data.count {
            let prefix = data[i]
            if prefix == 0xFE {
                guard i + 1 < data.count else { return false }
                i += 3 + Int(data[i + 1])
                continue
            }
            let sizeCode = Int(prefix & 0x03)
            let size = sizeCode == 3 ? 4 : sizeCode
            if (prefix >> 2) & 0x03 == 1, prefix >> 4 == 8 { return true }
            i += 1 + size
        }
        return false
    }

    // MARK: The Xbox-protocol packet

    /// The button bits of the Xbox 360 protocol's input packet (bytes 2 and 3, least significant bit first), as published for that protocol.
    static let xinputButtons = ["D-pad up", "D-pad down", "D-pad left", "D-pad right", "Start", "Back", "LS", "RS",
                                "LB", "RB", "Guide", "unused bit 3 of byte 3", "A", "B", "X", "Y"]

    /// The first byte that is not part of the published packet: what a vendor adds from here on is classified as press bits.
    static let xinputFixedBytes = 14

    /// The layout of an Xbox-protocol input packet read from an interrupt endpoint: byte 0 the message type (0 = input), byte 1 the
    /// length, bytes 2 and 3 sixteen buttons, byte 4 the left trigger, byte 5 the right trigger, bytes 6 to 13 the two sticks (four
    /// little-endian 16-bit values: LX, LY, RX, RY). Every bit of byte 14 and after is classified as a press bit named "extra byte N bit M":
    /// a vendor's own keys would sit there, and the noise mask of a hands-still step still removes any that move by themselves.
    /// There is no report id, so the layout answers to id 0.
    static func xinput(packetSize: Int) -> HIDReportDescriptor {
        func field(_ offset: Int, size: Int, count: Int = 1, label: String, flags: Int = 0x02) -> HIDField {
            HIDField(reportID: 0, bitOffset: offset, bitSize: size, count: count, usagePage: 0, usages: [], logicalMin: 0,
                     logicalMax: (1 << min(size, 30)) - 1, flags: flags, label: label)
        }
        var fields = [field(0, size: 8, count: 2, label: "message type and length", flags: 0x01)]
        for (i, name) in xinputButtons.enumerated() { fields.append(field(16 + i, size: 1, label: name)) }
        fields.append(field(32, size: 8, label: "LT"))
        fields.append(field(40, size: 8, label: "RT"))
        for (i, name) in ["LX", "LY", "RX", "RY"].enumerated() { fields.append(field(48 + 16 * i, size: 16, label: name)) }
        let bytes = max(packetSize, xinputFixedBytes)
        for byte in xinputFixedBytes..<bytes {
            for bit in 0..<8 { fields.append(field(byte * 8 + bit, size: 1, label: "extra byte \(byte) bit \(bit)")) }
        }
        var d = HIDReportDescriptor()
        d.inputs[0] = HIDReportLayout(id: 0, fields: fields, bitCount: bytes * 8)
        return d
    }

    // MARK: Reading values

    /// The unsigned value of `size` bits starting at `offset` (least significant bit first); bytes past the end read as 0.
    static func value(of bytes: [UInt8], bitOffset offset: Int, bitSize size: Int) -> Int {
        var v = 0
        for k in 0..<min(size, 62) {
            let bit = offset + k
            let byte = bit / 8
            guard byte < bytes.count else { break }
            if bytes[byte] & UInt8(1 << (bit % 8)) != 0 { v |= 1 << k }
        }
        return v
    }

    // MARK: Names

    private static let desktopUsages: [Int: String] = [
        0x30: "X", 0x31: "Y", 0x32: "Z", 0x33: "Rx", 0x34: "Ry", 0x35: "Rz", 0x36: "Slider", 0x37: "Dial", 0x38: "Wheel", 0x39: "Hat",
    ]

    /// The owner's word for element `i` of `field`: "Button 2", "Hat", "X", "vendor 0x21 bit 5".
    static func name(of field: HIDField, element i: Int) -> String {
        if let label = field.label { return label }
        guard let u = field.usage(ofElement: i) else { return "padding" }
        switch field.usagePage {
        case 0x01: return desktopUsages[u] ?? "usage 0x\(String(u, radix: 16))"
        case 0x09: return "Button \(u)"
        default: return name(ofUsage: u, page: field.usagePage, bitIndex: field.bitSize == 1 ? i : nil)
        }
    }

    /// The owner's word for a usage on a page ("key 1", "Button 2", "consumer 0xea"); `bitIndex` is the element's index in a one-bit
    /// vendor field ("vendor 0x21 bit 5"). The words of a list's slots come from here too.
    static func name(ofUsage u: Int, page: Int, bitIndex: Int? = nil) -> String {
        func hex(_ n: Int) -> String { String(n, radix: 16) }
        switch page {
        case 0x01: return desktopUsages[u] ?? "usage 0x\(hex(u))"
        case 0x07: return keyboardName(u)
        case 0x09: return "Button \(u)"
        case 0x0C: return "consumer 0x\(hex(u))"
        case let p where p >= 0xFF00:
            let pageText = p == 0xFF00 ? "" : "0x\(String(p, radix: 16, uppercase: true)):"
            let name = "vendor \(pageText)0x\(hex(u))"
            // One-bit fields count their bits from 0; a field of bytes is named by its usage.
            return bitIndex.map { "\(name) bit \($0)" } ?? name
        default: return "usage 0x\(hex(page)):0x\(hex(u))"
        }
    }

    private static let keyboardModifiers = ["Left Control", "Left Shift", "Left Option", "Left Command",
                                            "Right Control", "Right Shift", "Right Option", "Right Command"]

    /// The word for a usage of the keyboard page (0x07): "key A", "key 1", "key Return", "key F5", "keypad 3", "key Left Shift"; any other
    /// usage "keyboard 0x1f".
    static func keyboardName(_ u: Int) -> String {
        switch u {
        case 0x04...0x1D: return "key " + String(UnicodeScalar(UInt8(0x41 + u - 0x04)))
        case 0x1E...0x26: return "key \(u - 0x1E + 1)"
        case 0x27: return "key 0"
        case 0x28: return "key Return"
        case 0x29: return "key Escape"
        case 0x2A: return "key Delete"
        case 0x2B: return "key Tab"
        case 0x2C: return "key Space"
        case 0x3A...0x45: return "key F\(u - 0x3A + 1)"
        case 0x68...0x73: return "key F\(u - 0x68 + 13)"
        case 0x59...0x61: return "keypad \(u - 0x59 + 1)"
        case 0x62: return "keypad 0"
        case 0xE0...0xE7: return "key " + keyboardModifiers[u - 0xE0]
        default: return "keyboard 0x\(String(u, radix: 16))"
        }
    }

    /// "none", "N", "NE" … for a hat value (outside the logical range = none).
    static func hatName(_ v: Int, field: HIDField) -> String {
        let n = v - field.logicalMin
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        guard n >= 0, n < names.count, v <= field.logicalMax else { return "none" }
        return names[n]
    }

    // MARK: Press changes

    /// The press-class changes from `old` to `new` in report `id`, each named from the descriptor. A change whose bits are all in
    /// `noise` (a mask learned while hands were still, same length as the report) is left out.
    func pressChanges(reportID id: Int, old: [UInt8], new: [UInt8], noise: [UInt8]? = nil) -> [HIDChange] {
        guard let layout = layout(forReport: id) else { return [] }
        var out: [HIDChange] = []
        for f in layout.fields where f.bitClass == .press {
            if f.isList {
                out += Self.listChanges(f, old: old, new: new, noise: noise)
                continue
            }
            for e in 0..<f.count {
                let off = f.bitOffset + e * f.bitSize
                let before = Self.value(of: old, bitOffset: off, bitSize: f.bitSize)
                let after = Self.value(of: new, bitOffset: off, bitSize: f.bitSize)
                guard before != after else { continue }
                if let noise {
                    let changed = Self.value(of: noise, bitOffset: off, bitSize: f.bitSize)
                    let diff = before ^ after
                    if diff & ~changed == 0 { continue }
                }
                let isHat = f.isHat && f.isVariable
                let from = f.bitSize == 1 ? (before == 0 ? "off" : "on") : isHat ? Self.hatName(before, field: f) : String(before)
                let to = f.bitSize == 1 ? (after == 0 ? "off" : "on") : isHat ? Self.hatName(after, field: f) : String(after)
                let down = f.bitSize == 1 ? after != 0 : (isHat ? Self.hatName(after, field: f) != "none" : after != 0)
                out.append(HIDChange(byte: off / 8, bit: off % 8, width: f.bitSize, name: Self.name(of: f, element: e),
                                     from: from, to: to, down: down))
            }
        }
        return out
    }

    /// The changes of one list of usages: the set of usages down before against the set after (a key that moves to another slot is no
    /// change), each that appeared down and each that went up, named from its usage. A report with an error code in the list (rollover) says
    /// nothing about it, so nothing is reported for that list when either report holds one.
    private static func listChanges(_ f: HIDField, old: [UInt8], new: [UInt8], noise: [UInt8]?) -> [HIDChange] {
        let before = f.listState(in: old, noise: noise), after = f.listState(in: new, noise: noise)
        guard !before.error, !after.error else { return [] }
        func change(_ usage: Int, down: Bool) -> HIDChange {
            HIDChange(byte: f.bitOffset / 8, bit: f.bitOffset % 8, width: f.bitSize,
                      name: name(ofUsage: usage, page: f.usagePage), from: down ? "off" : "on", to: down ? "on" : "off", down: down,
                      listWord: f.listWord, listBytes: f.listBytesText)
        }
        return before.down.filter { !after.down.contains($0) }.map { change($0, down: false) }
            + after.down.filter { !before.down.contains($0) }.map { change($0, down: true) }
    }

    /// Whether report `id` shows any press-class control held (a button on, a hat off centre) outside `noise`: the state, not a change.
    func holdsPress(reportID id: Int, bytes: [UInt8], noise: [UInt8]? = nil) -> Bool {
        guard let layout = layout(forReport: id) else { return false }
        for f in layout.fields where f.bitClass == .press {
            if f.isList {
                if !f.listState(in: bytes, noise: noise).down.isEmpty { return true }
                continue
            }
            for e in 0..<f.count {
                let off = f.bitOffset + e * f.bitSize
                let after = Self.value(of: bytes, bitOffset: off, bitSize: f.bitSize)
                if let noise, after & ~Self.value(of: noise, bitOffset: off, bitSize: f.bitSize) == 0 { continue }
                if f.isHat && f.isVariable {
                    if Self.hatName(after, field: f) != "none" { return true }
                } else if after != 0 {
                    return true
                }
            }
        }
        return false
    }

    /// "bytes 28–31, 33": the bytes with at least one bit set in `mask` (byte numbers as in the report), as runs.
    static func byteRangesText(_ mask: [UInt8]) -> String {
        var runs: [ClosedRange<Int>] = []
        for (i, b) in mask.enumerated() where b != 0 {
            if let last = runs.last, last.upperBound == i - 1 { runs[runs.count - 1] = last.lowerBound...i } else { runs.append(i...i) }
        }
        guard !runs.isEmpty else { return "" }
        let parts = runs.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" }
        return (runs.count == 1 && runs[0].count == 1 ? "byte " : "bytes ") + parts.joined(separator: ", ")
    }
}
