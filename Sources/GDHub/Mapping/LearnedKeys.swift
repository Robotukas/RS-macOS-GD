import Foundation
import os

// The keyboard keys GDHub learned for a controller's learnable controls (docs/plans/omega-plan.md, O7b; the owner, 2026-12-08: "Paddles, side buttons
// and touchpad buttons are supposed to be included in remap", and he gives them keys in SCUF's app as he did for G1-G5). Foundation only: the app
// writes the file and both processes read it.
//
// - `LearnedKeys` is the content: control id -> the usage on the keyboard page (7) its key sends.
// - `LearnedKeysStore` is the one file (`DeviceFiles.learnedKeys`): atomic writes, the previous file kept in the device's `learned-keys-backups/`.
//   A missing or unreadable file is "nothing learned".
// - `LearnedKeyPlan` is what the engine and the app work from: which frame button each learned control is (a generic allocation over the description's
//   learnable groups), and which usage reaches which button.
// Nothing here names a controller or a control.

/// Control id -> HID usage (keyboard page 7) of the key that control sends, as learned. The controls of one learnable group share one key.
struct LearnedKeys: Equatable, Sendable {
    var keys: [String: Int] = [:]

    static let empty = LearnedKeys()
    static let version = 1

    /// The usages a key of a control can be: the keys (a letter, a digit, F13...), not the keyboard's error codes (0...3) and not a modifier.
    static func isKeyUsage(_ usage: Int) -> Bool { (4...0xDF).contains(usage) }
    /// The eight modifier usages (Control, Shift, Option, Command on each side).
    static func isModifierUsage(_ usage: Int) -> Bool { (0xE0...0xE7).contains(usage) }

    func usage(of control: String) -> Int? { keys[control] }

    /// The usage of `group` (its first control that has one).
    func usage(ofGroup group: [String]) -> Int? { group.lazy.compactMap { keys[$0] }.first }

    /// The group (of `groups`) whose key is `usage`, or nil.
    func group(of usage: Int, in groups: [[String]]) -> [String]? { groups.first { self.usage(ofGroup: $0) == usage } }

    /// `self` with `group` given `usage`: every control of the group holds it, and the group that had it before (another one) loses it.
    func assigning(_ usage: Int, to group: [String], in groups: [[String]]) -> LearnedKeys {
        var next = self
        for other in groups where other != group && self.usage(ofGroup: other) == usage { for c in other { next.keys[c] = nil } }
        for c in group { next.keys[c] = usage }
        return next
    }

    /// `self` as `groups` allows it: only controls of a group, only key usages, every control of a group holding the group's one key, and one group
    /// per usage (the first group in the list keeps it). Pure; a file that says otherwise is read as this.
    func normalised(groups: [[String]]) -> LearnedKeys {
        var out = LearnedKeys()
        var taken = Set<Int>()
        for group in groups {
            guard let u = group.lazy.compactMap({ keys[$0] }).first(where: { Self.isKeyUsage($0) }), taken.insert(u).inserted else { continue }
            for c in group { out.keys[c] = u }
        }
        return out
    }
}

extension LearnedKeys: Codable {
    private enum CodingKeys: String, CodingKey { case version, keys }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keys = try c.decodeIfPresent([String: Int].self, forKey: .keys) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.version, forKey: .version)
        try c.encode(keys, forKey: .keys)
    }
}

/// How a key's usage is written on a screen: as macOS names it ("F13", "6", "-"), a modifier as its symbol. Pure.
enum LearnedKeyNames {
    /// "F13" for 0x68 ... "F24" for 0x73; the key table's own name for any other key it knows; "key 0x75" for the rest. A modifier: ⌃ ⇧ ⌥ ⌘.
    static func name(ofUsage usage: Int) -> String {
        if let m = modifierSymbol(usage) { return m }
        if (0x68...0x73).contains(usage) { return "F\(usage - 0x68 + 13)" }
        if let chord = KeyChord.key(UInt16(truncatingIfNeeded: usage)), !chord.keyName.isEmpty { return chord.keyName }
        return "key 0x" + String(usage, radix: 16, uppercase: true)
    }

    /// The symbol of a modifier usage (either side), nil for any other.
    static func modifierSymbol(_ usage: Int) -> String? {
        switch usage {
        case 0xE0, 0xE4: return "⌃"
        case 0xE1, 0xE5: return "⇧"
        case 0xE2, 0xE6: return "⌥"
        case 0xE3, 0xE7: return "⌘"
        default: return nil
        }
    }
}

/// What the engine and the app work from, made from a description's learnable groups and the learned keys: each group that has a key is one frame
/// button of the canonical frame, in the order of the list, from `firstButton` on (so a key learned later never moves another's button, and no
/// decoder or Envision binding can already use them: the receiver's report ends at button 19).
struct LearnedKeyPlan: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        /// The controls that share the key (a group of the description).
        var controls: [String]
        /// The usage on the keyboard page.
        var usage: Int
        /// The 1-based button of the canonical frame.
        var button: Int
    }

    /// The first frame button given to a learnable group (button 20: past the 19 buttons of a receiver report).
    static let firstButton = 20
    /// The most groups a description may list (buttons `firstButton`...32).
    static let maxGroups = 32 - firstButton + 1

    let entries: [Entry]

    static let none = LearnedKeyPlan(entries: [])

    init(entries: [Entry]) { self.entries = entries }

    /// The plan of `keys` over `groups`: the group at index `i` is button `firstButton + i`. A group with no key has none.
    init(groups: [[String]], keys: LearnedKeys) {
        var out: [Entry] = []
        for (i, group) in groups.prefix(Self.maxGroups).enumerated() {
            guard let u = keys.usage(ofGroup: group), LearnedKeys.isKeyUsage(u) else { continue }
            out.append(Entry(controls: group, usage: u, button: Self.firstButton + i))
        }
        entries = out
    }

    /// Control id -> its frame button (what `ControlMapping.ownButtons` holds).
    var ownButtons: [String: Int] {
        var m: [String: Int] = [:]
        for e in entries { for c in e.controls { m[c] = e.button } }
        return m
    }

    /// Keyboard usage -> frame button, for the pad's key-list decoding.
    var buttonsByUsage: [Int: Int] { Dictionary(entries.map { ($0.usage, $0.button) }, uniquingKeysWith: { a, _ in a }) }

    var usages: Set<Int> { Set(entries.map(\.usage)) }

    /// Each learned control with its usage (every control of a group, so both touchpad halves).
    var controlUsages: [(control: String, usage: Int)] { entries.flatMap { e in e.controls.map { ($0, e.usage) } } }

    /// `mapping` told what the plan says: the controls that own a frame button, and the control ids beyond the Envision's lists that profiles
    /// may map.
    func applying(to mapping: ControlMapping, extraControls: [String]) -> ControlMapping {
        var m = mapping
        m.ownButtons = ownButtons
        m.extraControlIDs = extraControls
        return m
    }
}

/// The learned-keys file of one controller. Reading: a missing, unreadable or undecodable file is `LearnedKeys.empty`. Writing: atomic, and the file
/// it replaces is kept in `learned-keys-backups/` beside it (the last `backupsKept`). Never any other controller's file: every path comes from the
/// controller's `DeviceFiles`.
struct LearnedKeysStore: Sendable {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "mapping")
    static let backupsKept = 40

    let url: URL
    let backupsDirectory: URL
    /// The description's learnable groups: what a file may hold.
    let groups: [[String]]

    init(files: DeviceFiles, groups: [[String]]) {
        url = files.learnedKeysURL
        backupsDirectory = files.learnedKeysBackupsURL
        self.groups = groups
    }

    /// The keys in the file as `groups` allows them; nothing when there is no file or it cannot be read.
    func load() -> LearnedKeys {
        (try? loadStrict()) ?? .empty
    }

    /// Missing file: empty. A file that cannot be decoded throws (a watcher keeps the last good value then).
    func loadStrict() throws -> LearnedKeys {
        guard FileManager.default.fileExists(atPath: url.path) else { return .empty }
        return try JSONDecoder().decode(LearnedKeys.self, from: Data(contentsOf: url)).normalised(groups: groups)
    }

    /// Writes `keys` (as `groups` allows them). The previous file, when its bytes differ, is first copied into the backups. False when the write failed.
    @discardableResult
    func save(_ keys: LearnedKeys, now: Date = Date()) -> Bool {
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(keys.normalised(groups: groups))
            if let existing = try? Data(contentsOf: url), existing != data { backUp(existing, now: now) }
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            Self.log.error("could not save \(url.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// The backups, newest first.
    func backups() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Best effort: a backup that cannot be written never costs the save itself.
    private func backUp(_ data: Data, now: Date) {
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd HH-mm-ss"
            let stamp = f.string(from: now)
            var candidate = backupsDirectory.appendingPathComponent("learned-keys \(stamp).json")
            var n = 2
            while fm.fileExists(atPath: candidate.path) {            // two changes in one second: keep both
                candidate = backupsDirectory.appendingPathComponent("learned-keys \(stamp)-\(n).json"); n += 1
            }
            try data.write(to: candidate, options: .atomic)
            for old in backups().dropFirst(Self.backupsKept) { try? fm.removeItem(at: old) }
        } catch {
            Self.log.error("could not back up \(url.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }
}

/// Follows the learned-keys file (the engine and the app each hold one): the same directory watch the mapping and the profiles files use, delivering
/// a keys value that differs from the last one delivered.
final class LearnedKeysWatcher: @unchecked Sendable {
    private let watcher: FileValueWatcher<LearnedKeys>

    init(store: LearnedKeysStore, initial: LearnedKeys, queue: DispatchQueue, debounce: TimeInterval = 0.05,
         onKeys: @escaping (LearnedKeys) -> Void) {
        watcher = FileValueWatcher(name: "learned keys", directory: store.url.deletingLastPathComponent(), initial: initial, queue: queue,
                                   debounce: debounce,
                                   load: { try store.loadStrict() },
                                   onValue: onKeys)
    }

    @discardableResult
    func start() -> Bool { watcher.start() }

    /// Safe from any thread.
    func stop() { watcher.stop() }
}
