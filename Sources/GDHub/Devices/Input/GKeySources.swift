import Foundation

// Where the G-keys (canonical buttons 12-16) come from, for a device whose G-keys arrive as keyboard keys (docs/plans/omega-plan.md V3.2).
// The sources are numbers, derived once at load from the description's `signals` rows of the role the engine reads ("key 1" -> g1 ...,
// and the factory Consumer usages of G2 and G4, "consumer 0xea" and "consumer 0xe9"), never typed in twice. Pure and engine-safe.

/// One way a G-key reaches the Mac: a usage on a HID usage page that is down while the key is held.
struct GKeySource: Equatable, Sendable {
    /// HID usage page (7 keyboard, 0x0C consumer) and usage.
    let page: Int
    let usage: Int
    /// 1...5.
    let gKey: Int
}

enum GKeySources {
    /// The canonical button of G1 (`ControlMapping.default`: g1 is button 12 ... g5 button 16).
    static let firstButton = 12
    static let count = 5

    /// The G-key sources of `description`'s `signals` rows for the role its `engineRead` names, in the order of the rows' names. Empty when
    /// the description reads nothing.
    static func derive(from description: DeviceDescription) -> [GKeySource] {
        guard let read = description.engineRead else { return [] }
        let rows = description.signalRows(forRole: read.role)
        var out: [GKeySource] = []
        for name in rows.keys.sorted() {
            guard let control = rows[name]?.control, let g = gKey(ofControl: control), let u = usage(ofRowName: name) else { continue }
            out.append(GKeySource(page: u.page, usage: u.usage, gKey: g))
        }
        return out
    }

    /// The G-key sources with the keys learned for the G-keys applied (O7n; the owner, 2026-12-10: "G1-G5 to F19-F23 in hardware"). A G-key the description
    /// lets Learn (`DeviceDescription.learnableGKey`) that has a learned key is read from that key alone, on the keyboard page: the description's own
    /// sources of that G-key (its digit, and a factory Consumer usage) are dropped, so G2 learned has no volume rule. A G-key with nothing learned keeps
    /// the description's sources; so does everything when `learned` is empty (`derive(from:)` is this with nothing learned). A default source of
    /// another G-key on the same usage as a learned key gives way to the learned one (a hand-edited file cannot make one key two G-keys).
    static func derive(from description: DeviceDescription, learned: LearnedKeys) -> [GKeySource] {
        let base = derive(from: description)
        var keyOf: [Int: Int] = [:]
        for (g, control) in description.learnableGKeyControls.sorted(by: { $0.key < $1.key }) {
            if let u = learned.usage(of: control), LearnedKeys.isKeyUsage(u) { keyOf[g] = u }
        }
        guard !keyOf.isEmpty else { return base }
        let taken = Set(keyOf.values)
        var out = base.filter { s in keyOf[s.gKey] == nil && !(s.page == KeyListDecoder.keyboardPage && taken.contains(s.usage)) }
        for g in keyOf.keys.sorted() { out.append(GKeySource(page: KeyListDecoder.keyboardPage, usage: keyOf[g]!, gKey: g)) }
        return out
    }

    /// "g3" -> 3; anything else nil.
    static func gKey(ofControl id: String) -> Int? {
        guard id.count == 2, id.hasPrefix("g"), let n = Int(id.dropFirst()), (1...count).contains(n) else { return nil }
        return n
    }

    /// The (page, usage) a row name stands for: the decoder's own words read the other way ("key 1" is keyboard usage 0x1e, "consumer 0xea"
    /// is Consumer usage 0xea). nil for a name that is neither.
    static func usage(ofRowName name: String) -> (page: Int, usage: Int)? {
        if name.hasPrefix("consumer 0x") {
            guard let u = Int(name.dropFirst("consumer 0x".count), radix: 16) else { return nil }
            return (0x0C, u)
        }
        for u in 0...0xFF where HIDReportDescriptor.name(ofUsage: u, page: 0x07) == name { return (0x07, u) }
        return nil
    }

    /// The bit of button `button` (12...16) as a G-key mask bit (0...4), or nil.
    static func gBit(ofButton button: Int) -> Int? {
        (firstButton..<firstButton + count).contains(button) ? button - firstButton : nil
    }
}

/// Decodes the receiver's keyboard interface reports into the set of G-keys down. Built once from the interface's report descriptor
/// (already checked against the description's hash): which input reports can carry a G-key source at all (`watchedReportIDs`), so the
/// reader's callback can drop every other report (the touch pad's runs at about 900 a second) before it decodes, logs or allocates.
struct KeyListDecoder: Equatable, Sendable {
    let descriptor: HIDReportDescriptor
    let sources: [GKeySource]
    /// The ids of the input reports that hold a field with a source's usage, ascending.
    let watchedReportIDs: [Int]
    /// The same ids as a bit mask (ids 0...63), for the callback's first test.
    let watchedMask: UInt64

    /// nil when no report carries any source, or `keyListReportID` is not one that does (the layout is not the one the description names).
    /// A report is watched when it holds a field with a source's usage, or a field of the keyboard page (7): every key of the key list can be a
    /// learned control's (docs/plans/omega-plan.md, O7b), so the key list's report is read for all of them.
    init?(descriptor: HIDReportDescriptor, sources: [GKeySource], keyListReportID: Int) {
        var ids: [Int] = []
        for id in descriptor.reportIDs where id >= 0 && id < 64 {
            guard let layout = descriptor.layout(forReport: id) else { continue }
            let carries = layout.fields.contains { f in
                !f.isConstant && (f.usagePage == Self.keyboardPage || sources.contains { s in s.page == f.usagePage && f.usages.contains(s.usage) })
            }
            if carries { ids.append(id) }
        }
        guard !sources.isEmpty, ids.contains(keyListReportID) else { return nil }
        self.descriptor = descriptor
        self.sources = sources
        watchedReportIDs = ids
        watchedMask = ids.reduce(0) { $0 | (1 << UInt64($1)) }
    }

    static let keyboardPage = 0x07

    /// Whether `reportID` can carry a G-key (the callback's first test: no allocation).
    @inline(__always)
    func watches(reportID: UInt32) -> Bool { reportID < 64 && watchedMask & (1 << UInt64(reportID)) != 0 }

    /// The G-keys down in one report (bit 0 = G1 ... bit 4 = G5), or nil when the report says nothing about the keys (not a watched
    /// report, or a rollover error code in a key list: the last answer for that report stands).
    func gBits(reportID: Int, bytes: [UInt8]) -> UInt8? { decode(reportID: reportID, bytes: bytes)?.bits }

    /// What one watched report says: the G-keys down (as `gBits`) and every usage on the keyboard page that is down (the keys of the list and the
    /// modifier bits), each once, ascending. nil as `gBits` is. The one pass the key-list reader makes per report.
    func decode(reportID: Int, bytes: [UInt8]) -> (bits: UInt8, keys: [Int])? {
        guard watchedReportIDs.contains(reportID), let layout = descriptor.layout(forReport: reportID) else { return nil }
        var bits: UInt8 = 0
        var keys: [Int] = []
        for f in layout.fields where !f.isConstant && (f.usagePage == 0x07 || f.usagePage == 0x0C) {
            var down: [Int] = []
            if f.isList {
                let state = f.listState(in: bytes)
                if state.error { return nil }
                down = state.down
            } else if f.isVariable, f.bitSize == 1 {
                for e in 0..<f.count where HIDReportDescriptor.value(of: bytes, bitOffset: f.bitOffset + e, bitSize: 1) != 0 {
                    if let u = f.usage(ofElement: e) { down.append(u) }
                }
            }
            for s in sources where s.page == f.usagePage && down.contains(s.usage) { bits |= 1 << UInt8(s.gKey - 1) }
            if f.usagePage == Self.keyboardPage { for u in down where !keys.contains(u) { keys.append(u) } }
        }
        return (bits, keys.sorted())
    }
}
