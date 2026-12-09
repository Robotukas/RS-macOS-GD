import Foundation

/// Where a template in the picker comes from.
enum DevTemplateSource: String, Equatable {
    /// Bundled with the app (`dev-script-<id>.json`), read-only, always the version this build shipped.
    case builtIn
    /// A file in `~/Library/Application Support/GDHub/dev-scripts/`.
    case local
    /// A local file whose id is a built-in's: it wins.
    case localOverride

    var tag: String {
        switch self {
        case .builtIn: return "built-in"
        case .local: return "local"
        case .localOverride: return "local override"
        }
    }
}

/// One line of the template picker. A file that does not decode or does not validate is still an entry, with its
/// problems, so the hint can say what is wrong instead of the template silently missing.
struct DevTemplateEntry: Equatable, Identifiable {
    var id: String
    var template: DevTemplate?
    var source: DevTemplateSource
    var url: URL
    var errors: [String] = []
    var warnings: [String] = []

    var problems: [String] { errors + warnings }
    /// Start is disabled while any error stands.
    var isRunnable: Bool { template != nil && errors.isEmpty }
    var title: String { template.map { $0.title.isEmpty ? $0.id : $0.title } ?? url.deletingPathExtension().lastPathComponent }
}

enum DevTemplates {
    static let filePrefix = "dev-script-"
    /// The picker order of the built-ins; anything else follows in id order, local files last.
    static let builtInOrder = ["full", "sticks", "gkeys", "paddles-sax-echo", "remap-g1-as-y", "remap-swap-a-b",
                               "gkeys-volume", "t7-rt-hold-toggle", "t8-latency", "echo-survey", "remap-paddles", "remap-triggers",
                               "hw-read", "hw-lights", "hw-software-mode", "hw-profile-to-app", "hw-gkeys-to-app", "hw-after-power-off",
                               "hw-light-rewrite", "hw-every-control", "hold-check",
                               "profiles-switch", "profiles-front-app", "keys-mouse-reach"]

    /// The picker order of each other controller's built-ins (by device id); anything else follows in id order, local files last.
    /// Each listed controller's own rows (O1e), from the generator. "any" (Every controller) has an order of its own, empty for now.
    static let otherBuiltInOrders: [String: [String]] = DevBuiltins.listedRowOrders.merging([DevTemplate.anyDevice: DevBuiltins.everyControllerRowIDs]) { a, _ in a }

    /// The built-in order of `device`'s list: the Envision's `builtInOrder` (24 rows, unchanged), another controller's own table, or
    /// `DevTemplate.anyDevice`'s for "Every controller".
    static func builtInOrder(for device: String) -> [String] {
        device == DeviceRegistry.envisionID ? builtInOrder : otherBuiltInOrders[device] ?? []
    }

    /// The controllers whose input GDHub can decode (a non-listening template may run on them). Only the Envision today.
    static let decodableDevices: Set<String> = [DeviceRegistry.envisionID]

    /// `~/Library/Application Support/GDHub/dev-scripts/` (or under `GDHUB_SUPPORT_DIR`).
    static var folderURL: URL { MappingStore.defaultURL(fileName: "dev-scripts") }

    /// The picker list of one controller: its own built-ins in its own order, then the built-ins of "Every controller", then the local
    /// files whose `device` is this controller (no `device` = the Envision Pro) or "any". Each is validated against the Envision's
    /// `layout`, `hardware` and `lights` (the only controller GDHub can decode), a listening template against no layout. A local file
    /// with a built-in's id and the same device replaces it. A file that does not decode belongs to no controller, so only the
    /// Envision's list shows it. Nothing is copied anywhere, so a fix shipped in the app reaches every Mac.
    static func load(device: String = DeviceRegistry.envisionID, bundle: Bundle = .module, folder: URL? = nil, layout: ControlLayout?,
                     hardware: HardwareDescription = .bundled, lights: LightsDescription = .bundled) -> [DevTemplateEntry] {
        // "Every controller" rows decode the controller's input, so a controller GDHub cannot decode yet (a listed one) does not see them:
        // hidden, not greyed. They appear on it when it joins `decodableDevices`.
        let decodes = decodableDevices.contains(device)
        func belongs(_ e: DevTemplateEntry) -> Bool {
            guard let t = e.template else { return device == DeviceRegistry.envisionID }
            if t.isForEveryController { return decodes }
            return t.deviceID == device
        }
        var entries: [DevTemplateEntry] = []

        let bundled = (bundle.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(filePrefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for url in bundled {
            let e = entry(from: url, source: .builtIn, layout: layout, hardware: hardware, lights: lights)
            if belongs(e) { entries.append(e) }
        }

        let dir = folder ?? folderURL
        let local = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for url in local {
            var e = entry(from: url, source: .local, layout: layout, hardware: hardware, lights: lights)
            guard belongs(e) else { continue }
            if let t = e.template {
                if let at = entries.firstIndex(where: { $0.template?.id == t.id && $0.template?.deviceID == t.deviceID && $0.source == .builtIn }) {
                    e.source = .localOverride
                    entries[at] = e
                    continue
                }
                if entries.contains(where: { $0.template?.id == t.id }) {
                    e.errors.append("\(url.lastPathComponent): another local file already uses the id \"\(t.id)\"")
                }
            }
            entries.append(e)
        }

        // Own rows, then "Every controller", then local files; inside each, the built-in order of its device.
        func rank(_ e: DevTemplateEntry) -> (Int, Int, String) {
            let group = e.template?.isForEveryController == true ? 1 : e.source == .local ? 2 : 0
            let order = builtInOrder(for: group == 1 ? DevTemplate.anyDevice : device)
            let builtinSlot = e.template.flatMap { order.firstIndex(of: $0.id) }
            return (group, builtinSlot ?? order.count, e.id)
        }
        return entries.sorted { rank($0) < rank($1) }
    }

    /// Reads and validates one file.
    static func entry(from url: URL, source: DevTemplateSource, layout: ControlLayout?,
                      hardware: HardwareDescription = .bundled, lights: LightsDescription = .bundled) -> DevTemplateEntry {
        let fallbackID = url.deletingPathExtension().lastPathComponent
        var e = DevTemplateEntry(id: fallbackID, template: nil, source: source, url: url)
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            e.errors = ["\(url.lastPathComponent): cannot read the file (\(error.localizedDescription))"]
            return e
        }
        do {
            let t = try DevTemplate.decode(data)
            e.template = t
            if !t.id.isEmpty { e.id = t.id }
            // A listening template names controls in words: no layout, and no hardware or lights of the Envision's to check against.
            let v = t.isListening ? t.validation(layout: nil, hardware: .empty, lights: .empty)
                                  : t.validation(layout: layout, hardware: hardware, lights: lights)
            e.errors = v.errors
            e.warnings = v.warnings
        } catch {
            e.errors = ["\(url.lastPathComponent): \(describe(error))"]
        }
        return e
    }

    private static func describe(_ error: Error) -> String {
        if let e = error as? DevSchemaError { return e.description }
        if let e = error as? DecodingError {
            switch e {
            case .dataCorrupted(let c): return "not a readable template (\(c.debugDescription))"
            case .typeMismatch(_, let c), .valueNotFound(_, let c), .keyNotFound(_, let c):
                let path = c.codingPath.map(\.stringValue).joined(separator: ".")
                return "not a readable template (\(path.isEmpty ? "top level" : path): \(c.debugDescription))"
            @unknown default: return "not a readable template"
            }
        }
        return error.localizedDescription
    }
}

/// The templates that are generated from the layout, so they cannot drift from it. The bundled
/// `dev-script-<id>.json` files are these, written out; a unit test fails when the two differ.
enum DevBuiltins {
    static func fileName(for template: DevTemplate) -> String { "\(DevTemplates.filePrefix)\(template.id).json" }

    /// `lights` says which button steps the controller's profile (the Full check puts it last and has the owner press it until
    /// the light is back); a device without a profile in its description has no such button.
    /// The generated built-ins of one controller (`DevTemplate.anyDevice` for "Every controller"): the Envision's, and the listening rows of
    /// a listed controller (`listedTemplates`); the next controller's rows are generated there when they exist (or stay bundled files
    /// only, which `DevTemplates.load` reads as well).
    static func generate(device: String, layout: ControlLayout, lights: LightsDescription = .bundled) -> [DevTemplate] {
        if let listed = listedTemplates(device: device) { return listed }
        if device == DevTemplate.anyDevice { return everyControllerTemplates() }
        return device == DeviceRegistry.envisionID ? generate(layout: layout, lights: lights) : []
    }

    static func generate(layout: ControlLayout, lights: LightsDescription = .bundled) -> [DevTemplate] {
        let ordered = layout.controlsByOrder
        let profileID = lights.profile?.button
        let full = DevTemplate(
            id: "full", version: 2, title: "Full check",
            notes: "Every control: both sticks first, then a hands-off check, then the rest in layout order (triggers, every button "
                + "including the D-pad, the paddles, the SAX buttons, G1-G5, Profile and Start). About three minutes. Run it on the "
                + "Engine path first and on Driver LIVE after that, then compare the two reports. The sticks come before the "
                + "hands-off check because the pad posts nothing while idle and does not answer GetReport: its state is known only "
                + "after it has moved once, and a stick step ends at centre. Profile comes last: each press switches the "
                + "controller's onboard profile, which changes what the paddles and SAX keys echo (seen 2026-11-09); its step has "
                + "you press it until the light is the colour it was when the run began.",
            steps: ordered.filter { $0.kind == .stick }.map(step(for:)) + [restStep()]
                + ordered.filter { $0.kind != .stick && $0.id != profileID }.map(step(for:))
                + ordered.filter { $0.id == profileID }.map(profileStep(for:)))
        let sticks = DevTemplate(
            id: "sticks", title: "Sticks check",
            notes: "Both sticks, then a hands-off check (after the sticks, so the pad's state is known). Use it after changing "
                + "anything in the stick path (dead band, scaling).",
            steps: ordered.filter { $0.kind == .stick }.map(step(for:)) + [restStep()])
        let gkeyIDs = ["g1", "g2", "g3", "g4", "g5", "profile", "start"]
        let gkeys = DevTemplate(
            id: "gkeys", title: "G keys, Profile and Start",
            notes: "G1-G5 and Profile are not forwarded to the pad unless a mapping routes them, so the pad must stay quiet; "
                + "Start arrives as the Guide button (report 0x02). Use it after touching key mappings.",
            steps: gkeyIDs.compactMap { layout.control(id: $0) }.map(step(for:)))
        let echoIDs = ["paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right"]
        var echo = DevTemplate(
            id: "paddles-sax-echo", title: "Paddles and SAX echo (App, then Driver)",
            notes: "The four paddles and the two SAX keys, without touching Profile, run on the App path and then on Driver LIVE "
                + "back to back. Each press must bring exactly one pad item, whichever button the controller's current profile "
                + "gives (the result names it), and the same item on both paths: compare the two reports with "
                + "scripts/tools/dev-run-compare.py, which names the item per key and fails on a difference. The factory D-pad and "
                + "A / B echoes are not assumed any more, so a changed profile does not fail a step; a key for which the "
                + "controller sends no button reads \"cannot judge\". If the two passes differ, the driver's translation is at "
                + "fault, not the profile. Do not press Profile.",
            steps: echoIDs.compactMap { layout.control(id: $0) }.map(step(for:)))
        echo.paths = ["engine", "driver"]
        return [full, sticks, gkeys, echo, remapG1AsY(), remapSwapAB(), gkeysVolume(), t7RTHoldToggle(), t8Latency(layout: layout),
                echoSurvey(layout: layout), remapPaddles(layout: layout), remapTriggers()]
            + controllerTests(layout: layout, lights: lights)
            + profileTests(layout: layout)
    }

    // MARK: Echo survey

    /// Picker row 10: what the controller adds next to each paddle and SAX key (remap step 2, survey S2). Steps of kind
    /// `record`: nothing is judged, the receiver's reports are stored in the run file and `scripts/tools/echo-survey.py`
    /// reads them. No `requires`: it runs on any mapping, because a record step opens by the fixed table of extra bits.
    static func echoSurvey(layout: ControlLayout) -> DevTemplate {
        func name(_ id: String) -> String { layout.control(id: id)?.label ?? id }
        func record(_ id: String, _ controls: [String], _ title: String, _ detail: String, rises: Int, seconds: Double) -> DevStep {
            var step = DevStep(id: id, kind: .record, controls: controls, title: title, detail: detail, seconds: seconds)
            var e = DevExpect()
            e.rises = rises
            step.expect = e
            return step
        }
        let keys = ["paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right"]
        let ending = " Then let go of everything and keep your hands off until the screen moves on."
        var steps: [DevStep] = []

        // Each key alone.
        for id in keys {
            steps.append(record("alone-\(id)", [id], "Press \(name(id)) ten times",
                                "Press it, let go completely, wait a moment, and again, ten times in all, about one a second. Touch nothing else." + ending,
                                rises: 10, seconds: 30))
        }
        // One real D-pad direction held, one key pressed once: the same, the next and the opposite direction.
        for id in ["paddle_inner_left", "paddle_outer_right", "paddle_inner_right", "paddle_outer_left"] {
            steps.append(record("up-held-\(id)", ["dpad_up", id], "Hold D-pad up, press \(name(id)) once",
                                "Press and hold D-pad up. While you hold it, press \(name(id)) once and let go of it. Then let go of D-pad up.",
                                rises: 2, seconds: 15))
        }
        // A key held, something else pressed twice.
        func held(_ id: String, _ heldID: String, _ pressedID: String, _ what: String, rises: Int = 3) {
            steps.append(record(id, [heldID, pressedID], "Hold \(name(heldID)), press \(name(pressedID)) twice",
                                "Press and hold \(name(heldID)). While you hold it, press \(name(pressedID)) twice, letting go in between, \(what) Then let go of \(name(heldID)).",
                                rises: rises, seconds: 15))
        }
        held("outer-right-dpad-up", "paddle_outer_right", "dpad_up", "to see which of the two the controller shows.")
        held("outer-right-dpad-left", "paddle_outer_right", "dpad_left", "to see which of the two the controller shows.")
        held("outer-right-outer-left", "paddle_outer_right", "paddle_outer_left", "to see how two keys behave together.")
        held("outer-right-inner-right", "paddle_outer_right", "paddle_inner_right", "to see how two keys behave together.")
        held("a-held-sax-left", "a", "sax_left", "to see how the controller's A and SAX left behave together.")
        held("sax-left-held-a", "sax_left", "a", "to see how SAX left and the controller's A behave together.")
        // Two keys together.
        func together(_ id: String, _ a: String, _ b: String) {
            steps.append(record(id, [a, b], "Press \(name(a)) and \(name(b)) together, twice",
                                "Press both at the same moment, let go of both, wait a moment, and again. Twice in all.",
                                rises: 4, seconds: 15))
        }
        together("together-outer", "paddle_outer_left", "paddle_outer_right")
        together("together-inner", "paddle_inner_left", "paddle_inner_right")
        together("together-sax", "sax_left", "sax_right")
        // Profile blocks: another profile may add something else, and Profile during a hold is the odd case.
        for block in 1...3 {
            steps.append(record("profile-block-\(block)", ["paddle_outer_right", "profile"],
                                "Hold \(name("paddle_outer_right")), press Profile once",
                                "Press and hold \(name("paddle_outer_right")). While you hold it, press Profile once. Let go of Profile, then let go of the paddle. Then look at the light colour on the controller and make a note of it (block \(block) of 3).",
                                rises: 2, seconds: 20))
            for id in keys {
                steps.append(record("profile-\(block)-\(id)", [id], "Press \(name(id)) three times (block \(block) of 3)",
                                    "Press it, let go completely, wait a moment, and again, three times in all. Touch nothing else." + ending,
                                    rises: 3, seconds: 20))
            }
        }
        // Last, because a rest step is judged against the pad's state, which is only known once the pad has posted.
        steps.append(DevStep(id: "rest", kind: .rest, title: "Hands off everything",
                             detail: "Put the controller down and let go of every stick, trigger and button. The receiver has to stay still.",
                             seconds: 3))

        return DevTemplate(
            id: "echo-survey", title: "Paddles and SAX: what the controller adds (survey)",
            notes: "This only watches and writes down what the controller's receiver sends when you press each paddle and SAX key, alone and "
                + "in pairs, so we learn what extra button the controller adds next to each one. Nothing passes or fails: every step ends "
                + "with \"Recorded\". Before you start: the controller on and awake, Mapping off, the Parallels VM not running, Shadow not "
                + "forwarding the receiver, and look at the light colour on the controller and remember it. Run it on the App path. "
                + "Do not press Profile except where a step says so. For each step: let go of everything and wait for Go, then do what the "
                + "step says at an easy pace (about one press a second, letting go completely each time); the step ends by itself a moment "
                + "after you are done. \"Hold X, press Y\" means keep X held down while you press Y, and let go of X last. The last three "
                + "blocks press Profile once while a paddle is held: after each one, look at the light colour and write it down. After the "
                + "last block, press Profile until your starting colour is back. Afterwards the run file in the dev-runs folder is read "
                + "with scripts/tools/echo-survey.py.",
            recordReceiver: true,
            steps: steps)
    }

    // MARK: Paddle and SAX remap check (picker row 11) and the trigger check (row 12)

    /// A digital step with its expectation written out, so the template does not check the mapper against itself.
    private static func writtenOut(_ id: String, _ controls: [String], title: String, detail: String, expect items: DevExpectedItems,
                                   times: Int, seconds: Double, background: [String]? = nil, builtInEcho: Bool = false) -> DevStep {
        var s = DevStep(id: id, kind: .digital, controls: controls, title: title, detail: detail, seconds: seconds)
        var e = DevExpect()
        if !builtInEcho { e.items = items }
        e.times = times
        e.background = background
        if builtInEcho { e.builtInEcho = true }
        s.expect = e
        return s
    }

    /// Picker row 11: every paddle and SAX key remapped except paddle inner right, which stays on Controller's profile
    /// (remap step 2, S4). The picks are outside every echo the survey saw, so a leaked echo cannot pass for a pick:
    /// paddle outer right to R3, paddle outer left to L3, paddle inner left to Nothing, SAX left to View, SAX right to Menu.
    /// `recordReceiver` keeps the receiver's reports, which the hiding verdict of each remapped key reads. Every
    /// expectation is written out. Steps that hold one control while another is pressed say "press the held control first":
    /// the controller's own rules about two directions depend on the order.
    static func remapPaddles(layout: ControlLayout) -> DevTemplate {
        let need = ["paddle_outer_right": "r3", "paddle_outer_left": "l3", "paddle_inner_left": "nothing",
                    "sax_left": "view", "sax_right": "menu", "paddle_inner_right": "built_in"]
        func name(_ id: String) -> String { layout.control(id: id)?.label ?? id }
        let ending = " Then let go of everything and keep your hands off until the screen moves on."
        func ten(_ id: String, _ key: String, _ out: DevExpectedItems) -> DevStep {
            writtenOut(id, [key], title: "Press \(name(key)) ten times",
                       detail: "Press it, let go completely, wait a moment, and again, ten times in all, about one a second. Touch nothing else." + ending,
                       expect: out, times: 10, seconds: 30)
        }
        func held(_ id: String, _ heldID: String, _ pressedID: String, _ out: DevExpectedItems) -> DevStep {
            writtenOut(id, [heldID, pressedID], title: "Hold \(name(heldID)), press \(name(pressedID)) twice",
                       detail: "Press the held control first: press and hold \(name(heldID))"
                           + (heldID == "dpad_left" ? ", and keep it down the whole step" : "")
                           + ". While it is held, press \(name(pressedID)), let go, press it again, let go. Then let go of \(name(heldID)).",
                       expect: out, times: 2, seconds: 15, background: [heldID])
        }
        let steps: [DevStep] = [
            restStep(),
            ten("outer-right", "paddle_outer_right", DevExpectedItems(buttons: ["RS"])),
            ten("outer-left", "paddle_outer_left", DevExpectedItems(buttons: ["LS"])),
            ten("inner-left", "paddle_inner_left", DevExpectedItems()),
            ten("sax-left", "sax_left", DevExpectedItems(buttons: ["View"])),
            ten("sax-right", "sax_right", DevExpectedItems(buttons: ["Menu"])),
            writtenOut("inner-right-profile", ["paddle_inner_right"], title: "Press \(name("paddle_inner_right")) twice",
                       detail: "Press it, let go, press it again, let go. It is left on Controller's profile: the pad shows the one button the controller gives it.",
                       expect: DevExpectedItems(), times: 2, seconds: 6, builtInEcho: true),
            held("outer-right-dpad-up", "paddle_outer_right", "dpad_up", DevExpectedItems(hat: "N")),
            held("outer-right-dpad-left", "paddle_outer_right", "dpad_left", DevExpectedItems(hat: "W")),
            held("dpad-left-outer-right", "dpad_left", "paddle_outer_right", DevExpectedItems(buttons: ["RS"])),
            held("a-held-sax-left", "a", "sax_left", DevExpectedItems(buttons: ["View"])),
            writtenOut("together-outer", ["paddle_outer_left", "paddle_outer_right"],
                       title: "Both outer paddles together twice",
                       detail: "Press Paddle outer left and Paddle outer right at the same moment, let go of both, wait a moment, and again. Twice in all.",
                       expect: DevExpectedItems(buttons: ["LS", "RS"]), times: 2, seconds: 15),
            writtenOut("dpad-right", ["dpad_right"], title: "Press \(name("dpad_right")) twice alone",
                       detail: "Press it, let go, press it again, let go. Nothing else.",
                       expect: DevExpectedItems(hat: "E"), times: 2, seconds: 6),
            writtenOut("a", ["a"], title: "Press \(name("a")) twice alone", detail: "Press it, let go, press it again, let go. Nothing else.",
                       expect: DevExpectedItems(buttons: ["A"]), times: 2, seconds: 6),
        ]
        return DevTemplate(
            id: "remap-paddles", title: "Remap check: paddles and SAX (App, then Driver)",
            notes: "Picks: Paddle outer right → R3, Paddle outer left → L3, Paddle inner left → Nothing, SAX left → View, SAX right → Menu; "
                + "Paddle inner right stays on Controller's profile. Do not press Profile. Press the held control first, as the step "
                + "says. Afterwards: Mapping → Reset all remaps. "
                + "Use it after changing anything that hides the controller's own button for a remapped paddle or SAX key: the echo "
                + "filter, the mapper or the driver's map. Each remapped key must send only its pick, and the button the controller "
                + "adds for it must never reach the pad. The result of a ten-press step says whether that was really tested: "
                + "\"cannot judge\" means the controller's current profile gives the key the same button as its pick or as a button "
                + "you hold, so a pass proves nothing about hiding (press Profile once and run it again); \"not exercised\" means the "
                + "controller sent no such button during the hold, for example because it cancels it against a held opposite "
                + "direction. Paddle inner right is left alone and must send one pad item per press, whichever the profile gives. "
                + "The receiver's reports are kept in the run file. Runs on the App path and then on Driver LIVE; a driver build that "
                + "cannot hide the controller's own button stands down for the Driver pass (press Stop at that question).",
            paths: ["engine", "driver"],
            recordReceiver: true,
            steps: steps.map { requiring(need, $0) })
    }

    /// Picker row 12: triggers, and three sources on one pad button (remap step 2, S4). G1 to LT, LT to RT (RT still sends
    /// RT), X to A and G5 to A. `requires` on every step names A and RT too, so a leftover remap of either cannot change what
    /// "A twice" and "RT twice" test.
    static func remapTriggers() -> DevTemplate {
        let need = ["g1": "lt", "lt": "rt", "x": "a", "g5": "a", "a": "a", "rt": "rt"]
        func pull(_ id: String, _ control: String, _ label: String, out: DevExpectedItems, detail: String) -> DevStep {
            var s = DevStep(id: id, kind: .trigger, controls: [control], title: "Pull \(label) fully twice", detail: detail,
                            seconds: 8, releaseSeconds: 0.5)
            var e = DevExpect()
            e.items = out
            e.times = 2
            s.expect = e
            return s
        }
        var handOver = DevStep(id: "hold-x-then-g5", kind: .held, controls: ["x", "g5"],
                               title: "Hold X until A shows, then add G5, then let go of X",
                               detail: "Press and hold X: A shows on the pad. While it is held, also press and hold G5. Then let go of X and keep holding G5 until the screen says \"Let go now\". A must stay down the whole time.",
                               seconds: 8)
        var handOverExpect = DevExpect()
        handOverExpect.item = "A"
        handOverExpect.releases = ["x"]
        handOver.expect = handOverExpect
        var both = DevStep(id: "pull-lt-rt-let-go-lt", kind: .held, controls: ["lt", "rt"],
                           title: "Pull LT and RT together, let go of LT",
                           detail: "Pull LT and RT all the way down together. Then let go of LT and keep RT pulled until the screen says \"Let go now\". The pad's RT must stay down the whole time.",
                           seconds: 8)
        var bothExpect = DevExpect()
        bothExpect.item = "RT"
        bothExpect.releases = ["lt"]
        both.expect = bothExpect
        let steps: [DevStep] = [
            restStep(),
            writtenOut("g1", ["g1"], title: "Press G1 twice",
                       detail: "Press G1, let go, press it again, let go. G1 now sends LT: the pad must show a full LT pull each time, and its RT must stay still.",
                       expect: DevExpectedItems(lt: true), times: 2, seconds: 6),
            pull("lt", "lt", "LT", out: DevExpectedItems(rt: true),
                 detail: "Pull LT all the way, let go, pull it again, let go. LT now sends RT: the pad must show RT, and its LT must stay still."),
            pull("rt", "rt", "RT", out: DevExpectedItems(rt: true),
                 detail: "Pull RT all the way, let go, pull it again, let go. RT still sends RT, and the pad's LT must stay still."),
            writtenOut("x", ["x"], title: "Press X twice", detail: "Press X, let go, press it again, let go. X now sends A: the pad shows A.",
                       expect: DevExpectedItems(buttons: ["A"]), times: 2, seconds: 6),
            writtenOut("g5", ["g5"], title: "Press G5 twice", detail: "Press G5, let go, press it again, let go. G5 now sends A: the pad shows A.",
                       expect: DevExpectedItems(buttons: ["A"]), times: 2, seconds: 6),
            writtenOut("a", ["a"], title: "Press A twice", detail: "Press A, let go, press it again, let go. A still sends A.",
                       expect: DevExpectedItems(buttons: ["A"]), times: 2, seconds: 6),
            handOver,
            both,
        ]
        return DevTemplate(
            id: "remap-triggers", title: "Remap check: triggers and three sources (App, then Driver)",
            notes: "Picks: G1 → LT, LT → RT (RT still sends RT), X → A, G5 → A. Do not press Profile. Afterwards: Mapping → Reset all remaps. "
                + "Use it after changing anything that sends a button to a trigger, moves a trigger, or sends several controls to one pad "
                + "button. A button sent to LT pulls it all the way each time, a trigger sent to the other trigger pulls that one and "
                + "leaves its own still, and three controls on A (X, G5 and A itself) each show A, the last one let go ends it. "
                + "The expectations are written out in the template on purpose, so it does not check the mapper against itself. "
                + "Runs on the App path and then on Driver LIVE; a driver build that cannot take the mapping stands down for the "
                + "Driver pass (press Stop at that question).",
            paths: ["engine", "driver"],
            steps: steps.map { requiring(need, $0) })
    }

    // MARK: Remap checks

    /// A step that only counts when the mapping has these picks (the runner never sets a mapping; the owner does, in Mapping).
    static func requiring(_ mapping: [String: String], _ step: DevStep) -> DevStep {
        var s = step
        var r = DevRequires()
        r.mapping = mapping
        s.requires = r
        return s
    }

    /// A digital step whose expectation is written out, so the template does not check the mapper against itself.
    private static func pressing(_ id: String, label: String, expect buttons: [String], detail: String) -> DevStep {
        var s = DevStep(id: id, kind: .digital, controls: [id], title: "Press \(label) twice", detail: detail, seconds: 3)
        var e = DevExpect()
        e.items = DevExpectedItems(buttons: buttons)
        s.expect = e
        return s
    }

    /// G1 sent to the pad's Y (remap R4): the key presses Y, the real Y still presses Y, and handing Y from one to the
    /// other leaves it held.
    static func remapG1AsY() -> DevTemplate {
        let need = ["g1": "y"]
        var hold = DevStep(id: "hold-g1-then-y", kind: .held, controls: ["g1", "y"],
                           title: "Hold G1, then also hold Y, let go of G1, keep Y held",
                           detail: "Press and hold G1. While it is held, also press and hold Y. Then let go of G1 and keep holding Y until the screen says \"Let go now\". The pad's Y must stay down the whole time.",
                           seconds: 6)
        var holdExpect = DevExpect()
        holdExpect.item = "Y"
        holdExpect.releases = ["g1"]
        hold.expect = holdExpect
        return DevTemplate(
            id: "remap-g1-as-y", title: "Remap check: G1 sent to Y (App, then Driver)",
            notes: "Use it after changing anything that remaps keys: the mapper, the driver's map or Mapping itself. Before you start: "
                + "Mapping → G1 → Y. Afterwards: Mapping → Reset all remaps. Pressing G1 must show Y on the pad, pressing Y must "
                + "still show Y, and with both down the pad's Y must stay down when G1 is let go. The expectations are written out in "
                + "the template on purpose, so it does not check the mapper against itself. Runs on the App path and then on Driver "
                + "LIVE; if the driver cannot express the mapping, the Driver pass says so instead of passing.",
            paths: ["engine", "driver"],
            steps: [
                requiring(need, restStep()),
                requiring(need, pressing("g1", label: "G1", expect: ["Y"],
                                         detail: "Press G1, let go, press it again, let go. With G1 sent to Y the pad shows Y.")),
                requiring(need, pressing("y", label: "Y", expect: ["Y"],
                                         detail: "Press Y, let go, press it again, let go. Y still shows Y on the pad.")),
                requiring(need, hold),
            ])
    }

    /// A and B swapped (remap R4): the two keys cross over on the pad, and a swap left on breaks games, so the notes end
    /// with the reset.
    static func remapSwapAB() -> DevTemplate {
        let need = ["a": "b", "b": "a"]
        return DevTemplate(
            id: "remap-swap-a-b", title: "Remap check: A and B swapped (App, then Driver)",
            notes: "Use it after changing anything that remaps keys. Before you start: Mapping → A → B, then Mapping → B → A. "
                + "Afterwards: Mapping → Reset all remaps (an A/B swap left on breaks games). Pressing A must show B on the pad "
                + "and pressing B must show A. The expectations are written out in the template on purpose, so it does not check the "
                + "mapper against itself. Runs on the App path and then on Driver LIVE.",
            paths: ["engine", "driver"],
            steps: [
                requiring(need, restStep()),
                requiring(need, pressing("a", label: "A", expect: ["B"],
                                         detail: "Press A, let go, press it again, let go. With A and B swapped the pad shows B.")),
                requiring(need, pressing("b", label: "B", expect: ["A"],
                                         detail: "Press B, let go, press it again, let go. With A and B swapped the pad shows A.")),
            ])
    }

    /// The volume keys under a remap (remap R3/R4): a G key sent to the pad leaves the Mac's volume alone, a silenced one
    /// does too, and one left at its built-in function still changes it. The volume is judged from change events on the
    /// Mac's output and the controller's own volume-key reports, so a silenced key still proves it was pressed.
    static func gkeysVolume() -> DevTemplate {
        let need = ["g3": "rb", "g4": "built_in", "g2": "nothing"]
        func step(_ id: String, _ control: String, _ title: String, _ detail: String, times: Int,
                  buttons: [String], volume: DevVolumeExpectation) -> DevStep {
            var s = DevStep(id: id, kind: .digital, controls: [control], title: title, detail: detail,
                            seconds: 6, releaseSeconds: 1)
            var e = DevExpect()
            e.items = DevExpectedItems(buttons: buttons)
            e.times = times
            e.volume = volume.rawValue
            s.expect = e
            return requiring(need, s)
        }
        return DevTemplate(
            id: "gkeys-volume", title: "Volume keys under a remap: G2, G3, G4 (App, then Driver)",
            notes: "Use it after changing anything about the volume keys G2, G3 and G4 or about remapping. Before you start, in "
                + "Mapping: G3 → RB, leave G4 as it is (Mute, built in), G2 → Nothing. Choose the Mac's own speakers as the sound "
                + "output (a headset with its own volume wheel cannot be checked) and set them to "
                + "about half volume and not muted (not at the very bottom or top, or a step cannot tell and says so), and leave the "
                + "sound output alone while it runs. Afterwards: Mapping → Reset all remaps. G3 must send RB to the pad and leave the "
                + "Mac's volume alone; G4 must still mute and then unmute the Mac (two separate steps); G2 must send nothing to the "
                + "pad and leave the volume alone. The volume is judged from what the Mac's sound output does while the controller "
                + "reports the key press, so a key that is silenced still has to be pressed to count; a step that cannot tell "
                + "(no key press seen, the output has no volume or mute, the volume already at its limit, the output changed) "
                + "shows as inconclusive, not as a pass. The pad side is written out in the template on purpose, so it does not "
                + "check the mapper against itself. Runs on the App path and then on Driver LIVE.",
            paths: ["engine", "driver"],
            steps: [
                requiring(need, restStep()),
                step("g3-rb", "g3", "Press G3 twice",
                     "Press G3, let go, press it again, let go. G3 now sends RB: the pad must show RB, and the Mac's volume must not move.",
                     times: 2, buttons: ["RB"], volume: .unchanged),
                step("g4-mute-on", "g4", "Press G4 once",
                     "Press G4 once and let go. It still does its own job: the Mac's sound should switch off (mute).",
                     times: 1, buttons: [], volume: .changes),
                step("g4-mute-off", "g4", "Press G4 once more",
                     "Press G4 once more and let go. The Mac's sound should come back on (unmute).",
                     times: 1, buttons: [], volume: .changes),
                step("g2-nothing", "g2", "Press G2 twice",
                     "Press G2, let go, press it again, let go. G2 now sends Nothing: the pad must stay quiet and the Mac's volume must not move.",
                     times: 2, buttons: [], volume: .unchanged),
            ])
    }

    /// RT held while the app hands the controller between Driver and App (the T7 driver check the stopwatch kept
    /// failing): the window opens when RT is held and the pad's RT must never drop for the whole of it.
    static func t7RTHoldToggle() -> DevTemplate {
        var hold = DevStep(id: "rt-hold", kind: .held, controls: ["rt"], title: "Pull RT all the way in and just hold it still",
                           detail: "Only hold RT. Do not press or move anything else, and do not let go until the screen says \"Let go now\" (about 40 s). You have nothing else to do: the app itself switches who drives the controller, App and Driver in turn, 12 times while you hold.",
                           seconds: 45)
        var toggle = DevToggleInputPath()
        toggle.values = ["driver", "engine"]
        toggle.intervalMs = 3000
        toggle.count = 12
        var action = DevAction()
        action.toggleInputPath = toggle
        hold.actions = [action]
        var expect = DevExpect()
        expect.item = "RT"
        expect.minLevel = 0.5
        hold.expect = expect
        return DevTemplate(
            id: "t7-rt-hold-toggle", title: "Hold RT while the app switches App ↔ Driver (T7)",
            notes: "Pull RT all the way down and keep it there. While you hold it the app switches who drives the controller, "
                + "Driver then App, 12 times (every 3 s, about 40 s in all), and the check is that the virtual pad's RT never "
                + "drops below 0.5 in that time: no hand-over may let the trigger go. Use it after any change to pad "
                + "arbitration, pinning or the posting gate. It needs the background engine. Start it with the App path "
                + "selected; the path is put back to the run's target when the hand-overs are done and to what it was before "
                + "when the run ends. The result also says how many hand-overs the engine was seen following (armed live / inert). "
                + "Added 2026-11-09 for the T7 driver check.",
            steps: [hold])
    }

    /// The receiver-takeover gate's latency rows (docs/plans/receiver-takeover-plan.md 9.3, G4a and G4b): presses and
    /// stick onsets with the per-event latency from the kernel timestamps of the receiver frames and the pad reports,
    /// App path then Driver LIVE in one session so `dev-run-compare.py` can put the two side by side.
    static func t8Latency(layout: ControlLayout) -> DevTemplate {
        var flick = DevStep(id: "flick-left", kind: .stick, controls: ["left_stick"],
                            title: "Flick the LEFT stick hard and let it spring back, 10 times",
                            detail: "Snap the left stick out to the rim and let go so it springs back to centre by itself, ten times, about one a second. Wait for it to settle between flicks. Leave the right stick alone.",
                            seconds: 12, releaseSeconds: 0.5)
        var flickExpect = DevExpect()
        flickExpect.flicks = 10
        flickExpect.requireDirections = false
        flick.expect = flickExpect

        func taps(_ id: String, _ label: String) -> DevStep {
            var s = DevStep(id: id, kind: .digital, controls: [id.replacingOccurrences(of: "tap-", with: "")],
                            title: "Tap \(label) 10 times",
                            detail: "Press \(label) and let go again, ten times, at an easy pace (a few a second). Each press and each release is timed.",
                            seconds: 10)
            var e = DevExpect()
            e.times = 10
            s.expect = e
            return s
        }

        var pull = DevStep(id: "pull-rt", kind: .trigger, controls: ["rt"],
                           title: "Pull RT all the way and release, 5 times",
                           detail: "Squeeze RT all the way down and let it come fully back up, five times, with a short pause between.",
                           seconds: 10, releaseSeconds: 0.5)
        var pullExpect = DevExpect()
        pullExpect.times = 5
        pull.expect = pullExpect

        var circle = DevBuiltins.step(for: layout.control(id: "left_stick")!)
        circle.id = "circle-left"

        return DevTemplate(
            id: "t8-latency", title: "Latency: controller to pad, per press (App, then Driver) — T8 gate",
            notes: "Measures how long the virtual pad takes to show each press, release, trigger pull and stick onset after the "
                + "receiver reports it (kernel timestamps on both sides, per event). It is the evidence for the receiver-takeover gate "
                + "(docs/plans/receiver-takeover-plan.md 9.3): G4a, Driver digital p50 is 0.5 ms or less; G4b, Driver is at least "
                + "0.2 ms lower than App on digital and on stick onset. Both passes run back to back in one session (App path, then "
                + "Driver LIVE), so the two reports share the mapping and the template and can be compared with "
                + "scripts/tools/dev-run-compare.py A.json B.json, which prints the per-step latency columns and a one-line gate summary. "
                + "Each step also has to pass as an ordinary check (ten flicks, ten taps of A and of B, five full RT pulls). Do the "
                + "movements the same way in both passes; the hands-still gate waits for you between steps. Added 2026-11-09 for T8.",
            paths: ["engine", "driver"],
            steps: [flick, taps("tap-a", "A"), taps("tap-b", "B"), pull, circle])
    }

    /// The Profile step of the Full check: press the button until the light is the colour it had when the run began. The words
    /// of the colours are placeholders the run fills from the lights description (`DevProfileText`); the bundled file keeps
    /// them as they are. 10 s, because three presses and the controller's answer take longer than the usual 3.
    static func profileStep(for control: ControlLayout.Control) -> DevStep {
        var s = DevStep(id: control.id, kind: .digital, controls: [control.id],
                        title: "Press \(control.label) until the light is \(DevProfileText.startPlaceholder) again",
                        detail: "Press \(control.label); the light steps \(DevProfileText.cyclePlaceholder). Stop when it is \(DevProfileText.startPlaceholder) again.",
                        seconds: 10)
        var e = DevExpect()
        e.profileBack = true
        s.expect = e
        return s
    }

    static func restStep() -> DevStep {
        DevStep(id: "rest", kind: .rest, title: "Hands off everything",
                detail: "Put the controller down and let go of every stick, trigger and button. The pad has to stay completely still.",
                seconds: 3)
    }

    static func step(for control: ControlLayout.Control) -> DevStep {
        let where_ = "on the \(placeName(control.view))"
        switch control.kind {
        case .stick:
            let side = control.id.hasPrefix("left") ? "LEFT" : (control.id.hasPrefix("right") ? "RIGHT" : control.label.uppercased())
            let otherSide = control.id.hasPrefix("left") ? "right" : "left"
            return DevStep(id: control.id, kind: .stick, controls: [control.id],
                           title: "Roll the \(side) stick in one or two slow circles, then let go",
                           detail: "Push it to the rim and go all the way round, slowly, once or twice, then release it. Leave the \(otherSide) stick alone.",
                           seconds: 5, releaseSeconds: 0.5)
        case .trigger:
            return DevStep(id: control.id, kind: .trigger, controls: [control.id],
                           title: "Pull \(control.label) fully, then let go",
                           detail: "\(control.label) is \(where_). Squeeze it all the way down and release it completely.",
                           seconds: 3, releaseSeconds: 0.5)
        case .button, .light:
            // A light is not a pressable control and is never passed here (templates are built from `controls`, which hold no
            // light); it only keeps the switch total.
            return DevStep(id: control.id, kind: .digital, controls: [control.id],
                           title: "Press \(control.label) twice",
                           detail: "\(control.label) is \(where_). Press it, let go, press it again, let go. \(buttonNote(control.id))",
                           seconds: 3)
        }
    }

    private static func buttonNote(_ id: String) -> String {
        switch id {
        case "g1", "g2", "g3", "g4", "g5":
            return "The pad should send nothing for this key unless a mapping routes it."
        case "profile":
            return "The pad should send nothing for this key. " + RemapMenuModel.profileNote
        case "start":
            return "The pad shows Start as the Guide button."
        case "sax_left", "sax_right":
            return "The pad shows this one as the button the controller's own profile sends for it."
        default:
            return id.hasPrefix("paddle_") ? "The pad shows a paddle as the button the controller's own profile sends for it." : ""
        }
    }

    private static func placeName(_ side: ControlLayout.Side) -> String {
        switch side {
        case .front: return "top"
        case .back: return "bottom"
        case .sideLeft: return "left side"
        case .sideRight: return "right side"
        case .frontEdge: return "front edge"
        case .backEdge: return "back edge"
        }
    }
}
