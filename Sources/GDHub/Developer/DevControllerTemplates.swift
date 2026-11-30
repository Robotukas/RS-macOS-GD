import Foundation

// Picker rows 13-18: the controller's own tests H1-H6 (docs/plans/controller-tests-plan.md, "K3"). Each is a Developer-mode
// template with `controller` ops, so the run takes the controller with the owner's yes, records, and gives it back.
// Rows 19 and 20: the two tests of P1 of docs/plans/app-profiles-plan.md (how long a colour stays; every control in software mode).
// Row 21: the check of P3 of the same plan, run with the engine's controller-hold on (no controller ops, no lease).

extension DevBuiltins {
    static func controllerTests(layout: ControlLayout, lights: LightsDescription) -> [DevTemplate] {
        let profile = (lights.profile?.button).flatMap { layout.control(id: $0) } ?? layout.control(id: "profile")
        return [hwRead(), hwLights(profile: profile), hwSoftwareMode(profile: profile), hwProfileToApp(profile: profile), hwGKeysToApp(), hwAfterPowerOff(profile: profile),
                hwLightRewrite(profile: profile), hwEveryControl(layout: layout, profile: profile),
                holdCheck(layout: layout, profile: profile)]
    }

    // MARK: Step helpers

    private static func op(_ name: String, led: Int? = nil, color: String? = nil, others: String? = nil, all: String? = nil,
                           controls: [String]? = nil, on: Bool? = nil, expectRefusal: Bool? = nil, seconds: Double? = nil,
                           keepLights: Bool? = nil) -> DevControllerOpSpec {
        DevControllerOpSpec(op: name, led: led, color: color, others: others, all: all, controls: controls, on: on,
                            expectRefusal: expectRefusal, seconds: seconds, keepLights: keepLights)
    }

    private static func consent(_ title: String, _ detail: String) -> DevStep {
        var s = DevStep(id: "consent", kind: .ask, title: title, detail: detail)
        s.consent = true
        return s
    }

    private static func ask(_ id: String, _ title: String, _ detail: String, choices: [String], ops: [DevControllerOpSpec] = [],
                            seconds: Double? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: title, detail: detail, seconds: seconds)
        var e = DevExpect()
        e.choices = .list(choices)
        s.expect = e
        if !ops.isEmpty { s.controller = ops }
        return s
    }

    private static func recording(_ id: String, _ control: String, times: Int, _ title: String, _ detail: String,
                                  ops: [DevControllerOpSpec] = [], noPressSeconds: Double? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .record, controls: [control], title: title, detail: detail)
        var e = DevExpect()
        e.rises = times
        e.noPressSeconds = noPressSeconds
        s.expect = e
        if !ops.isEmpty { s.controller = ops }
        return s
    }

    private static func profileBack(_ profile: ControlLayout.Control?, id: String = "profile-back", restore: Bool = true,
                                    maybeAlready: Bool = false) -> [DevStep] {
        guard let profile else { return [] }
        var s = profileStep(for: profile)
        s.id = id
        s.controller = restore ? [op("restore")] : nil
        // Rows 19 and 20: the light may well be the start colour already. The step has no way to tell a colour from the rainbow, so
        // the owner is told what to do and that the step ends by itself (the verdict then says no press was made).
        if maybeAlready {
            s.detail += " If it is already \(DevProfileText.startPlaceholder), press nothing: this step moves on by itself after 10 s."
        }
        return [s]
    }

    private static let rainbowNote = "After the controller is given back it shows its own moving rainbow until Profile is pressed once round, "
        + "so the test ends with that."

    /// What a press step that may legitimately see nothing tells the owner (`expect.noPressSeconds` is 10).
    private static let noPressText = "If nothing happens, wait: this step moves on by itself after 10 s."

    /// What the light did on the press just made: the answers of every light question of H4 and H6, the "nothing happened" ones
    /// near the top.
    private static let lightAnswers = ["Nothing happened", "Changed colour", "Went off", "Blinked, then stayed the same", "A moving rainbow",
                                       "Something else", "Not sure"]

    /// What magenta lights can do while H3 waits, pressed the moment it happens (the run keeps the time of any answer).
    private static func magentaWatch(seconds: String) -> (detail: String, choices: [String]) {
        ("Press the answer the moment the lights change. If they stay magenta, you need not press anything: the step moves on by itself "
            + "after \(seconds).",
         ["They stayed magenta the whole time", "They went back to \(DevProfileText.startPlaceholder), my colour, just now",
          "A moving rainbow started just now", "They went off just now", "They changed to another colour just now",
          "They blinked and came back just now", "They were not magenta when this step began", "Something else", "Not sure"])
    }

    private static let planNote = "Plan: docs/plans/controller-tests-plan.md"
    private static let profilesPlanNote = "Plan: docs/plans/app-profiles-plan.md"

    // MARK: H1

    static func hwRead() -> DevTemplate {
        DevTemplate(
            id: "hw-read", version: 2, title: "Controller settings: read only (H1)",
            notes: "Reads the controller's mode and its key-assignment table and writes nothing (no consent question, nothing to put back). "
                + "Run it first: it shows whether the key table can be read, which is the copy the key tests put back. \(planNote) (H1).",
            recordReceiver: true,
            steps: [ask("read", "The controller's settings were read", "Nothing was changed on the controller.", choices: ["OK, nothing changed on the controller", "The controller's light changed", "The controller switched off or disconnected",
                                 "Something else", "Not sure"],
                        ops: [op("readMode"), op("readKeyTable")])])
    }

    // MARK: H2

    static func hwLights(profile: ControlLayout.Control?) -> DevTemplate {
        let leds = 9
        var steps = [
            consent("This test lights the controller's LEDs one by one",
                    "It puts the controller in software mode and sets its light colours from the app. Everything is put back at the end. Go on?"),
            ask("own-mode-led", "Did any light on the controller change?",
                "The app asked for one white light while the controller is still in its own mode.",
                choices: ["Nothing changed", "A light turned white", "A light changed to another colour", "A light went off", "The lights went dark",
                          "Something else", "Not sure"],
                ops: [op("lights", led: 0, color: "#ffffff", others: "#000000", expectRefusal: true)]),
            ask("software-mode", "Did the lights change when the controller went into software mode?", "Nothing else was asked for yet.",
                choices: ["No change", "They went dark", "They changed colour", "A moving rainbow", "They blink", "Something else", "Not sure"], ops: [op("softwareMode"), op("readMode")]),
        ]
        let places = ["All lights off", "Light bar", "G2 label", "G3 label", "G4 label", "Battery bolt", "Profile button",
                      "More than one", "Somewhere else", "Not sure"]
        for i in 0..<leds {
            steps.append(ask("led-\(i)", "Which light is lit?", "One LED is white and every other LED is dark (LED \(i + 1) of \(leds)).",
                             choices: places, ops: [op("lights", led: i, color: "#ffffff", others: "#000000")]))
        }
        steps.append(ask("all-magenta", "Are all the lights magenta?", "Every LED was set to magenta.",
                         choices: ["Yes, all of them", "Some of them", "No, the lights are off", "No, another colour", "No, a moving rainbow",
                                   "Something else", "Not sure"],
                         ops: [op("lights", all: "#ff00ff")]))
        steps.append(ask("given-back", "Is the light back to \(DevProfileText.startPlaceholder)?",
                         "The app gave the controller back its own settings.",
                         choices: ["Yes", "No, a moving rainbow", "No, still magenta", "No, another colour", "It is dark", "Something else", "Not sure"],
                         ops: [op("restore")]))
        steps += profileBack(profile, restore: false)
        return DevTemplate(
            id: "hw-lights", version: 4, title: "Controller lights: which LED is which (H2)",
            notes: "Lights the controller's nine LEDs one at a time from the app, so each LED can be tied to a light on the controller (U1), "
                + "and checks whether a colour needs software mode and whether the profile colour comes back afterwards (U2). Nothing is "
                + "changed before Go on; everything is put back at the end. \(rainbowNote) \(planNote) (H2).",
            recordReceiver: true, steps: steps)
    }

    // MARK: H3

    static func hwSoftwareMode(profile: ControlLayout.Control?) -> DevTemplate {
        let magenta = op("lights", all: "#ff00ff")
        return DevTemplate(
            id: "hw-software-mode", version: 4, title: "Controller software mode: how long it lasts (H3)",
            notes: "Leaves the controller in software mode with magenta lights, no keep-alive and the app's own reads paused, to see when it "
                + "falls back to its own mode by itself (U3); then the same with the keep-alive. A and Paddle outer right are recorded before "
                + "and during software mode, to see whether software mode changes what they send. Up to about 14 minutes. Nothing is changed "
                + "before Go on; everything is put back at the end. \(rainbowNote) \(planNote) (H3).",
            recordReceiver: true,
            steps: [
                consent("This test leaves the controller in software mode for up to 13 minutes",
                        "Its lights turn magenta. Keep it switched on and near the Mac; you can put it down. Everything is put back at the end. Go on?"),
                recording("before-a", "a", times: 2, "Press A twice", "The controller is in its own mode."),
                recording("before-paddle", "paddle_outer_right", times: 2, "Press Paddle outer right twice", "The controller is in its own mode."),
                ask("alone", "Watch the magenta lights for up to 10 minutes",
                    "Software mode with no keep-alive from the app. Leave the controller alone. " + magentaWatch(seconds: "10 minutes").detail,
                    choices: magentaWatch(seconds: "10 minutes").choices, ops: [op("softwareMode"), magenta, op("heartbeat", on: false), op("quiet", on: true)], seconds: 600),
                ask("after-alone", "Are the lights magenta now?", "The app read the controller's mode.",
                    choices: ["Yes, magenta", "No, back to its own colour", "No, the lights are off", "No, a moving rainbow", "No, another colour",
                              "Something else", "Not sure"],
                    ops: [op("readMode"), op("quiet", on: false)]),
                ask("with-keepalive", "Watch the magenta lights for 3 minutes",
                    "Software mode with the app's keep-alive every 10 s. " + magentaWatch(seconds: "3 minutes").detail,
                    choices: magentaWatch(seconds: "3 minutes").choices, ops: [op("softwareMode"), magenta, op("heartbeat", on: true)], seconds: 180),
                recording("during-a", "a", times: 2, "Press A twice", "The controller is in software mode."),
                recording("during-paddle", "paddle_outer_right", times: 2, "Press Paddle outer right twice", "The controller is in software mode."),
                ask("given-back", "Is the light back to \(DevProfileText.startPlaceholder)?", "The app gave the controller back its own settings.",
                    choices: ["Yes", "No, a moving rainbow", "No, still magenta", "No, the lights are off", "No, another colour", "Something else",
                              "Not sure"],
                    ops: [op("restore")]),
            ] + profileBack(profile, restore: false))
    }

    // MARK: H4

    static func hwProfileToApp(profile: ControlLayout.Control?) -> DevTemplate {
        func light(_ id: String) -> DevStep {
            ask(id, "What did the light do on that press?", "Only the press just made counts.", choices: lightAnswers,
                ops: [op("readProfile")])
        }
        return DevTemplate(
            id: "hw-profile-to-app", version: 3, title: "Controller keys: Profile handed to the app (H4)",
            notes: "Hands the Profile button to the app through the controller's key table and checks whether a press still steps the onboard "
                + "profile (U4). A press in the controller's own mode and one in software mode alone come first, as the comparison; after each "
                + "press the app reads the profile slot and asks what the light did. Once Profile is handed over, the press reaches the app as "
                + "its own key event and not in the controller's report; that step moves on by itself after 10 s if nothing arrives. At the end "
                + "the table and the mode are put back and Profile is pressed until the colour is back. Nothing is changed before Go on. "
                + "\(planNote) (H4).",
            recordReceiver: true,
            steps: [
                consent("This test hands the Profile button to the app for a moment",
                        "It reads the controller's key table, puts the controller in software mode and changes one entry of the table (Profile). Everything is put back at the end. Go on?"),
                recording("own-mode-press", "profile", times: 1, "Press Profile once",
                          "The controller is in its own mode, so the light should change colour.", ops: [op("readKeyTable")]),
                light("own-mode-light"),
                recording("software-press", "profile", times: 1, "Press Profile once more", "Software mode; nothing is handed to the app yet.",
                          ops: [op("softwareMode")]),
                light("software-light"),
                recording("handed-press", "profile", times: 1, "Press Profile once",
                          "Profile is handed to the app now; the press reaches the app as its own key event. \(noPressText)",
                          ops: [op("keysToApp", controls: ["profile"])], noPressSeconds: 10),
                light("handed-light"),
            ] + profileBack(profile, id: "profile"))
    }

    // MARK: H5

    static func hwGKeysToApp() -> DevTemplate {
        let need = ["g2": "built_in", "g3": "built_in", "g4": "built_in"]
        var works = DevStep(id: "works-again", kind: .digital, controls: ["g4"], title: "Press G4 twice",
                            detail: "The controller has its own settings back: the sound mutes, then unmutes.", seconds: 6, releaseSeconds: 1)
        var e = DevExpect()
        e.items = DevExpectedItems(buttons: [])
        e.times = 2
        e.volume = DevVolumeExpectation.changes.rawValue
        works.expect = e
        works.controller = [op("restore")]
        let steps: [DevStep] = [
            consent("This test sets G2, G3 and G4 the other way for a moment",
                    "Set the Mac's sound to about half and not muted first. It reads the key table, puts the controller in software mode and changes three entries (G2, G3, G4). Everything is put back at the end. Go on?"),
            recording("own-mode-g4", "g4", times: 2, "Press G4 twice", "The controller is in its own mode: the sound mutes, then unmutes.",
                      ops: [op("readKeyTable")]),
            recording("software-g4", "g4", times: 2, "Press G4 twice", "Software mode; the key table is not changed yet.",
                      ops: [op("softwareMode")]),
            recording("changed-g2", "g2", times: 2, "Press G2 twice", "G2, G3 and G4 are set the other way now.",
                      ops: [op("keysToController", controls: ["g2", "g3", "g4"])]),
            recording("changed-g3", "g3", times: 2, "Press G3 twice", "Set the other way."),
            recording("changed-g4", "g4", times: 2, "Press G4 twice", "Set the other way."),
            ask("sound", "Did the Mac's sound change on the last three steps (G2, G3, G4)?", "Volume down, volume up or mute.",
                choices: ["No, the sound did not change", "Yes, on all three", "Only on some of them", "It changed, but not as I expected",
                         "Something else", "Not sure"]),
            works,
        ]
        return DevTemplate(
            id: "hw-gkeys-to-app", version: 3, title: "Controller keys: G2, G3, G4 set the other way (H5)",
            notes: "On this controller G2, G3 and G4 are 0 in the key table and still send volume and mute. This test sets them to 1 and "
                + "checks whether the controller's volume and mute keys change (U5). G4 in the controller's own mode and in software mode "
                + "alone come first, as the comparison. Before you start: G2, G3 and G4 at their built-in functions in Mapping (Reset them "
                + "if needed), the Mac's own speakers at about half volume and not muted. Nothing is changed before Go on; everything is "
                + "put back at the end. \(planNote) (H5).",
            recordReceiver: true, steps: steps.map { requiring(need, $0) })
    }

    // MARK: H6

    static func hwAfterPowerOff(profile: ControlLayout.Control?) -> DevTemplate {
        var power = DevStep(id: "power", kind: .power, title: "Switch the controller off, then on",
                            detail: "Hold its power button until it turns off, then turn it on again.")
        power.controller = [op("readKeyTable"), op("softwareMode"), op("keysToApp", controls: ["profile"])]
        return DevTemplate(
            id: "hw-after-power-off", version: 3, title: "Controller keys: after switching off (H6)",
            notes: "Hands the Profile button to the app, has you switch the controller off and on, and reads the key table again, to see whether "
                + "the change survives switching off (U6). After switching on, the Profile press may show nowhere (that is what the test asks): "
                + "the press step moves on by itself after 10 s if nothing arrives. At the end the table and the mode are put back and Profile "
                + "is pressed until the colour is back. Nothing is changed before Go on. \(planNote) (H6).",
            recordReceiver: true,
            steps: [
                consent("This test hands the Profile button to the app and asks you to switch the controller off and on",
                        "Everything is put back at the end, also if the change survives switching off. Go on?"),
                power,
                recording("after-press", "profile", times: 1, "Press Profile once",
                          "After switching on; Profile is handed to the app, so the press may reach the app as its own key event, or nowhere. \(noPressText)",
                          ops: [op("readMode"), op("readKeyTable")], noPressSeconds: 10),
                ask("colour", "What did the light do on that press?", "The press after switching on.", choices: lightAnswers,
                    ops: [op("readProfile")]),
            ] + profileBack(profile))
    }

    // MARK: Row 19 (P1)

    static func hwLightRewrite(profile: ControlLayout.Control?) -> DevTemplate {
        let cyan = "#00e5ff", amber = "#ffb000", blue = "#0050ff", white = "#ffffff"
        let nothingOrColour = ["Nothing, it is off", "A moving rainbow", "\(DevProfileText.startPlaceholder), my colour",
                               "The last test colour", "Another colour", "It blinks or flickers", "Something else", "Not sure"]
        // v2 (owner, 2026-11-30): v1 had only "Now" and one other answer, so a colour that changed, blinked or never showed had no
        // button. Every timed question now has one answer per thing the light can do, pressed the moment it happens (the run keeps
        // the time of any answer), and the step still moves on by itself when nothing changes.
        func timed(_ id: String, _ title: String, _ detail: String, seconds: Double, choices: [String], ops: [DevControllerOpSpec]) -> DevStep {
            ask(id, title, detail + " Press the answer the moment it happens. If nothing changes, you need not press anything: the step "
                + "moves on by itself after \(Int(seconds)) s.", choices: choices, ops: ops, seconds: seconds)
        }
        func colourAnswers(_ name: String, rewritten: Bool) -> [String] {
            var out = ["\(name) stayed on the whole time", "\(name) went off just now", "\(name) blinked once and came back just now"]
            if rewritten { out.append("\(name) blinks again and again") }
            out += ["It changed to another colour just now", "A moving rainbow started just now",
                    "\(name) never came on: the light stayed off", "\(name) never came on: another colour or the rainbow shows",
                    "Something else", "Not sure"]
            return out
        }
        func rewriting(_ id: String, colour: String, name: String, every: Double) -> DevStep {
            timed(id, "Watch the \(name.lowercased()) light",
                  "\(name) was sent, and is sent again every \(Int(every)) s, for 60 s.",
                  seconds: 60, choices: colourAnswers(name, rewritten: true),
                  ops: [op("lights", all: colour), op("lightRewrite", seconds: every)])
        }
        var steps = [
            consent("This test puts the controller in software mode for about 6 minutes and lights its bar in four colours",
                    "Everything is put back at the end. Go on?"),
            timed("wait-dark", "Watch the light",
                  "Software mode with the keep-alive, no colour sent yet. Earlier tests saw the light go off about 16 s after this begins.",
                  seconds: 40,
                  choices: ["Nothing changed the whole time", "It went off just now", "It changed colour just now",
                            "It blinked and came back just now", "A moving rainbow started just now",
                            "It was already off when this step began", "Something else", "Not sure"],
                  ops: [op("softwareMode"), op("heartbeat", on: true)]),
            timed("one-write", "Watch the cyan light", "Cyan was sent once, then nothing for 90 s.",
                  seconds: 90, choices: colourAnswers("Cyan", rewritten: false), ops: [op("lights", all: cyan)]),
            rewriting("every-12", colour: amber, name: "Amber", every: 12),
            rewriting("every-8", colour: blue, name: "Blue", every: 8),
            rewriting("every-4", colour: white, name: "White", every: 4),
            ask("given-back-open", "What does the light show now?",
                "The app gave the controller back its own settings but left the lights open.", choices: nothingOrColour,
                ops: [op("lightRewrite"), op("restore", keepLights: true)]),
            ask("given-back", "And now?", "The lights were closed as well.", choices: nothingOrColour, ops: [op("restore")]),
        ]
        steps += profileBack(profile, restore: false, maybeAlready: true)
        return DevTemplate(
            id: "hw-light-rewrite", version: 2, title: "Controller lights: how long a colour stays (P1)",
            notes: "In software mode with the keep-alive the light goes dark by itself about 16 s after the mode begins (U2). This test finds out "
                + "whether a colour sent once stays (90 s), and whether sending it again every 12, 8 and 4 s keeps it on for 60 s each. Each step "
                + "lists what the light can do (stays on, goes off, blinks, changes colour, never comes on); you press the one you see the "
                + "moment it happens, or nothing if nothing changes. It ends with two give-backs: the first leaves the lights open, the second closes them, "
                + "and each time you say what the light shows (the rainbow, or the profile colour). About 6 minutes. Nothing is changed before "
                + "Go on; everything is put back at the end. \(rainbowNote) \(profilesPlanNote) (P1, row 19).",
            recordReceiver: true, steps: steps)
    }

    // MARK: Row 20 (P1)

    /// The order of the presses of row 20: the layout's ids, one control after the other.
    static let everyControlOrder = ["dpad_up", "dpad_down", "dpad_left", "dpad_right", "a", "b", "x", "y", "lb", "rb", "lt", "rt", "l3", "r3",
                                    "view", "menu", "start", "paddle_outer_left", "paddle_inner_left", "paddle_inner_right",
                                    "paddle_outer_right", "sax_left", "sax_right", "g1", "g2", "g3", "g4", "g5"]

    static func hwEveryControl(layout: ControlLayout, profile: ControlLayout.Control?) -> DevTemplate {
        func label(_ id: String) -> String { layout.control(id: id)?.label ?? id }
        func press(_ prefix: String, _ id: String, mode: String, ops: [DevControllerOpSpec]) -> DevStep {
            let times = ["g4", "g5"].contains(id) ? 2 : 1
            let once = times == 1 ? "once" : "twice"
            var title = "Press \(label(id)) \(once)"
            var detail = mode
            switch id {
            case "lt", "rt": title = "Pull \(label(id)) fully once"
            case "l3", "r3": title = "Press \(label(id)) in once"; detail += " Push the stick straight down like a button; do not move it."
            case "start": detail += " A short press; do not hold it."
            case "g2": detail += " In the controller's own mode it turns the Mac's volume down."
            case "g3": detail += " In the controller's own mode it turns the Mac's volume up."
            case "g4": detail += " In the controller's own mode it mutes the Mac, then unmutes it."
            case "g5": detail += " Twice, so that a possible eco toggle is undone."
            default: break
            }
            return recording("\(prefix)-\(id)", id, times: times, title, "\(detail) \(noPressText)", ops: ops, noPressSeconds: 10)
        }
        func g5Question(_ id: String) -> DevStep {
            ask(id, "Did the light or anything else change when you pressed G5?", "The two presses just made.",
                choices: ["Nothing happened", "The light changed colour", "The light got dimmer or brighter", "The light went off",
                          "The light blinked", "The Mac's sound changed", "Something else", "Not sure"])
        }
        let own = "The controller is in its own mode."
        let software = "Software mode, with G1 to G5 set to 1 (the controller's own)."
        var steps = [consent("This test presses every control twice over, once in the controller's own mode and once in software mode",
                             "It reads the controller's key table, then puts the controller in software mode and sets G1 to G5 to 1. Set the Mac's sound to about half and not muted first. Everything is put back at the end. Go on?")]
        for (n, id) in everyControlOrder.enumerated() {
            steps.append(press("own", id, mode: own, ops: n == 0 ? [op("readKeyTable")] : []))
            if id == "g5" { steps.append(g5Question("own-g5-answer")) }
        }
        for (n, id) in everyControlOrder.enumerated() {
            steps.append(press("sw", id, mode: software,
                               ops: n == 0 ? [op("softwareMode"), op("keysToController", controls: ["g1", "g2", "g3", "g4", "g5"])] : []))
            if id == "g5" { steps.append(g5Question("sw-g5-answer")) }
        }
        if layout.control(id: "profile") != nil {
            steps.append(recording("sw-profile", "profile", times: 1, "Press Profile once",
                                   "\(software) It is not pressed in the controller's own mode, where it would step the profile. \(noPressText)",
                                   noPressSeconds: 10))
        }
        steps += profileBack(profile, maybeAlready: true)
        return DevTemplate(
            id: "hw-every-control", version: 2, title: "Controller keys: every control in software mode (P1)",
            notes: "Each control is pressed once in the controller's own mode and once in software mode with the table the hold would use "
                + "(G1 to G5 set to 1, the controller's own); the receiver's reports and the software events are kept, and "
                + "scripts/tools/controller-tests.py tells which controls still show in the controller's reports in software mode and which "
                + "software-event bit each one has. "
                + "G4 and G5 are pressed twice (G4 mutes, then unmutes the Mac; G5 twice so that a possible eco toggle is undone), and "
                + "you say whether the light or anything else changed on G5 each time. In the controller's own mode G2 and G3 change the Mac's "
                + "volume: set the sound to about half and not muted first. Profile is pressed only in software mode, where it does not step the "
                + "profile. A press that shows nowhere but the software events is fine: the step moves on by itself after 10 s. "
                + "An eco toggle on G5, if there is one, may outlast the restore (the restore puts back the mode and the key table, not an "
                + "eco setting): if the light or the controller is not as before at the end, switch it off and on. Nothing is changed before "
                + "Go on; everything else is put back at the end. \(rainbowNote) \(profilesPlanNote) (P1, row 20).",
            recordReceiver: true, steps: steps)
    }
}

// MARK: Row 21 (P3)

extension DevBuiltins {
    /// Row 21 `hold-check`: the owner runs it with "Let GDHub run the controller" turned on and the bar Green. It takes no lease and
    /// asks the controller for nothing (`underHold`: P2's validation refuses a template with controller ops that says so), so every check
    /// is a question, a recorded or judged press, or the power step; the picker refuses it with a plain reason until the hold is on and
    /// held (`requires.hold`). The run records the hold's status at every step's start and end (`DevAttempt.hold`), and
    /// `scripts/tools/controller-tests.py` prints it with each step's answer. The power step is the run's own: it takes no lease, so
    /// nothing is suspended or restored when the controller is switched off and on, and the hold sets up again by itself.
    static func holdCheck(layout: ControlLayout, profile: ControlLayout.Control?) -> DevTemplate {
        func label(_ id: String) -> String { layout.control(id: id)?.label ?? id }
        let green = "Green"
        func timedAsk(_ id: String, _ title: String, _ detail: String, choices: [String], seconds: Double) -> DevStep {
            var s = DevStep(id: id, kind: .ask, title: title, detail: detail, seconds: seconds)
            var e = DevExpect()
            e.choices = .list(choices)
            s.expect = e
            return s
        }
        func ask(_ id: String, _ title: String, _ detail: String, choices: [String]) -> DevStep {
            var s = DevStep(id: id, kind: .ask, title: title, detail: detail)
            var e = DevExpect()
            e.choices = .list(choices)
            s.expect = e
            return s
        }
        // Version 3 (owner, 2026-11-30): every question lists every outcome, "Something else" and "Not sure" last; a timed question
        // has one answer per kind of change, pressed when it happens, and no bare "Now".
        let greenAgain = ["Yes", "No, it is off", "No, a moving rainbow", "No, another colour", "No, it blinks or flickers", "Something else",
                          "Not sure"]

        var steps: [DevStep] = []
        // 1. The bar stays lit.
        steps.append(timedAsk("bar-lit", "Watch the bar for 2 minutes",
                              "GDHub holds the controller with its bar \(green). Leave the controller on. Press the answer the moment it happens. If nothing changes, you need not press anything: the step moves on by itself after 2 minutes.",
                              choices: ["It stayed \(green) the whole time", "It went off just now", "It blinked and came back just now",
                                        "It changed to another colour just now", "A moving rainbow started just now",
                                        "It was not \(green) when this step began", "Something else", "Not sure"], seconds: 120))
        // 2. Each paddle and SAX key reaches the pad as one item (the one the owner's own profile gives it).
        for id in ["paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right"] {
            var s = DevStep(id: "echo-\(id)", kind: .digital, controls: [id], title: "Press \(label(id)) once",
                            detail: "GDHub holds the controller: the key still has to reach the pad, as the one button the controller's own profile gives it.",
                            seconds: 6)
            var e = DevExpect()
            e.times = 1
            e.builtInEcho = true
            s.expect = e
            steps.append(s)
        }
        // 3. G2, G3 and G4 change the Mac's volume and send nothing to the pad (row 17's `works-again` rule).
        let need = ["g2": "built_in", "g3": "built_in", "g4": "built_in"]
        func volume(_ id: String, times: Int, _ what: String) -> DevStep {
            var s = DevStep(id: "volume-\(id)", kind: .digital, controls: [id], title: "Press \(label(id)) \(times == 1 ? "once" : "twice")",
                            detail: what, seconds: 6, releaseSeconds: 1)
            var e = DevExpect()
            e.items = DevExpectedItems(buttons: [])
            e.times = times
            e.volume = DevVolumeExpectation.changes.rawValue
            s.expect = e
            return requiring(need, s)
        }
        steps.append(volume("g2", times: 1, "The Mac's sound goes down. Set it to about half and not muted before the run."))
        steps.append(volume("g3", times: 1, "The Mac's sound goes up."))
        steps.append(volume("g4", times: 2, "The Mac's sound mutes, then unmutes."))
        // 4. Switching the controller off and on: the hold sets up again by itself.
        steps.append(DevStep(id: "power", kind: .power, title: "Switch the controller off, then on",
                             detail: "Hold its power button until it turns off, then turn it on again. GDHub sets up again by itself; give it about 15 seconds before you answer."))
        steps.append(ask("power-green", "Is the bar \(green) again?", "After switching the controller off and on.", choices: greenAgain))
        // 5. Mac sleep and wake.
        steps.append(ask("sleep", "Put the Mac to sleep (Apple menu → Sleep), wake it, then press Done",
                         "GDHub gives the controller back when the Mac sleeps and sets up again after the wake. Give it about 15 seconds after the wake before you answer the next question.",
                         choices: ["Done: the Mac slept and woke", "The Mac did not go to sleep", "The Mac did not wake properly", "I could not do it",
                                   "Something else", "Not sure"]))
        steps.append(ask("sleep-green", "Is the bar \(green) again?", "After the Mac slept and woke.", choices: greenAgain))
        // 6. Ten minutes with another app in front.
        steps.append(timedAsk("fullscreen", "Open a game or any app in full screen for 10 minutes",
                              "Come back and press what you saw. If you did not look, or nothing changed, you need not press anything: this question ends by itself after 10 minutes.",
                              choices: ["The bar stayed \(green) the whole time", "The bar went off while I was away", "The bar blinked while I was away",
                                        "The bar changed colour while I was away", "A moving rainbow while I was away",
                                        "I could not open a full-screen app", "Something else", "Not sure"], seconds: 600))
        steps.append(ask("fullscreen-green", "Is the bar still \(green)?", "After ten minutes with another app in front.",
                         choices: greenAgain))
        // 7. Turning the setting off gives the controller back.
        steps.append(ask("setting-off", "Turn off Controller → Let GDHub run the controller, then press Done",
                         "GDHub gives the controller back its own settings.",
                         choices: ["Done", "I could not find it", "It was already off", "Something else", "Not sure"]))
        steps.append(ask("setting-off-bar", "What does the bar show now?", "The setting is off.",
                         choices: ["Nothing, it is off", "A moving rainbow", "\(green), my colour", "Another colour", "It blinks or flickers",
                                   "Something else", "Not sure"]))
        // Under the hold the app stops reading the profile slot, so there is nothing to count presses against: a plain question.
        steps.append(ask("own-colour-back", "Press Profile until the light shows your own colour, then press Done",
                         "GDHub gave the controller back its own settings; it may show a moving rainbow until Profile is pressed. If it already shows your colour, press nothing.",
                         choices: ["Done: my colour is back", "It was already my colour", "It did not come back", "It stays a moving rainbow",
                                   "Something else", "Not sure"]))

        return DevTemplate(
            id: "hold-check", version: 3, title: "GDHub holds the controller (P3)",
            notes: "Run it with Controller → Let GDHub run the controller turned on and the bar \(green) (Start says so when it is not). It checks, "
                + "in this order: the bar stays lit for 2 minutes; each paddle and SAX key reaches the pad as one button; G2, G3 and G4 change "
                + "the Mac's volume and send nothing to the pad; the hold sets up again after the controller is switched off and on, and after "
                + "the Mac sleeps and wakes; after 10 minutes with another app in full screen the bar is still lit; turning the setting off gives "
                + "the controller back. Before you start: the Mac's sound about half and not muted, G2, G3 and G4 at their built-in functions in "
                + "Mapping. The run takes no hold of the controller and changes nothing on it; at the end it asks you to turn the setting off, "
                + "so turn it on again afterwards if you want the hold. The report keeps the hold's state, lapses and set-ups at the start and "
                + "end of every step: read it with scripts/tools/controller-tests.py. About 20 minutes. \(profilesPlanNote) (P3, row 21).",
            underHold: true, requires: DevTemplateRequires(hold: true), steps: steps)
    }
}
