import Foundation

// Picker rows 13-18: the controller's own tests H1-H6 (docs/plans/controller-tests-plan.md, "K3"). Each is a Developer-mode
// template with `controller` ops, so the run takes the controller with the owner's yes, records, and gives it back.

extension DevBuiltins {
    static func controllerTests(layout: ControlLayout, lights: LightsDescription) -> [DevTemplate] {
        let profile = (lights.profile?.button).flatMap { layout.control(id: $0) } ?? layout.control(id: "profile")
        return [hwRead(), hwLights(profile: profile), hwSoftwareMode(profile: profile), hwProfileToApp(profile: profile), hwGKeysToApp(), hwAfterPowerOff(profile: profile)]
    }

    // MARK: Step helpers

    private static func op(_ name: String, led: Int? = nil, color: String? = nil, others: String? = nil, all: String? = nil,
                           controls: [String]? = nil, on: Bool? = nil, expectRefusal: Bool? = nil) -> DevControllerOpSpec {
        DevControllerOpSpec(op: name, led: led, color: color, others: others, all: all, controls: controls, on: on,
                            expectRefusal: expectRefusal)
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

    private static func profileBack(_ profile: ControlLayout.Control?, id: String = "profile-back", restore: Bool = true) -> [DevStep] {
        guard let profile else { return [] }
        var s = profileStep(for: profile)
        s.id = id
        s.controller = restore ? [op("restore")] : nil
        return [s]
    }

    private static let rainbowNote = "After the controller is given back it shows its own moving rainbow until Profile is pressed once round, "
        + "so the test ends with that."

    /// What a press step that may legitimately see nothing tells the owner (`expect.noPressSeconds` is 10).
    private static let noPressText = "If nothing happens, wait: this step moves on by itself after 10 s."

    /// What the light did on the press just made: the answers of every light question of H4 and H6, the "nothing happened" ones
    /// near the top.
    private static let lightAnswers = ["Changed colour", "Nothing happened", "Went off", "A moving rainbow", "Something else", "Not sure"]

    private static let planNote = "Plan: docs/plans/controller-tests-plan.md"

    // MARK: H1

    static func hwRead() -> DevTemplate {
        DevTemplate(
            id: "hw-read", title: "Controller settings: read only (H1)",
            notes: "Reads the controller's mode and its key-assignment table and writes nothing (no consent question, nothing to put back). "
                + "Run it first: it shows whether the key table can be read, which is the copy the key tests put back. \(planNote) (H1).",
            recordReceiver: true,
            steps: [ask("read", "The controller's settings were read", "Nothing was changed on the controller.", choices: ["OK"],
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
                choices: ["A light changed", "Nothing changed"],
                ops: [op("lights", led: 0, color: "#ffffff", others: "#000000", expectRefusal: true)]),
            ask("software-mode", "Did the lights change when the controller went into software mode?", "Nothing else was asked for yet.",
                choices: ["They went dark", "They changed colour", "No change"], ops: [op("softwareMode"), op("readMode")]),
        ]
        let places = ["All lights off", "Light bar", "G2 label", "G3 label", "G4 label", "Battery bolt", "Profile button",
                      "More than one", "Somewhere else"]
        for i in 0..<leds {
            steps.append(ask("led-\(i)", "Which light is lit?", "One LED is white and every other LED is dark (LED \(i + 1) of \(leds)).",
                             choices: places, ops: [op("lights", led: i, color: "#ffffff", others: "#000000")]))
        }
        steps.append(ask("all-magenta", "Are all the lights magenta?", "Every LED was set to magenta.",
                         choices: ["Yes, all of them", "Some of them", "No, the lights are off", "No, another colour"],
                         ops: [op("lights", all: "#ff00ff")]))
        steps.append(ask("given-back", "Is the light back to \(DevProfileText.startPlaceholder)?",
                         "The app gave the controller back its own settings.",
                         choices: ["Yes", "No, a moving rainbow", "No, still magenta", "No, another colour", "It is dark"],
                         ops: [op("restore")]))
        steps += profileBack(profile, restore: false)
        return DevTemplate(
            id: "hw-lights", version: 3, title: "Controller lights: which LED is which (H2)",
            notes: "Lights the controller's nine LEDs one at a time from the app, so each LED can be tied to a light on the controller (U1), "
                + "and checks whether a colour needs software mode and whether the profile colour comes back afterwards (U2). Nothing is "
                + "changed before Go on; everything is put back at the end. \(rainbowNote) \(planNote) (H2).",
            recordReceiver: true, steps: steps)
    }

    // MARK: H3

    static func hwSoftwareMode(profile: ControlLayout.Control?) -> DevTemplate {
        let magenta = op("lights", all: "#ff00ff")
        return DevTemplate(
            id: "hw-software-mode", version: 3, title: "Controller software mode: how long it lasts (H3)",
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
                ask("alone", "Press Now when the lights stop being magenta",
                    "Software mode with no keep-alive from the app. Leave the controller alone; this waits up to 10 minutes.",
                    choices: ["Now"], ops: [op("softwareMode"), magenta, op("heartbeat", on: false), op("quiet", on: true)], seconds: 600),
                ask("after-alone", "Are the lights magenta now?", "The app read the controller's mode.",
                    choices: ["Yes, magenta", "No, back to its own colour", "No, the lights are off"],
                    ops: [op("readMode"), op("quiet", on: false)]),
                ask("with-keepalive", "Press Now if the lights stop being magenta",
                    "Software mode with the app's keep-alive every 10 s. This waits 3 minutes.",
                    choices: ["Now"], ops: [op("softwareMode"), magenta, op("heartbeat", on: true)], seconds: 180),
                recording("during-a", "a", times: 2, "Press A twice", "The controller is in software mode."),
                recording("during-paddle", "paddle_outer_right", times: 2, "Press Paddle outer right twice", "The controller is in software mode."),
                ask("given-back", "Is the light back to \(DevProfileText.startPlaceholder)?", "The app gave the controller back its own settings.",
                    choices: ["Yes", "No, a moving rainbow", "No, still magenta", "No, the lights are off", "No, another colour"],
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
            id: "hw-profile-to-app", version: 2, title: "Controller keys: Profile handed to the app (H4)",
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
                choices: ["Yes", "No", "Not sure"]),
            works,
        ]
        return DevTemplate(
            id: "hw-gkeys-to-app", version: 2, title: "Controller keys: G2, G3, G4 set the other way (H5)",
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
            id: "hw-after-power-off", version: 2, title: "Controller keys: after switching off (H6)",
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
}
