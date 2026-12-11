import Foundation

// The runner of Developer mode as a pure state machine (docs/plans/developer-mode-plan.md, "Runner"). Events go in,
// actions come out; there is no clock, no IOKit, no UI and no file access in here, so every rule has a unit test with
// scripted events and a fake clock. `DevSession` is the thin shell that feeds it and carries the actions out.

// MARK: - Vocabulary

/// Who drives the virtual pad for a run ("Record on").
enum DevTarget: String, CaseIterable, Identifiable, Codable {
    case engine, shadow, driver, inApp

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .engine: return "App drives the controller (the background engine)"
        case .shadow: return "App drives; the driver translates alongside and the app compares (diagnostic)"
        case .driver: return "Driver drives the controller"
        case .inApp: return "This app drives the controller (no background engine)"
        }
    }

    /// The `inputPath` value that selects it; nil for in-app, where nothing is switched.
    var pathValue: String? {
        switch self {
        case .engine: return "engine"
        case .shadow: return "shadow"
        case .driver: return "driver"
        case .inApp: return nil
        }
    }

    /// What `TapStatusReport.armed` says once the path really is in force.
    var expectedArmed: String? {
        switch self {
        case .engine: return "inert"
        case .shadow: return "shadow"
        case .driver: return "live"
        case .inApp: return nil
        }
    }

    /// The word the report and its file name use for the path.
    var pathName: String { self == .inApp ? "in-app" : (pathValue ?? "unknown") }

    /// A template's `paths` entry ("engine", "shadow", "driver").
    init?(templatePath: String) {
        switch templatePath {
        case "engine": self = .engine
        case "shadow": self = .shadow
        case "driver": self = .driver
        default: return nil
        }
    }

    /// `armed` → the path vocabulary of reports: inert is the engine's own path, live is the driver's.
    static func pathName(forArmed armed: String) -> String {
        switch armed {
        case "inert": return "engine"
        case "live": return "driver"
        default: return armed
        }
    }
}

/// How the drawing shows a control during a run.
enum DevHighlight: String, Equatable, Codable {
    case wanted, linked, passed, failed, skipped, inconclusive, restOutline
    /// A `record` step that stored its frames: no verdict colour.
    case recorded
}

/// Numbers for the live strip, refreshed at most 4 times a second.
struct DevLiveStats: Equatable {
    var target = ""
    /// What the engine reports it is armed with (nil while no report matches the running engine).
    var armed: String?
    /// Receiver frames the GUI saw in the last second.
    var framesPerSecond = 0.0
    /// Receiver frames seen since the window started.
    var framesInWindow = 0
    /// Pad reports and changes since the window started.
    var padReports = 0
    var padChanged = 0
    /// Changes the receiver frames should have produced so far.
    var expectedChanges = 0
    var parityOkBucket: Int?
    var parityMismatches: Int?
    var matched = 0
    /// A listening run's live line and `Seen` list; nil for every other run.
    var listen: DevListenLive?
}

enum DevPrompt: Equatable {
    /// The path could not be confirmed in 10 s; the text is `InputPathMenu.status`.
    case runAnyway(String)
    /// The breaker or the limiter stopped the driver path; the text says why.
    case rearmLatched(String)
}

/// One step as the runner sees it: the template step plus everything worked out from the mapping and layout.
struct DevResolvedStep: Equatable {
    var step: DevStep
    /// What the pad should show (digital steps; empty otherwise).
    var expected: DevExpectedItems
    /// Controls to light as "press this".
    var wanted: [String]
    /// Output controls to light dimmer because the pad shows the press there.
    var linked: [String]
    /// The step is recorded as skipped without asking for anything.
    var skipReason: String?
    /// The step takes the `builtInEcho` rule (one pad item per press, whichever the controller's profile gives).
    var builtInEcho = false
    /// What the step's `background` controls send to the pad.
    var background: Set<PadItem> = []
    /// The remapped paddle and SAX keys among the step's controls: the ones whose hidden button the step makes a claim
    /// about (only in a template that records the receiver).
    var hiddenKeys: [String] = []
    /// A `profileBack` step: the owner's word for its button ("Profile"), for the text a run without a start slot falls back to.
    var profileLabel: String?
    /// An ask step: the words on its buttons, in order (the consent ask's `Go on` and `Stop`, or the step's `expect.choices`
    /// with `"lights"` worked out from the lights description). Empty for every other step.
    var choices: [String] = []

    /// The steps of a listening template: no control, no expectation, no skip. A question's answers are its own list.
    static func listening(template: DevTemplate) -> [DevResolvedStep] {
        template.steps.map { step in
            var r = DevResolvedStep(step: step, expected: DevExpectedItems(), wanted: step.shows ?? [], linked: [])
            if step.devKind == .ask {
                r.choices = step.isConsentAsk ? DevChoices.consentAnswers : (step.expect?.choices?.answers(lights: .empty) ?? [])
            }
            return r
        }
    }

    /// Resolves every step against `mapping` and `layout`; `lights` names the lights an ask's `"lights"` choice offers.
    static func resolve(template: DevTemplate, mapping: ControlMapping, layout: ControlLayout,
                        lights: LightsDescription = .bundled) -> [DevResolvedStep] {
        template.steps.enumerated().map { (index, step) in
            let kind = step.devKind
            var expected = DevExpectedItems()
            var linked: [String] = []
            var background: Set<PadItem> = []
            var echo = false
            if kind == .digital || kind == .held || kind == .trigger {
                echo = DevExpectation.usesBuiltInEcho(step: step, mapping: mapping)
                expected = DevExpectation.resolve(step: step, mapping: mapping, layout: layout)
                linked = DevExpectation.linkedOutputControls(for: expected).filter { !step.controls.contains($0) }
                background = DevExpectation.backgroundItems(step: step, mapping: mapping, layout: layout)
            }
            let hidden = template.recordsReceiver(stepAt: index) && kind != .record
                ? step.controls.filter { DevExpectation.isHiddenKey($0, mapping: mapping) } : []
            var resolved = DevResolvedStep(step: step, expected: expected, wanted: step.controls, linked: linked,
                                           skipReason: requirementSkip(step, mapping: mapping, layout: layout),
                                           builtInEcho: echo, background: background, hiddenKeys: hidden)
            if step.expect?.profileBack == true, let id = step.controls.first { resolved.profileLabel = label(id, layout) }
            if kind == .ask {
                resolved.choices = step.isConsentAsk ? DevChoices.consentAnswers : (step.expect?.choices?.answers(lights: lights) ?? [])
            }
            return resolved
        }
    }

    // MARK: Skip reasons (plain words, layout labels)

    /// The owner's word for a control: the layout label ("G1"), else the id.
    static func label(_ id: String, _ layout: ControlLayout) -> String { layout.control(id: id)?.label ?? id }

    /// The owner's word for an output: "Y", "D-pad up", "Nothing", "its built-in function" ("Controller's profile" on a
    /// paddle or SAX key, where `built_in` is the menu's "Controller's profile (built in)").
    static func label(_ output: ControlOutput, _ layout: ControlLayout) -> String {
        switch output {
        case .nothing: return "Nothing"
        case .builtIn: return "its built-in function"
        case .pad(let p): return layout.control(id: p.rawValue)?.label ?? p.padItem?.name ?? p.rawValue.uppercased()
        case .key, .mouse, .wheel, .pointer, .stickKeys: return output.inputName ?? output.string
        case .shifter(let n): return "Button Shifter \(n)"
        case .trackpadShifter: return "TrackPad Shifter"
        }
    }

    /// One `requires.mapping` entry the current mapping does not meet.
    struct RequirementMiss: Equatable {
        var control: String
        /// The value as the template wrote it.
        var value: String
        /// nil when the value is not an output this build knows.
        var output: ControlOutput?
    }

    /// `requires.mapping`: every named control must currently send the named output (`effectiveOutput`, by value).
    /// The misses, in control order.
    static func requirementMisses(_ step: DevStep, mapping: ControlMapping) -> [RequirementMiss] {
        var want = step.requires?.mapping ?? [:]
        // A held step that names its own trigger (row 8 holds RT) needs that trigger to still send itself: with RT sent
        // elsewhere the pad's RT is not what the owner holds, and the step is skipped (as step 1 skipped it), not failed.
        if step.devKind == .held, let name = step.expect?.item, case .trigger(let t)? = DevHeldItem(name: name) {
            let id = t == .left ? "lt" : "rt"
            if step.controls == [id], want[id] == nil { want[id] = id }
        }
        guard !want.isEmpty else { return [] }
        var out: [RequirementMiss] = []
        for (cid, value) in want.sorted(by: { $0.key < $1.key }) {
            let output = ControlOutput(string: value)
            if let output, mapping.effectiveOutput(cid) == output { continue }
            out.append(RequirementMiss(control: cid, value: value, output: output))
        }
        return out
    }

    /// The first miss, in the owner's words.
    private static func requirementSkip(_ step: DevStep, mapping: ControlMapping, layout: ControlLayout) -> String? {
        guard let miss = requirementMisses(step, mapping: mapping).first else { return nil }
        let who = label(miss.control, layout)
        guard let output = miss.output else { return "needs \(who) → \"\(miss.value)\": not an output this build knows" }
        if output == .builtIn {
            let how = RemapMenuModel.builtInRequirement(for: miss.control)
            return "needs \(who) \(ControlMapping.echoKeyIDs.contains(miss.control) ? "" : "left ")\(how): Reset it in Mapping"
        }
        let how = mapping.defaultOutput(miss.control) == output ? "Reset it in Mapping" : "set it in Mapping"
        return "needs \(who) → \(label(output, layout)): \(how)"
    }
}

/// The words of the controller's profile slots in a step's text. A `profileBack` step's title and detail carry the
/// placeholders `{profileStart}` (the name of the slot the run began on, as the lights description writes it: "Green") and
/// `{profileCycle}` (the slots' names, lower case, in the order Profile steps through them starting after the start slot and
/// ending on it: "blue, red, green"). The bundled template keeps them literally; the run core fills them when a run starts.
enum DevProfileText {
    static let startPlaceholder = "{profileStart}"
    static let cyclePlaceholder = "{profileCycle}"

    /// The start slot when the run can check the colour: a slot the description names.
    static func validStart(_ start: Int?, names: [String]) -> Int? {
        guard let start, names.indices.contains(start) else { return nil }
        return start
    }

    /// "blue, red, green" for names [Blue, Red, Green] and start 2.
    static func cycle(names: [String], start: Int) -> String {
        guard !names.isEmpty else { return "" }
        return (1...names.count).map { names[(start + $0) % names.count].lowercased() }.joined(separator: ", ")
    }

    /// A slot's name for a sentence ("green"); "slot 3" for one the description does not name.
    static func word(_ slot: Int, names: [String]) -> String {
        names.indices.contains(slot) ? names[slot].lowercased() : "slot \(slot)"
    }

    /// An ask step's title and detail with the placeholders filled. Without a usable start slot the words say "the colour it had
    /// when the run began" (the question still makes sense; only the name of the colour is missing).
    static func filledAsk(_ step: DevStep, names: [String], start: Int?) -> DevStep {
        var out = step
        func fill(_ t: String) -> String {
            if let start = validStart(start, names: names) {
                return t.replacingOccurrences(of: startPlaceholder, with: names[start])
                    .replacingOccurrences(of: cyclePlaceholder, with: cycle(names: names, start: start))
            }
            return t.replacingOccurrences(of: startPlaceholder, with: "the colour it had when the run began")
                .replacingOccurrences(of: cyclePlaceholder, with: "the colours in turn")
        }
        out.title = fill(step.title)
        out.detail = fill(step.detail)
        // The answers too: "{profileStart}, my colour" is a button of row 19.
        if case .list(let answers)? = step.expect?.choices { out.expect?.choices = .list(answers.map(fill)) }
        return out
    }

    /// The step with its placeholders filled. Without a usable start slot the colour cannot be checked: the step becomes
    /// "press twice, pad quiet" and says so.
    static func filled(_ step: DevStep, names: [String], start: Int?, label: String?) -> DevStep {
        var out = step
        if let start = validStart(start, names: names) {
            func fill(_ t: String) -> String {
                t.replacingOccurrences(of: startPlaceholder, with: names[start])
                    .replacingOccurrences(of: cyclePlaceholder, with: cycle(names: names, start: start))
            }
            out.title = fill(step.title)
            out.detail = fill(step.detail)
        } else {
            out.title = "Press \(label ?? "it") twice"
            out.detail = "Press it, let go, press it again, let go. The pad should send nothing for this key. "
                + "The light colour could not be checked on this run (the controller's profile was not read before it began), so only the pad is checked."
        }
        return out
    }
}

/// Everything `start` needs, gathered by the shell.
struct DevRunSetup {
    var target: DevTarget
    var template: DevTemplate
    var steps: [DevResolvedStep]
    var mapping: ControlMapping
    /// Every control of the layout, for the rest step's outline.
    var allControlIDs: [String]
    /// Report header with everything the shell knows (builds, mapping hash, template hash …).
    var header: DevRunHeader
    var startedAt: Date
    /// The run's time zero on the `LatencyMeter.nowNs()` timeline; `nowNs` is that clock at `start`.
    var t0Ns: UInt64
    var nowNs: UInt64
    /// What the pad reader held when the run began (nil = it had seen nothing): the first step's entry state.
    var padSeed: PadDecodedState?
    /// The names of the controller's profile slots (slot 0, 1, 2 …) and the id of the button that steps them, from the lights
    /// description; empty / nil for a device without a profile. The slot the run began on is `header.profileAtStart`.
    var profileSlotNames: [String]
    var profileButton: String?
    /// The key table's index of each control (`keyTable.keys` of the hardware description): bit n of a software event's mask is
    /// the key with index n. Empty for a device without a key table (then software events open no record window).
    var keyTableIndexes: [String: Int]
    /// The engine's hold status when the run began (the app's mirror); only read for a template with `underHold`.
    var holdAtStart: DevHoldStatus?
    /// A listening run of a template with `watchUSBHolders`: reads who holds the watched USB interfaces now (registry only). The core calls
    /// it at the start and at the end of every step. nil for every other run.
    var usbHolders: DevUSBHolders.Sampler?
    /// A run of a template with `watchPad`: reads what the registry says about GDHub's published pad now (registry only). The core calls it at the
    /// start and at the end of every step. nil for every other run.
    var padRegistry: DevPadRegistry.Sampler?

    init(target: DevTarget, template: DevTemplate, steps: [DevResolvedStep], mapping: ControlMapping,
         allControlIDs: [String] = [], header: DevRunHeader = DevRunHeader(), startedAt: Date = Date(),
         t0Ns: UInt64 = 0, nowNs: UInt64 = 0, padSeed: PadDecodedState? = nil,
         profileSlotNames: [String] = [], profileButton: String? = nil, keyTableIndexes: [String: Int] = [:]) {
        self.target = target; self.template = template; self.steps = steps; self.mapping = mapping
        self.allControlIDs = allControlIDs; self.header = header; self.startedAt = startedAt
        self.t0Ns = t0Ns == 0 ? nowNs : t0Ns; self.nowNs = nowNs; self.padSeed = padSeed
        self.profileSlotNames = profileSlotNames; self.profileButton = profileButton; self.keyTableIndexes = keyTableIndexes
    }
}

// MARK: - Core

struct DevRunCore {
    enum Phase: Equatable {
        case ready, window, release, judging
        /// The step's controller ops are in flight (entered at the step's start, before its ready phase).
        case controller
        /// An ask step waits for the owner's answer.
        case ask
        /// A power step waits for the controller to go off and on.
        case power
    }

    /// Where Resume goes back to.
    enum Resume: Equatable {
        /// The ready phase of the step at this index.
        case step(Int)
        /// The path switch (it re-confirms).
        case switching
    }

    enum State: Equatable {
        case idle
        /// Left within the `start` event: the shell takes its snapshot while the actions of that event run.
        case snapshot
        case switching(startedNs: UInt64, expectedArmed: String)
        case step(index: Int, phase: Phase)
        case paused(index: Int, resumeTo: Resume)
        /// The switch to the next pass of a `paths` template: the same confirmation, but with the drawing cleared.
        case betweenPasses(next: Int, startedNs: UInt64, expectedArmed: String)
        /// The run is over and the controller is being given back; the report is written when the result arrives.
        case restoring
        case finished
    }

    enum Event {
        case start(DevRunSetup)
        case tick(UInt64)
        /// A receiver frame with its kernel timestamp (`tK`, ns).
        case frame(GamepadFrame, tNs: UInt64)
        case reports([DevJudge.TimedReport])
        case status(TapStatusReport?)
        case enginePid(Int?)
        case controllerActive(Bool)
        /// How many virtual pads the reader matches.
        case readerMatched(Int)
        /// The default output device as it stands (when the watch starts), for steps with `expect.volume`.
        case volumeState(VolumeState, tNs: UInt64)
        /// A real change of the default output device's volume, mute or identity.
        case volumeEvent(VolumeEvent)
        /// A raw 0x11 report from the receiver's consumer interface (the volume keys).
        case consumerReport(DevConsumerReport)
        /// A listening run: a report of one HID interface of the template's products, as the raw tap read it (`bytes` are the report as
        /// delivered, the id byte first when the descriptor has ids), with its kernel timestamp.
        case deviceReport(src: Int, id: Int, bytes: [UInt8], tNs: UInt64)
        /// A listening run: an interface attached or went away.
        case deviceInterface(DevInterfaceChange, tNs: UInt64)
        /// A listening run: the registry says a USB device of the template's vendor arrived or left.
        case usbObservation(DevUSBObservation, tNs: UInt64)
        /// A listening run: something the USB-interface listener says in words (an interface a driver holds and was left alone, an open that
        /// failed). It goes into the run's notes.
        case deviceNote(String, tNs: UInt64)
        /// A listening run with `watchAudio`: sound devices began to be watched (with the values they had then).
        case audioDevices([DevAudioDeviceBlock], tNs: UInt64)
        /// A listening run with `watchAudio`: a real change of a sound device's volume, mute, data source or of the default device.
        case audioChange(DevAudioEvent, tNs: UInt64)
        /// A reading of the controller's profile slot (nil = cleared or unknown) with the time it reached the app (ns on the
        /// frames' clock). Every reading counts, also one that repeats the last value. Never asked for by a run.
        case profileSlot(Int?, tNs: UInt64)
        /// The engine's hold status as the app's mirror has it, whenever it changes (kept for a template with `underHold`).
        case hold(DevHoldStatus)
        case pause, resume, back, skip, stop, terminate
        /// What the controller answered to the ops of the step at `step`: one record per op, in order (fewer when the shell
        /// stopped after an op that was refused).
        case controllerOpResult(step: Int, results: [DevControllerOpRecord], tNs: UInt64)
        /// The result of the `restoreController` action.
        case restoreResult(DevControllerRestoreRecord)
        /// The guard gave the controller back for a reason of its own (the controller was switched off and on outside a power
        /// step, the Mac slept, the menu item, Cmd-Q): the run ends. The reason is in plain words.
        case restoredEarly(reason: String, DevControllerRestoreRecord)
        /// An input report 0x03 of the control interface as hex, with the time it reached the app.
        case softwareEvent(hex: String, tNs: UInt64)
        /// The owner's answer to the open ask (one of its buttons).
        case answer(String)
        /// The owner's own words for the open ask (not the consent ask), typed instead of a button (owner, 2026-11-30: "just
        /// allow me to type it answer").
        case typedAnswer(String)
        /// The owner began typing an answer: a timed question stops counting down, and the time the owner noticed is now.
        case typingStarted
        /// Answers the open prompt: "Run anyway" for `.runAnyway`, "Re-arm" for `.rearmLatched`.
        case runAnyway
        case cancelSwitch
        /// The run cannot go on (the mode flipped, say): finish as incomplete with this note.
        case abort(String)
        /// After `finished`: run one step again (on the last pass unless `pass` says otherwise).
        case rerun(Int, pass: Int? = nil)
        case rerunFailed(pass: Int? = nil)
        /// After a run that was stopped: run the steps it did not finish, in order, and merge them into its results (owner,
        /// 2026-11-30: "I pressed ESC accidentally. Why can't I resume?").
        case continueRun(pass: Int? = nil)
    }

    enum Action: Equatable {
        case setCapture(Bool)
        /// Read the raw path keys now and keep them for `restorePath`.
        case takeSnapshot
        case writePath(String)
        case restorePath
        /// Do these ops through the lease, one by one, and answer with `controllerOpResult` (one record each).
        case controllerOps(step: Int, ops: [DevControllerOpSpec])
        /// The owner said "Go on" on the consent ask: the lease may change the controller from now on (and not before).
        case grantConsent
        /// Give the controller back its own settings, and answer with `restoreResult`.
        case restoreController
        /// The power step starts (true) or ends (false): the guard does not restore on a power cycle while it is true.
        case setPowerCycleSuspended(Bool)
        case writeReport(DevRunReport, complete: Bool)
        case setHighlights([String: DevHighlight])
        case setInstruction(title: String, detail: String, ringTotalNs: UInt64?, ringElapsedNs: UInt64?)
        case setLiveStrip(DevLiveStats)
        case needsPrompt(DevPrompt)
        case clearPrompt
        case done
    }

    enum Timing {
        static let still: UInt64 = 300_000_000
        static let confirmTimeout: UInt64 = 10_000_000_000
        /// The judge runs on the running stream at most this often.
        static let evalEvery: UInt64 = 100_000_000
        /// The control must have been at rest this long before the window may end early: the judge wants 300 ms
        /// of held rest on the pad, which lags the receiver by a few ms.
        static let restForEarlyEnd: UInt64 = 350_000_000
        static let framesFlowing: UInt64 = 250_000_000
        /// Reports still on their way from the reader when a window ends.
        static let grace: UInt64 = 30_000_000
        static let backRestartsWithin: UInt64 = 1_000_000_000
        /// The release tail stretches until the control has been at rest for `restForEarlyEnd`, up to this much
        /// beyond its nominal length: an owner who rolls the stick until the ring fills needs a moment to let go.
        static let releaseGrace: UInt64 = 3_000_000_000
        static let liveEvery: UInt64 = 250_000_000
        /// A held step's last 2 s say "Keep holding…" without the hand-over count.
        static let holdingTail: UInt64 = 2_000_000_000
        /// How long the shell may take for the ops of one step before the core stops waiting.
        static let opsDeadline: UInt64 = 60_000_000_000
        /// The report waits this long for the restore result.
        static let restoreDeadline: UInt64 = 10_000_000_000
    }

    // MARK: State

    private(set) var state = State.idle
    private(set) var results: [[DevStepResult?]] = []
    private(set) var passes: [DevTarget] = []
    private(set) var pass = 0
    private(set) var notes: [String] = []
    private(set) var pathEvents: [DevPathEvent] = []
    private(set) var prompt: DevPrompt?
    private(set) var pauseReason: String?
    /// True from the moment the hands are still until the window starts: the box says "Go".
    var isGo: Bool { cur?.goNs != nil }

    private var setup: DevRunSetup?
    /// The decoder of the pad identity the run reads back: the identity the engine said it published (`header.padIdentity`), never the saved key.
    private var padDecoder: PadReportDecoding { PadDecoders.decoder(forIdentityID: setup?.header.padIdentity) }
    private var order: [Int] = []
    private var pos = 0
    private var isRerun = false
    private var cur: Cur?
    private var clock: UInt64 = 0
    private var phaseStartNs: UInt64 = 0

    // Inputs the core keeps track of whatever the state.
    private var pid: Int?
    private var status: TapStatusReport?
    private var controllerActive = false
    private var matched = 0
    private var lastFrameNs: UInt64?
    private var stillSince: UInt64?
    /// Whether the frame before the one being handled was at rest (`stillSince` as it stood before this frame updated it); false before any frame.
    private var neutralBeforeFrame = false
    private var lastSeen: PadDecodedState?
    private var lastRaw: [UInt8: [UInt8]] = [:]
    private var refLast: PadState?
    private var cached: (frame: GamepadFrame, sum: FrameSummary)?
    private var digitalIDs: [String] = []
    /// The default output device's state over the run (the state at the watch's start, then after every event).
    private var volumeTimeline: [(tNs: UInt64, state: VolumeState)] = []
    /// The controller's profile slot as the last event said (seeded from the header's `profileAtStart`), and the slot the
    /// run's `profileBack` steps want to see again (nil when the run began without a reading: those steps fall back).
    private var profileNow: Int?
    private var profileStart: Int?
    /// The hold's status as the last event said (seeded from the setup's `holdAtStart`).
    private var holdNow: DevHoldStatus?
    /// The keys a software event last said were down (bit n = key-table index n), over the run: a rising bit is a press.
    private var softwareMask: UInt32 = 0
    /// The run-long filter: the rule that hides a remapped paddle or SAX key's own button (`EchoFilter`), stepped on every
    /// receiver report of the run, so that the reference, the window of a step and the hiding check all see the report the
    /// pad is meant to show. Parameters come from the mapping the run started with.
    private var echoState = EchoState()
    private var echoParams = EchoParams.none
    private var echoHeld: UInt8 = 0
    private var echoCounters = EchoCounters()
    /// A listening run's recording state (the raw tap's interfaces, the noise mask, the open step's record); idle for every other run.
    private var listen = DevListenRun()
    private var listenReportsAtLastLive = 0
    /// What the last attempt's recording held, for the words of its verdict.
    private var lastListenRecord: DevListenRecord?
    /// The sound devices a `watchAudio` run watches, in the order met; they go into the report's header.
    private var audioDevices: [DevAudioDeviceBlock] = []
    /// Set when the Driver pass was not run because the driver cannot take the mapping and the owner stopped there: the
    /// pass (index) and the plain words. The views show a "stood down" chip instead of a row of steps.
    private(set) var standDownPass: Int?
    private(set) var standDownNote: String?
    private var promptStandDownWhy: String?

    /// The pass whose results the finished screen shows and a re-run defaults to: the last one, or the one before a Driver
    /// pass that stood down (that pass never ran, so its row is empty).
    var shownPass: Int { standDownPass.map { max($0 - 1, 0) } ?? max(results.count - 1, 0) }

    /// What the run's own filter did, counted over the run: reports it changed, reports that showed a direction the
    /// controller did not send, presses that showed another item than the stored one, presses it could not read.
    struct EchoCounters: Equatable {
        var hiddenFrames = 0
        var recoveredFrames = 0
        var other = 0
        var unconfirmed = 0
    }

    // Controller ops (docs/plans/controller-tests-plan.md, K2).
    /// The owner said "Go on" on the consent ask: set only by that answer, never by anything else.
    private(set) var consentGiven = false
    /// Some op was handed to the shell, so the controller has to be given back at the end.
    private var opsEmitted = false
    /// A write op (software mode, the lights, the key table) was handed to the shell.
    private(set) var controllerTouched = false
    /// What the ops of each step answered, so a step that is entered again (Resume) does not do them again.
    private var opsRecords: [Int: [DevControllerOpRecord]] = [:]
    /// Stop was pressed while ops were in flight: finish when their result is in.
    private var stopAfterOps = false
    /// The position of the step whose `restore` op was accepted (the controller is back in its own mode from there on).
    private var restoredAtPos: Int?
    /// Ops that go in front of the next step's own ops: a Back past a published trial pad puts the earlier pad back (`padTrialBackPrefix`).
    private var backPrefix: [DevControllerOpSpec] = []
    /// An op that changes the controller has been handed out since the start or since the last `restore` (a restore op in the
    /// same list, after it, clears it): what a Back has to undo.
    private var dirtySinceRestore = false
    /// The steps (indexes) whose `opsRecords` come from an entry that began with a restore and the earlier steps' ops.
    private var opsRewound: Set<Int> = []
    /// Back was pressed on a paused run (or the run was paused while a rewound entry's ops were out): the step is entered with
    /// the rewind when it is resumed.
    private var rewindOnResume = false
    private var powerSuspended = false
    private var restoreStartNs: UInt64 = 0
    private var finishComplete = false
    /// What the restore found; set when the run finishes.
    private(set) var restoreRecord: DevControllerRestoreRecord?

    // Per pass.
    private var pathUnconfirmed = false
    private var armedBaseline: String?
    private var rearmAccepted = false
    /// The last value a hand-over wrote and has not been undone yet: the path goes back to the pass's target as soon
    /// as no hand-over can follow (window over, paused, stepped away from).
    private var handOverValue: String?

    // Output de-duplication.
    private var lastHighlights: [String: DevHighlight]?
    private var lastInstruction: InstructionKey?
    private var lastLiveNs: UInt64 = 0
    private var framesTotal = 0
    private var framesAtLastLive = 0

    private struct InstructionKey: Equatable {
        var title: String
        var detail: String
        var total: UInt64?
        var ringStart: UInt64?
    }

    private struct FrameSummary {
        var pad: PadState
        var neutral: Bool
        var snapped: PadState
    }

    /// One path write of a held step's actions: when (ms from the window start, as ns) and what.
    private struct ScheduledWrite: Equatable {
        var offsetNs: UInt64
        var value: String
    }

    /// A path write that has been made, and whether the engine was seen armed as it should be before the next one.
    private struct HandOver: Equatable {
        var value: String
        var expectedArmed: String?
        var atNs: UInt64
        var confirmed = false
    }

    /// The attempt being recorded.
    private struct Cur {
        var idx: Int
        var startedNs: UInt64
        var entry: PadDecodedState?
        var entryRaw: [UInt8: [UInt8]]
        var reports: [DevJudge.TimedReport] = []
        var goNs: UInt64?
        var windowStartNs: UInt64?
        var windowEndNs: UInt64?
        var releaseEndNs: UInt64?
        var pathAtReady: String?
        var pathAtStart: String?
        var pathAtEnd: String?
        var matchedAtStart = 1
        var padReportsInWindow = 0
        var padChanged = 0
        var refChanges: [UInt64] = []
        /// The receiver frame just before the window opened was at rest (false when none was seen before it).
        var restBeforeWindow = false
        var frameTimes: [UInt64] = []
        /// The receiver-derived pad state of each of those frames (same order), for the per-event latency.
        var frameStates: [PadState] = []
        /// A held step with `expect.releases`: which of those controls each receiver frame had active.
        var controlActivity: [DevJudge.ControlSample] = []
        var wantedActiveSeen = false
        var wantedNowActive = false
        /// A step with `background` controls counts its presses without them (the held control stays down the whole step).
        var pressedNowActive = false
        var lastWantedActiveNs: UInt64?
        var wantedRises = 0
        /// The engine's hold status when the step began (a template with `underHold` only).
        var holdAtStart: DevHoldStatus?
        /// A listening step of a template with `watchUSBHolders`: who held the watched interfaces when the step began, and when that was.
        var holdersAtStart: [DevUSBHolderRead]?
        var holdersAtStartNs: UInt64 = 0
        /// A step of a template with `watchPad`: what the registry said about the pad when the step began, and when that was.
        var padAtStart: DevPadRegistryRead?
        var padAtStartNs: UInt64 = 0
        /// The profile slot when Go was said; when the last press of the step came down; and the time of the first reading of
        /// the run's start slot after that press (a `profileBack` step ends on it; nil until then).
        var profileAtGo: Int?
        var lastRiseNs: UInt64?
        var profileBackNs: UInt64?
        /// Steps with `expect.volume`: the change events and the 0x11 reports since the step began.
        var volumeEvents: [VolumeEvent] = []
        var consumerReports: [DevConsumerReport] = []
        var lastEvalNs: UInt64 = 0
        var evalVersion = 0
        var lastEvalVersion = -1
        /// Shadow runs: the parity counters when the step began.
        var parityBefore: (ok: Int, mismatches: Int)?
        /// A held step with actions: the writes still to make, how many are done, and what became of each.
        var schedule: [ScheduledWrite] = []
        var nextWrite = 0
        var handOvers: [HandOver] = []
        /// A step that records the receiver: the reports whose non-stick bytes changed (and the first of the step), the
        /// ones left out over the cap, the non-stick bytes of the previous report and of the report at Go, and since
        /// when the receiver has shown the bytes it showed at Go.
        var receiver: [ReceiverSample] = []
        var receiverDropped = 0
        var lastNonStick: [UInt8]?
        var baselineNonStick: [UInt8]?
        var quietSinceNs: UInt64?
        /// A `record` step: for each of its controls, how often it came down and whether it has gone back up.
        var recordControls: [String: RecordedControl] = [:]
        /// A record step's window was opened by a software event (the receiver showed nothing).
        var openedBySoftwareEvent = false
        /// A record step: its controls have been seen at rest since the step began (so a press now is this step's own, not one
        /// carried over), and whether the press came before Go and was counted (`earlyPressCounted`).
        var recordRestSeen = false
        var earlyPressCounted = false
        /// A listen step that waits for a press: no unmasked press-class control was held on some report of this step yet (so a
        /// button still down from the step before never counts as this step's own press).
        var listenRestSeen = false
        /// The presses of remapped paddle and SAX keys since the step began, and the run's echo counters at its start.
        var echoHolds: [EchoHold] = []
        var echoBefore: (counters: EchoCounters, valid: Bool)?
        /// A step that records the receiver: the software events (0x03) and consumer reports (0x11) since the step began, the
        /// ones left out over the cap.
        var softwareEvents: [TimedHexSample] = []
        var softwareEventsDropped = 0
        var consumerRecorded: [TimedHexSample] = []
        var consumerDropped = 0
        /// A step with controller ops: what the controller answered.
        var controllerRecords: [DevControllerOpRecord] = []
        /// The ops of this entry as handed to the shell (the step's own, or after a Back that rewinds: a restore, the earlier
        /// steps' ops, then its own), and how many of them come before the step's own.
        var ops: [DevControllerOpSpec] = []
        var ownOffset = 0
        /// This entry follows a Back that put the controller back first.
        var rewound = false
        /// An ask step: when the question was put.
        var askStartNs: UInt64 = 0
        /// When the owner began typing an answer to this ask (the first time); a timed ask does not run out after it.
        var typingStartNs: UInt64?
        /// A power step: whether the controller has been seen inactive since it began, and when it first was.
        var powerStartNs: UInt64 = 0
        var powerSawInactive = false
        var powerOffNs: UInt64?
    }

    private struct TimedHexSample: Equatable {
        var tNs: UInt64
        var hex: String
    }

    private struct EchoHold {
        var key: Int
        var pressN: Int
        var releaseN: Int?
        var code: UInt8
        var found: DevJudge.HidingEvidence.Found
        var recovered: UInt16 = 0
    }

    private struct ReceiverSample: Equatable {
        var n: Int
        var tNs: UInt64
        var bytes: [UInt8]
        /// `EchoFilter.items` of the report as the controller sent it.
        var items: UInt16
    }

    private struct RecordedControl: Equatable {
        /// Down in the receiver reports / down in the software events.
        var active = false
        var softwareActive = false
        var rises = 0
        var fell = false
        /// When a rise of one source was counted and the other source has not yet shown the same press (`DevRecorder.samePressNs`).
        var openFrameRiseNs: UInt64?
        var openSoftwareRiseNs: UInt64?
    }

    // MARK: Read-only views for the shell

    var isRunning: Bool {
        switch state {
        case .idle, .finished: return false
        default: return true
        }
    }

    /// The index of the step being worked on (or paused on).
    var currentStepIndex: Int? {
        switch state {
        case .step(let i, _), .paused(let i, _): return i
        default: return nil
        }
    }

    /// True when Back would go to a previous step; false when it restarts this one ("Restart step").
    var canGoToPreviousStep: Bool { backTarget(before: pos) != nil }

    var setupSteps: [DevResolvedStep] { setup?.steps ?? [] }

    /// The template asks the controller for something: it ran under a lease, and it has no re-run and no "Re-run failed" after
    /// the run (the views hide them: a re-run would start without the owner's yes and without software mode). Back stays: it
    /// does the step's ops again when the step is entered.
    var usesController: Bool { setup?.template.hasControllerOps ?? false }

    /// The run listens to a controller GDHub cannot decode (its template has a `match` block): it reads the raw tap, never the pad, and
    /// switches no input path, takes no lease and sends no controller op.
    var isListening: Bool { setup?.template.isListening == true }

    /// No re-run and no continuing after the run: the template changes the controller, or asks the engine for the test profiles or the keys test (a
    /// step run again alone would run without them: the set ended with the run).
    var rerunBlocked: Bool { usesController || (setup?.template.hasEngineOps ?? false) || (setup?.template.hasKeysProbeOps ?? false) }

    /// The question on screen: its buttons, whether it is the consent ask, and its limit in seconds (nil = none).
    struct AskInfo: Equatable {
        var step: Int
        var choices: [String]
        var isConsent: Bool
        var seconds: Double?
    }

    var currentAsk: AskInfo? {
        guard case .step(let i, .ask) = state, let r = rs else { return nil }
        return AskInfo(step: i, choices: r.choices, isConsent: r.step.isConsentAsk, seconds: r.step.askSeconds)
    }

    /// The step on hand takes no pause (ops in flight, a question, the power step).
    var isDialogueStep: Bool {
        if case .step(_, let p) = state { return p == .controller || p == .ask || p == .power }
        return false
    }

    var isRestoring: Bool { state == .restoring }

    /// The verdict a step stands on: the last attempt that was not superseded.
    static func latestVerdict(_ r: DevStepResult?) -> DevVerdict? {
        r?.attempts.last(where: { !$0.superseded })?.verdict
    }

    /// A press step (`record`) that ended by itself with no press: done, but nothing came, so the chip, the table and the picture
    /// show it amber rather than green. A question that ran out is a "nothing changed" answer and stays green.
    static func noPressRecorded(_ r: DevStepResult?, kind: DevKind?) -> Bool {
        guard kind == .record || kind == .listen, let last = r?.attempts.last(where: { !$0.superseded }), case .recorded = last.verdict else { return false }
        return last.timedOut == true
    }

    // MARK: Events

    @discardableResult
    mutating func handle(_ event: Event, now: UInt64? = nil) -> [Action] {
        if let now { clock = max(clock, now) }
        var a: [Action] = []
        switch event {
        case .start(let s): start(s, a: &a)
        case .tick(let t): tick(t, a: &a)
        case .frame(let f, let t): onFrame(f, tIn: t, a: &a)
        case .reports(let r): onReports(r, a: &a)
        case .status(let s): onStatus(s, a: &a)
        case .enginePid(let p): onPid(p, a: &a)
        case .controllerActive(let on): onController(on, a: &a)
        case .readerMatched(let n): onMatched(n, a: &a)
        case .volumeState(let s, let t): volumeTimeline.append((t, s))
        case .volumeEvent(let e): onVolumeEvent(e)
        case .consumerReport(let r): onConsumerReport(r)
        case .deviceReport(let src, let id, let bytes, let t): onDeviceReport(src: src, id: id, bytes: bytes, tNs: t, a: &a)
        case .deviceInterface(let change, let t): onDeviceInterface(change, tNs: t, a: &a)
        case .usbObservation(let o, let t): onUSBObservation(o, tNs: t)
        case .deviceNote(let text, let t): onDeviceNote(text, tNs: t)
        case .audioDevices(let blocks, let t): onAudioDevices(blocks, tNs: t)
        case .audioChange(let e, let t): onAudioChange(e, tNs: t)
        case .profileSlot(let slot, let t): onProfileSlot(slot, tNs: t)
        case .hold(let status): holdNow = status
        case .pause: pause(reason: nil, a: &a)
        case .resume: resume(a: &a)
        case .back: back(a: &a)
        case .skip: skip(a: &a)
        case .stop: stopRun(a: &a)
        case .terminate: if isRunning { finishForQuit(a: &a) }
        case .abort(let note): if isRunning, state != .restoring { finish(complete: false, note: note, a: &a) }
        case .controllerOpResult(let step, let results, _): onOpResults(step: step, results: results, a: &a)
        case .restoreResult(let r): onRestoreResult(r, a: &a)
        case .restoredEarly(let why, let r): onRestoredEarly(why, r, a: &a)
        case .softwareEvent(let hex, let t): onSoftwareEvent(hex: hex, tNs: t, a: &a)
        case .answer(let text): onAnswer(text, a: &a)
        case .typedAnswer(let text): onTypedAnswer(text, a: &a)
        case .typingStarted: onTypingStarted()
        case .runAnyway: answerRunAnyway(a: &a)
        case .cancelSwitch: cancelSwitch(a: &a)
        case .rerun(let i, let p): rerun([i], pass: p, a: &a)
        case .rerunFailed(let p): rerunFailed(pass: p, a: &a)
        case .continueRun(let p):
            let left = unfinishedSteps(pass: p)
            if let first = left.first, let s = setup {
                rerun(left, pass: p, note: "Continued from step \(first + 1) (\(s.steps[first].step.id)) after the run was stopped; the earlier results of this pass are kept.", a: &a)
            }
        }
        putPathBackAfterHandOvers(&a)
        refreshOutputs(&a)
        return a
    }

    // MARK: Start

    private mutating func start(_ s: DevRunSetup, a: inout [Action]) {
        guard !isRunning else { return }
        // A template that asks the controller for something does not start while a step is skipped for the mapping (the bar
        // says which control to set first): a skipped step would leave the questions about it unasked.
        if s.template.hasControllerOps, s.steps.contains(where: { $0.skipReason != nil }) { return }
        var s = s
        // A listening run switches no input path, whatever the shell says: nothing is armed, snapshotted, written or put back.
        if s.template.isListening { s.target = .inApp }
        // Actions switch the input path, which only the background engine can follow.
        if s.target == .inApp {
            for i in s.steps.indices where s.steps[i].skipReason == nil && s.steps[i].step.hasInputPathActions {
                s.steps[i].skipReason = "needs the background engine"
            }
        }
        // The profile steps' words, from the slot the run begins on.
        softwareMask = 0
        profileNow = s.header.profileAtStart
        holdNow = s.holdAtStart
        profileStart = DevProfileText.validStart(s.header.profileAtStart, names: s.profileSlotNames)
        if let st = profileStart, s.header.profileName == nil { s.header.profileName = s.profileSlotNames[st] }
        for i in s.steps.indices where s.steps[i].step.expect?.profileBack == true {
            s.steps[i].step = DevProfileText.filled(s.steps[i].step, names: s.profileSlotNames, start: profileStart,
                                                    label: s.steps[i].profileLabel)
        }
        for i in s.steps.indices where s.steps[i].step.devKind == .ask {
            s.steps[i].step = DevProfileText.filledAsk(s.steps[i].step, names: s.profileSlotNames, start: profileStart)
        }
        consentGiven = false
        opsEmitted = false
        controllerTouched = false
        opsRecords = [:]
        restoredAtPos = nil
        backPrefix = []
        dirtySinceRestore = false
        opsRewound = []
        rewindOnResume = false
        stopAfterOps = false
        powerSuspended = false
        restoreRecord = nil
        finishComplete = false
        setup = s
        clock = max(clock, s.nowNs)
        passes = Self.passes(for: s)
        pass = 0
        results = passes.map { _ in Array(repeating: nil, count: s.steps.count) }
        notes = []
        pathEvents = []
        isRerun = false
        order = Array(s.steps.indices)
        pos = 0
        cur = nil
        prompt = nil
        pauseReason = nil
        digitalIDs = Array(Set(s.mapping.buttons.keys).union(s.mapping.physicalBits.keys)).sorted()
        echoState = EchoState()
        listen = DevListenRun()
        listenReportsAtLastLive = 0
        lastListenRecord = nil
        audioDevices = []
        echoParams = s.mapping.echoParams
        echoHeld = 0
        echoCounters = EchoCounters()
        standDownPass = nil
        standDownNote = nil
        promptStandDownWhy = nil
        volumeTimeline = []
        handOverValue = nil
        resetPassFlags()
        lastHighlights = nil
        lastInstruction = nil
        refLast = nil
        cached = nil
        lastSeen = s.padSeed
        lastRaw = [:]
        stillSince = nil
        neutralBeforeFrame = false
        framesTotal = 0; framesAtLastLive = 0; lastLiveNs = clock
        state = .snapshot
        phaseStartNs = clock
        a.append(.setCapture(true))
        if s.target != .inApp { a.append(.takeSnapshot) }
        recordPathEvent()
        beginSwitch(a: &a)
    }

    private static func passes(for s: DevRunSetup) -> [DevTarget] {
        if s.target == .inApp { return [.inApp] }
        if let p = s.template.paths?.compactMap(DevTarget.init(templatePath:)), !p.isEmpty { return p }
        return [s.target]
    }

    private mutating func resetPassFlags() {
        pathUnconfirmed = false
        armedBaseline = nil
        rearmAccepted = false
        prompt = nil
    }

    // MARK: Switching the path

    private var target: DevTarget { passes.indices.contains(pass) ? passes[pass] : .inApp }

    /// The report of the running engine, or nil when the file belongs to another process.
    private var liveStatus: TapStatusReport? {
        guard let s = status, let pid, s.pid == Int32(truncatingIfNeeded: pid) else { return nil }
        return s
    }

    private var statusText: String {
        InputPathMenu.status(mode: .engine, engineRunningPid: pid.map { Int32(truncatingIfNeeded: $0) }, report: status)
    }

    /// The engine's note when the driver cannot take the current mapping (build 24 cannot hide a paddle's own button, or
    /// pull a trigger from a button), without its closing full stop. A note that starts with "internal:" is a GDHub fault,
    /// which resetting a remap does not fix, so it is not one.
    private var standDownWhy: String? {
        guard target == .driver, let s = liveStatus, s.latched == nil, s.fallback == nil,
              let note = s.mappingNote, !note.hasPrefix("internal:") else { return nil }
        return note.hasSuffix(".") ? String(note.dropLast()) : note
    }

    /// The "Run anyway" question. A Driver pass that cannot be confirmed because the driver cannot express the current
    /// mapping names that mapping note and what to do (the App pass has run, so Stop keeps its result); every other reason
    /// keeps the status line.
    private var runAnywayText: String {
        if let why = standDownWhy {
            return "Driver pass cannot be confirmed: \(why). Press Stop to keep the App result, or Reset that remap first."
        }
        return statusText
    }

    /// The plan's confirm rule: this engine, no fallback, no latch, no mapping note, and armed as the target needs.
    /// The engine path keeps posting whatever the driver does, so it only needs `inert`.
    private func confirmed(for t: DevTarget) -> Bool {
        guard let s = liveStatus, let want = t.expectedArmed else { return false }
        if t == .engine { return s.armed == want }
        return s.armed == want && s.fallback == nil && s.latched == nil && s.mappingNote == nil
            && !(t == .driver && s.liveUnavailable)
    }

    /// Whether the engine already acts on the path this target asks for, so nothing needs writing.
    private func requestSatisfied(for t: DevTarget) -> Bool {
        guard let s = liveStatus, s.path == t.pathValue else { return false }
        if t == .engine { return true }
        return s.latched == nil && (s.fallback == nil || s.fallbackRetrying)
    }

    private func latchReason() -> String? {
        guard let s = liveStatus else { return nil }
        if let l = s.latched {
            return l == "limiter" ? "limiter: repeated fallbacks" : "breaker: repeated driver restarts"
        }
        if let f = s.fallback, !s.fallbackRetrying { return "fallback: \(f)" }
        return nil
    }

    private mutating func beginSwitch(a: inout [Action]) {
        let t = target
        guard let expected = t.expectedArmed, let value = t.pathValue else {
            // In-app: nothing is switched and nothing is confirmed.
            armedBaseline = nil
            beginSteps(a: &a)
            return
        }
        let between = pass > 0 && !isRerun
        func set(_ at: UInt64) -> State {
            between ? .betweenPasses(next: pass, startedNs: at, expectedArmed: expected) : .switching(startedNs: at, expectedArmed: expected)
        }
        if !requestSatisfied(for: t) {
            if t != .engine, !rearmAccepted, let why = latchReason() {
                prompt = .rearmLatched(why)
                state = set(clock); phaseStartNs = clock
                a.append(.needsPrompt(.rearmLatched(why)))
                return
            }
            a.append(.writePath(value))
        }
        state = set(clock)
        phaseStartNs = clock
        checkSwitch(now: clock, a: &a)
    }

    private var switchStart: UInt64? {
        switch state {
        case .switching(let s, _), .betweenPasses(_, let s, _): return s
        default: return nil
        }
    }

    private mutating func checkSwitch(now: UInt64, a: inout [Action]) {
        guard let started = switchStart, prompt == nil else { return }
        // A Driver pass of a mapping this driver cannot take stands down by itself (plan S4: "stands down quietly"): the
        // engine's mapping note already says so, so there is nothing to wait for and no question to ask. (The question
        // also blanked the window, 2026-11-27.) The App pass before it is the result of the run.
        if pass > 0, let why = standDownWhy {
            let words = "Driver pass not run: this driver version cannot take this mapping (\(why)). The App pass is the result of this run."
            standDownPass = pass
            standDownNote = words
            notes.append(words)
            // As if stopped at the question: the Driver pass has no attempt, so no report is written for it; the App
            // pass already has its own.
            finish(complete: false, note: nil, a: &a)
            return
        }
        if confirmed(for: target) {
            armedBaseline = target.expectedArmed
            beginSteps(a: &a)
        } else if now >= started, now - started >= Timing.confirmTimeout {
            let p = DevPrompt.runAnyway(runAnywayText)
            promptStandDownWhy = standDownWhy
            prompt = p
            a.append(.needsPrompt(p))
        }
    }

    private mutating func answerRunAnyway(a: inout [Action]) {
        guard let p = prompt, switchStart != nil else { return }
        prompt = nil
        a.append(.clearPrompt)
        switch p {
        case .runAnyway:
            pathUnconfirmed = true
            armedBaseline = liveStatus?.armed
            notes.append("Run anyway: the \(target.pathName) path could not be confirmed (\(statusText)); every step of this pass is marked pathUnconfirmed.")
            beginSteps(a: &a)
        case .rearmLatched(let why):
            rearmAccepted = true
            notes.append("The driver path was stopped (\(why)); the owner chose to re-arm it for this run.")
            beginSwitch(a: &a)
        }
    }

    private mutating func cancelSwitch(a: inout [Action]) {
        guard switchStart != nil || (prompt != nil && isRunning) else { return }
        finish(complete: false, note: "cancelled while switching the input path", a: &a)
    }

    // MARK: Steps

    private mutating func beginSteps(a: inout [Action]) {
        order = isRerun ? order : Array(setup!.steps.indices)
        enterStep(at: 0, a: &a)
    }

    /// Where Back goes from `p`: the previous step that is not skipped, but never to a step before the one whose `restore` op
    /// has run (the controller is back in its own mode there, which the earlier steps' ops do not expect). Nil: Back restarts
    /// the step.
    private func backTarget(before p: Int) -> Int? {
        guard let q = previousPos(before: p) else { return nil }
        if let r = restoredAtPos, q < r { return nil }
        return q
    }

    private func previousPos(before p: Int) -> Int? {
        guard let s = setup else { return nil }
        var i = min(p, order.count) - 1
        while i >= 0 {
            if s.steps[order[i]].skipReason == nil { return i }
            i -= 1
        }
        return nil
    }

    private mutating func enterStep(at start: Int, rewind: Bool = false, a: inout [Action]) {
        guard let s = setup else { return }
        var p = start
        while p < order.count {
            let idx = order[p]
            if let reason = s.steps[idx].skipReason {
                var att = DevAttempt()
                att.startedNs = clock
                att.verdict = .skipped(reason)
                att.metrics.detail = reason
                append(att, to: idx)
                p += 1
                continue
            }
            pos = p
            var c = Cur(idx: idx, startedNs: clock, entry: lastSeen, entryRaw: lastRaw)
            c.rewound = rewind && p == start
            c.holdAtStart = holdNow
            c.pathAtReady = observedPathName()
            c.parityBefore = parity()
            c.echoBefore = (echoCounters, echoState.flags & EchoState.valid != 0)
            cur = c
            pauseReason = nil
            if isListening {
                listen.beginStep(learning: false)
                if let reads = sampleUSBHolders() {
                    cur!.holdersAtStart = reads
                    cur!.holdersAtStartNs = clock
                }
            }
            if let read = samplePadRegistry() {
                cur!.padAtStart = read
                cur!.padAtStartNs = clock
            }
            beginStep(a: &a)
            return
        }
        passFinished(a: &a)
    }

    /// The start of the step on hand: its controller ops first (once per run), then the step itself. After a Back that rewinds,
    /// the ops are a restore, the earlier steps' ops and then the step's own (`rewindPrefix`).
    private mutating func beginStep(a: inout [Action]) {
        guard let c = cur, let r = rs else { return }
        var ops = r.step.controller ?? []
        var offset = 0
        if c.rewound, let prefix = rewindPrefix(at: pos) {
            offset = prefix.count
            ops = prefix + ops
        }
        // A Back past the step that published a trial pad puts the earlier pad back before this step's own ops (docs/plans/ps-pad-identity-plan.md, PS2).
        if !backPrefix.isEmpty {
            ops = backPrefix + ops
            offset += backPrefix.count
            backPrefix = []
        }
        cur!.ops = ops
        cur!.ownOffset = offset
        if !ops.isEmpty {
            if let done = opsRecords[c.idx] {
                // Entered again (Resume): the ops were done, they are not done twice.
                cur!.controllerRecords = done
                if opsRewound.contains(c.idx) { cur!.rewound = true }
            } else {
                startOps(ops, a: &a)
                return
            }
        }
        beginBody(a: &a)
    }

    /// What the step is about, after its ops: a question, the power step, or the ready phase of every other kind.
    private mutating func beginBody(a: inout [Action]) {
        guard let c = cur, let r = rs else { return }
        switch r.step.devKind {
        case .ask?:
            cur!.askStartNs = clock
            state = .step(index: c.idx, phase: .ask)
            phaseStartNs = clock
        case .power?:
            cur!.powerStartNs = clock
            cur!.powerSawInactive = !controllerActive
            if !controllerActive { cur!.powerOffNs = clock }
            state = .step(index: c.idx, phase: .power)
            phaseStartNs = clock
            if !powerSuspended {
                powerSuspended = true
                a.append(.setPowerCycleSuspended(true))
            }
        default:
            state = .step(index: c.idx, phase: .ready)
            phaseStartNs = clock
            evaluateReady(now: clock, a: &a)
        }
    }

    private mutating func passFinished(a: inout [Action]) {
        cur = nil
        if pass < passes.count - 1 && !isRerun {
            // Each pass is a report of its own: the compare tool pairs a report with a report.
            a.append(.writeReport(buildReport(complete: true), complete: true))
            pass += 1
            resetPassFlags()
            lastHighlights = nil
            beginSwitch(a: &a)
        } else {
            finish(complete: true, note: nil, a: &a)
        }
    }

    /// The engine's parity counters while a shadow run is in force.
    private func parity() -> (ok: Int, mismatches: Int)? {
        guard let s = liveStatus, s.armed == "shadow" || s.parityChecked else { return nil }
        return (s.parityOkBucket, s.parityMismatches)
    }

    private func observedPathName() -> String? {
        liveStatus.map { DevTarget.pathName(forArmed: $0.armed) }
    }

    private var rs: DevResolvedStep? {
        guard let c = cur, let s = setup, s.steps.indices.contains(c.idx) else { return nil }
        return s.steps[c.idx]
    }

    private mutating func setPhase(_ p: Phase, now: UInt64) {
        guard let c = cur else { return }
        state = .step(index: c.idx, phase: p)
        phaseStartNs = now
    }

    // MARK: Ready

    /// `ignoringStillness`: everything but "still" and "keep still for a moment" (a record step's own press before Go).
    private func readyGate(now: UInt64, ignoringStillness: Bool = false) -> (ok: Bool, why: String) {
        guard let c = cur, let r = rs else { return (false, "") }
        if isListening { return listenGate(now: now, c, r) }
        if !controllerActive { return (false, "Waiting for the controller (asleep or not connected)") }
        if lastFrameNs.map({ now >= $0 && now - $0 > Timing.framesFlowing }) ?? true { return (false, "Waiting for controller frames") }
        if matched != 1 { return (false, "Waiting for the virtual pad (the reader sees \(matched))") }
        if !pathReady() {
            return (false, "Waiting for the \(target.pathName) path (engine armed: \(liveStatus?.armed ?? "unknown"), needs \(armedBaseline ?? target.expectedArmed ?? "?"))")
        }
        if ignoringStillness { return (true, "") }
        if stillSince.map({ now < $0 || now - $0 < Timing.still }) ?? true { return (false, "Let go of everything; waiting for the controller to be still") }
        let need = UInt64(r.step.effectiveReadySeconds * 1e9)
        // `now` may be a receiver frame's kernel timestamp, taken before the step started on the runner's clock.
        if now < c.startedNs || now - c.startedNs < need { return (false, "Keep still for a moment") }
        return (true, "")
    }

    /// The path is as it was confirmed (or as it stood when the owner chose to run anyway).
    private func pathReady() -> Bool {
        if target == .inApp { return true }
        guard let s = liveStatus else { return pathUnconfirmed && armedBaseline == nil }
        if pathUnconfirmed { return armedBaseline == nil || s.armed == armedBaseline }
        return confirmed(for: target)
    }

    private mutating func evaluateReady(now: UInt64, a: inout [Action]) {
        guard case .step(_, .ready) = state, cur != nil, let r = rs else { return }
        let gate = readyGate(now: now)
        if gate.ok {
            if cur!.goNs == nil {
                cur!.goNs = now
                cur!.pathAtReady = observedPathName()
                cur!.profileAtGo = profileNow
            }
            if r.step.devKind == .rest { startWindow(at: now, restBefore: stillSince != nil, a: &a) }
            if r.step.devKind == .listen, cur!.windowStartNs == nil, listenOpensAtGo(r.step) { startListenWindow(at: now) }
        } else if cur!.goNs != nil {
            // Something the Go depended on broke before the hands moved (frames stopped, the path changed).
            cur!.goNs = nil
        }
    }

    // MARK: Window

    /// `restBefore`: the last receiver frame before the window opened was at rest. A window opened by a timer or an event, not by a frame, passes
    /// the state of the last frame seen (`stillSince`); one opened by a frame passes what the frame before it was (`neutralBeforeFrame`).
    private mutating func startWindow(at t: UInt64, restBefore: Bool, a: inout [Action]) {
        guard let r = rs else { return }
        cur!.windowStartNs = t
        cur!.restBeforeWindow = restBefore
        // A held step with actions runs until its last action is done and 1.5 s have passed; any other step for
        // `seconds`.
        cur!.windowEndNs = t + UInt64(r.step.windowSeconds * 1e9)
        cur!.schedule = r.step.devKind == .held
            ? r.step.inputPathSchedule.map { ScheduledWrite(offsetNs: UInt64($0.offsetMs) * 1_000_000, value: $0.value) } : []
        cur!.nextWrite = 0
        cur!.handOvers = []
        cur!.pathAtStart = observedPathName()
        cur!.matchedAtStart = matched
        cur!.refChanges = []
        cur!.frameTimes = []
        cur!.frameStates = []
        cur!.controlActivity = []
        cur!.padReportsInWindow = 0
        cur!.padChanged = 0
        cur!.wantedRises = 0
        cur!.lastRiseNs = nil
        cur!.profileBackNs = nil
        cur!.wantedActiveSeen = false
        cur!.wantedNowActive = false
        cur!.pressedNowActive = false
        cur!.lastWantedActiveNs = nil
        cur!.evalVersion = 0; cur!.lastEvalVersion = -1; cur!.lastEvalNs = t
        // Reports that arrived before the window (the ready phase) are in `reports`; padChanged counts from here on.
        setPhase(.window, now: t)
        emitDueWrites(a: &a)
    }

    // MARK: Hand-overs

    /// Makes the writes of a held step's actions that are due: the first one with the window start, then one per
    /// interval. All the timing is the runner's clock; the shell only carries each `.writePath` out.
    private mutating func emitDueWrites(a: inout [Action]) {
        guard cur != nil, case .step(_, .window) = state, let ws = cur!.windowStartNs else { return }
        while cur!.nextWrite < cur!.schedule.count, clock >= ws + cur!.schedule[cur!.nextWrite].offsetNs {
            let w = cur!.schedule[cur!.nextWrite]
            cur!.nextWrite += 1
            cur!.handOvers.append(HandOver(value: w.value, expectedArmed: DevTarget(templatePath: w.value)?.expectedArmed, atNs: clock))
            handOverValue = w.value
            writePathEvent(w.value, a: &a)
        }
        noteHandOverConfirmation()
    }

    /// The engine counts as having followed a write once it reports the armed state the value asks for, before the
    /// next write: `inert` for engine, `live` for driver, `shadow` for shadow.
    private mutating func noteHandOverConfirmation() {
        guard cur != nil, let i = cur!.handOvers.indices.last, !cur!.handOvers[i].confirmed,
              let want = cur!.handOvers[i].expectedArmed, liveStatus?.armed == want else { return }
        cur!.handOvers[i].confirmed = true
    }

    private mutating func writePathEvent(_ value: String, a: inout [Action]) {
        a.append(.writePath(value))
        let s = liveStatus
        pathEvents.append(DevPathEvent(tMs: pathEventMs(), armed: s?.armed ?? "", fallback: s?.fallback, latched: s?.latched,
                                       liveUnavailable: s?.liveUnavailable ?? false, mappingNote: s?.mappingNote, wrote: value))
    }

    private func pathEventMs() -> Double {
        guard let t0 = setup?.t0Ns else { return 0 }
        return clock >= t0 ? Double(clock - t0) / 1e6 : 0
    }

    /// After the hand-overs: the path goes back to what the pass is testing, so the next step waits on the right path
    /// and Resume finds it as it should be. Not while a window may still hand over, and not once the run has
    /// finished: `restorePath` puts the original keys back and must have the last word.
    private mutating func putPathBackAfterHandOvers(_ a: inout [Action]) {
        guard let v = handOverValue, state != .finished else { return }
        if case .step(_, .window) = state { return }
        handOverValue = nil
        if let want = target.pathValue, want != v { writePathEvent(want, a: &a) }
    }

    /// Hand-overs reached and confirmed, for the verdict detail.
    private func handOverText(_ c: Cur) -> String {
        guard !c.handOvers.isEmpty else { return "" }
        let ok = c.handOvers.filter(\.confirmed).count
        var byArmed: [String: (ok: Int, all: Int)] = [:]
        for h in c.handOvers {
            let k = h.expectedArmed ?? h.value
            var e = byArmed[k] ?? (0, 0)
            e.all += 1; if h.confirmed { e.ok += 1 }
            byArmed[k] = e
        }
        let groups = byArmed.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.ok)/\($0.value.all)" }.joined(separator: ", ")
        var t = " Hand-overs confirmed \(ok)/\(c.handOvers.count) (armed \(groups))."
        if ok < c.handOvers.count {
            t += " The engine was not seen following every write, so the driver may not have carried the pad all the time."
        }
        return t
    }

    private mutating func endWindow(at t: UInt64, a: inout [Action]) {
        guard let r = rs, cur != nil else { return }
        cur!.windowEndNs = t
        cur!.pathAtEnd = observedPathName()
        let release = UInt64(r.step.effectiveReleaseSeconds * 1e9)
        cur!.releaseEndNs = t + release
        setPhase(release > 0 ? .release : .judging, now: t)
    }

    private mutating func finalizeIfDue(now: UInt64, a: inout [Action]) {
        guard let c = cur, let end = c.releaseEndNs ?? c.windowEndNs else { return }
        switch state {
        case .step(_, .release):
            if now >= end {
                // Nominal tail over: judge as soon as the control has been at rest long enough, or give up after the grace.
                let atRest = !c.wantedNowActive && (c.lastWantedActiveNs.map { now >= $0 && now - $0 >= Timing.restForEarlyEnd } ?? true)
                let hardEnd = (c.windowEndNs ?? end) + UInt64(rs.map { $0.step.effectiveReleaseSeconds * 1e9 } ?? 0) + Timing.releaseGrace
                if atRest || now >= hardEnd {
                    cur!.releaseEndNs = now
                    setPhase(.judging, now: now)
                } else {
                    return
                }
            }
        default: break
        }
        if case .step(_, .judging) = state, now >= end + Timing.grace {
            judgeAndAdvance(a: &a)
        }
    }

    private func rules(for r: DevResolvedStep) -> DevJudge.Rules { DevJudge.Rules().applying(r.step.expect) }

    private func reference(_ c: Cur, from ws: UInt64, to end: UInt64) -> DevJudge.Reference? {
        let frames = c.frameTimes.filter { $0 >= ws && $0 <= end }
        guard !frames.isEmpty else { return nil }
        let changes = c.refChanges.filter { $0 >= ws && $0 <= end }
        let fps: Double
        if frames.count > 1, let f = frames.first, let l = frames.last, l > f {
            fps = Double(frames.count - 1) / (Double(l - f) / 1e9)
        } else {
            fps = 0
        }
        var moving = 0.0
        if changes.count > 1, let f = changes.first, let l = changes.last { moving = Double(l - f) / 1e6 }
        var states: [DevJudge.Reference.Frame] = []
        states.reserveCapacity(frames.count)
        for (i, t) in c.frameTimes.enumerated() where t >= ws && t <= end && c.frameStates.indices.contains(i) {
            states.append(.init(tNs: t, pad: c.frameStates[i]))
        }
        return DevJudge.Reference(expectedChanges: changes.count, firstFrameChangeNs: changes.first,
                                  framesSeen: frames.count, framesPerSecond: fps, movingMs: moving, frames: states)
    }

    private func judgeInput(_ c: Cur, _ r: DevResolvedStep, ws: UInt64, we: UInt64, end: UInt64) -> DevJudge.Input {
        // A pad that said nothing before the step but spoke during the ready phase is known by then.
        var entry = c.entry ?? (c.reports.contains { $0.tNs < ws } ? PadDecodedState.neutral : nil)
        // Still nothing: the Developer pad reader starts afresh with each run, the virtual pad answers no GetReport and reports only on a change,
        // so a step whose right answer is "the pad gets nothing" never hears from the pad at all (the retired profiles-combo-fast row, 2026-12-01). The receiver frame just
        // before the window opened was at rest (`summary(for:).neutral`, which also needs none of the step's digital controls active), and a
        // controller at rest gives a neutral pad under any mapping: so the pad was at rest. No frame before the window, or one that was not at
        // rest: still unknown.
        if entry == nil && c.restBeforeWindow { entry = PadDecodedState.neutral }
        // From Go, not from the first movement: the key's report may reach the app a moment before its receiver frame.
        let volume = r.step.expect?.volume == nil ? nil
            : DevVolumeObservation.make(timeline: volumeTimeline, events: c.volumeEvents, reports: c.consumerReports,
                                        from: min(c.goNs ?? ws, ws), to: end)
        return DevJudge.Input(step: r.step, expected: r.expected, entryState: entry, reports: c.reports,
                              windowStartNs: ws, windowEndNs: we, endNs: end, matchedCount: c.matchedAtStart,
                              reference: reference(c, from: ws, to: end), handOvers: c.handOvers.count,
                              controlActivity: c.controlActivity, volume: volume,
                              background: r.background, builtInEcho: r.builtInEcho, hiding: hidingEvidence(c, r))
    }

    private mutating func judgeAndAdvance(a: inout [Action]) {
        guard let c = cur, let r = rs, let ws = c.windowStartNs, let we = c.windowEndNs else { return }
        let end = c.releaseEndNs ?? we
        let input = judgeInput(c, r, ws: ws, we: we, end: end)
        let o = DevJudge.judge(input, decoder: padDecoder)
        var att = makeAttempt(c, raw: input.rawReports())
        att.verdict = o.verdict
        att.metrics = o.metrics
        att.volume = o.volume
        att.hiding = o.hiding
        att.echoItem = o.echoItem
        if r.step.expect?.profileBack == true { profileBackDetail(c, &att) }
        if r.step.devKind == .record {
            att.verdict = .recorded(DevRecorder.summary(frames: c.receiver.count, dropped: c.receiverDropped, seconds: Double(end - ws) / 1e9))
            att.metrics.detail = DevRecorder.kept(frames: c.receiver.count, dropped: c.receiverDropped)
            if c.earlyPressCounted {
                att.earlyPress = true
                att.metrics.detail += " " + DevRecorder.earlyPressText
            }
        }
        if let note = profileChangeNote(att, r) { att.metrics.detail += (att.metrics.detail.isEmpty ? "" : " ") + note }
        // The run's own filter, before and after the step (a Driver pass gets the driver's counters from S6 on).
        if echoParams.hideMask != 0, let before = c.echoBefore {
            let now = (echoCounters, echoState.flags & EchoState.valid != 0)
            let v: [(String, Double, Double)] = [
                ("hiddenFrames", Double(before.counters.hiddenFrames), Double(now.0.hiddenFrames)),
                ("recoveredFrames", Double(before.counters.recoveredFrames), Double(now.0.recoveredFrames)),
                ("other", Double(before.counters.other), Double(now.0.other)),
                ("unconfirmed", Double(before.counters.unconfirmed), Double(now.0.unconfirmed)),
                ("valid", before.valid ? 1 : 0, now.1 ? 1 : 0),
            ]
            for (name, b, n) in v {
                att.metrics.values["echo.\(name)Before"] = b
                att.metrics.values["echo.\(name)After"] = n
            }
        }
        if !c.handOvers.isEmpty {
            att.metrics.values["held.handOvers"] = Double(c.handOvers.count)
            att.metrics.values["held.handOversConfirmed"] = Double(c.handOvers.filter(\.confirmed).count)
            att.metrics.detail += handOverText(c)
        }
        // A shadow run's driver evidence is parity: keep the counters from before and after the step.
        if let before = c.parityBefore, let after = parity() {
            att.metrics.values["parity.okBefore"] = Double(before.ok)
            att.metrics.values["parity.okAfter"] = Double(after.ok)
            att.metrics.values["parity.mismatchesBefore"] = Double(before.mismatches)
            att.metrics.values["parity.mismatchesAfter"] = Double(after.mismatches)
        }
        append(att, to: c.idx)
        cur = nil
        enterStep(at: pos + 1, a: &a)
    }

    private mutating func makeAttempt(_ c: Cur, raw: [DevRawReport]) -> DevAttempt {
        var att = DevAttempt()
        att.startedNs = c.startedNs
        att.readyNs = c.goNs ?? 0
        att.windowStartNs = c.windowStartNs ?? 0
        att.windowEndNs = c.windowEndNs ?? 0
        att.pathUnconfirmed = pathUnconfirmed
        // The slot as the app knew it at Go and now (the step's end), from the readings it was fed.
        if c.profileAtGo != nil || profileNow != nil { att.profile = DevAttemptProfile(atStart: c.profileAtGo, atEnd: profileNow) }
        if setup?.template.underHold == true, c.holdAtStart != nil || holdNow != nil {
            att.hold = DevAttemptHold(atStart: c.holdAtStart, atEnd: holdNow)
        }
        att.entryState = c.entry
        att.entryRaw = c.entryRaw.keys.sorted().map { DevRawReport.hex(c.entryRaw[$0] ?? []) }
        att.effectivePath = DevEffectivePath(atReady: c.pathAtReady, atStart: c.pathAtStart, atEnd: c.pathAtEnd)
        att.raw = raw
        if let s = setup, s.template.recordsReceiver(stepAt: c.idx) {
            let base = c.windowStartNs ?? c.startedNs
            att.receiver = c.receiver.map {
                DevReceiverFrame(n: $0.n, t: ($0.tNs >= base ? Double($0.tNs - base) : -Double(base - $0.tNs)) / 1e6, bytes: $0.bytes)
            }
            if c.receiverDropped > 0 { att.receiverDropped = c.receiverDropped }
            if !c.softwareEvents.isEmpty { att.softwareEvents = hexSamples(c.softwareEvents, base: base) }
            if c.softwareEventsDropped > 0 { att.softwareEventsDropped = c.softwareEventsDropped }
            if !c.consumerRecorded.isEmpty { att.consumer = hexSamples(c.consumerRecorded, base: base) }
            if c.consumerDropped > 0 { att.consumerDropped = c.consumerDropped }
        }
        if !c.controllerRecords.isEmpty { att.controller = c.controllerRecords }
        if let start = c.padAtStart, let end = samplePadRegistry() {
            func ms(_ t: UInt64) -> Double { (t >= (setup?.t0Ns ?? 0) ? Double(t - (setup?.t0Ns ?? 0)) : 0) / 1e6 }
            att.padRegistry = [DevPadRegistry.records(start, at: "start", t: ms(c.padAtStartNs)), DevPadRegistry.records(end, at: "end", t: ms(clock))]
        }
        if c.rewound { att.afterBackRestore = true }
        if c.openedBySoftwareEvent { att.pressSource = "softwareEvent" }
        if isListening { takeListenRecord(c, into: &att) }
        return att
    }

    /// The step's recording goes on its attempt: times in ms from the window start (from the question's start for an ask, from Go
    /// before any window).
    private mutating func takeListenRecord(_ c: Cur, into att: inout DevAttempt) {
        let base = c.windowStartNs ?? (c.askStartNs != 0 ? c.askStartNs : (c.goNs ?? c.startedNs))
        let end = max(min(c.windowEndNs ?? clock, clock), base)
        let rec = listen.endStep(base: base, endNs: end)
        lastListenRecord = rec
        att.deviceReports = rec.reports
        att.deviceReportsDropped = rec.dropped > 0 ? rec.dropped : nil
        att.deviceSummary = rec.summary
        att.usbEvents = rec.usbEvents.isEmpty ? nil : rec.usbEvents
        att.interfaceEvents = rec.interfaceEvents.isEmpty ? nil : rec.interfaceEvents
        att.audioEvents = rec.audioEvents.isEmpty ? nil : rec.audioEvents
        att.audioEventsDropped = rec.audioDropped > 0 ? rec.audioDropped : nil
        if let start = c.holdersAtStart, let endReads = sampleUSBHolders() {
            func ms(_ t: UInt64) -> Double { (t >= base ? Double(t - base) : -Double(base - t)) / 1e6 }
            let all = DevUSBHolders.records(start, at: "start", t: ms(c.holdersAtStartNs))
                + DevUSBHolders.records(endReads, at: "end", t: ms(clock))
            att.usbHolders = all.isEmpty ? nil : all
        }
        att.learnedNoise = rec.noise.isEmpty ? nil : rec.noise
        att.metrics.framesSeen = rec.reportCount
        att.metrics.framesPerSecond = rec.reportsPerSecond
    }

    /// Closes the open attempt without judging it. Only an attempt that reached its window is worth keeping.
    private mutating func closeOpen(_ verdict: DevVerdict, superseded: Bool, detail: String) {
        guard let c = cur else { return }
        defer {
            cur = nil
            if isListening, listen.stepOpen { _ = listen.endStep(base: clock, endNs: clock) }       // nothing kept: the step is dropped
        }
        // Only an attempt that reached its window is worth keeping, or one whose ops were done (the report shows them). In a listening
        // run a question is kept too: its recording is the point of it (a stop in a 12-minute wait keeps what was heard).
        let askOpened: UInt64? = isListening && c.askStartNs != 0 ? c.askStartNs : nil
        guard let ws = c.windowStartNs ?? (c.controllerRecords.isEmpty ? askOpened : c.startedNs) else { return }
        let we = c.windowEndNs ?? ws
        let input = DevJudge.Input(step: rs?.step ?? DevStep(id: "", kind: .rest, title: ""), entryState: c.entry,
                                   reports: c.reports, windowStartNs: ws, windowEndNs: min(we, max(clock, ws)),
                                   endNs: min(c.releaseEndNs ?? we, max(clock, ws)), matchedCount: c.matchedAtStart)
        var att = makeAttempt(c, raw: input.rawReports())
        att.verdict = verdict
        att.superseded = superseded
        att.metrics.detail = detail
        att.metrics.padReports = c.padReportsInWindow
        att.metrics.padChanged = c.padChanged
        att.windowEndNs = clock
        append(att, to: c.idx)
    }

    private mutating func append(_ att: DevAttempt, to idx: Int) {
        guard let s = setup, s.steps.indices.contains(idx), results.indices.contains(pass) else { return }
        let rsx = s.steps[idx]
        var r = results[pass][idx] ?? DevStepResult(index: idx, stepId: rsx.step.id, kind: rsx.step.kind,
                                                      controls: rsx.step.controls, expected: rsx.expected)
        if !att.superseded {
            for i in r.attempts.indices { r.attempts[i].superseded = true }
        }
        r.attempts.append(att)
        results[pass][idx] = r
    }

    private mutating func supersedeLast(of idx: Int) {
        guard results.indices.contains(pass), results[pass].indices.contains(idx),
              var r = results[pass][idx], !r.attempts.isEmpty else { return }
        r.attempts[r.attempts.count - 1].superseded = true
        results[pass][idx] = r
    }

    // MARK: Frames

    private mutating func summary(for f: GamepadFrame) -> FrameSummary {
        if let c = cached, c.frame == f { return c.sum }
        let m = setup!.mapping
        let pad = PassthroughPadMapper.padState(f, m)
        let base = DevJudge.Rules()
        func mag(_ x: Double, _ y: Double) -> Double { (x * x + y * y).squareRoot() }
        var neutral = pad.buttons.isEmpty
            && mag(pad.lx, pad.ly) <= base.deadZone && mag(pad.rx, pad.ry) <= base.deadZone
            && pad.lt <= base.triggerRelease && pad.rt <= base.triggerRelease
        if neutral { neutral = !digitalIDs.contains { m.isActive($0, f) } }
        let sum = FrameSummary(pad: pad, neutral: neutral,
                               snapped: VirtualPadSink.snapped(pad, axisDeadband: 0.002, triggerDeadband: 0.002))
        cached = (f, sum)
        return sum
    }

    private func wantedActive(_ r: DevResolvedStep, _ f: GamepadFrame, _ pad: PadState, excluding: Set<String> = []) -> Bool {
        let ru = rules(for: r)
        func mag(_ x: Double, _ y: Double) -> Double { (x * x + y * y).squareRoot() }
        let m = setup!.mapping
        switch r.step.devKind {
        case .stick?:
            return r.step.controls.filter { !excluding.contains($0) }.contains { cid in
                switch cid {
                case "left_stick": return mag(pad.lx, pad.ly) > ru.deadZone
                case "right_stick": return mag(pad.rx, pad.ry) > ru.deadZone
                default: return m.isActive(cid, f)
                }
            }
        case .trigger?, .held?:
            return r.step.controls.filter { !excluding.contains($0) }.contains { cid in
                switch cid {
                // The physical pull (the control's own binding), not the pad's trigger: under a remap the pad's value
                // may come from another control. Without remaps this is the same number the mapper puts on the pad.
                case "lt", "rt": return (m.triggerValue(cid, f) ?? 0) > ru.triggerRelease
                default: return m.isActive(cid, f)
                }
            }
        case .digital?:
            return r.step.controls.filter { !excluding.contains($0) }.contains { m.isActive($0, f) }
        case .record?:
            return r.step.controls.filter { !excluding.contains($0) }.contains { DevRecorder.isActive($0, f, mapping: m) }
        default:
            return false
        }
    }

    private mutating func onFrame(_ raw: GamepadFrame, tIn: UInt64, a: inout [Action]) {
        // Kernel timestamps are monotonic per device; a frame that still arrives older than the last one (a replay, a
        // second reader) keeps its data but takes the last time, so no interval below ever runs backwards.
        let t = max(tIn, lastFrameNs ?? tIn)
        clock = max(clock, t)
        lastFrameNs = t
        guard isRunning, setup != nil else { return }
        framesTotal += 1
        // The run-long filter sees every report. `f` is the report as the pad is meant to show it (a remapped paddle's own
        // button hidden); `raw` is what the controller sent, which the receiver recording keeps.
        let pre = echoState
        let word = echoState.step(echoParams, frame: raw)
        let f = EchoFilter.apply(word, to: raw)
        noteEcho(word: word, raw: raw, pre: pre, tNs: t)
        let sum = summary(for: f)
        neutralBeforeFrame = stillSince != nil
        if sum.neutral { if stillSince == nil { stillSince = t } } else { stillSince = nil }

        var changed = false
        if let last = refLast {
            if !VirtualPadSink.unchanged(sum.snapped, last, axisDeadband: 0.002, triggerDeadband: 0.002) {
                changed = true
                refLast = sum.snapped
            }
        } else {
            refLast = sum.snapped
        }

        guard case .step(_, let phase) = state, cur != nil, let r = rs else { return }
        if setup!.template.recordsReceiver(stepAt: cur!.idx) { noteReceiverFrame(raw, tNs: t) }
        // A record step is about what the controller sent, whatever the mapping hides.
        let seen = r.step.devKind == .record ? raw : f
        if phase == .ready {
            let wanted = r.step.devKind != .rest && wantedActive(r, seen, sum.pad)
            // The window starts on the frame that first moves a wanted control.
            if cur!.goNs != nil, wanted {
                startWindow(at: t, restBefore: neutralBeforeFrame, a: &a)
            } else if wanted, r.step.devKind == .record, cur!.recordRestSeen, readyGate(now: t, ignoringStillness: true).ok {
                // A press step's own control pressed before Go (the owner read "Pull LT fully once" and pulled; owner,
                // 2026-11-30): it was seen at rest in this step first, so the press is this step's own. It counts: Go is now.
                cur!.goNs = t
                cur!.pathAtReady = observedPathName()
                cur!.profileAtGo = profileNow
                cur!.earlyPressCounted = true
                startWindow(at: t, restBefore: neutralBeforeFrame, a: &a)
            } else {
                if r.step.devKind == .record, !wanted { cur!.recordRestSeen = true }
                evaluateReady(now: t, a: &a)
            }
        }
        guard case .step(_, let phase2) = state, phase2 == .window || phase2 == .release,
              let ws = cur!.windowStartNs, t >= ws else { return }
        cur!.frameTimes.append(t)
        cur!.frameStates.append(sum.snapped)
        if r.step.devKind == .held, let ids = r.step.expect?.releases, !ids.isEmpty {
            let m = setup!.mapping
            // Every control of the step, not only the listed ones: the judge also needs to know when the owner let go of
            // the held item's own button (the end of the step, as opposed to the pad dropping it).
            cur!.controlActivity.append(.init(tNs: t, active: Set(Set(ids).union(r.step.controls).filter { m.isActive($0, f) })))
        }
        if changed { cur!.refChanges.append(t) }
        if r.step.devKind == .record, phase2 == .window { noteRecordedControls(r, raw, tNs: t) }
        // Tracked in the release phase too: the tail ends when the control has come back to rest.
        let act = wantedActive(r, seen, sum.pad)
        let background = Set(r.step.expect?.background ?? [])
        let pressed = background.isEmpty ? act : wantedActive(r, seen, sum.pad, excluding: background)
        if act {
            if phase2 == .window {
                if pressed && !cur!.pressedNowActive {
                    cur!.wantedRises += 1
                    // A reading of the start slot only counts after the last press.
                    cur!.lastRiseNs = t
                    cur!.profileBackNs = nil
                }
                cur!.wantedActiveSeen = true
                cur!.evalVersion += 1
            }
            cur!.lastWantedActiveNs = t
        }
        cur!.wantedNowActive = act
        cur!.pressedNowActive = pressed
    }

    // MARK: The run's echo filter

    /// Counts what the filter did on this report and keeps the presses of remapped keys for the step on hand.
    private mutating func noteEcho(word: UInt32, raw: GamepadFrame, pre: EchoState, tNs t: UInt64) {
        if word & EchoFilter.wordApplied != 0 { echoCounters.hiddenFrames += 1 }
        if word & EchoFilter.wordRecovered != 0 { echoCounters.recoveredFrames += 1 }
        if word & EchoFilter.wordOther != 0 { echoCounters.other += 1 }
        if word & EchoFilter.wordUnconfirmed != 0 { echoCounters.unconfirmed += 1 }
        let held: UInt8 = word == 0 ? 0 : UInt8((word >> 16) & 0x3F)
        let pressed = held & ~echoHeld
        let released = echoHeld & ~held
        echoHeld = held
        guard cur != nil, (pressed | released) != 0 || word & EchoFilter.wordRecovered != 0 else { return }
        for k in 0..<6 where (pressed >> UInt8(k)) & 1 == 1 {
            let code = UInt8((echoState.cur >> UInt64(8 * k)) & 0xFF)
            let stored = echoParams.items[k]
            let found: DevJudge.HidingEvidence.Found
            if (echoState.known >> UInt8(k)) & 1 == 1 {
                // "Seen" only when the rule read the item off this very press: its stored item was not on before, exactly one
                // of the six keys changed and exactly one item changed. Every other known press was agreed with ("confirmed"),
                // including a key pressed together with another key or with another change in the same report.
                let obs = EchoFilter.items(word: 0, buttons: raw.buttons, hat: raw.hat)
                let single = pre.flags & EchoState.valid != 0 && (UInt8(truncatingIfNeeded: raw.extra & 0x3F) ^ pre.six).nonzeroBitCount == 1
                let c: UInt16 = single ? EchoFilter.changed(pre.prev, obs) : 0
                let readOffThePress = !EchoFilter.on(EchoFilter.mask(stored), in: pre.prev) && c.nonzeroBitCount == 1
                found = readOffThePress ? .seen : .confirmed
            } else {
                found = code != stored ? .other : .unconfirmed
            }
            cur!.echoHolds.append(EchoHold(key: k, pressN: framesTotal, releaseN: nil, code: code, found: found))
        }
        for k in 0..<6 where (released >> UInt8(k)) & 1 == 1 {
            if let i = cur!.echoHolds.lastIndex(where: { $0.key == k && $0.releaseN == nil }) { cur!.echoHolds[i].releaseN = framesTotal }
        }
        if word & EchoFilter.wordRecovered != 0 {
            // A direction the pad shows and the controller did not send.
            let sent = EchoFilter.items(word: 0, buttons: raw.buttons, hat: raw.hat)
            let shown = EchoFilter.items(word: word, buttons: raw.buttons, hat: raw.hat)
            let extra = shown & ~sent & 0x3C00
            for i in cur!.echoHolds.indices where cur!.echoHolds[i].releaseN == nil { cur!.echoHolds[i].recovered |= extra }
        }
    }

    /// What the judge needs for the hiding check of a step, or nil when the step has no remapped key to check.
    private func hidingEvidence(_ c: Cur, _ r: DevResolvedStep) -> DevJudge.HidingEvidence? {
        guard !r.hiddenKeys.isEmpty else { return nil }
        let ids = ControlMapping.echoKeyIDs
        let holds = c.echoHolds.compactMap { h -> DevJudge.HidingEvidence.Hold? in
            guard ids.indices.contains(h.key), r.hiddenKeys.contains(ids[h.key]) else { return nil }
            return .init(control: ids[h.key], pressN: h.pressN, releaseN: h.releaseN, code: h.code, found: h.found, recovered: h.recovered)
        }
        return .init(keys: r.hiddenKeys, holds: holds, reports: c.receiver.map { .init(n: $0.n, items: $0.items) })
    }

    // MARK: Receiver recording

    /// Keeps `f` when its non-stick bytes differ from the report before (and always the step's first report), up to the
    /// cap, and tracks how long the receiver has shown what it showed at Go.
    private mutating func noteReceiverFrame(_ f: GamepadFrame, tNs t: UInt64) {
        let bytes = f.nonStickBytes
        // The bytes at Go are the rest the step's early end waits for; a frame with a record step's own control down (a press
        // before Go) is not a rest.
        let ownDown = rs.map { r in r.step.devKind == .record && r.step.controls.contains { DevRecorder.isActive($0, f, mapping: setup!.mapping) } } ?? false
        if cur!.goNs == nil, !ownDown { cur!.baselineNonStick = bytes }
        if cur!.lastNonStick != bytes {
            if cur!.receiver.count < DevRecorder.maxFramesPerStep {
                cur!.receiver.append(ReceiverSample(n: framesTotal, tNs: t, bytes: f.rawBytes,
                                                    items: EchoFilter.items(word: 0, buttons: f.buttons, hat: f.hat)))
            } else {
                cur!.receiverDropped += 1
            }
            cur!.lastNonStick = bytes
        }
        // "Back to what it showed at Go" leaves the triggers out: a trigger is analog, and the frame before a pull counted before
        // Go was already part way down (owner's row 20, 2026-11-30: LT and RT ran their whole 20 s). Whether the step's own
        // trigger is down is `recordControls`' job (above the press threshold).
        if let base = cur!.baselineNonStick, Self.withoutTriggers(base) == Self.withoutTriggers(bytes) {
            if cur!.quietSinceNs == nil { cur!.quietSinceNs = t }
        } else {
            cur!.quietSinceNs = nil
        }
    }

    /// Bytes 9 to 15 of a receiver report with the two 10-bit trigger values zeroed (bytes 9 and 10, and the low four bits of
    /// byte 11); the hat (the high four bits of byte 11), the buttons and the extra bits stay.
    static func withoutTriggers(_ nonStick: [UInt8]) -> [UInt8] {
        var b = nonStick
        if b.count > 0 { b[0] = 0 }
        if b.count > 1 { b[1] = 0 }
        if b.count > 2 { b[2] &= 0xF0 }
        return b
    }

    /// A record step counts how often each of its controls comes down and whether it has gone back up.
    private mutating func noteRecordedControls(_ r: DevResolvedStep, _ f: GamepadFrame, tNs t: UInt64) {
        let m = setup!.mapping
        for cid in r.step.controls {
            var s = cur!.recordControls[cid] ?? RecordedControl()
            let on = DevRecorder.isActive(cid, f, mapping: m)
            if on && !s.active {
                // The software event of the same press came first: one press, not two.
                if let p = s.openSoftwareRiseNs, Self.within(t, p) { s.openSoftwareRiseNs = nil } else {
                    s.rises += 1
                    s.openFrameRiseNs = t
                }
            }
            if !on && s.active { s.fell = true }
            s.active = on
            cur!.recordControls[cid] = s
        }
    }

    /// A record step may end early once every one of its controls has gone down and up, the presses asked for (`rises`)
    /// are in, and the receiver has shown what it showed at Go for `restForEarlyEnd` (so a late echo release is seen).
    private func recordIsDone(_ c: Cur, _ r: DevResolvedStep, now: UInt64) -> Bool {
        guard !r.step.controls.isEmpty,
              r.step.controls.allSatisfy({ c.recordControls[$0].map { $0.rises >= 1 && $0.fell } ?? false }),
              c.recordControls.values.reduce(0, { $0 + $1.rises }) >= (r.step.expect?.rises ?? 0),
              let quiet = c.quietSinceNs, now >= quiet, now - quiet >= Timing.restForEarlyEnd else { return false }
        return true
    }

    private static func within(_ a: UInt64, _ b: UInt64) -> Bool { (a >= b ? a - b : b - a) <= DevRecorder.samePressNs }

    /// A software event on a record step: a rising bit of a control the step records is a press of it, and a falling bit lets go.
    /// With Profile handed to the app this is the only trace of the press (report 0x06 stays quiet); with the key not handed over
    /// both arrive, and `within` makes the pair one press, in either order.
    private mutating func noteSoftwareRecord(rising: UInt32, falling: UInt32, tNs t: UInt64, a: inout [Action]) {
        guard cur != nil, let r = rs, r.step.devKind == .record, let table = setup?.keyTableIndexes else { return }
        let bit: (String) -> UInt32 = { id in
            guard let n = table[id], (0..<32).contains(n) else { return 0 }
            return UInt32(1) << UInt32(n)
        }
        let up = r.step.controls.filter { rising & bit($0) != 0 }
        if case .step(_, .ready) = state, cur!.goNs != nil, cur!.windowStartNs == nil {
            guard !up.isEmpty else { return }
            // The window starts on the event exactly as it would on a frame that first moves a wanted control.
            cur!.openedBySoftwareEvent = true
            startWindow(at: t, restBefore: stillSince != nil, a: &a)
        }
        guard case .step(_, .window) = state else { return }
        for cid in r.step.controls {
            var s = cur!.recordControls[cid] ?? RecordedControl()
            if rising & bit(cid) != 0 {
                if let p = s.openFrameRiseNs, Self.within(t, p) { s.openFrameRiseNs = nil } else {
                    s.rises += 1
                    s.openSoftwareRiseNs = t
                }
                s.softwareActive = true
            }
            if falling & bit(cid) != 0, s.softwareActive {
                s.softwareActive = false
                s.fell = true
            }
            cur!.recordControls[cid] = s
        }
    }

    // MARK: Listening

    /// What a listening run records as its path (nothing is switched, so there is no path to arm or to name).
    static let noPath = "none"

    /// The ready gate of a listen step: a listed identity is present and its reports arrived within 250 ms (`Timing.framesFlowing`).
    /// Nothing about the controller's own state is asked: no pad check, no input-path check, no `controllerActive`.
    private func listenGate(now: UInt64, _ c: Cur, _ r: DevResolvedStep, ignoringCountdown: Bool = false) -> (ok: Bool, why: String) {
        if listen.attached.isEmpty { return (false, "Waiting for the receiver: no listed device is plugged in") }
        if !listen.reportsFlowing(now: now, within: Timing.framesFlowing) { return (false, "Waiting for the receiver's reports") }
        if ignoringCountdown { return (true, "") }
        let need = UInt64(r.step.effectiveReadySeconds * 1e9)
        if now < c.startedNs || now - c.startedNs < need { return (false, "Starting in a moment") }
        return (true, "")
    }

    /// A hands-still step, and any step with no `noPressSeconds`, records from its Go for its whole `seconds`. A step with
    /// `noPressSeconds` waits for the first press instead (the window opens on it, as a record step's does).
    private func listenOpensAtGo(_ step: DevStep) -> Bool {
        step.expect?.learnNoise == true || step.expect?.noPressSeconds == nil
    }

    private mutating func startListenWindow(at t: UInt64) {
        guard let r = rs, cur != nil else { return }
        cur!.windowStartNs = t
        cur!.windowEndNs = t + UInt64(r.step.windowSeconds * 1e9)
        if r.step.expect?.learnNoise == true { listen.clearNoise() }
        listen.setLearning(r.step.expect?.learnNoise == true)
        setPhase(.window, now: t)
    }

    private mutating func tickListenWindow(now: UInt64, a: inout [Action]) {
        guard let c = cur, let we = c.windowEndNs, now >= we else { return }
        finishListen(a: &a)
    }

    /// The window is over: the step's recording is its attempt, "recorded", never a failure.
    private mutating func finishListen(a: inout [Action]) {
        guard let c = cur, let r = rs else { return }
        let learn = r.step.expect?.learnNoise == true
        var att = makeAttempt(c, raw: [])
        let rec = lastListenRecord ?? DevListenRecord()
        let text = DevListenText.summary(rec, learning: learn)
        att.verdict = .recorded(text)
        att.metrics.detail = text
        if c.earlyPressCounted {
            att.earlyPress = true
            att.metrics.detail += " " + DevRecorder.earlyPressText
        }
        att.metrics.values["listen.presses"] = Double(rec.presses)
        att.metrics.values["listen.reports"] = Double(rec.reportCount)
        att.metrics.values["listen.movingBytes"] = Double(rec.movingByteCount)
        if learn {
            let noise = listen.noiseText()
            notes.append("Step \(r.step.id) (hands still): " + (noise.isEmpty ? "nothing moved by itself." : "\(noise) move by themselves; later steps treat them as noise."))
        }
        append(att, to: c.idx)
        cur = nil
        enterStep(at: pos + 1, a: &a)
    }

    /// A listen step with `expect.noPressSeconds` that has had its Go for that long with no unmasked press ends by itself: "No press seen
    /// in N s", a recorded finding, and the run goes on.
    private mutating func endListenWithoutPressIfDue(now: UInt64, a: inout [Action]) {
        guard let c = cur, let r = rs, case .step(_, .ready) = state, c.windowStartNs == nil, let go = c.goNs,
              let wait = r.step.expect?.noPressSeconds, r.step.expect?.learnNoise != true else { return }
        let secs = min(max(wait, 1), DevTemplate.maxSeconds)
        guard now >= go, now - go >= UInt64(secs * 1e9) else { return }
        cur!.windowStartNs = go
        cur!.windowEndNs = now
        var att = makeAttempt(cur!, raw: [])
        let text = DevListenText.noPress(seconds: secs)
        att.timedOut = true
        att.verdict = .recorded(text)
        att.metrics.detail = text
        append(att, to: c.idx)
        cur = nil
        enterStep(at: pos + 1, a: &a)
    }

    private mutating func onDeviceReport(src: Int, id: Int, bytes: [UInt8], tNs: UInt64, a: inout [Action]) {
        guard isListening, setup != nil else { return }
        let got = listen.report(src: src, id: id, bytes: bytes, tNs: tNs)
        // This report may be what lets the step go (the receiver was quiet): look before judging the press, so the press is not lost.
        if isRunning, case .step(_, .ready) = state, cur != nil, rs?.step.devKind == .listen { evaluateReady(now: clock, a: &a) }
        // A step that waits for a press opens its window on the first press outside the noise mask.
        guard isRunning, case .step(_, .ready) = state, let r = rs, r.step.devKind == .listen, let c = cur,
              c.windowStartNs == nil, !listenOpensAtGo(r.step) else { return }
        if let go = c.goNs {
            guard !got.presses.isEmpty else { return }
            startListenWindow(at: max(tNs, go))
            return
        }
        // Before Go (the countdown): a press of the step's own counts, as a record step's does. It is this step's own when the pad
        // was seen at rest in this step first (a button held over from the step before never is), and the receiver's reports flow.
        if !listen.pressHeld { cur!.listenRestSeen = true }
        guard cur!.listenRestSeen, got.presses.contains(where: \.down), listenGate(now: tNs, c, r, ignoringCountdown: true).ok else { return }
        let go = max(tNs, c.startedNs)
        cur!.goNs = go
        cur!.pathAtReady = observedPathName()
        cur!.profileAtGo = profileNow
        cur!.earlyPressCounted = true
        startListenWindow(at: go)
    }

    private mutating func onDeviceInterface(_ change: DevInterfaceChange, tNs: UInt64, a: inout [Action]) {
        guard isListening, setup != nil else { return }
        let during = listen.stepOpen
        listen.apply(change, tNs: tNs)
        // In a step it is in the step's record; between steps (paused) it goes to the run's notes.
        guard isRunning, !during else { return }
        switch change {
        case .attached(let i):
            notes.append("Interface attached while no step was open: \(Self.idText(i.vendorId, i.productId)) (\(runTime(tNs))).")
        case .detached(let src):
            if let i = listen.interfaces[src] {
                notes.append("Interface detached while no step was open: \(Self.idText(i.vendorId, i.productId)) (\(runTime(tNs))).")
            }
        }
    }

    private mutating func onDeviceNote(_ text: String, tNs: UInt64) {
        guard isListening, setup != nil else { return }
        notes.append("\(text) (\(runTime(tNs))).")
    }

    private mutating func onUSBObservation(_ o: DevUSBObservation, tNs: UInt64) {
        guard isListening, let s = setup else { return }
        guard listen.stepOpen else {
            if isRunning {
                notes.append("USB \(o.arrived ? "arrival" : "departure") while no step was open: \(Self.idText(o.vendorId, o.productId)) \(o.productString ?? "") (\(runTime(tNs))).")
            }
            return
        }
        listen.note(usb: o, listed: s.template.match?.productIds.contains(o.productId) == true, tNs: tNs)
    }

    private var watchesAudio: Bool { isListening && setup?.template.watchAudio == true }

    /// What the registry says about GDHub's pad now; nil when the template does not watch it. Registry only.
    private func samplePadRegistry() -> DevPadRegistryRead? {
        guard setup?.template.watchPad == true else { return nil }
        return setup?.padRegistry?()
    }

    /// Who holds the watched USB interfaces now; nil when the template watches none. Registry only.
    private func sampleUSBHolders() -> [DevUSBHolderRead]? {
        guard setup?.template.watchUSBHolders?.isEmpty == false else { return nil }
        return setup?.usbHolders?()
    }

    private mutating func onAudioDevices(_ blocks: [DevAudioDeviceBlock], tNs: UInt64) {
        guard watchesAudio, let s = setup else { return }
        for var b in blocks where !audioDevices.contains(where: { b.objectId != nil && $0.objectId != nil ? $0.objectId == b.objectId : $0.name == b.name }) {
            b.index = audioDevices.count
            b.addedMs = tNs >= s.t0Ns ? (Double(tNs - s.t0Ns) / 1e6).rounded() : 0
            audioDevices.append(b)
        }
    }

    private mutating func onAudioChange(_ e: DevAudioEvent, tNs: UInt64) {
        guard watchesAudio else { return }
        if !listen.note(audio: e, tNs: tNs), isRunning {
            notes.append("Sound changed while no step was open: \(DevAudioText.words(e)) (\(runTime(tNs))).")
        }
    }

    /// "12.3 s into the run".
    private func runTime(_ tNs: UInt64) -> String {
        let t0 = setup?.t0Ns ?? 0
        return String(format: "%.1f s into the run", tNs >= t0 ? Double(tNs - t0) / 1e9 : 0)
    }

    /// "1B1C:3A29".
    static func idText(_ vendor: Int, _ product: Int) -> String {
        func h(_ n: Int) -> String {
            let d = String(n, radix: 16, uppercase: true)
            return String(repeating: "0", count: max(0, 4 - d.count)) + d
        }
        return h(vendor) + ":" + h(product)
    }

    /// The header's USB device blocks: one per product id the run saw, in the order seen, each with its interfaces (one entry per distinct
    /// interface, a replugged one is not listed twice). With nothing seen, one block with the template's vendor and no product.
    private func usbDeviceBlocks(_ s: DevRunSetup) -> [DevUSBDeviceBlock] {
        var blocks: [DevUSBDeviceBlock] = []
        var seen: [(vendor: Int, product: Int)] = []
        for i in listen.interfaces.values.sorted(by: { $0.src < $1.src }) {
            if !seen.contains(where: { $0 == (i.vendorId, i.productId) }) { seen.append((i.vendorId, i.productId)) }
        }
        for (vendor, product) in seen {
            let all = listen.interfaces.values.filter { $0.vendorId == vendor && $0.productId == product }.sorted { $0.src < $1.src }
            var interfaces: [DevUSBInterfaceBlock] = []
            for i in all {
                let b = DevUSBInterfaceBlock(i)
                if !interfaces.contains(b) { interfaces.append(b) }
            }
            let first = all.first
            blocks.append(DevUSBDeviceBlock(vendorId: DevMatch.hex(vendor), productId: DevMatch.hex(product),
                                            product: first?.productString, bcdDevice: first.map { DevMatch.hex($0.bcdDevice) },
                                            interfaces: interfaces))
        }
        if blocks.isEmpty {
            blocks.append(DevUSBDeviceBlock(vendorId: DevMatch.hex(s.template.match?.vendorId ?? 0), productId: nil, product: nil,
                                            bcdDevice: nil, interfaces: []))
        }
        return blocks
    }

    /// The live line and the `Seen` list of a listening run (refreshed with the live strip).
    private func liveListen(dt: Double) -> DevListenLive {
        var l = DevListenLive()
        let ints = listen.attached.compactMap { listen.interfaces[$0] }
        l.product = ints.first?.productString ?? ""
        var ids: [String] = []
        for i in ints {
            let t = Self.idText(i.vendorId, i.productId)
            if !ids.contains(t) { ids.append(t) }
        }
        l.ids = ids.joined(separator: " ")
        l.interfaces = ints.count
        l.reportsPerSecond = dt > 0 ? Double(listen.totalReports - listenReportsAtLastLive) / dt : 0
        l.holders = listen.holders.count
        var moved = listen.lastMoved ?? ""
        let noise = listen.noiseText()
        if !noise.isEmpty { moved += (moved.isEmpty ? "" : " · ") + "\(noise) move by themselves" }
        l.whatMoved = moved
        l.seen = DevListenText.seen(listen.peek())
        if case .step(_, .ready) = state, let c = cur, let r = rs, r.step.devKind == .listen, c.goNs == nil {
            l.waiting = listenGate(now: clock, c, r).why
        }
        return l
    }

    // MARK: Volume

    /// Only a step that asks for the volume keeps what comes in, so every other step costs nothing.
    private var watchesVolume: Bool { rs?.step.expect?.volume != nil }

    private mutating func onVolumeEvent(_ e: VolumeEvent) {
        volumeTimeline.append((e.tNs, e.state))
        if cur != nil, watchesVolume { cur!.volumeEvents.append(e) }
    }

    private mutating func onConsumerReport(_ r: DevConsumerReport) {
        if cur != nil, watchesVolume { cur!.consumerReports.append(r) }
        // A step that records the receiver keeps the 0x11 reports too (the volume keys).
        guard cur != nil, setup?.template.recordsReceiver(stepAt: cur!.idx) == true else { return }
        if cur!.consumerRecorded.count < DevRecorder.maxFramesPerStep {
            cur!.consumerRecorded.append(TimedHexSample(tNs: r.tNs, hex: DevRawReport.hex(r.bytes)))
        } else {
            cur!.consumerDropped += 1
        }
    }

    // MARK: Profile slot

    /// A reading of the profile slot. It is remembered for the next step's Go and for the end of the one on hand; a
    /// `profileBack` step watches for the start slot after its last press.
    private mutating func onProfileSlot(_ slot: Int?, tNs t: UInt64) {
        profileNow = slot
        guard cur != nil, case .step(_, .window) = state, rs?.step.expect?.profileBack == true, profileStart != nil,
              let slot, slot == profileStart, let rise = cur!.lastRiseNs, t >= rise else { return }
        if cur!.profileBackNs == nil { cur!.profileBackNs = t }
    }

    /// A `profileBack` step that can check the colour (the run began with a reading).
    private func checksProfileColour(_ r: DevResolvedStep) -> Bool { r.step.expect?.profileBack == true && profileStart != nil }

    /// What a `profileBack` step adds to its detail (and, when the pad was quiet but the light never came back, to its
    /// verdict): the colour could not be checked, or it is back after N presses, or it was not back.
    private func profileBackDetail(_ c: Cur, _ att: inout DevAttempt) {
        let names = setup?.profileSlotNames ?? []
        guard let start = profileStart else {
            att.metrics.detail += " The light colour could not be checked on this run (the controller's profile was not read before it began)."
            return
        }
        let startWord = DevProfileText.word(start, names: names)
        if c.profileBackNs != nil {
            att.metrics.detail += " The light is \(startWord) again after \(c.wantedRises) press\(c.wantedRises == 1 ? "" : "es")."
            return
        }
        let shows = profileNow.map { DevProfileText.word($0, names: names) } ?? "unknown"
        let text = "the light did not come back to \(startWord) (last reading: \(shows)) after \(c.wantedRises) press\(c.wantedRises == 1 ? "" : "es")"
        att.metrics.detail += " " + text.prefix(1).uppercased() + text.dropFirst() + "."
        if att.verdict == .pass { att.verdict = .inconclusive(text) }
    }

    /// The change note: the controller's profile moved during a step that was not about Profile.
    private func profileChangeNote(_ att: DevAttempt, _ r: DevResolvedStep) -> String? {
        guard let a = att.profile?.atStart, let b = att.profile?.atEnd, a != b,
              r.step.expect?.profileBack != true,
              !(setup?.profileButton.map { r.step.controls.contains($0) } ?? false) else { return nil }
        let names = setup?.profileSlotNames ?? []
        return "profile changed: \(DevProfileText.word(a, names: names)) → \(DevProfileText.word(b, names: names)) during the step (paddles and SAX send the new profile's buttons)"
    }

    // MARK: Pad reports

    private mutating func onReports(_ list: [DevJudge.TimedReport], a: inout [Action]) {
        let dec = padDecoder
        for r in list {
            var held = lastSeen ?? .neutral
            let didChange = dec.apply(reportID: r.id, bytes: r.bytes, to: &held)
            lastSeen = held
            clock = max(clock, r.tNs)
            // A PlayStation pad's keep-alive repeats the last report: it changes nothing and is not a pad report.
            if dec.countsOnlyChanges, !didChange { continue }
            lastRaw[r.id] = r.bytes
            guard cur != nil else { continue }
            if r.tNs < cur!.startedNs {
                // Late delivery of a report that happened before this attempt: it belongs to the entry state.
                var e = cur!.entry ?? .neutral
                dec.apply(reportID: r.id, bytes: r.bytes, to: &e)
                cur!.entry = e
                cur!.entryRaw[r.id] = r.bytes
                continue
            }
            cur!.reports.append(r)
            if let ws = cur!.windowStartNs, r.tNs >= ws {
                cur!.padReportsInWindow += 1
                if didChange { cur!.padChanged += 1 }
                cur!.evalVersion += 1
            }
        }
    }

    // MARK: Ticks

    private mutating func tick(_ now: UInt64, a: inout [Action]) {
        guard isRunning, now >= phaseStartNs else { return }
        clock = max(clock, now)
        switch state {
        case .switching, .betweenPasses:
            checkSwitch(now: now, a: &a)
        case .restoring:
            if now >= restoreStartNs, now - restoreStartNs >= Timing.restoreDeadline {
                restoreRecord = DevControllerRestoreRecord(ok: false, readBack: "not read back",
                    note: "The controller did not answer in \(Timing.restoreDeadline / 1_000_000_000) s. It is put back when it is next on, or use Controller > Give the controller back its own settings.")
                completeFinish(complete: finishComplete, a: &a)
            }
        case .step(_, let phase):
            switch phase {
            case .controller:
                tickOps(now: now, a: &a)
            case .ask:
                tickAsk(now: now, a: &a)
            case .power:
                tickPower(now: now, a: &a)
            case .ready where rs?.step.devKind == .listen:
                evaluateReady(now: now, a: &a)
                endListenWithoutPressIfDue(now: now, a: &a)
            case .window where rs?.step.devKind == .listen:
                tickListenWindow(now: now, a: &a)
            case .ready:
                // No time limit before the first press (owner, 2026-11-27: "I need to read the text first, but the time is
                // running while I am reading"). The step's clock starts on the first movement of a wanted control; until
                // then it waits, and Skip is there for a step the owner does not want to do.
                evaluateReady(now: now, a: &a)
                endWithoutPressIfDue(now: now, a: &a)
            case .window:
                tickWindow(now: now, a: &a)
            case .release, .judging:
                finalizeIfDue(now: now, a: &a)
            }
        default:
            break
        }
        emitLive(now: now, a: &a)
    }

    private mutating func tickWindow(now: UInt64, a: inout [Action]) {
        guard let c = cur, let r = rs, let ws = c.windowStartNs, let we = c.windowEndNs else { return }
        emitDueWrites(a: &a)
        if now >= we {
            endWindow(at: we, a: &a)
            finalizeIfDue(now: now, a: &a)
            return
        }
        // Early end: the judge would pass on what has been seen and the control has been at rest long enough. A held
        // step never ends early: it is about the whole window.
        let kind = r.step.devKind
        if kind == .record {
            if recordIsDone(c, r, now: now) {
                endWindow(at: now, a: &a)
                finalizeIfDue(now: now, a: &a)
            }
            return
        }
        // The Profile step that checks the light: it ends when the start colour has been read again after the last press (the
        // pad's verdict and the colour are settled when the window closes), not on a count of presses.
        if checksProfileColour(r) {
            guard c.profileBackNs != nil, c.wantedActiveSeen, !c.wantedNowActive, let lastAct = c.lastWantedActiveNs,
                  now >= lastAct, now - lastAct >= Timing.restForEarlyEnd else { return }
            endWindow(at: now, a: &a)
            finalizeIfDue(now: now, a: &a)
            return
        }
        guard kind != .rest, kind != .held, c.wantedActiveSeen, !c.wantedNowActive, let lastAct = c.lastWantedActiveNs,
              now >= lastAct, now - lastAct >= Timing.restForEarlyEnd,
              kind != .digital || c.wantedRises >= rules(for: r).digitalTimes,
              now >= c.lastEvalNs, now - c.lastEvalNs >= Timing.evalEvery, c.evalVersion != c.lastEvalVersion else { return }
        cur!.lastEvalNs = now
        cur!.lastEvalVersion = c.evalVersion
        let input = judgeInput(c, r, ws: ws, we: now, end: now)
        if DevJudge.judge(input, decoder: padDecoder).verdict == .pass {
            endWindow(at: now, a: &a)
            finalizeIfDue(now: now, a: &a)
        }
    }

    // MARK: Status, engine, controller, reader

    private mutating func recordPathEvent() {
        guard isRunning, let s = liveStatus, setup != nil else { return }
        let ev = DevPathEvent(tMs: pathEventMs(), armed: s.armed, fallback: s.fallback,
                              latched: s.latched, liveUnavailable: s.liveUnavailable, mappingNote: s.mappingNote)
        if let last = pathEvents.last(where: { $0.wrote == nil && $0.padTrial == nil }),
           (last.armed, last.fallback, last.latched, last.liveUnavailable, last.mappingNote)
            == (ev.armed, ev.fallback, ev.latched, ev.liveUnavailable, ev.mappingNote) { return }
        pathEvents.append(ev)
    }

    private mutating func onStatus(_ s: TapStatusReport?, a: inout [Action]) {
        let before = liveStatus
        status = s
        guard isRunning else { return }
        recordPathEvent()
        noteHandOverConfirmation()
        switch state {
        case .switching, .betweenPasses:
            checkSwitch(now: clock, a: &a)
        case .step(_, let phase):
            guard target != .inApp else { return }
            let after = liveStatus
            if target != .engine {
                let appeared = (after?.fallback != nil && before?.fallback == nil) || (after?.latched != nil && before?.latched == nil)
                if appeared {
                    let why = after?.latched != nil ? "the driver path was stopped (\(after!.latched!))" : "the driver fell back (\(after?.fallback ?? "?"))"
                    pause(reason: "Paused: \(why). \(statusText)", a: &a)
                    return
                }
            }
            // A step with actions switches the path itself: the changes are expected (they are in pathEvents).
            let handsOver = !(cur?.schedule.isEmpty ?? true)
            if phase == .window || phase == .release, !handsOver, let s = after, let base = armedBaseline, s.armed != base {
                let text = "path changed: the engine went from \(base) to \(s.armed) during the step"
                closeOpen(.invalid(text), superseded: false, detail: text)
                enterStep(at: pos + 1, a: &a)
                return
            }
            if phase == .ready { evaluateReady(now: clock, a: &a) }
        default:
            break
        }
    }

    private mutating func onPid(_ p: Int?, a: inout [Action]) {
        let old = pid
        pid = p
        guard isRunning, target != .inApp else { return }
        if case .step = state, let old, old != p {
            pause(reason: p == nil ? "Paused: the engine stopped" : "Paused: the engine restarted (pid \(old) to \(p!))", a: &a)
        }
    }

    private mutating func onController(_ on: Bool, a: inout [Action]) {
        let was = controllerActive
        controllerActive = on
        guard isRunning, case .step(_, let phase) = state else { return }
        // The power step is about exactly this: it is never paused by it, and it ends when the controller is back.
        if phase == .power {
            if !on, cur?.powerSawInactive == false {
                cur!.powerSawInactive = true
                cur!.powerOffNs = clock
            } else if on, cur?.powerSawInactive == true {
                finishPower(timedOut: false, a: &a)
            }
            return
        }
        guard was, !on else { return }
        // A question and the ops in flight need no input from the controller; a run that changed it is ended by the guard when
        // the controller is back (`restoredEarly`).
        if phase == .ask || phase == .controller { return }
        // A rest step may run while the controller dozes off: that is the sleep check.
        if phase != .ready, rs?.step.devKind == .rest { return }
        pause(reason: "Paused: the controller left the connected state", a: &a)
    }

    private mutating func onMatched(_ n: Int, a: inout [Action]) {
        let was = matched
        matched = n
        guard isRunning, was != n, n != 1, case .step = state else { return }
        pause(reason: "Paused: the pad reader sees \(n) virtual pads (needs exactly 1)", a: &a)
    }

    // MARK: Controller ops, questions, the power step, the restore

    private func hexSamples(_ list: [TimedHexSample], base: UInt64) -> [DevTimedHex] {
        list.map { DevTimedHex(t: ($0.tNs >= base ? Double($0.tNs - base) : -Double(base - $0.tNs)) / 1e6, hex: $0.hex) }
    }

    /// Hands the step's ops to the shell. A write op without the owner's yes is never handed over (plan rule 3): the step fails
    /// and the run ends.
    private mutating func startOps(_ ops: [DevControllerOpSpec], a: inout [Action]) {
        guard let c = cur else { return }
        state = .step(index: c.idx, phase: .controller)
        phaseStartNs = clock
        if ops.contains(where: \.changesController), !consentGiven {
            failOpStep("the owner has not said yes to changing the controller, so nothing was sent", a: &a)
            return
        }
        // An ask of the engine alone (the test profiles, the keys test) takes no lease: there is nothing to put back at the end.
        if ops.contains(where: { !$0.isEngineOp }) { opsEmitted = true }
        if ops.contains(where: \.changesController) { controllerTouched = true }
        for op in ops {
            if op.op == "restore" { dirtySinceRestore = false } else if op.changesController { dirtySinceRestore = true }
        }
        a.append(.controllerOps(step: c.idx, ops: ops))
    }

    private mutating func onOpResults(step: Int, results: [DevControllerOpRecord], a: inout [Action]) {
        guard case .step(let idx, .controller) = state, idx == step, cur != nil, let r = rs else { return }
        let specs = cur!.ops
        let own = cur!.ownOffset
        cur!.controllerRecords = results
        opsRecords[idx] = results
        if cur!.rewound { opsRewound.insert(idx) }
        // Only the step's own restore marks the point Back does not cross; the one that opens a rewound entry does not.
        if zip(specs, results).enumerated().contains(where: { $0.offset >= own && $0.element.0.op == "restore" && $0.element.1.status == 0 }) {
            restoredAtPos = pos
        }
        // The key silence's probe: what was asked and what the engine said (set, or waiting for a held key), in the report.
        for (i, record) in results.enumerated() where i < specs.count && DevControllerOpSpec.keyMuteOps.contains(specs[i].op) {
            let spec = specs[i]
            let asked = spec.op == "keyMute" ? "keyMute \((spec.controls ?? []).joined(separator: ",")) on \(spec.device ?? "")" : "keyMuteEnd on \(spec.device ?? "")"
            let answer = record.status == 0 ? (record.note ?? "done") : "refused: \(record.statusWords)"
            pathEvents.append(DevPathEvent(tMs: pathEventMs(), armed: liveStatus?.armed ?? "", padTrial: "\(asked): \(answer)"))
        }
        // A pad trial's ops are recorded in `pathEvents`: what was asked and what the engine answered.
        for (i, record) in results.enumerated() where i < specs.count && DevControllerOpSpec.padTrialOps.contains(specs[i].op) {
            let spec = specs[i]
            let asked = spec.op == "padTrial" ? "padTrial \(spec.pad ?? "") pattern \(spec.pattern ?? "off")" : spec.op
            let answer = record.status == 0 ? (record.note ?? "done") : "refused: \(record.statusWords)"
            pathEvents.append(DevPathEvent(tMs: pathEventMs(), armed: liveStatus?.armed ?? "", padTrial: "\(asked): \(answer)"))
        }
        for (i, record) in results.enumerated() where i < specs.count && specs[i].failed(record) {
            let who = specs[i].isEngineOp ? "the engine" : "the controller"
            failOpStep("\(who) did not accept: \(specs[i].op) (\(record.statusWords))", a: &a)
            return
        }
        if results.count < specs.count {
            let who = specs.contains(where: \.isEngineOp) && !specs.contains(where: { !$0.isEngineOp }) ? "the engine" : "the controller"
            failOpStep("\(who) did not do all of this step's ops (\(results.count) of \(specs.count))", a: &a)
            return
        }
        if stopAfterOps {
            stopAfterOps = false
            finish(complete: false, note: nil, a: &a)
            return
        }
        beginBody(a: &a)
    }

    /// The step failed on its ops: the attempt says why, and the run restores and ends (incomplete).
    private mutating func failOpStep(_ reason: String, a: inout [Action]) {
        guard let c = cur else { return }
        var att = makeAttempt(c, raw: [])
        att.verdict = .fail(reason)
        att.metrics.detail = reason
        append(att, to: c.idx)
        cur = nil
        finish(complete: false, note: reason.prefix(1).uppercased() + reason.dropFirst() + ".", a: &a)
    }

    private mutating func tickOps(now: UInt64, a: inout [Action]) {
        guard now >= phaseStartNs, now - phaseStartNs >= Timing.opsDeadline else { return }
        let seen = cur?.controllerRecords.count ?? 0
        let total = cur?.ops.count ?? 0
        let who = (cur?.ops ?? []).allSatisfy(\.isEngineOp) ? "the engine" : "the controller"
        failOpStep("\(who) did not answer (\(seen) of \(total) ops done after \(Timing.opsDeadline / 1_000_000_000) s)", a: &a)
    }

    // MARK: Questions

    private mutating func onAnswer(_ text: String, a: inout [Action]) {
        guard case .step(let idx, .ask) = state, let c = cur, let r = rs, r.choices.contains(text) else { return }
        var att = makeAttempt(c, raw: [])
        let seconds = clock >= c.askStartNs ? Double(clock - c.askStartNs) / 1e9 : 0
        att.answer = text
        att.answeredMs = (seconds * 1000 * 10).rounded() / 10
        att.verdict = .recorded("Answered: \(text).")
        att.metrics.detail = "Answer: \(text) (after \(String(format: "%.1f", seconds)) s)"
        append(att, to: idx)
        cur = nil
        guard r.step.isConsentAsk else {
            enterStep(at: pos + 1, a: &a)
            return
        }
        if text == DevChoices.goOn {
            consentGiven = true
            // A listening run holds no lease: there is nothing for the consent to open.
            if !isListening { a.append(.grantConsent) }
            enterStep(at: pos + 1, a: &a)
        } else {
            finish(complete: false, note: consentEndNote("The owner answered Stop at the consent question"), a: &a)
        }
    }

    /// The note of a run that ended at the consent question: nothing was written, unless the owner went back to it after the
    /// ops had begun (the consent already given stays given and the controller is given back as for any Stop).
    private func consentEndNote(_ what: String) -> String {
        what + (controllerTouched ? " after going back to it; the controller is given back." : "; nothing was written to the controller.")
    }

    /// The owner began typing: kept once; a timed ask no longer runs out (the owner is answering).
    private mutating func onTypingStarted() {
        guard case .step(_, .ask) = state, cur != nil, let r = rs, !r.step.isConsentAsk, cur!.typingStartNs == nil else { return }
        cur!.typingStartNs = clock
    }

    /// The owner's own words. The time kept is when typing began (when the owner saw it), not when Return was pressed.
    private mutating func onTypedAnswer(_ raw: String, a: inout [Action]) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .step(let idx, .ask) = state, let c = cur, let r = rs, !r.step.isConsentAsk, !text.isEmpty else { return }
        var att = makeAttempt(c, raw: [])
        let noticed = c.typingStartNs ?? clock
        let seconds = noticed >= c.askStartNs ? Double(noticed - c.askStartNs) / 1e9 : 0
        att.answer = text
        att.typed = true
        att.answeredMs = (seconds * 1000 * 10).rounded() / 10
        // The owner's own full stop (or ? or !) is not doubled.
        att.verdict = .recorded("Typed: \(text)" + (text.last.map { ".!?".contains($0) } == true ? "" : "."))
        att.metrics.detail = "Typed: \(text) (began typing after \(String(format: "%.1f", seconds)) s)"
        append(att, to: idx)
        cur = nil
        enterStep(at: pos + 1, a: &a)
    }

    private mutating func tickAsk(now: UInt64, a: inout [Action]) {
        guard let c = cur, c.typingStartNs == nil, let r = rs, case .step(let idx, .ask) = state, let limit = r.step.askSeconds,
              now >= c.askStartNs, now - c.askStartNs >= UInt64(limit * 1e9) else { return }
        var att = makeAttempt(c, raw: [])
        let words = "no change in \(limit == limit.rounded() ? String(Int(limit)) : String(limit)) s"
        att.timedOut = true
        att.verdict = .recorded(words.prefix(1).uppercased() + words.dropFirst() + ".")
        att.metrics.detail = words
        append(att, to: idx)
        cur = nil
        if r.step.isConsentAsk {
            finish(complete: false, note: consentEndNote("The consent question ran out of time"), a: &a)
        } else {
            enterStep(at: pos + 1, a: &a)
        }
    }

    // MARK: A press that may show nowhere

    /// A record step with `expect.noPressSeconds` that has had its Go for that long without a press from either source (the
    /// window opens on the first one) ends by itself: the result is "No press reached the app in N s", a recorded outcome like
    /// an ask that ran out, not a failure and not a skip, and the run goes on.
    private mutating func endWithoutPressIfDue(now: UInt64, a: inout [Action]) {
        guard let c = cur, let r = rs, case .step(let idx, .ready) = state, r.step.devKind == .record,
              c.windowStartNs == nil, let go = c.goNs, let wait = r.step.expect?.noPressSeconds,
              now >= go, now - go >= UInt64(min(max(wait, 1), DevTemplate.maxSeconds) * 1e9) else { return }
        cur!.windowStartNs = go
        cur!.windowEndNs = now
        var att = makeAttempt(cur!, raw: [])
        let text = DevRecorder.noPressText(seconds: min(max(wait, 1), DevTemplate.maxSeconds))
        att.timedOut = true
        att.verdict = .recorded(text)
        att.metrics.detail = text
        append(att, to: idx)
        cur = nil
        enterStep(at: pos + 1, a: &a)
    }

    // MARK: Power step

    /// The run has seen the controller go inactive and then active again, or the time is up.
    private mutating func finishPower(timedOut: Bool, a: inout [Action]) {
        guard let c = cur, case .step(let idx, .power) = state else { return }
        endPowerSuspension(&a)
        var att = makeAttempt(c, raw: [])
        if timedOut {
            let words = "the controller was not switched off and on"
            att.verdict = .inconclusive(words)
            att.metrics.detail = words.prefix(1).uppercased() + words.dropFirst() + " within \(Int(rs?.step.effectiveSeconds ?? 120)) s."
        } else {
            let off = c.powerOffNs.map { clock >= $0 ? Double(clock - $0) / 1e9 : 0 } ?? 0
            let text = "The controller went off and came back after \(String(format: "%.1f", off)) s."
            att.verdict = .recorded(text)
            att.metrics.detail = text
        }
        append(att, to: idx)
        cur = nil
        enterStep(at: pos + 1, a: &a)
    }

    private mutating func tickPower(now: UInt64, a: inout [Action]) {
        guard let c = cur, let r = rs, now >= c.powerStartNs, now - c.powerStartNs >= UInt64(r.step.effectiveSeconds * 1e9) else { return }
        finishPower(timedOut: true, a: &a)
    }

    private mutating func endPowerSuspension(_ a: inout [Action]) {
        guard powerSuspended else { return }
        powerSuspended = false
        a.append(.setPowerCycleSuspended(false))
    }

    // MARK: Recordings

    private mutating func onSoftwareEvent(hex: String, tNs t: UInt64, a: inout [Action]) {
        guard isRunning else { return }
        if let mask = DevRecorder.softwareEventMask(hex: hex) {
            let rising = mask & ~softwareMask, falling = softwareMask & ~mask
            softwareMask = mask
            noteSoftwareRecord(rising: rising, falling: falling, tNs: t, a: &a)
        }
        guard cur != nil, setup?.template.recordsReceiver(stepAt: cur!.idx) == true else { return }
        if cur!.softwareEvents.count < DevRecorder.maxFramesPerStep {
            cur!.softwareEvents.append(TimedHexSample(tNs: t, hex: hex))
        } else {
            cur!.softwareEventsDropped += 1
        }
    }

    // MARK: Stop, quit, restore

    private mutating func stopRun(a: inout [Action]) {
        guard isRunning, state != .restoring else { return }
        // Ops in flight are not recalled: their result is awaited, then the controller is given back.
        if case .step(_, .controller) = state {
            stopAfterOps = true
            return
        }
        finish(complete: false, note: nil, a: &a)
    }

    /// Cmd-Q: no waiting. The report is written now with what is known of the restore.
    private mutating func finishForQuit(a: inout [Action]) {
        if state == .restoring {
            restoreRecord = DevControllerRestoreRecord(ok: false, readBack: "not read back",
                note: "The app was quit before the controller was confirmed back; it is put back the next time the controller is on.")
            completeFinish(complete: false, a: &a)
            return
        }
        finish(complete: false, note: "the app was quit during the run", a: &a, quit: true)
    }

    private mutating func onRestoreResult(_ r: DevControllerRestoreRecord, a: inout [Action]) {
        guard state == .restoring else { return }
        restoreRecord = r
        completeFinish(complete: finishComplete, a: &a)
    }

    private mutating func onRestoredEarly(_ why: String, _ r: DevControllerRestoreRecord, a: inout [Action]) {
        guard isRunning else { return }
        if state == .restoring {
            restoreRecord = r
            completeFinish(complete: finishComplete, a: &a)
            return
        }
        finish(complete: false, note: "The controller was given back early because \(why); the run ended there and is not resumed.",
               a: &a, restored: r)
    }

    // MARK: Pause, resume, back, skip

    private mutating func pause(reason: String?, a: inout [Action]) {
        guard prompt == nil, !isDialogueStep else { return }
        switch state {
        case .step(let idx, _):
            // Paused with a rewound entry's ops still out (their answer is dropped): the step is entered with the rewind again.
            if cur?.rewound == true, opsRecords[idx] == nil { rewindOnResume = true }
            closeOpen(.invalid("paused" + (reason.map { ": " + $0 } ?? "")), superseded: true, detail: reason ?? "Paused by the owner.")
            state = .paused(index: idx, resumeTo: .step(pos))
        case .switching, .betweenPasses:
            let idx = order.first ?? 0
            state = .paused(index: idx, resumeTo: .switching)
        default:
            return
        }
        phaseStartNs = clock
        pauseReason = reason
    }

    private mutating func resume(a: inout [Action]) {
        guard case .paused(_, let to) = state else { return }
        pauseReason = nil
        switch to {
        case .step(let p):
            let rewind = rewindOnResume
            rewindOnResume = false
            enterStep(at: p, rewind: rewind, a: &a)
        case .switching: beginSwitch(a: &a)
        }
    }

    /// Back is always there. During a step it goes to the previous step (a question, the power step and the start of a window)
    /// or redoes the step; the ops of the step it lands on are done again when it is entered, and what the ops answered the
    /// first time stays in the report as a superseded attempt. Consent already given stays given. Ops in flight are not
    /// recalled and Back is ignored until they have answered (pressing it again is cheap; waiting would leave a decision
    /// hanging behind the ops).
    ///
    /// A Back that lands on an earlier step after the controller was changed puts the controller back first and makes the
    /// earlier steps' changes again (`rewindPrefix`): the step then runs with the controller as it was the first time it was
    /// reached. Restarting the step ("Restart step") does not: its own ops are idempotent.
    private mutating func back(a: inout [Action]) {
        switch state {
        case .step(_, .controller):
            return
        case .step(_, let phase):
            let early = phase == .ready || phase == .ask || phase == .power
                || (phase == .window && (cur?.windowStartNs).map { clock >= $0 && clock - $0 < Timing.backRestartsWithin } ?? true)
            if phase == .power { endPowerSuspension(&a) }
            if early, let p = backTarget(before: pos) {
                closeOpen(.invalid("went back"), superseded: true, detail: "The owner went back.")
                supersedeLast(of: order[p])
                let rewind = rewindApplies(at: p)
                noteBackAfterChange(to: order[p], rewind: rewind)
                backPrefix = padTrialBackPrefix(from: pos, to: p) + keyMuteBackPrefix(from: pos, to: p) + keysBackPrefix(from: pos, to: p)
                forgetOps(from: p)
                enterStep(at: p, rewind: rewind, a: &a)
            } else {
                closeOpen(.invalid("restarted"), superseded: true, detail: "The owner restarted the step.")
                backPrefix = []
                forgetOps(from: pos)
                enterStep(at: pos, a: &a)
            }
        case .paused(_, .step(let at)):
            if let p = backTarget(before: at) {
                supersedeLast(of: order[p])
                let rewind = rewindApplies(at: p)
                noteBackAfterChange(to: order[p], rewind: rewind)
                backPrefix = padTrialBackPrefix(from: at, to: p) + keyMuteBackPrefix(from: at, to: p) + keysBackPrefix(from: at, to: p)
                forgetOps(from: p)
                rewindOnResume = rewind
                pos = p
                state = .paused(index: order[p], resumeTo: .step(p))
            }
        default:
            break
        }
    }

    /// The pad a trial has published when the step at position `p` begins, by the ops of the earlier steps (not skipped): the pad of the last
    /// `padTrial` that no `padTrialEnd` undid; nil when none. With `includingOwn`, the step at `p`'s own ops count too.
    private func padTrialPad(before p: Int, includingOwn: Bool = false) -> String? {
        guard let s = setup else { return nil }
        var pad: String?
        for q in 0..<min(includingOwn ? p + 1 : p, order.count) where s.steps[order[q]].skipReason == nil {
            for op in s.steps[order[q]].step.controller ?? [] {
                if op.op == "padTrial" { pad = op.pad } else if op.op == "padTrialEnd" { pad = nil }
            }
        }
        return pad
    }

    /// A Back from position `from` to `p` leaves the trial pad as the steps in between set it, which is not what the step it lands on expects: a Back
    /// past the step that published puts the earlier pad back first; a Back from the step that put it back (the last) publishes it again. A step
    /// that sets the pad by its own ops needs neither ("Back into it publishes again"; the engine does nothing when the pad is already as asked).
    private func padTrialBackPrefix(from: Int, to p: Int) -> [DevControllerOpSpec] {
        guard let s = setup, p < order.count else { return [] }
        let now = padTrialPad(before: from, includingOwn: true), entering = padTrialPad(before: p)
        guard now != entering else { return [] }
        if (s.steps[order[p]].step.controller ?? []).contains(where: { DevControllerOpSpec.padTrialOps.contains($0.op) }) { return [] }
        if let pad = entering { return [DevControllerOpSpec(op: "padTrial", pad: pad, pattern: PadTrialPattern.off.rawValue)] }
        return [DevControllerOpSpec(op: "padTrialEnd")]
    }

    /// What the key silence's probe has switched off when the step at position `p` begins, by the ops of the earlier steps (not skipped): the device and the
    /// G-keys of the last `keyMute` that no `keyMuteEnd` undid; nil when none. With `includingOwn`, the step at `p`'s own ops count too.
    private func keyMuteState(before p: Int, includingOwn: Bool = false) -> (device: String, controls: [String])? {
        guard let s = setup else { return nil }
        var state: (device: String, controls: [String])?
        for q in 0..<min(includingOwn ? p + 1 : p, order.count) where s.steps[order[q]].skipReason == nil {
            for op in s.steps[order[q]].step.controller ?? [] {
                if op.op == "keyMute" { state = (op.device ?? "", op.controls ?? []) } else if op.op == "keyMuteEnd" { state = nil }
            }
        }
        return state
    }

    /// A Back from position `from` to `p` leaves the keys as the steps in between set them (the same rule as `padTrialBackPrefix`): a Back past the step
    /// that switched them off puts them back first; a Back from the step that put them back switches them off again.
    private func keyMuteBackPrefix(from: Int, to p: Int) -> [DevControllerOpSpec] {
        guard let s = setup, p < order.count else { return [] }
        let now = keyMuteState(before: from, includingOwn: true), entering = keyMuteState(before: p)
        guard now?.device != entering?.device || now?.controls != entering?.controls else { return [] }
        if (s.steps[order[p]].step.controller ?? []).contains(where: { DevControllerOpSpec.keyMuteOps.contains($0.op) }) { return [] }
        if let e = entering { return [DevControllerOpSpec(op: "keyMute", controls: e.controls, device: e.device)] }
        return [DevControllerOpSpec(op: "keyMuteEnd", device: now?.device)]
    }

    /// K2d: where the Omega's keys are read from when the step at position `p` begins, by the `keysPath` ops of the earlier steps (not skipped); nil = nothing
    /// set yet, which is the shared default. With `includingOwn`, the step at `p`'s own ops count too.
    private func keysPathState(before p: Int, includingOwn: Bool = false) -> String {
        guard let s = setup else { return "shared" }
        var state = "shared"
        for q in 0..<min(includingOwn ? p + 1 : p, order.count) where s.steps[order[q]].skipReason == nil {
            for op in s.steps[order[q]].step.controller ?? [] where op.op == "keysPath" { state = op.path ?? state }
        }
        return state
    }

    /// Whether the keys driver is armed when the step at position `p` begins, by the arm and disarm ops of the earlier steps (not skipped).
    private func keysProbeArmedState(before p: Int, includingOwn: Bool = false) -> Bool {
        guard let s = setup else { return false }
        var armed = false
        for q in 0..<min(includingOwn ? p + 1 : p, order.count) where s.steps[order[q]].skipReason == nil {
            for op in s.steps[order[q]].step.controller ?? [] {
                if op.op == "keysProbeArm" { armed = true } else if op.op == "keysProbeDisarm" || op.op == "keysProbeTerminate" { armed = false }
            }
        }
        return armed
    }

    /// A Back from position `from` to `p` leaves the keys switch (and the driver's arm) as the steps in between set them, which is not what the step it
    /// lands on expects: a Back past the step that switched to the driver puts the switch back to shared first (and a Back from the step that put it back
    /// switches to the driver again, as the same rule does for the key silence); a Back past the arm disarms the driver, which also ends the lease's renewal.
    /// A step that sets either by its own ops needs no prefix.
    private func keysBackPrefix(from: Int, to p: Int) -> [DevControllerOpSpec] {
        guard let s = setup, p < order.count else { return [] }
        let own = s.steps[order[p]].step.controller ?? []
        var prefix: [DevControllerOpSpec] = []
        let nowPath = keysPathState(before: from, includingOwn: true), enteringPath = keysPathState(before: p)
        if nowPath != enteringPath, !own.contains(where: { $0.op == "keysPath" }) { prefix.append(DevControllerOpSpec(op: "keysPath", path: enteringPath)) }
        if keysProbeArmedState(before: from, includingOwn: true), !keysProbeArmedState(before: p), !own.contains(where: { $0.op == "keysProbeArm" }) {
            prefix.append(DevControllerOpSpec(op: "keysProbeDisarm"))
        }
        return prefix
    }

    /// The ops of the step at `p` and of every later step are done again when they are entered: the controller is no longer as
    /// their first run left it (the lit LED of the step before is another one now). Only a Resume keeps a step's ops as done.
    private mutating func forgetOps(from p: Int) {
        for q in p..<max(order.count, p) {
            opsRecords[order[q]] = nil
            opsRewound.remove(order[q])
        }
    }

    /// Whether a Back to position `p` has to put the controller back first: it was changed since the start or the last restore,
    /// and the step's own ops do not restore anyway (the restore step itself).
    private func rewindApplies(at p: Int) -> Bool {
        guard dirtySinceRestore, let s = setup, p < order.count else { return false }
        return !(s.steps[order[p]].step.controller ?? []).contains { $0.op == "restore" }
    }

    /// The ops that come before the own ops of the step at `p` after a rewinding Back: a restore, then the ops of every step
    /// that is not skipped from the last restore point (the step whose restore ran, else the first) up to the one before `p`,
    /// in order, without their restore ops.
    private func rewindPrefix(at p: Int) -> [DevControllerOpSpec]? {
        guard let s = setup, p <= order.count else { return nil }
        var ops = [DevControllerOpSpec(op: "restore")]
        for q in (restoredAtPos ?? 0)..<p {
            let rsx = s.steps[order[q]]
            guard rsx.skipReason == nil else { continue }
            ops += (rsx.step.controller ?? []).filter { $0.op != "restore" && !$0.isEngineOp }
        }
        return ops
    }

    /// Going back after the controller was changed puts it back and makes the earlier changes again. The report says so, once
    /// per Back.
    private mutating func noteBackAfterChange(to idx: Int, rewind: Bool) {
        guard rewind, let s = setup, s.steps.indices.contains(idx) else { return }
        notes.append("The owner went back to step \(s.steps[idx].step.id) after the controller had been changed; the controller was put back and the earlier steps' changes were made again before \(s.steps[idx].step.id) ran.")
    }

    private mutating func skip(a: inout [Action]) {
        func skipped(_ idx: Int) -> DevAttempt {
            var att = DevAttempt()
            att.startedNs = clock
            att.verdict = .skipped("by user")
            att.metrics.detail = "Skipped by the owner."
            return att
        }
        switch state {
        case .step(_, .controller):
            // The ops are already on their way: they are not recalled, and the step is not skipped.
            return
        case .step(_, .ask) where rs?.step.isConsentAsk == true:
            // Skip on the consent question is "no": the run ends with nothing written.
            finish(complete: false, note: consentEndNote("The owner skipped the consent question"), a: &a)
        case .step(let idx, let phase):
            if phase == .power { endPowerSuspension(&a) }
            let records = cur?.controllerRecords ?? []
            // A window that was already open is kept, superseded, as what the owner walked away from.
            closeOpen(.invalid("skipped"), superseded: true, detail: "Skipped by the owner.")
            var att = skipped(idx)
            if !records.isEmpty { att.controller = records }
            append(att, to: idx)
            cur = nil
            enterStep(at: pos + 1, a: &a)
        case .paused(let idx, .step(let at)):
            rewindOnResume = false
            append(skipped(idx), to: idx)
            var p = at + 1
            while p < order.count, setup!.steps[order[p]].skipReason != nil {
                var att = DevAttempt(); att.verdict = .skipped(setup!.steps[order[p]].skipReason!)
                append(att, to: order[p])
                p += 1
            }
            if p >= order.count {
                passFinished(a: &a)
            } else {
                pos = p
                state = .paused(index: order[p], resumeTo: .step(p))
            }
        default:
            break
        }
    }

    // MARK: Finish

    /// The single exit of a run: stop capture, close the open attempt as "stopped", write the report once, put the path
    /// back, say done.
    ///
    /// A run that handed ops to the controller gives it back first: `restoreController` goes out and the report waits for
    /// `restoreResult` (or `Timing.restoreDeadline`). `restored` is a restore that already happened (the guard's own, with
    /// the reason it gave); `quit` writes at once, with the restore not confirmed (Cmd-Q cannot wait).
    private mutating func finish(complete: Bool, note: String?, a: inout [Action],
                                 restored: DevControllerRestoreRecord? = nil, quit: Bool = false) {
        guard isRunning else { return }
        closeOpen(.invalid("stopped"), superseded: false, detail: "The run was stopped during this step.")
        if let note { notes.append(note) }
        // Stopped at the question of a Driver pass the driver cannot take: that pass stood down, the earlier one counts.
        if let why = promptStandDownWhy, case .runAnyway? = prompt {
            let words = "Driver pass not run: this driver version cannot take this mapping (\(why)). The App pass is the result of this run."
            standDownPass = pass
            standDownNote = words
            notes.append(words)
        }
        promptStandDownWhy = nil
        endPowerSuspension(&a)
        if usesController {
            if let restored {
                restoreRecord = restored
            } else if !opsEmitted {
                restoreRecord = .nothingChanged
            } else if quit {
                restoreRecord = controllerTouched
                    ? DevControllerRestoreRecord(ok: false, readBack: "not read back",
                        note: "The app was quit before the controller was confirmed back; it is put back the next time the controller is on.")
                    : .nothingChanged
            } else {
                state = .restoring
                phaseStartNs = clock
                restoreStartNs = clock
                finishComplete = complete
                prompt = nil
                pauseReason = nil
                a.append(.setCapture(false))
                a.append(.clearPrompt)
                a.append(.restoreController)
                refreshOutputs(&a)
                return
            }
        }
        completeFinish(complete: complete, a: &a)
    }

    /// The end of every run: the report (after the restore, for a run that changed the controller), the path, done.
    private mutating func completeFinish(complete: Bool, a: inout [Action]) {
        if usesController, let r = restoreRecord, !r.ok {
            notes.append("The controller could not be confirmed back: \(r.note.isEmpty ? r.readBack : r.note)")
        }
        notes.removeAll { $0.hasPrefix(Self.leftoverProfilePrefix) }
        if let note = leftoverProfileNote { notes.append(note) }
        let hasAttempt = results.indices.contains(pass) && results[pass].contains { $0 != nil }
        state = .finished
        phaseStartNs = clock
        prompt = nil
        pauseReason = nil
        a.append(.setCapture(false))
        a.append(.clearPrompt)
        refreshOutputs(&a)
        if hasAttempt || complete {
            a.append(.writeReport(buildReport(complete: complete), complete: complete))
        }
        if setup?.target != .inApp { a.append(.restorePath) }
        a.append(.done)
    }

    private static let leftoverProfilePrefix = "The controller is on "

    /// What the owner has to do when the run ends with the controller on another profile than it began on (a stopped run, a
    /// failed one, Cmd-Q): "The controller is on Green now; it began on Red. Press Profile until it is Red again." Nil when the run
    /// did not know its start slot, has no later reading, or the last reading is the start slot. The slot names are the lights
    /// description's ("Red"), the button's word the one a `profileBack` step carries.
    var leftoverProfileNote: String? {
        guard let s = setup, let start = profileStart, let now = profileNow, now != start else { return nil }
        func name(_ slot: Int) -> String { s.profileSlotNames.indices.contains(slot) ? s.profileSlotNames[slot] : "slot \(slot)" }
        let button = s.steps.lazy.compactMap(\.profileLabel).first ?? "Profile"
        return "\(Self.leftoverProfilePrefix)\(name(now)) now; it began on \(name(start)). Press \(button) until it is \(name(start)) again."
    }

    private func buildReport(complete: Bool) -> DevRunReport {
        guard let s = setup else { return DevRunReport() }
        var r = DevRunReport()
        let started = rerunStart ?? s.startedAt
        r.startedAt = DevRunReport.iso(started)
        r.t0Ns = s.t0Ns
        r.complete = complete
        r.requestedPath = target.pathName
        r.effectivePath = armedBaseline.map(DevTarget.pathName(forArmed:)) ?? observedPathName()
        if isListening {
            // Nothing drives anything in a listening run: both paths are "none", and the header says what was read.
            r.requestedPath = Self.noPath
            r.effectivePath = Self.noPath
        }
        r.pathEvents = pathEvents
        r.header = s.header
        if s.template.hasControllerOps {
            let restore = restoreRecord ?? .nothingChanged
            r.header.restore = restore
            r.header.controllerChanged = controllerTouched && !restore.ok
        }
        r.header.readerMatched = matched
        if isListening {
            let blocks = usbDeviceBlocks(s)
            r.header.usbDevice = blocks.first
            r.header.otherUsbDevices = blocks.count > 1 ? Array(blocks.dropFirst()) : nil
            r.header.audioDevices = watchesAudio && !audioDevices.isEmpty ? audioDevices : nil
        }
        r.steps = results.indices.contains(pass) ? results[pass].compactMap { $0 } : []
        r.notes = notes
        return r
    }

    /// Wall-clock start of a re-run, derived from the monotonic clock so the core needs no calendar.
    private var rerunStartedAt: Date?
    private var rerunStart: Date? { isRerun ? rerunStartedAt : nil }

    // MARK: Re-run

    private mutating func rerunFailed(pass p: Int?, a: inout [Action]) {
        guard !rerunBlocked else { return }
        let p = p ?? shownPass
        guard results.indices.contains(p) else { return }
        let idx = results[p].enumerated().compactMap { (i, r) -> Int? in
            guard setup?.steps[i].skipReason == nil, let v = Self.latestVerdict(r) else { return nil }
            switch v {
            case .fail, .inconclusive, .invalid: return i
            case .pass, .skipped, .recorded: return nil
            }
        }
        rerun(idx, pass: p, a: &a)
    }

    /// The steps of a finished pass that a stopped run did not finish: the one it stopped in and every one with no result yet,
    /// in order. Empty for a run that ended normally, and for a template that changes the controller (no re-run there).
    func unfinishedSteps(pass p: Int? = nil) -> [Int] {
        guard state == .finished, let s = setup, !rerunBlocked else { return [] }
        let p = p ?? shownPass
        guard results.indices.contains(p) else { return [] }
        return s.steps.indices.filter { i in
            guard s.steps[i].skipReason == nil else { return false }
            switch Self.latestVerdict(results[p][i]) {
            case nil: return true
            case .invalid(let why)?: return why == "stopped"
            default: return false
            }
        }
    }

    private mutating func rerun(_ indices: [Int], pass p: Int?, note: String? = nil, a: inout [Action]) {
        guard state == .finished, let s = setup, !indices.isEmpty, !rerunBlocked else { return }
        let p = p ?? shownPass
        let valid = indices.filter { s.steps.indices.contains($0) && s.steps[$0].skipReason == nil }
        guard results.indices.contains(p), !valid.isEmpty else { return }
        pass = p
        isRerun = true
        if isListening {
            // The tap is opened again for the re-run and says what it finds; what the run learned about noise stays.
            listen.resetStreams()
            listenReportsAtLastLive = listen.totalReports
        }
        order = valid
        pos = 0
        cur = nil
        resetPassFlags()
        pathEvents = []
        handOverValue = nil
        notes.append(note ?? "Re-run of \(valid.map { s.steps[$0].step.id }.joined(separator: ", ")) merged into the earlier results of this pass.")
        rerunStartedAt = s.startedAt.addingTimeInterval(clock >= s.nowNs ? Double(clock - s.nowNs) / 1e9 : 0)
        lastHighlights = nil
        lastInstruction = nil
        state = .snapshot
        phaseStartNs = clock
        a.append(.setCapture(true))
        if target != .inApp { a.append(.takeSnapshot) }
        recordPathEvent()
        beginSwitch(a: &a)
    }

    // MARK: Outputs

    private func highlightMap() -> [String: DevHighlight] {
        guard let s = setup, results.indices.contains(pass) else { return [:] }
        switch state {
        case .switching, .betweenPasses, .snapshot, .idle: return [:]
        default: break
        }
        var map: [String: DevHighlight] = [:]
        for (i, st) in s.steps.enumerated() {
            guard let v = Self.latestVerdict(results[pass][i]) else { continue }
            let h: DevHighlight
            switch v {
            case .pass: h = .passed
            case .fail: h = .failed
            case .skipped: h = .skipped
            case .inconclusive, .invalid: h = .inconclusive
            case .recorded: h = Self.noPressRecorded(results[pass][i], kind: st.step.devKind) ? .inconclusive : .recorded
            }
            // A listening step names the controls it asks for in `shows`; they keep the step's colour like any control does.
            for cid in st.step.controls + (st.step.shows ?? []) { map[cid] = h }
        }
        var idx: Int?
        switch state {
        case .step(let i, _), .paused(let i, _): idx = i
        default: break
        }
        if let i = idx, s.steps.indices.contains(i) {
            let r = s.steps[i]
            if r.step.devKind == .rest {
                for cid in s.allControlIDs where map[cid] == nil { map[cid] = .restOutline }
            }
            for cid in r.linked where !r.wanted.contains(cid) { map[cid] = .linked }
            for cid in r.wanted { map[cid] = .wanted }
        }
        return map
    }

    private func instruction(now: UInt64) -> (title: String, detail: String, total: UInt64?, ringStart: UInt64?) {
        let name = target.displayName
        switch state {
        case .idle, .snapshot:
            return ("", "", nil, nil)
        case .switching(let started, let expected), .betweenPasses(_, let started, let expected):
            if let p = prompt {
                switch p {
                case .runAnyway(let text): return ("Could not confirm the \(name) path", text, nil, nil)
                case .rearmLatched(let why): return ("The driver path is stopped", "\(why). Re-arm it for this run?", nil, nil)
                }
            }
            let secs = now >= started ? Int((now - started) / 1_000_000_000) : 0
            var detail = "Engine armed: \(liveStatus?.armed ?? "unknown"); waiting for \(expected) (\(secs) s of 10). Keep the controller awake."
            if case .betweenPasses = state { detail = "Hands off. " + detail }
            return ("Switching to \(name)…", detail, Timing.confirmTimeout, started)
        case .step(_, let phase):
            guard let r = rs, let c = cur else { return ("", "", nil, nil) }
            switch phase {
            case .ready:
                // The instruction is on screen from the start of the step, so it can be read before anything counts.
                if let go = c.goNs {
                    // A press step that moves on by itself with no press shows that time as the ring, and says so (owner,
                    // 2026-11-30: "time is not working": the words said "take your time" while 10 s ran unseen).
                    if r.step.devKind == .record || r.step.devKind == .listen, let wait = r.step.expect?.noPressSeconds {
                        let secs = min(max(wait, 1), DevTemplate.maxSeconds)
                        let text = "Your turn: do it now. If nothing is pressed, this step moves on by itself when the ring runs out "
                            + "(\(Int(secs)) s). " + r.step.detail
                        return (r.step.title, text, UInt64(secs * 1e9), go)
                    }
                    let goText = r.step.devKind == .rest ? "" : "Your turn. Take your time: the clock starts on your first press. "
                    return (r.step.title, goText + r.step.detail, nil, nil)
                }
                let gate = readyGate(now: now)
                return (r.step.title, "Read this first. " + gate.why, nil, nil)
            case .window:
                let total = c.windowStartNs.flatMap { ws in c.windowEndNs.map { $0 >= ws ? $0 - ws : 0 } } ?? UInt64(r.step.windowSeconds * 1e9)
                if r.step.devKind == .held { return (r.step.title, holdingText(c, r, now: now), total, c.windowStartNs) }
                return (r.step.title, r.step.detail, total, c.windowStartNs)
            case .release:
                let nominal = UInt64(r.step.effectiveReleaseSeconds * 1e9)
                let overdue = c.windowEndNs.map { now >= $0 + nominal } ?? false
                return ("Let go now", overdue ? "Waiting for the control to come back to rest." : "Release it and keep your hands off.",
                        nominal + Timing.releaseGrace, c.windowEndNs)
            case .judging:
                return ("Checking…", "", nil, nil)
            case .controller:
                // An ask of the engine alone says what it is doing (the keys test needs the owner to look), not "the controller".
                if let words = Self.engineWorking(c.ops) { return (words.title, words.detail, nil, nil) }
                return ("Talking to the controller…", "", nil, nil)
            case .ask:
                if c.typingStartNs != nil {
                    return (r.step.title, "Type what you saw and press Return. The step waits while you type.", nil, nil)
                }
                let total = r.step.askSeconds.map { UInt64($0 * 1e9) }
                return (r.step.title, r.step.detail, total, total == nil ? nil : c.askStartNs)
            case .power:
                let total = UInt64(r.step.effectiveSeconds * 1e9)
                let title = r.step.title.isEmpty ? "Switch the controller off, then on" : r.step.title
                let detail = r.step.detail.isEmpty
                    ? "Switch it off, wait a moment, then switch it on again. The run goes on when it is back." : r.step.detail
                return (title, detail, total, c.powerStartNs)
            }
        case .paused:
            return ("Paused", pauseReason ?? "Press Resume to carry on.", nil, nil)
        case .restoring:
            return ("Putting the controller back…", "Keep it switched on until this is done.", nil, nil)
        case .finished:
            return lastFinishedText
        }
    }

    /// What the screen says while a step's ops are asks of the engine only: the keys test is the one the owner has to be ready for.
    static func engineWorking(_ ops: [DevControllerOpSpec]) -> (title: String, detail: String)? {
        guard !ops.isEmpty, ops.allSatisfy(\.isEngineOp) else { return nil }
        if ops.contains(where: { $0.op == "postTestWheel" }) {
            return ("Go to the place now: GDHub turns the wheel in 5 seconds",
                    "Click into the page you opened, then leave the keyboard and the mouse alone. GDHub turns the wheel 5 steps up. "
                        + "It sends nothing while its own window is in front. The question comes when it is done.")
        }
        if ops.contains(where: { $0.op == "postTestKeys" }) {
            return ("Go to the place now: GDHub types three keys in 5 seconds",
                    "Click into the place you opened, then leave the keyboard and the mouse alone. GDHub types the key left of 1, a space and the key "
                        + "next to the left Shift. It sends nothing while its own window is in front. The question comes when it is done.")
        }
        if ops.contains(where: { $0.op == "postTestInput" }) {
            return ("Go to the place now: GDHub types, moves the pointer and right-clicks in 5 seconds",
                    "Click into the place you opened, then leave the keyboard and the mouse alone. GDHub types gdhub, moves the pointer in a square and "
                        + "right-clicks. It sends nothing while its own window is in front. The question comes when it is done.")
        }
        if ops.contains(where: { $0.op == "padTrial" }) {
            return ("Setting the PlayStation pad…", "GDHub publishes the pad for this run only, nothing is saved, and your own pad comes back at the end.")
        }
        if ops.contains(where: { $0.op == "padTrialEnd" }) {
            return ("Putting your own pad back…", "")
        }
        if ops.contains(where: \.isKeysProbeOp) {
            return ("Asking GDHub's keys driver…", "GDHub reads or sets what the receiver-keys part of its driver counts. It sends nothing to the controller.")
        }
        if ops.contains(where: { $0.op == "testSet" }) {
            return ("Putting the test profiles in…", "Your own profiles are kept aside and come back at the end of the run.")
        }
        return ("Putting your profiles back…", "")
    }

    /// The line under a held step's title: which hand-over is on, and "Keep holding…" for the last 2 s.
    private func holdingText(_ c: Cur, _ r: DevResolvedStep, now: UInt64) -> String {
        if let we = c.windowEndNs, now + Timing.holdingTail >= we { return "Keep holding…" }
        guard let last = c.handOvers.last else { return "Keep holding…" }
        let who: String
        switch last.value {
        case "driver": who = "Driver"
        case "engine": who = "App"
        case "shadow": who = "App, driver alongside"
        default: who = last.value
        }
        return "Keep holding RT still, nothing else to do — switch \(c.handOvers.count) of \(c.schedule.count), now driven by \(who)"
    }

    private var lastFinishedText: (title: String, detail: String, total: UInt64?, ringStart: UInt64?) {
        var pass_ = 0, fail = 0, other = 0, recorded = 0
        if results.indices.contains(finishedPass) {
            for r in results[finishedPass] {
                guard let v = Self.latestVerdict(r) else { continue }
                switch v {
                case .pass: pass_ += 1
                case .fail: fail += 1
                case .recorded: recorded += 1
                default: other += 1
                }
            }
        }
        let title = finishedComplete ? "Run complete" : "Run stopped"
        var text = "\(pass_) passed, \(fail) failed, \(other) skipped or unclear."
        if recorded > 0 { text += " \(recorded) recorded." }
        return (title, text, nil, nil)
    }

    /// The pass the finished summary counts: the one before a Driver pass that stood down, else the one that was running.
    private var finishedPass: Int { standDownPass.map { max($0 - 1, 0) } ?? pass }

    private var finishedComplete: Bool {
        guard let s = setup, results.indices.contains(finishedPass) else { return false }
        return !s.steps.indices.contains { Self.latestVerdict(results[finishedPass][$0]) == nil }
    }

    private mutating func refreshOutputs(_ a: inout [Action]) {
        guard setup != nil else { return }
        let h = highlightMap()
        if h != lastHighlights {
            lastHighlights = h
            a.append(.setHighlights(h))
        }
        guard state != .idle, state != .snapshot else { return }
        let i = instruction(now: clock)
        let key = InstructionKey(title: i.title, detail: i.detail, total: i.total, ringStart: i.ringStart)
        if key != lastInstruction {
            lastInstruction = key
            let elapsed = i.ringStart.map { clock >= $0 ? clock - $0 : 0 }
            a.append(.setInstruction(title: i.title, detail: i.detail, ringTotalNs: i.total, ringElapsedNs: elapsed))
        }
    }

    private mutating func emitLive(now: UInt64, a: inout [Action]) {
        guard now >= lastLiveNs, now - lastLiveNs >= Timing.liveEvery else { return }
        let dt = Double(now - lastLiveNs) / 1e9
        var st = DevLiveStats()
        st.target = target.pathName
        st.armed = liveStatus?.armed
        st.framesPerSecond = Double(framesTotal - framesAtLastLive) / dt
        lastLiveNs = now
        framesAtLastLive = framesTotal
        if let c = cur, let ws = c.windowStartNs {
            let end = c.releaseEndNs ?? .max
            st.framesInWindow = c.frameTimes.filter { $0 >= ws && $0 <= end }.count
            st.padReports = c.padReportsInWindow
            st.padChanged = c.padChanged
            st.expectedChanges = c.refChanges.count
        }
        if let s = liveStatus, s.armed == "shadow" || s.parityChecked {
            st.parityOkBucket = s.parityOkBucket
            st.parityMismatches = s.parityMismatches
        }
        st.matched = matched
        if isListening {
            st.target = Self.noPath
            st.listen = liveListen(dt: dt)
            listenReportsAtLastLive = listen.totalReports
        }
        a.append(.setLiveStrip(st))
    }
}
