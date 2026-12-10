import Foundation

// The Developer input monitor of a listed controller (docs/plans/omega-plan.md, "Answers" 20:52 and 21:07; mockup C): what it shows of the
// reports the listening taps deliver. This file is the pure core: no IOKit, no clock, no taps. It is fed interface changes, reports,
// sound changes and notes with kernel times, and it answers with a snapshot: the source chips, what is held now, the raw line of the
// stream that changed last, the log (newest first, 500 lines) and which controls of the drawing light up.
//
// Decoding is `DevListenRun`'s, unchanged (descriptor parsing, the noise a first second of reports shows moving by itself, the trigger
// words "LT pulled past half"). What is new is only the naming: the device's description says, per role of the identity a report came
// from, what each decoded signal is (`DeviceSignalRow`: its control on the drawing and the controls that send the same signal).
// Nothing here names a device. Nothing here sends anything: the taps only listen.

// MARK: - What the drawing shows

/// How the input monitor lights a control of the drawing.
enum DevLit: Equatable {
    /// The control the signal belongs to (and any control that lights with it): filled orange, as a pressed button on the Envision's page.
    case pressed
    /// A control that sends the very same signal in this connection: a dashed orange outline.
    case same
}

// MARK: - What the monitor needs of a device (data)

/// A device's description turned into what the monitor reads: the vendor, the products and USB interfaces to listen to, the role of each
/// product (which signal table applies to its reports), and the labels of the drawing's controls.
struct DevInputMonitorProfile: Equatable {
    var vendorId: Int
    var productIds: [Int]
    var usbInterfaces: [DevUSBInterfaceMatch]
    var roleByProduct: [Int: String]
    var roleWords: [String: String]
    /// Role, then the signal's name, to its row.
    var rows: [String: [String: DeviceSignalRow]]
    /// Control id to the label the drawing shows for it.
    var labels: [String: String]
    /// The touchpad the controller's keyboard interface reports (docs/plans/omega-plan.md, O7c), and the pinned descriptor hash of that interface (lowercase hex):
    /// its touch report is decoded as touch, not as raw usages, only on an interface whose descriptor is that one. nil: none.
    var touch: TouchLayout?
    var touchDescriptorSHA256: String?
    /// The bytes of a touch report that can change what it says (`TouchLayout.significantBytes`), worked out once.
    var touchSignificant: [Int] = []
    /// The controls whose own keys arrive on the keyboard interface (the G-keys and the paddles and side buttons: `DeviceDescription.keyControls`). While the
    /// engine holds that interface exclusively (O7m) the monitor reads their presses from the engine's input mirror.
    var keyControls: Set<String> = []

    /// nil when the description has no `listen` (the device has no monitor of this kind) or no identity. `learned`: the keys learned for the controller's
    /// G-keys (O7n) are the keys those rows stand for ("key F21" is G3), in place of the description's own.
    init?(description: DeviceDescription, layout: ControlLayout?, learned: LearnedKeys = .empty) {
        guard let listen = description.listen, let vendor = description.identities.first?.vendorId else { return nil }
        let own = description.identities.filter { $0.vendorId == vendor }
        vendorId = vendor
        productIds = own.map(\.productId)
        usbInterfaces = listen.usbInterfaces ?? []
        roleByProduct = Dictionary(own.map { ($0.productId, $0.role) }, uniquingKeysWith: { first, _ in first })
        roleWords = listen.roleWords ?? [:]
        var rows: [String: [String: DeviceSignalRow]] = [:]
        for i in own { rows[i.role] = Self.applyingLearnedGKeys(learned, to: description.signalRows(forRole: i.role), description: description) }
        self.rows = rows
        labels = Dictionary((layout?.controls ?? []).map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        touch = description.touchLayout
        touchDescriptorSHA256 = description.touchLayout == nil ? nil : description.engineRead?.keyList.descriptorSHA256.lowercased()
        touchSignificant = description.touchLayout?.significantBytes ?? []
        keyControls = description.keyControls
    }

    /// `rows` with the keys learned for the G-keys (O7n) in place of their defaults: the rows whose control is a G-key that has a learned key (its digit,
    /// and a factory Consumer usage) are replaced by one row for the learned key, named as the monitor names a keyboard usage ("key F21"), so the
    /// line says "key F21 = G3 down" and the drawing lights G3. A G-key with nothing learned keeps its rows. Pure.
    static func applyingLearnedGKeys(_ learned: LearnedKeys, to rows: [String: DeviceSignalRow], description: DeviceDescription) -> [String: DeviceSignalRow] {
        var out = rows
        for control in description.learnableGKeyControls.values.sorted() {
            guard let usage = learned.usage(of: control), LearnedKeys.isKeyUsage(usage), out.values.contains(where: { $0.control == control }) else { continue }
            for (name, row) in rows where row.control == control { out[name] = nil }
            out[HIDReportDescriptor.name(ofUsage: usage, page: KeyListDecoder.keyboardPage)] = DeviceSignalRow(control: control)
        }
        return out
    }

    /// The match the taps are given: every HID interface of the listed products, and the listed USB interfaces.
    var match: DevMatch {
        DevMatch(vendorId: vendorId, productIds: productIds, usagePages: nil, usbInterfaces: usbInterfaces.isEmpty ? nil : usbInterfaces)
    }

    func label(_ control: String) -> String { labels[control] ?? control }
}

// MARK: - What the snapshot holds

struct DevInputMonitorSnapshot: Equatable {
    /// One source the monitor reads: an interface, or the Mac's sound.
    struct Source: Equatable, Identifiable {
        var id: Int
        var title: String
        var detail: String
        /// "250/s", "quiet" (nothing came in the last moment), or for the sound the volume.
        var rate: String
        /// Something changed on it a moment ago.
        var flashing: Bool
        /// The word the log puts in its source column.
        var short: String
    }

    /// A signal that is down now.
    struct Held: Equatable, Identifiable {
        var id: String
        /// "A = ✕", "LT = L2 100%".
        var text: String
    }

    struct Line: Equatable, Identifiable {
        var id: Int
        var tNs: UInt64
        var source: String
        var text: String
        /// "byte 8 bit 5"; "CoreAudio" for a sound change.
        var place: String
    }

    /// The newest report of the stream that changed last: its first bytes, which changed, which move by themselves.
    struct RawLine: Equatable {
        /// "report 01", "XInput packet".
        var label: String
        var bytes: [UInt8]
        var changed: [Bool]
        var still: [Bool]
        /// How many more bytes the report has than are shown.
        var more: Int
    }

    var sources: [Source] = []
    var held: [Held] = []
    var raw: RawLine?
    /// Newest first.
    var log: [Line] = []
    var lit: [String: DevLit] = [:]
    var paused = false
    /// "PC position · 1B1C:3A2A"-style words (the role, then vendor:product) of what is attached; "" while nothing is.
    var connection = ""
    /// What the taps said about interfaces they left alone or could not open (the newest few).
    var notes: [String] = []

    static let empty = DevInputMonitorSnapshot()
}

// MARK: - The core

struct DevInputMonitorCore {
    /// Lines kept in the log.
    static let capacity = 500
    /// A first stretch of reports on each interface learns what moves by itself.
    static let learnNs: UInt64 = 1_000_000_000
    /// How long a source chip flashes after something changed on it.
    static let flashNs: UInt64 = 400_000_000
    /// Bytes of a report shown on the raw line (more, when a changed byte lies beyond).
    static let rawBytes = 16
    static let maxNotes = 3
    /// The sound source's id (interfaces have the run's numbers, 0 or more).
    static let soundSource = -1

    /// A key learned for a G-key changes its rows (`DevInputMonitorProfile.applyingLearnedGKeys`): the profile is replaced, never what was read.
    var profile: DevInputMonitorProfile
    private var run = DevListenRun()
    private var learnUntil: UInt64?
    private var infos: [Int: SourceInfo] = [:]
    private var rates: [Int: Rate] = [:]
    private var flashAt: [Int: UInt64] = [:]
    private var previous: [DevListenRun.Key: [UInt8]] = [:]
    private var held: [HeldEntry] = []
    private var log: [DevInputMonitorSnapshot.Line] = []
    private var nextLine = 0
    private var rawSource: RawSource?
    private var paused = false
    private var notes: [String] = []
    // The Mac's sound (the default output's main volume).
    private var defaultOutputs: Set<String> = []
    private var volumes: [String: Double] = [:]
    private var volumeChannel: [String: Int] = [:]
    private var soundSeen = false
    private var touchWatch: [Int: TouchWatch] = [:]

    /// A finger has to move this far (of 1919 by 1079) from where it was last told to be worth a line, and lines about movement come at most a few
    /// a second: a change of direction after `moveGapNs`, the same direction again after `sameDirectionGapNs`.
    static let moveBand = 40
    static let moveGapNs: UInt64 = 150_000_000
    static let sameDirectionGapNs: UInt64 = 300_000_000

    /// Told of every line the monitor makes, before Pause is looked at (the recording reads here; nothing else does).
    var onLine: ((DevInputMonitorSnapshot.Line) -> Void)?

    init(profile: DevInputMonitorProfile) { self.profile = profile }

    /// The title of an interface the core knows ("Game pad", "Keys and volume"), nil for one it does not.
    func interfaceTitle(src: Int) -> String? { infos[src]?.title }

    private struct SourceInfo {
        /// The interface's report descriptor is the pinned one, so its touch report is decoded as touch.
        var touch = false
        var title: String
        var detail: String
        var short: String
        var vendorId: Int
        var productId: Int
        var role: String?
        var reportIDs: Bool
        var isUSB: Bool
    }

    /// What the monitor follows of one finger to say it in words: where it was last told, which way it went, and when.
    private struct FingerWatch {
        var down = false
        var refX = 0
        var refY = 0
        var direction: String?
        var lastNs: UInt64 = 0
    }

    /// What the monitor follows of one interface's touchpad.
    private struct TouchWatch {
        var tracker = TouchClickTracker()
        var fingers = [FingerWatch(), FingerWatch()]
    }

    private struct Rate {
        var startNs: UInt64
        var count = 0
        var perSecond = 0.0
        var lastNs: UInt64
    }

    private struct Trigger {
        var id: Int
        var bitOffset: Int
        var bitSize: Int
        var low: Int
        var high: Int
    }

    private struct HeldEntry {
        var key: String
        var src: Int
        var name: String
        var row: DeviceSignalRow?
        var trigger: Trigger?
        var percent: Int?
        /// A control the drawing lights without a signal row (what the engine's mirror says, O7m).
        var litControl: String?
    }

    private struct RawSource {
        var src: Int
        var id: Int
        var bytes: [UInt8]
        var changedBytes: [Bool]
    }

    // MARK: Input

    /// An interface attached or went away. A new interface learns noise for its first second.
    mutating func interface(_ change: DevInterfaceChange, tNs: UInt64) {
        run.apply(change, tNs: tNs)
        switch change {
        case .attached(let info):
            infos[info.src] = Self.describe(run.interfaces[info.src] ?? info, profile: profile)
            learnUntil = max(learnUntil ?? 0, tNs + Self.learnNs)
            run.setLearning(true)
        case .detached(let src):
            infos[src] = nil
            rates[src] = nil
            flashAt[src] = nil
            held.removeAll { $0.src == src }
            touchWatch[src] = nil
            previous = previous.filter { $0.key.src != src }
            if rawSource?.src == src { rawSource = nil }
        }
    }

    /// One input report, with the kernel time it was taken.
    mutating func report(src: Int, id: Int, bytes: [UInt8], tNs: UInt64) {
        guard let info = infos[src] else { return }
        if run.learning, let until = learnUntil, tNs >= until {
            run.setLearning(false)
            learnUntil = nil
        }
        let key = DevListenRun.Key(src: src, id: id)
        let before = previous[key]
        let ingested = run.report(src: src, id: id, bytes: bytes, tNs: tNs)
        previous[key] = bytes
        count(src: src, tNs: tNs)
        // The raw line follows a report whose change is outside the noise learnt (bits that move by themselves): a stream whose only
        // changes are noise (a counter ~900 times a second) must not take the line over from the packet of a button just pressed.
        if before == nil || ingested.changed {
            let noise = run.noiseMask(src: src, id: id) ?? []
            var moved = [Bool](repeating: false, count: bytes.count)
            if let before {
                for i in bytes.indices {
                    let diff = i >= before.count ? 0xFF : before[i] ^ bytes[i]
                    if diff & ~(i < noise.count ? noise[i] : 0) != 0 { moved[i] = true }
                }
            }
            if before == nil ? rawSource == nil : moved.contains(true) {
                rawSource = RawSource(src: src, id: id, bytes: bytes, changedBytes: moved)
            }
        }
        if info.touch, let layout = profile.touch, id == layout.reportID {
            // The touchpad's report is told as touch (where the finger is, which way it goes, when it lifts, the click), not as raw usages.
            if let before, !profile.touchSignificant.contains(where: { $0 < before.count && $0 < bytes.count && before[$0] != bytes[$0] }) {
                // nothing that matters changed (the scan-time counter does, hundreds of times a second): no decode
            } else {
                touch(layout, bytes: bytes, src: src, info: info, tNs: tNs)
            }
        } else {
            for change in ingested.presses { handle(change, src: src, id: id, info: info, bytes: bytes, tNs: tNs) }
        }
        refreshPercents(src: src, id: id, bytes: bytes)
    }

    /// The Mac's sound devices that began to be watched (the first call has the ones found at the start).
    mutating func audio(devices blocks: [DevAudioDeviceBlock]) {
        for b in blocks {
            let outputs = b.atStart.filter { $0.scope == .output && $0.property == .volume }
            if let main = outputs.min(by: { $0.channel < $1.channel }) {
                volumeChannel[b.name] = main.channel
                volumes[b.name] = main.value
            }
            if b.roles.contains("default output") { defaultOutputs.insert(b.name) }
        }
        if !defaultOutputs.isEmpty { soundSeen = true }
    }

    /// A change on a sound device. Only the default output's volume is logged ("Mac volume 50% → 44%").
    mutating func audio(change e: DevAudioEvent, tNs: UInt64) {
        if e.property == .defaultDevice, e.scope == .output {
            defaultOutputs = [e.device]
            soundSeen = true
            return
        }
        guard e.property == .volume, e.scope == .output, defaultOutputs.contains(e.device), e.channel == (volumeChannel[e.device] ?? 0) else { return }
        let from = e.from ?? volumes[e.device]
        volumes[e.device] = e.value
        flashAt[Self.soundSource] = tNs
        let to = Self.percent(e.value)
        let text = from.map { "Mac volume \(Self.percent($0))% → \(to)%" } ?? "Mac volume \(to)%"
        append(source: "sound", text: text, place: "CoreAudio", tNs: tNs)
    }

    /// What a tap said about an interface it left alone or could not read.
    mutating func note(_ text: String) {
        guard !notes.contains(text) else { return }
        notes.append(text)
        if notes.count > Self.maxNotes { notes.removeFirst(notes.count - Self.maxNotes) }
    }

    mutating func setPaused(_ on: Bool) { paused = on }

    var isPaused: Bool { paused }

    /// Empties the log (what is held, the raw line and the noise learnt stay).
    mutating func clearLog() { log = [] }

    var logCount: Int { log.count }

    // MARK: The touchpad

    /// One touch report: the lines for a finger that touches, slides or lifts and for the click, and the click's half held (lit on the drawing).
    private mutating func touch(_ layout: TouchLayout, bytes: [UInt8], src: Int, info: SourceInfo, tNs: UInt64) {
        guard let s = layout.sample(bytes) else { return }
        var watch = touchWatch[src] ?? TouchWatch()
        defer { touchWatch[src] = watch }
        func halfWords(_ x: Int) -> String { layout.click.halves[layout.half(ofX: x)].word + " half" }
        for n in 1...min(2, layout.fingers.count) {
            let f = s.finger(n)
            let f0 = layout.fingers[n - 1]
            let place = "bytes \(f0.flags)–\(f0.y + 1)"
            var w = watch.fingers[n - 1]
            if f.down {
                if !w.down {
                    w = FingerWatch(down: true, refX: f.x, refY: f.y, direction: nil, lastNs: tNs)
                    flashAt[src] = tNs
                    append(source: info.short, text: "Finger \(n) touches at \(f.x), \(f.y) (\(halfWords(f.x)))", place: place, tNs: tNs)
                } else {
                    let dx = f.x - w.refX, dy = f.y - w.refY
                    if max(abs(dx), abs(dy)) >= Self.moveBand {
                        let direction = abs(dx) >= abs(dy) ? (dx > 0 ? "right" : "left") : (dy > 0 ? "down" : "up")
                        let gap = tNs &- w.lastNs
                        if gap >= (direction == w.direction ? Self.sameDirectionGapNs : Self.moveGapNs) {
                            w.refX = f.x; w.refY = f.y; w.direction = direction; w.lastNs = tNs
                            flashAt[src] = tNs
                            append(source: info.short, text: "Finger \(n) moves \(direction) to \(f.x), \(f.y)", place: place, tNs: tNs)
                        }
                    }
                }
            } else if w.down {
                w = FingerWatch()
                flashAt[src] = tNs
                append(source: info.short, text: "Finger \(n) lifts", place: place, tNs: tNs)
            }
            watch.fingers[n - 1] = w
        }
        let place = "byte \(layout.click.byte) bit \(layout.click.bit)"
        let table = info.role.flatMap { profile.rows[$0] } ?? [:]
        switch watch.tracker.step(s, layout: layout) {
        case .none:
            break
        case .down(let half):
            let name = "Touchpad click (\(layout.click.halves[half].word) half)"
            if !held.contains(where: { $0.key == "\(src)|\(name)" }) {
                held.append(HeldEntry(key: "\(src)|\(name)", src: src, name: name, row: table[name] ?? DeviceSignalRow(control: layout.click.halves[half].control),
                                      trigger: nil, percent: nil))
            }
            flashAt[src] = tNs
            append(source: info.short, text: "Touchpad click down (\(layout.click.halves[half].word) half)", place: place, tNs: tNs)
        case .up(let half):
            let name = "Touchpad click (\(layout.click.halves[half].word) half)"
            held.removeAll { $0.key == "\(src)|\(name)" }
            flashAt[src] = tNs
            append(source: info.short, text: "Touchpad click up (\(layout.click.halves[half].word) half)", place: place, tNs: tNs)
        }
    }

    // MARK: Signals

    private mutating func handle(_ c: HIDChange, src: Int, id: Int, info: SourceInfo, bytes: [UInt8], tNs: UInt64) {
        let table = info.role.flatMap { profile.rows[$0] } ?? [:]
        let pulled = " pulled past half"
        if c.name.hasSuffix(pulled) {
            let word = String(c.name.dropLast(pulled.count))
            signal(word, down: c.down, trigger: trigger(for: c, word: word, src: src, id: id), table: table, c: c, src: src, info: info, bytes: bytes, tNs: tNs)
        } else if c.name == "Hat", c.width == 4 {
            // A hat is one field with eight directions: leaving one releases its signal, entering another presses that one.
            if c.from != "none" { signal("Hat 0 (\(c.from))", down: false, trigger: nil, table: table, c: c, src: src, info: info, bytes: bytes, tNs: tNs) }
            if c.to != "none" { signal("Hat 0 (\(c.to))", down: true, trigger: nil, table: table, c: c, src: src, info: info, bytes: bytes, tNs: tNs) }
        } else {
            signal(c.name, down: c.down, trigger: nil, table: table, c: c, src: src, info: info, bytes: bytes, tNs: tNs)
        }
    }

    private mutating func signal(_ name: String, down: Bool, trigger: Trigger?, table: [String: DeviceSignalRow], c: HIDChange, src: Int,
                                 info: SourceInfo, bytes: [UInt8], tNs: UInt64) {
        let row = table[name]
        let key = "\(src)|\(name)"
        if down {
            if !held.contains(where: { $0.key == key }) {
                held.append(HeldEntry(key: key, src: src, name: name, row: row, trigger: trigger, percent: nil))
            }
        } else {
            held.removeAll { $0.key == key }
        }
        flashAt[src] = tNs
        append(source: info.short, text: lineText(name, row: row, down: down, isTrigger: trigger != nil || c.name.hasSuffix(" pulled past half")),
               place: c.placeText, tNs: tNs)
    }

    /// "Button 2 = ✕ down · or Paddle outer left, by the controller's own profile", "LT = L2 pulled past half", "Button 14 down · Touchpad left, Touchpad right send the same".
    private func lineText(_ name: String, row: DeviceSignalRow?, down: Bool, isTrigger: Bool) -> String {
        var t = name
        if let what = equals(row) { t += " = " + what }
        if isTrigger { t += down ? " pulled past half" : " let go" } else { t += down ? " down" : " up" }
        if down, let same = row?.same, !same.isEmpty {
            t += " · " + same.map(profile.label).joined(separator: ", ") + (same.count == 1 ? " sends" : " send") + " the same"
        }
        if down, let maybe = row?.maybe, !maybe.isEmpty {
            t += " · or " + maybe.map(profile.label).joined(separator: " or ") + ", by the controller's own profile"
        }
        return t
    }

    /// The labels of the controls a row stands for: "✕", "D-pad up, D-pad right"; nil when it has none of its own.
    private func equals(_ row: DeviceSignalRow?) -> String? {
        guard let row else { return nil }
        let controls = ([row.control].compactMap { $0 }) + (row.also ?? [])
        return controls.isEmpty ? nil : controls.map(profile.label).joined(separator: ", ")
    }

    private mutating func append(source: String, text: String, place: String, tNs: UInt64) {
        let line = DevInputMonitorSnapshot.Line(id: nextLine, tNs: tNs, source: source, text: text, place: place)
        // A recording (`InputRecorder`) gets every line, paused or not: Pause freezes only what is shown.
        onLine?(line)
        guard !paused else { return }
        log.append(line)
        nextLine += 1
        if log.count > Self.capacity { log.removeFirst(log.count - Self.capacity) }
    }

    /// Where the trigger axis of a "pulled past half" change is in its report and what its range is (for the percent under "Held now").
    private func trigger(for c: HIDChange, word: String, src: Int, id: Int) -> Trigger? {
        guard let layout = run.interfaces[src]?.descriptor?.layout(forReport: id) else { return nil }
        let offset = c.byte * 8 + c.bit
        for f in layout.fields {
            for e in 0..<f.count where f.bitOffset + e * f.bitSize == offset && f.triggerName(ofElement: e) == word {
                return Trigger(id: id, bitOffset: offset, bitSize: f.bitSize, low: f.logicalMin, high: f.logicalMax)
            }
        }
        return nil
    }

    private mutating func refreshPercents(src: Int, id: Int, bytes: [UInt8]) {
        for i in held.indices where held[i].src == src {
            guard let t = held[i].trigger, t.id == id, t.high > t.low else { continue }
            let v = HIDReportDescriptor.value(of: bytes, bitOffset: t.bitOffset, bitSize: t.bitSize)
            held[i].percent = max(0, min(100, Int((Double(v - t.low) * 100 / Double(t.high - t.low)).rounded())))
        }
    }

    // MARK: The engine's keys (O7m)

    /// The source id of the engine's mirror of the keyboard interface (interfaces have the run's numbers, 0 or more; the sound is -1).
    static let engineSource = -2
    /// The one note line that says where the keys come from while the engine holds the keyboard interface exclusively.
    static let engineKeysNote = "The keyboard interface is held by GDHub's engine (exclusive); keys come from the engine."

    private var engineKeys = false
    private var enginePad = false
    private var enginePadRate = Rate(startNs: 0, lastNs: 0)
    private var engineCount = 0
    private var engineRate = Rate(startNs: 0, lastNs: 0)
    private var engineFingers = [FingerWatch(), FingerWatch()]

    /// The engine holds the controller's keyboard interface exclusively (true) or no longer does: the monitor's own read of it gets nothing then, so its key
    /// lines (and the touchpad's, on the same interface) come from the engine's input mirror (`engineInput`). Lines the engine had given are not kept
    /// held when it stops.
    mutating func setEngineKeys(_ on: Bool) {
        guard on != engineKeys else { return }
        engineKeys = on
        held.removeAll { $0.src == Self.engineSource }
        engineFingers = [FingerWatch(), FingerWatch()]
        flashAt[Self.engineSource] = nil
    }

    var engineKeysOn: Bool { engineKeys }

    // MARK: The engine's game pad (O7o)

    /// The source id of the engine's mirror of the game pad.
    static let enginePadSource = -3
    /// The one note line that says where the game pad's lines come from while the engine reads its interface and the monitor does not.
    static let enginePadNote = "The game pad's interface is read by GDHub's engine; the monitor does not open it. Its lines come from the engine."

    /// The engine reads the controller's Xbox-protocol (game pad) interface and the monitor does not open it (docs/plans/omega-plan.md, O7o): the pad's
    /// buttons, D-pad and triggers come from the engine's input mirror (`engineInput`). What the engine had given is not kept held when it stops.
    mutating func setEnginePad(_ on: Bool) {
        guard on != enginePad else { return }
        enginePad = on
        held.removeAll { $0.src == Self.enginePadSource }
        flashAt[Self.enginePadSource] = nil
    }

    var enginePadOn: Bool { enginePad }

    /// A control of the game pad from the engine's mirror: a button or a D-pad direction pressed or let go, a trigger past half or not (and how far it
    /// is while held). A stick is not a line (the tap's own lines have none either).
    private mutating func enginePadEntry(_ e: EngineInputEntry) {
        let label = profile.label(e.control)
        let key = "engine|pad|\(e.control)"
        let percent = e.value.map { Self.percent(Double($0) / 1023) }
        if let down = e.down {
            if down {
                if !held.contains(where: { $0.key == key }) {
                    held.append(HeldEntry(key: key, src: Self.enginePadSource, name: label, row: nil, trigger: nil, percent: percent, litControl: e.control))
                }
            } else {
                held.removeAll { $0.key == key }
            }
            let text = e.value != nil ? "\(label) \(down ? "pulled past half" : "let go")" : "\(label) \(down ? "down" : "up")"
            flashAt[Self.enginePadSource] = e.tNs
            var r = enginePadRate
            if r.startNs == 0 { r = Rate(startNs: e.tNs, lastNs: e.tNs) }
            r.count += 1
            r.lastNs = max(r.lastNs, e.tNs)
            if e.tNs > r.startNs, e.tNs - r.startNs >= 1_000_000_000 {
                r.perSecond = Double(r.count) / (Double(e.tNs - r.startNs) / 1e9)
                r.startNs = e.tNs
                r.count = 0
            }
            enginePadRate = r
            append(source: "pad", text: text, place: "engine's mirror", tNs: e.tNs)
        } else if let p = percent, let i = held.firstIndex(where: { $0.key == key }) {
            held[i].percent = p
        }
    }

    /// What the engine's mirror says (`EngineEvent.inputChanges`) of the controller's keys: a G-key's or a paddle's or side button's press and release (by
    /// control), a key no control owns (`key X`), the fingers on the touchpad and its click. Anything else (the game pad, which the monitor reads itself)
    /// is not for this. Ignored unless the engine holds the interface.
    mutating func engineInput(_ entries: [EngineInputEntry]) {
        guard engineKeys || enginePad else { return }
        let halves = profile.touch?.click.halves ?? []
        for e in entries {
            let t = e.tNs
            // O7o: the game pad's controls (not a key's control, not the touchpad's click) are the pad lines, when the engine reads its interface.
            if enginePad, e.finger == nil, !e.isUnownedKey, !e.control.isEmpty, !profile.keyControls.contains(e.control),
               !halves.contains(where: { $0.control == e.control }) {
                enginePadEntry(e)
                continue
            }
            guard engineKeys else { continue }
            if let n = e.finger {
                engineFinger(n, e, layout: profile.touch, halves: halves)
                continue
            }
            if e.isUnownedKey, let usage = e.usage, let down = e.down {
                let named = LearnedKeyNames.name(ofUsage: usage)
                let key = "engine|usage \(usage)"
                setEngineHeld(key: key, name: "key " + (named.hasPrefix("key ") ? String(named.dropFirst(4)) : named), litControl: nil, down: down)
                engineLine("key \(named.hasPrefix("key ") ? String(named.dropFirst(4)) : named) \(down ? "down" : "up")", place: "engine's mirror, no control owns it", tNs: t)
                continue
            }
            guard let down = e.down, !e.control.isEmpty else { continue }
            if let half = halves.firstIndex(where: { $0.control == e.control }) {
                let words = halves[half].word + " half"
                setEngineHeld(key: "engine|\(e.control)", name: "Touchpad click (\(halves[half].word) half)", litControl: e.control, down: down)
                engineLine("Touchpad click \(down ? "down" : "up") (\(words))", place: "engine's mirror", tNs: t)
            } else if profile.keyControls.contains(e.control) {
                let label = profile.label(e.control)
                setEngineHeld(key: "engine|\(e.control)", name: label, litControl: e.control, down: down)
                engineLine("\(label) \(down ? "down" : "up")", place: "engine's mirror", tNs: t)
            }
        }
    }

    private mutating func setEngineHeld(key: String, name: String, litControl: String?, down: Bool) {
        if down {
            if !held.contains(where: { $0.key == key }) {
                held.append(HeldEntry(key: key, src: Self.engineSource, name: name, row: nil, trigger: nil, percent: nil, litControl: litControl))
            }
        } else {
            held.removeAll { $0.key == key }
        }
    }

    private mutating func engineLine(_ text: String, place: String, tNs: UInt64) {
        flashAt[Self.engineSource] = tNs
        var r = engineRate
        if r.startNs == 0 { r = Rate(startNs: tNs, lastNs: tNs) }
        r.count += 1
        r.lastNs = max(r.lastNs, tNs)
        if tNs > r.startNs, tNs - r.startNs >= 1_000_000_000 {
            r.perSecond = Double(r.count) / (Double(tNs - r.startNs) / 1e9)
            r.startNs = tNs
            r.count = 0
        }
        engineRate = r
        append(source: "keys", text: text, place: place, tNs: tNs)
    }

    /// A finger of the engine's touch entries, told in the words the monitor uses for the touch report (`touch(_:bytes:...)`).
    private mutating func engineFinger(_ n: Int, _ e: EngineInputEntry, layout: TouchLayout?, halves: [TouchLayout.Half]) {
        guard (1...2).contains(n), let layout else { return }
        var w = engineFingers[n - 1]
        defer { engineFingers[n - 1] = w }
        let place = "engine's mirror (touch, finger \(n))"
        func halfWords(_ x: Int) -> String { halves[layout.half(ofX: x)].word + " half" }
        if e.down == false {
            guard w.down else { return }
            w = FingerWatch()
            engineLine("Finger \(n) lifts", place: place, tNs: e.tNs)
        } else if let x = e.x, let y = e.y {
            if !w.down {
                w = FingerWatch(down: true, refX: x, refY: y, direction: nil, lastNs: e.tNs)
                engineLine("Finger \(n) touches at \(x), \(y) (\(halfWords(x)))", place: place, tNs: e.tNs)
            } else {
                let dx = x - w.refX, dy = y - w.refY
                guard max(abs(dx), abs(dy)) >= Self.moveBand else { return }
                let direction = abs(dx) >= abs(dy) ? (dx > 0 ? "right" : "left") : (dy > 0 ? "down" : "up")
                guard e.tNs &- w.lastNs >= (direction == w.direction ? Self.sameDirectionGapNs : Self.moveGapNs) else { return }
                w.refX = x; w.refY = y; w.direction = direction; w.lastNs = e.tNs
                engineLine("Finger \(n) moves \(direction) to \(x), \(y)", place: place, tNs: e.tNs)
            }
        }
    }

    private func engineRateText(nowNs: UInt64) -> String { rateText(of: engineRate, nowNs: nowNs) }

    private func rateText(of r: Rate, nowNs: UInt64) -> String {
        guard r.startNs != 0, nowNs < r.lastNs || nowNs - r.lastNs <= 1_500_000_000 else { return "quiet" }
        return r.perSecond >= 1 ? "\(Int(r.perSecond.rounded()))/s" : "quiet"
    }

    // MARK: Rates

    private mutating func count(src: Int, tNs: UInt64) {
        var r = rates[src] ?? Rate(startNs: tNs, lastNs: tNs)
        r.count += 1
        r.lastNs = max(r.lastNs, tNs)
        if tNs > r.startNs, tNs - r.startNs >= 1_000_000_000 {
            r.perSecond = Double(r.count) / (Double(tNs - r.startNs) / 1e9)
            r.startNs = tNs
            r.count = 0
        }
        rates[src] = r
    }

    // MARK: Words

    static func percent(_ v: Double) -> Int { Int((max(0, min(1, v)) * 100).rounded()) }

    /// What kind of source an interface is, from what the interface says of itself (its usage, or the USB class triple); no device is named.
    private static func describe(_ i: DevDeviceInterface, profile: DevInputMonitorProfile) -> SourceInfo {
        let role = profile.roleByProduct[i.productId]
        let ids = i.descriptor?.usesReportIDs ?? false
        let touch = profile.touchDescriptorSHA256.map { !$0.isEmpty && $0 == i.descriptorSha256.lowercased() } ?? false
        func make(_ title: String, _ detail: String, _ short: String, usb: Bool = false) -> SourceInfo {
            SourceInfo(touch: touch, title: title, detail: detail, short: short, vendorId: i.vendorId, productId: i.productId, role: role, reportIDs: ids,
                       isUSB: usb)
        }
        if let usb = i.usbRead {
            return usb.isXInput ? make("Game pad", "Xbox protocol (XInput)", "XInput", usb: true)
                : make("USB interface \(usb.number)", "class \(usb.interfaceClass)/\(usb.subClass)/\(usb.interfaceProtocol)", "usb", usb: true)
        }
        var detail = "HID"
        if let d = i.descriptor, d.usesReportIDs {
            let list = d.reportIDs.map(Self.hex2)
            detail = "HID report" + (list.count == 1 ? " " : "s ") + list.joined(separator: ", ")
        }
        let pages = Set([i.primaryUsagePage] + i.usagePairs.map(\.usagePage))
        if i.primaryUsagePage == 0x01, [0x04, 0x05].contains(i.primaryUsage) { return make("Game pad", detail, "pad") }
        if pages.contains(0x0C) || (i.primaryUsagePage == 0x01 && i.primaryUsage == 0x06) {
            return make(pages.contains(0x0C) ? "Keys and volume" : "Keyboard", detail, "keys")
        }
        if i.primaryUsagePage >= 0xFF00 { return make("Vendor channel", "read only", "vendor") }
        return make("HID interface", detail, "hid")
    }

    private func rawLine() -> DevInputMonitorSnapshot.RawLine? {
        guard let r = rawSource, let info = infos[r.src] else { return nil }
        let lastChanged = r.changedBytes.lastIndex(of: true) ?? -1
        let shown = min(r.bytes.count, max(Self.rawBytes, min(lastChanged + 1, 64)))
        let noise = run.noiseMask(src: r.src, id: r.id) ?? []
        let changed = (0..<shown).map { r.changedBytes[$0] }
        let still = (0..<shown).map { !changed[$0] && $0 < noise.count && noise[$0] != 0 }
        let label = info.isUSB ? "\(info.short) packet" : (info.reportIDs ? "report " + Self.hex2(r.id) : "report")
        return DevInputMonitorSnapshot.RawLine(label: label, bytes: Array(r.bytes.prefix(shown)), changed: changed, still: still,
                                               more: r.bytes.count - shown)
    }

    // MARK: Output

    /// Everything the panel and the drawing show, as of `nowNs`.
    func snapshot(nowNs: UInt64) -> DevInputMonitorSnapshot {
        var s = DevInputMonitorSnapshot()
        s.paused = paused
        s.notes = (engineKeys ? [Self.engineKeysNote] : []) + (enginePad ? [Self.enginePadNote] : []) + notes
        for src in run.attached {
            guard let info = infos[src] else { continue }
            if engineKeys, info.short == "keys" { continue }                     // the keyboard interface is the engine's: its source is the engine's mirror
            s.sources.append(.init(id: src, title: info.title, detail: info.detail, rate: rateText(src, nowNs: nowNs),
                                   flashing: flashing(src, nowNs: nowNs), short: info.short))
        }
        if engineKeys {
            s.sources.append(.init(id: Self.engineSource, title: "Keys and volume", detail: "from GDHub's engine (exclusive)",
                                   rate: engineRateText(nowNs: nowNs), flashing: flashing(Self.engineSource, nowNs: nowNs), short: "keys"))
        }
        if enginePad {
            s.sources.append(.init(id: Self.enginePadSource, title: "Game pad", detail: "from GDHub's engine (Xbox protocol)",
                                   rate: rateText(of: enginePadRate, nowNs: nowNs), flashing: flashing(Self.enginePadSource, nowNs: nowNs), short: "pad"))
        }
        if soundSeen {
            let volume = defaultOutputs.compactMap { volumes[$0] }.first
            s.sources.append(.init(id: Self.soundSource, title: "Sound", detail: "Mac volume", rate: volume.map { "\(Self.percent($0))%" } ?? "—",
                                   flashing: flashing(Self.soundSource, nowNs: nowNs), short: "sound"))
        }
        var seen: [String] = []
        for src in run.attached {
            guard let info = infos[src] else { continue }
            let text = Self.hex(info.vendorId) + ":" + Self.hex(info.productId)
            let words = info.role.map { profile.roleWords[$0] ?? $0 }
            let entry = (words.map { $0 + " · " } ?? "") + text
            if !seen.contains(entry) { seen.append(entry) }
        }
        s.connection = seen.joined(separator: "  ")
        var lit: [String: DevLit] = [:]
        for h in held {
            var text = h.name
            if let what = equals(h.row) { text += " = " + what }
            if let p = h.percent { text += " \(p)%" }
            s.held.append(.init(id: h.key, text: text))
            if let row = h.row {
                for id in ([row.control].compactMap { $0 }) + (row.also ?? []) { lit[id] = .pressed }
            }
            if let id = h.litControl { lit[id] = .pressed }
        }
        for h in held {
            for id in (h.row?.same ?? []) + (h.row?.maybe ?? []) where lit[id] == nil { lit[id] = .same }
        }
        s.lit = lit
        s.raw = rawLine()
        s.log = Array(log.reversed())
        return s
    }

    private func rateText(_ src: Int, nowNs: UInt64) -> String {
        guard let r = rates[src], nowNs < r.lastNs || nowNs - r.lastNs <= 1_500_000_000 else { return "quiet" }
        // The last whole second's count; before one has passed, what has come so far (once a quarter of a second has).
        var perSecond = r.perSecond
        let elapsed = nowNs > r.startNs ? Double(nowNs - r.startNs) / 1e9 : 0
        if perSecond == 0, elapsed >= 0.25 { perSecond = Double(r.count) / elapsed }
        return perSecond >= 1 ? "\(Int(perSecond.rounded()))/s" : "quiet"
    }

    private func flashing(_ src: Int, nowNs: UInt64) -> Bool {
        guard let t = flashAt[src] else { return false }
        return nowNs < t || nowNs - t <= Self.flashNs
    }

    private static func hex(_ n: Int) -> String {
        let digits = String(n, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }

    private static func hex2(_ n: Int) -> String {
        let digits = String(n, radix: 16)
        return String(repeating: "0", count: max(0, 2 - digits.count)) + digits
    }
}

extension HIDChange {
    /// Where the change is in the report, in words: "byte 8 bit 5", "byte 8 low nibble", "byte 5", "bytes 2–16" (a list).
    var placeText: String {
        if let listBytes { return listBytes }
        if width == 1 { return "byte \(byte) bit \(bit)" }
        if width == 4, bit == 0 { return "byte \(byte) low nibble" }
        if width == 4, bit == 4 { return "byte \(byte) high nibble" }
        if width == 8 { return "byte \(byte)" }
        return "byte \(byte) bits \(bit)–\(bit + width - 1)"
    }
}

// MARK: - Words for the time column

enum DevInputMonitorText {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// "14:03:21.482": a kernel time shown on the wall clock, from one pair (the kernel time and the date) taken together.
    static func time(_ tNs: UInt64, baseNs: UInt64, baseDate: Date) -> String {
        let delta = tNs >= baseNs ? Double(tNs - baseNs) : -Double(baseNs - tNs)
        return formatter.string(from: baseDate.addingTimeInterval(delta / 1e9))
    }
}
