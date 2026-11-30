import Foundation

// The controller-hold's values (docs/plans/app-profiles-plan.md, "P2: the hold in the engine"): what it shows, the numbers it waits
// on, and the two small files it keeps. Foundation only: the engine and the app both compile this (the status crosses the link).

/// What the hold says about itself: the engine's status file, the link's status event, the app's mirror and the Controller menu read
/// it. One plain state, a note when it is not doing what the owner asked, and the colour the bar shows while it holds.
struct HoldReadout: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        /// Not holding: the setting is off, or the hold waits for the controller (off, asleep, being given back) or for the Mac.
        case off
        /// Reading the key table, entering software mode, writing the table and the bar colour.
        case settingUp
        /// Software mode, the hold's key table and the bar colour are in place.
        case held
        /// Waiting a while: more than five set-ups in two minutes. It looks again at the next time the controller is on.
        case paused
        /// Given the controller back and stopped, with a note, until the owner turns the setting off and on.
        case stopped
    }

    /// "Let GDHub run the controller": the owner's choice, stored by the engine.
    var setting = false
    var state = State.off
    /// Why the hold is paused or stopped, in words for the owner.
    var note: String?
    /// Lapses (software mode lost without the owner or the Mac asking) in the last minute.
    var lapses = 0
    /// Lapses and set-ups since the engine started, for the Developer run that checks the hold (row 21 of the plan), which records
    /// them at each step's start and end: the minute's `lapses` above ages out during a ten-minute step, these do not.
    var lapsesTotal = 0
    var setUpsTotal = 0
    /// The colour the bar shows while the hold is on (`#rrggbb`) and its name; nil otherwise.
    var colour: String?
    var colourName: String?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        setting = try c.decodeIfPresent(Bool.self, forKey: .setting) ?? false
        state = (try? c.decodeIfPresent(State.self, forKey: .state)) ?? .off
        note = try c.decodeIfPresent(String.self, forKey: .note)
        lapses = try c.decodeIfPresent(Int.self, forKey: .lapses) ?? 0
        lapsesTotal = try c.decodeIfPresent(Int.self, forKey: .lapsesTotal) ?? 0
        setUpsTotal = try c.decodeIfPresent(Int.self, forKey: .setUpsTotal) ?? 0
        colour = try c.decodeIfPresent(String.self, forKey: .colour)
        colourName = try c.decodeIfPresent(String.self, forKey: .colourName)
    }

    /// The hold keeps the controller in software mode (or is getting there): the bar shows its colour, the paddles go through the
    /// App path, the slot is not read.
    var isOn: Bool { state == .settingUp || state == .held }

    /// The one plain line the Controller menu shows when the hold is paused or stopped; nil otherwise.
    var menuLine: String? {
        switch state {
        case .paused: return "GDHub paused holding the controller" + (note.map { ": \($0)" } ?? "")
        case .stopped: return "GDHub stopped holding the controller" + (note.map { ": \($0)" } ?? "")
        default: return nil
        }
    }
}

/// The numbers and choices of the hold that are not settled yet, in one place. Each one that waits for an owner's check names the row
/// that settles it; the defaults are the plan's.
struct HoldParameters: Equatable, Sendable {
    /// How often the bar colour is written again while held, in seconds. **Row 19** (`hw-light-rewrite`: "Controller lights: how long a
    /// colour stays", version 2, run 2026-11-30 09:19) settled it: in software mode with the keep-alive a colour written once stayed on
    /// for the whole 90 s (twice), and writes every 12, 8 and 4 s never made it blink (34 writes, none refused). So the write is not
    /// needed to keep the light; it is kept as cheap insurance at a third of the 90 s that was seen, and row 21 watches the bar for
    /// 2 and 10 minutes under it.
    var lightRewriteEvery: Double = 30
    /// The keys the hold's key table sets to `keep` (1); every other byte is as read. G1-G5 only. **Row 20** (`hw-every-control`:
    /// "Controller keys: every control in software mode", 2026-11-30 17:48) settled it: with G1-G5 at 1 every control shows in
    /// report 0x06 in software mode (the paddles and SAX by their own bit only, no echo) and sends its software event; byte 24 is
    /// Start, which shows although it is 0; bytes 0, 15 and 25 belong to no control. G5 pressed twice in software mode did nothing
    /// the owner could see, so it stays at 1.
    var tableKeys: [String] = ["g1", "g2", "g3", "g4", "g5"]
    /// The give-back closes the lighting handle (false). **Row 19** settled it: with the handle left open the controller still showed
    /// its moving rainbow (and closing it then left the light off), so keeping it open saves nothing; the owner's colour comes back
    /// only with Profile pressed once round, either way.
    var giveBackKeepsLights = false

    /// The hold's bar colour: the owner's profile colour, Green, as a constant until profiles arrive in P4. LED values, not a
    /// screen colour: the screen green #39C16C (blue 0x6C) showed as cyan on the bar (row 21, 2026-11-30: "always was cyan"),
    /// so the bar gets pure green.
    var barColour = LEDColor(r: 0x00, g: 0xFF, b: 0x00)
    var barColourName = "Green"

    /// After a lapse the hold sets up again at most once per this many seconds ...
    var lapseSetUpEvery: TimeInterval = 10
    /// ... and stops with a note at this many lapses within `lapseWindow` seconds.
    var lapseLimit = 3
    var lapseWindow: TimeInterval = 60
    /// More than this many set-ups within `setUpWindow` seconds pause the hold (an engine respawn loop).
    var setUpLimit = 5
    var setUpWindow: TimeInterval = 120

    /// `#rrggbb` of the bar colour.
    var barColourHex: String { String(format: "#%02X%02X%02X", barColour.r, barColour.g, barColour.b) }
}

/// The hold's two files under `state/`: the owner's setting (default off) and the times of the recent set-ups (the counter that
/// survives an engine respawn). With no URL it keeps both in memory, which is what a test and an engine without a data folder use.
final class HoldStore: @unchecked Sendable {
    static let settingFileName = "state/controller-hold.json"
    static let setUpsFileName = "state/controller-hold-setups.json"

    /// The owner's files (`GDHUB_SUPPORT_DIR`, a throw-away folder under the unit tests).
    static var standard: HoldStore {
        HoldStore(settingURL: MappingStore.defaultURL(fileName: settingFileName), setUpsURL: MappingStore.defaultURL(fileName: setUpsFileName))
    }

    private struct SettingFile: Codable { var schema = 1; var enabled = false }
    private struct SetUpsFile: Codable { var schema = 1; var times: [Double] = [] }

    private let settingURL: URL?
    private let setUpsURL: URL?
    private let lock = NSLock()
    private var memorySetting = false
    private var memorySetUps: [Double] = []

    init(settingURL: URL? = nil, setUpsURL: URL? = nil) {
        self.settingURL = settingURL
        self.setUpsURL = setUpsURL
    }

    /// Off when there is no file or it cannot be read.
    func loadSetting() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let url = settingURL else { return memorySetting }
        guard let data = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(SettingFile.self, from: data) else { return false }
        return f.enabled
    }

    func saveSetting(_ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        memorySetting = on
        guard let url = settingURL else { return }
        write(SettingFile(enabled: on), to: url)
    }

    /// The set-up times (seconds since 1970) not older than `window` before `now`.
    func recentSetUps(now: Double, window: TimeInterval) -> [Double] {
        lock.lock(); defer { lock.unlock() }
        return loadSetUps().filter { now - $0 < window && $0 <= now + 1 }
    }

    /// Adds one set-up at `now` and forgets the old ones.
    func recordSetUp(now: Double, window: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        let kept = loadSetUps().filter { now - $0 < window && $0 <= now + 1 } + [now]
        memorySetUps = kept
        if let url = setUpsURL { write(SetUpsFile(times: kept), to: url) }
    }

    private func loadSetUps() -> [Double] {
        guard let url = setUpsURL else { return memorySetUps }
        guard let data = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(SetUpsFile.self, from: data) else { return [] }
        return f.times
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        guard let data = try? e.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// Which mapping the engine drives: the owner's stored one, or, while the controller-hold is engaged, a copy with the paddle and SAX
/// keys left on "Controller's profile" composed into what their echo would have sent (`ControlMapping.composedForHold`), which the
/// driver's GDHM v1 refuses (`MapBlobEncoder.limit`), so the engine's Swift mapper drives the pad. One function so a test can say it.
enum MappingForHold {
    static func effective(stored: ControlMapping, holdEngaged: Bool) -> ControlMapping {
        holdEngaged ? stored.composedForHold() : stored
    }
}
