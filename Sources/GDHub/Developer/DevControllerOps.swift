import Foundation

// Developer mode and the controller's own channel (docs/plans/controller-tests-plan.md, "K2: Developer mode"). Everything in
// this file is pure: the vocabulary of a template's `controller` ops, the answers of an ask step, what a report keeps of an op,
// and the validation of both. The bytes of an op come from the device's hardware description (`HardwareDescription`), never
// from the template; `ControllerTakeover` (the guard) does the sending.

// MARK: - Ask answers

/// The answers of an ask step (`expect.choices`): a list of words, or the word `"lights"` for the lights the controller really
/// has (`LightsDescription.onDeviceLights`, by name) followed by "Nothing lit", "More than one" and "Somewhere else". The
/// consent ask has no choices: its answers are always `consentAnswers`.
enum DevChoices: Codable, Equatable {
    case list([String])
    case lights
    /// A word this build does not know: kept as written, refused by validation.
    case word(String)

    static let lightsWord = "lights"
    static let goOn = "Go on"
    static let stop = "Stop"
    static let consentAnswers = [goOn, stop]
    static let beyondLights = ["Nothing lit", "More than one", "Somewhere else"]

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let list = try? c.decode([String].self) { self = .list(list); return }
        let word = try c.decode(String.self)
        self = word == Self.lightsWord ? .lights : .word(word)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .list(let l): try c.encode(l)
        case .lights: try c.encode(Self.lightsWord)
        case .word(let w): try c.encode(w)
        }
    }

    /// The buttons of the question; nil for a word this build does not know.
    func answers(lights: LightsDescription) -> [String]? {
        switch self {
        case .list(let l): return l
        case .lights: return lights.onDeviceLights.map(\.name) + Self.beyondLights
        case .word: return nil
        }
    }
}

// MARK: - Ops in a template

/// One entry of a step's `controller` list. `op` is a name from `knownOps`; the other keys belong to some ops only.
struct DevControllerOpSpec: Codable, Equatable {
    var op = ""
    /// `lights`: one LED (0...leds-1) in `color`, every other LED in `others` (black when left out); or `all` LEDs in one colour.
    var led: Int?
    var color: String?
    var others: String?
    var all: String?
    /// `keysToApp` and `keysToController`: layout control ids from the hardware description's key table.
    var controls: [String]?
    /// `heartbeat` and `quiet`.
    var on: Bool?
    /// The controller is expected to refuse this op (or not answer): the status is recorded and the step goes on.
    var expectRefusal: Bool?
    /// `lightRewrite`: send the last colours again every this many seconds (1...60); 0 or absent turns it off.
    var seconds: Double?
    /// `restore`: give the controller back everything but the lighting handle, which is left open.
    var keepLights: Bool?
    /// `testSet`: a bundle id; that app has its own list of the test profiles (the rest use Red alone). Left out of the file when nil.
    var app: String?
    /// `padTrial`: the pad identity the engine publishes for the run (a `PadIdentity` id), and what its test pattern does (`PadTrialPattern`: off,
    /// once, loop, guideOnce; off when left out). Left out of the file when nil.
    var pad: String?
    var pattern: String?
    /// `keyMute` and `keyMuteEnd`: the controller (a `DeviceRegistry` id) whose receiver's keys the engine switches off, for the G-keys `controls` names
    /// (layout control ids, "g1"). Left out of the file when nil.
    var device: String?
    /// `keysProbeArm`: how many reads the keys driver keeps in flight (1...4; 2 when left out). Left out of the file when nil.
    var buffers: Int?
    /// `keysPath`: where the Omega's keys are read from, `driver` or `shared` (K2d). Left out of the file when nil.
    var path: String?

    static let writeOps: Set<String> = ["softwareMode", "lights", "keysToApp", "keysToController", "lightRewrite"]
    static let readOps: Set<String> = ["readKeyTable", "readMode", "readProfile"]
    /// Asks of the background engine that are not about the controller's own channel (app-profiles plan, rows 22-25): the test profiles
    /// (`testSet` begins them, `testSetEnd` puts the owner's back; they also end with the run and with the connection) and the keys and mouse
    /// test (`postTestInput`: after 5 s the engine types `gdhub`, moves the pointer in a square and right-clicks). They take no lease and ask the
    /// controller for nothing, so a template with only these runs under the hold.
    /// The pad trial (docs/plans/ps-pad-identity-plan.md, D4, PS2): `padTrial` publishes an identity for the run without saving it and sets the
    /// pad's test pattern; `padTrialEnd` puts the earlier pad back. They also end with the run and with the connection.
    /// The key silence's probe (docs/plans/omega-plan.md V3.5, P2; a system change that is not about the controller's own channel): `keyMute` switches
    /// off the keys of the G-keys named in `controls` on `device`'s receiver, `keyMuteEnd` puts them back. They also end with the run and with the connection.
    static let engineOps: Set<String> = ["testSet", "testSetEnd", "postTestInput", "postTestKeys", "postTestWheel", "padTrial", "padTrialEnd",
                                         "keyMute", "keyMuteEnd"]
    static let padTrialOps: Set<String> = ["padTrial", "padTrialEnd"]
    static let keyMuteOps: Set<String> = ["keyMute", "keyMuteEnd"]
    /// K1b (docs/plans/omega-keys-driver-plan.md): asks of the receiver-keys driver (the keys root in the second process of GDHub's own driver), done by the
    /// app itself (not by the engine, not by the controller's own channel). `keysProbeArm` and `keysProbeDisarm` set whether the driver claims the receiver's
    /// interfaces at the next link (arm only after the owner's yes in a consent ask); `keysProbeStatus` reads what it has counted and says it in the step's
    /// record; `keysProbeTerminate` ends the keys process's services so it can exit. Nothing is sent to the controller by any of them. There is no crash op.
    static let keysProbeOps: Set<String> = ["keysProbeArm", "keysProbeDisarm", "keysProbeStatus", "keysProbeTerminate"]
    /// K2d: the app switches where the Omega's keys are read from (`keysPath` with `path` driver or shared: the `omegaKeysPath` key the engine polls; `driver` only
    /// after the owner's yes in a consent ask) and writes down what the engine says of it (`keysPathStatus`). Done by the app itself, like the keys driver's ops,
    /// and counted with them (`isKeysProbeOp`). Nothing is sent to the controller.
    static let keysPathOps: Set<String> = ["keysPath", "keysPathStatus"]
    /// A status that cannot be read is a finding, not a failure of the step.
    static let keysProbeFindingOps: Set<String> = ["keysProbeStatus", "keysPathStatus"]
    /// The engine's keys and mouse tests: a refusal of one is an answer to the question that follows, not a failure.
    static let keysTestOps: Set<String> = ["postTestInput", "postTestKeys", "postTestWheel"]
    static let knownOps = ["softwareMode", "lights", "keysToApp", "keysToController", "heartbeat", "quiet", "readKeyTable", "readMode", "readProfile", "restore", "lightRewrite",
                           "testSet", "testSetEnd", "postTestInput", "postTestKeys", "postTestWheel", "padTrial", "padTrialEnd", "keyMute", "keyMuteEnd",
                           "keysProbeArm", "keysProbeDisarm", "keysProbeStatus", "keysProbeTerminate", "keysPath", "keysPathStatus"]

    init(op: String, led: Int? = nil, color: String? = nil, others: String? = nil, all: String? = nil,
         controls: [String]? = nil, on: Bool? = nil, expectRefusal: Bool? = nil, seconds: Double? = nil, keepLights: Bool? = nil,
         app: String? = nil, pad: String? = nil, pattern: String? = nil, device: String? = nil, buffers: Int? = nil, path: String? = nil) {
        self.path = path
        self.pad = pad; self.pattern = pattern; self.device = device; self.buffers = buffers
        self.op = op; self.led = led; self.color = color; self.others = others; self.all = all
        self.controls = controls; self.on = on; self.expectRefusal = expectRefusal
        self.seconds = seconds; self.keepLights = keepLights; self.app = app
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        op = try c.value(.op, "")
        led = try c.decodeIfPresent(Int.self, forKey: .led)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        others = try c.decodeIfPresent(String.self, forKey: .others)
        all = try c.decodeIfPresent(String.self, forKey: .all)
        controls = try c.decodeIfPresent([String].self, forKey: .controls)
        on = try c.decodeIfPresent(Bool.self, forKey: .on)
        expectRefusal = try c.decodeIfPresent(Bool.self, forKey: .expectRefusal)
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds)
        keepLights = try c.decodeIfPresent(Bool.self, forKey: .keepLights)
        app = try c.decodeIfPresent(String.self, forKey: .app)
        pad = try c.decodeIfPresent(String.self, forKey: .pad)
        pattern = try c.decodeIfPresent(String.self, forKey: .pattern)
        device = try c.decodeIfPresent(String.self, forKey: .device)
        buffers = try c.decodeIfPresent(Int.self, forKey: .buffers)
        path = try c.decodeIfPresent(String.self, forKey: .path)
    }

    /// The op changes the controller (software mode, the lights, the key table): it needs the owner's yes first (rule 3).
    var changesController: Bool { Self.writeOps.contains(op) }

    /// An ask of something other than the controller's own channel: the engine (`engineOps`) or the keys driver (`keysProbeOps`). Neither takes a lease.
    var isEngineOp: Bool { Self.engineOps.contains(op) || isKeysProbeOp }

    /// An ask of the keys driver, or the switch of where the Omega's keys are read from (K2d), which the app does itself (never the engine).
    var isKeysProbeOp: Bool { Self.keysProbeOps.contains(op) || Self.keysPathOps.contains(op) }

    /// Every op but the three reads has to be accepted; a read that gets no answer is a finding, not a failure. The keys test is a finding too: the
    /// engine refusing it (no permission, GDHub in front after the 5 s) is what the question that follows is about.
    var mustBeAccepted: Bool {
        Self.knownOps.contains(op) && !Self.readOps.contains(op) && !Self.keysTestOps.contains(op) && !Self.keysProbeFindingOps.contains(op)
    }

    var expectsRefusal: Bool { expectRefusal == true }

    /// The op went wrong: it had to be accepted, no refusal was expected, and the controller said otherwise.
    func failed(_ record: DevControllerOpRecord) -> Bool { mustBeAccepted && !expectsRefusal && record.status != 0 }
}

// MARK: - What a report keeps

/// One input report (software event 0x03, consumer 0x11) with its time in ms from the step's window start (negative before it).
struct DevTimedHex: Codable, Equatable {
    var t: Double
    var hex: String

    init(t: Double, hex: String) { self.t = t; self.hex = hex }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.value(.t, 0)
        hex = try c.value(.hex, "")
    }
}

/// What an attempt keeps of one op: the frames it sent (hex, ` | ` between frames), the controller's status (0 = accepted, a
/// positive one a refusal, a negative one: -1 no answer, -2 nothing sent, -3 no consent, -4 the run no longer holds the
/// controller, -5 not doable as asked), when it started (ms since the run took hold of the controller), and what it read.
struct DevControllerOpRecord: Codable, Equatable {
    var op: String
    var hex: String
    var status: Int
    var tMs: Int
    /// `readMode` and `readProfile`: the value read.
    var value: Int?
    /// The raw replies worth keeping, hex (the key table's probe and read; a restore's read-back words).
    var raw: [String]?
    /// `readKeyTable`: whether the reading passed the acceptance rule.
    var accepted: Bool?
    var note: String?

    init(op: String, hex: String = "", status: Int, tMs: Int = 0, value: Int? = nil, raw: [String]? = nil,
         accepted: Bool? = nil, note: String? = nil) {
        self.op = op; self.hex = hex; self.status = status; self.tMs = tMs; self.value = value
        self.raw = raw; self.accepted = accepted; self.note = note
    }

    init(_ r: ControllerOpResult) {
        self.init(op: r.op, hex: r.sent, status: r.status, tMs: r.tMs, value: r.value.map { Int($0) },
                  raw: r.raw.isEmpty ? nil : r.raw, accepted: r.accepted, note: r.note)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        op = try c.value(.op, "")
        hex = try c.value(.hex, "")
        status = try c.value(.status, 0)
        tMs = try c.value(.tMs, 0)
        value = try c.decodeIfPresent(Int.self, forKey: .value)
        raw = try c.decodeIfPresent([String].self, forKey: .raw)
        accepted = try c.decodeIfPresent(Bool.self, forKey: .accepted)
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }

    /// The status in plain words, for a step's failure line ("status 9", "no answer").
    var statusWords: String {
        switch status {
        case ControllerOpStatus.noReply: return "no answer"
        case ControllerOpStatus.notSent: return "nothing was sent"
        case ControllerOpStatus.noConsent: return "no consent"
        case ControllerOpStatus.leaseEnded: return "the run no longer holds the controller"
        case ControllerOpStatus.invalid: return "cannot be done as asked" + (note.map { ": \($0)" } ?? "")
        default: return "status \(status)" + (note.map { ": \($0)" } ?? "")
        }
    }
}

/// What the run's restore found, in the header of a run with controller ops.
struct DevControllerRestoreRecord: Codable, Equatable {
    var ok: Bool
    var readBack: String
    var note: String

    init(ok: Bool, readBack: String, note: String = "") { self.ok = ok; self.readBack = readBack; self.note = note }

    init(_ r: ControllerRestoreResult) { self.init(ok: r.ok, readBack: r.readBack, note: r.note) }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.value(.ok, false)
        readBack = try c.value(.readBack, "")
        note = try c.value(.note, "")
    }

    /// Nothing was sent to the controller, so there is nothing to put back.
    static let nothingChanged = DevControllerRestoreRecord(ok: true, readBack: "nothing was sent to the controller")
}

// MARK: - Op names to guard operations

enum DevControllerOps {
    /// The guard's operation for a template op, or why it cannot be built (the record then says `invalid`).
    static func operation(for spec: DevControllerOpSpec, hardware: HardwareDescription) -> (op: ControllerOp?, why: String?) {
        switch spec.op {
        case "softwareMode": return (.softwareMode, nil)
        case "readKeyTable": return (.readKeyTable, nil)
        case "readMode": return (.readMode, nil)
        case "readProfile": return (.readProfile, nil)
        case "restore": return (spec.keepLights == true ? .restoreKeepingLights : .restore, nil)
        case "lightRewrite":
            let seconds = spec.seconds ?? 0
            if seconds == 0 { return (.lightRewrite(every: nil), nil) }
            guard (1...60).contains(seconds) else { return (nil, "lightRewrite seconds must be 0 (off) or 1...60") }
            return (.lightRewrite(every: seconds), nil)
        case "heartbeat":
            guard let on = spec.on else { return (nil, "heartbeat needs on") }
            return (.heartbeat(on: on), nil)
        case "quiet":
            guard let on = spec.on else { return (nil, "quiet needs on") }
            return (.quiet(on: on), nil)
        case "keysToApp":
            guard let controls = spec.controls, !controls.isEmpty else { return (nil, "keysToApp needs controls") }
            return (.keysToApp(controls), nil)
        case "keysToController":
            guard let controls = spec.controls, !controls.isEmpty else { return (nil, "keysToController needs controls") }
            return (.keysToController(controls), nil)
        case "lights":
            guard let leds = hardware.lighting?.leds else { return (nil, "the device description has no lighting") }
            if let all = spec.all {
                guard let c = LEDColor(hex: all) else { return (nil, "the colour \(all) is not #rrggbb") }
                return (.lights([LEDColor](repeating: c, count: leds)), nil)
            }
            guard let led = spec.led, (0..<leds).contains(led), let colorText = spec.color, let color = LEDColor(hex: colorText) else {
                return (nil, "lights needs a led in 0...\(leds - 1) and a #rrggbb colour, or all")
            }
            guard let others = LEDColor(hex: spec.others ?? "#000000") else { return (nil, "the colour \(spec.others ?? "") is not #rrggbb") }
            var colors = [LEDColor](repeating: others, count: leds)
            colors[led] = color
            return (.lights(colors), nil)
        default:
            return (nil, "unknown op \(spec.op)")
        }
    }

    /// The record of an op that could not even be asked for.
    static func invalidRecord(_ spec: DevControllerOpSpec, why: String) -> DevControllerOpRecord {
        DevControllerOpRecord(op: spec.op, status: ControllerOpStatus.invalid, note: why)
    }

    /// The owner's words for why the guard gave the controller back before the run asked it to.
    static func words(_ reason: ControllerRestoreReason) -> String {
        switch reason {
        case .requested, .runEnd: return "the run asked for it"
        case .powerCycle: return "the controller was switched off and on"
        case .macSleep: return "the Mac went to sleep"
        case .macWake: return "the Mac woke up"
        case .launch: return "the app was started again"
        case .menu: return "Controller > Give the controller back its own settings was used"
        case .quit: return "the app was quit"
        case .retry: return "an earlier restore was tried again"
        case .engineRestarted: return "the background engine was restarted"
        }
    }
}

// MARK: - Validation

struct ControllerValidationState {
    /// An earlier step is a consent ask.
    var consentSeen = false
    /// A `softwareMode` op came earlier in the template.
    var softwareModeSeen = false
}

extension DevTemplate {
    /// Checks the ask fields and the `controller` ops of one step against the device's descriptions (plan rule 3 and K2.1).
    static func validateController(_ step: DevStep, kind: DevKind?, at: String, index: Int, hardware: HardwareDescription,
                                   lights: LightsDescription, state: inout ControllerValidationState,
                                   into v: inout Validation) {
        // Ask fields.
        if kind == .ask {
            if step.consent == true {
                if step.expect?.choices != nil {
                    v.errors.append("\(at): the consent ask has its own answers (Go on, Stop); leave expect choices out")
                }
            } else {
                switch step.expect?.choices {
                case nil:
                    v.errors.append("\(at): an ask step needs expect choices (a list of answers, or \"lights\")")
                case .word(let w)?:
                    v.errors.append("\(at): expect choices \"\(w)\" must be a list of answers or \"lights\"")
                case .list(let l)?:
                    if l.isEmpty || l.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        v.errors.append("\(at): expect choices needs at least one answer, none of them empty")
                    }
                case .lights?:
                    break
                }
            }
        } else if kind != nil {
            if step.consent == true { v.errors.append("\(at): consent only applies to ask steps") }
            if step.expect?.choices != nil { v.errors.append("\(at): expect choices only applies to ask steps") }
        }

        // Ops.
        for (n, spec) in (step.controller ?? []).enumerated() {
            let op = "\(at): controller op \(n + 1)"
            guard DevControllerOpSpec.knownOps.contains(spec.op) else {
                v.errors.append("\(op): unknown op \"\(spec.op)\"")
                continue
            }
            if spec.changesController, !state.consentSeen {
                v.errors.append("\(op): \(spec.op) changes the controller, so an ask step with consent: true must come in an earlier step")
            }
            switch spec.op {
            case "lights":
                if spec.all != nil {
                    if spec.led != nil || spec.color != nil || spec.others != nil {
                        v.errors.append("\(op): lights takes either all, or led with color (and others)")
                    }
                    Self.checkColour(spec.all, op: op, into: &v)
                } else if spec.led == nil || spec.color == nil {
                    v.errors.append("\(op): lights needs either all, or led with color")
                } else {
                    Self.checkColour(spec.color, op: op, into: &v)
                    if spec.others != nil { Self.checkColour(spec.others, op: op, into: &v) }
                }
                if let led = spec.led {
                    if let leds = hardware.lighting?.leds {
                        if !(0..<leds).contains(led) { v.errors.append("\(op): lights led \(led) must be 0…\(leds - 1)") }
                    } else {
                        v.errors.append("\(op): this device has no lights channel in its hardware description")
                    }
                }
            case "keysToApp", "keysToController":
                if (spec.controls ?? []).isEmpty {
                    v.errors.append("\(op): \(spec.op) needs controls")
                } else if let table = hardware.keyTable {
                    for id in spec.controls ?? [] where table.keys[id] == nil {
                        v.errors.append("\(op): \(spec.op) names \(id), which is not in the controller's key table")
                    }
                } else {
                    v.errors.append("\(op): this device has no key table in its hardware description")
                }
            case "heartbeat", "quiet":
                if spec.on == nil { v.errors.append("\(op): \(spec.op) needs on (true or false)") }
            case "lightRewrite":
                if let s = spec.seconds, s != 0, !(1...60).contains(s) {
                    v.errors.append("\(op): lightRewrite seconds must be 0 (off) or 1…60")
                }
            case "testSet":
                if let app = spec.app, app.isEmpty || app.contains(where: \.isWhitespace) {
                    v.errors.append("\(op): testSet app must be a bundle id (no spaces), such as com.apple.finder")
                }
            case "padTrial":
                if let id = spec.pad, PadIdentity.named(id) != nil {
                    // fine
                } else {
                    v.errors.append("\(op): padTrial needs pad, the id of a pad identity (\(PadIdentity.all.map(\.id).joined(separator: ", ")))")
                }
                if let pattern = spec.pattern, PadTrialPattern(rawValue: pattern) == nil {
                    v.errors.append("\(op): padTrial pattern must be one of \(PadTrialPattern.allCases.map(\.rawValue).joined(separator: ", "))")
                }
            case "keyMute", "keyMuteEnd":
                if let d = spec.device, DeviceFiles.isPlainID(d) {
                    // fine
                } else {
                    v.errors.append("\(op): \(spec.op) needs device, the id of the controller (letters, digits, - and _)")
                }
                if spec.op == "keyMute", (spec.controls ?? []).isEmpty || (spec.controls ?? []).contains(where: { GKeySources.gKey(ofControl: $0) == nil }) {
                    v.errors.append("\(op): keyMute needs controls, the G-keys to switch off (g1 … g5)")
                }
                if spec.op == "keyMuteEnd", spec.controls != nil { v.errors.append("\(op): keyMuteEnd takes no controls") }
            case "keysProbeArm":
                // Never without the owner's yes: while armed the keys driver takes the receiver's keys from GDHub's own mapping and every other program.
                if !state.consentSeen { v.errors.append("\(op): keysProbeArm takes the receiver's keys from every other program, so an ask step with consent: true must come in an earlier step") }
            case "keysPath":
                if spec.path != "driver", spec.path != "shared" { v.errors.append("\(op): keysPath needs path, driver or shared") }
                // Never without the owner's yes: the driver takes the Omega's keys from every other program (GeForce NOW, the Mac's own keys).
                if spec.path == "driver", !state.consentSeen { v.errors.append("\(op): keysPath driver takes the Omega's keys from every other program, so an ask step with consent: true must come in an earlier step") }
            default:
                break
            }
            if spec.path != nil, spec.op != "keysPath" { v.errors.append("\(op): path only applies to keysPath") }
            if let b = spec.buffers, spec.op != "keysProbeArm" || !(1...4).contains(b) {
                v.errors.append("\(op): buffers only applies to keysProbeArm and must be 1...4")
            }
            if spec.device != nil, !DevControllerOpSpec.keyMuteOps.contains(spec.op) { v.errors.append("\(op): device only applies to keyMute and keyMuteEnd") }
            if spec.pad != nil, spec.op != "padTrial" { v.errors.append("\(op): pad only applies to padTrial") }
            if spec.pattern != nil, spec.op != "padTrial" { v.errors.append("\(op): pattern only applies to padTrial") }
            if spec.seconds != nil, spec.op != "lightRewrite" { v.errors.append("\(op): seconds only applies to lightRewrite") }
            if spec.keepLights != nil, spec.op != "restore" { v.errors.append("\(op): keepLights only applies to restore") }
            if spec.app != nil, spec.op != "testSet" { v.errors.append("\(op): app only applies to testSet") }
            if ["lights", "keysToApp", "keysToController"].contains(spec.op), !state.softwareModeSeen, !spec.expectsRefusal {
                v.errors.append("\(op): \(spec.op) comes before any softwareMode op (add expectRefusal if the refusal is the point)")
            }
            if spec.op == "softwareMode" { state.softwareModeSeen = true }
        }
        if step.isConsentAsk { state.consentSeen = true }
    }

    private static func checkColour(_ c: String?, op: String, into v: inout Validation) {
        guard let c else { return }
        let isHex = c.count == 7 && c.hasPrefix("#") && LEDColor(hex: c) != nil
        if !isHex { v.errors.append("\(op): colour \"\(c)\" is not #rrggbb") }
    }
}
