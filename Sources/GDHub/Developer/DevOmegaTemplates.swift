import Foundation

// The Omega's own list in the Developer picker, rows 1 to 9 (docs/plans/omega-plan.md, "Templates" and "Answer lists"). Every row is a
// listening template: only `ask` and `listen` steps, no control, and nothing is ever sent to the controller. The owner names rows by
// number and title, so the titles are exact. The words are plain on purpose: the owner reads every title, detail and answer.

extension DevBuiltins {
    /// The Omega's id in the device list (`omega-device.json`). No code reads it as anything but a name.
    static let omegaID = "omega"

    /// The rows in picker order: the numbers 1 to 9 (row 8 is the G-keys and Profile, with the sound-device watch; row 9 the touchpad's touch).
    static let omegaRowIDs = ["omega-linked", "omega-every-control", "omega-paddles-profiles", "omega-power", "omega-platform-switch",
                              "omega-who-sees", "omega-cable", "omega-gkeys", "omega-touchpad", "omega-keymute", "omega-keys-probe", "omega-keys-only"]

    /// Each listed controller's built-in rows, by device id, in picker order.
    static let listedRowOrders: [String: [String]] = [omegaID: omegaRowIDs]

    /// The listing rows of `device`, or nil when it has none generated here.
    static func listedTemplates(device: String) -> [DevTemplate]? { device == omegaID ? omegaTemplates() : nil }

    static func omegaTemplates() -> [DevTemplate] {
        [omegaLinked(), omegaEveryControl(), omegaPaddlesProfiles(), omegaPower(), omegaPlatformSwitch(), omegaWhoSees(), omegaCable(),
         omegaGKeys(), omegaTouchpad(), omegaKeyMute(), omegaKeysProbe(), omegaKeysOnly()]
    }

    // MARK: The listening scope

    /// Vendor 0x1b1c; the receiver (3A29), its PC position (3A2A) and the cable (3A28); every HID interface of them.
    /// Also the Xbox-protocol ("XInput") USB interface, class 255, subclass 93, protocol 1: in the PC position the receiver and the cable carry the
    /// game pad there, it has no HID side and no driver, and the owner said yes (2026-12-05) to opening it when nothing holds it and reading its
    /// interrupt IN endpoint, nothing more.
    private static let xinputInterface = DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)

    private static let omegaMatch = DevMatch(vendorId: 0x1b1c, productIds: [0x3a29, 0x3a2a, 0x3a28], usbInterfaces: [xinputInterface])

    /// The "who else sees it" row (Omega 6) lists no `usbInterfaces`: GDHub's own tap would hold interface 5 and the row would find nobody
    /// else holding it by its own doing. It reads the HID interfaces only and records who holds the Xbox-protocol interface from the registry.
    private static let omegaHoldersMatch = DevMatch(vendorId: 0x1b1c, productIds: [0x3a29, 0x3a2a, 0x3a28])

    /// The cable row also reads 3A27, the identity another person reports for a controller in PlayStation mode, probably by cable.
    private static let omegaCableMatch = DevMatch(vendorId: 0x1b1c, productIds: [0x3a29, 0x3a2a, 0x3a28, 0x3a27], usbInterfaces: [xinputInterface])

    private static func omegaRow(_ id: String, _ title: String, version: Int = 1, notes: String, watchAudio: Bool = false,
                                 watchUSBHolders: [DevUSBInterfaceMatch]? = nil, match: DevMatch? = nil, typingBox: Bool = false,
                                 steps: [DevStep]) -> DevTemplate {
        DevTemplate(id: id, version: version, title: title, notes: notes, device: omegaID, match: match ?? omegaMatch,
                    watchAudio: watchAudio ? true : nil, watchUSBHolders: watchUSBHolders, typingBox: typingBox ? true : nil, steps: steps)
    }

    private static let listenOnly = "This row only listens. GDHub sends nothing to the controller."

    // MARK: Step helpers

    private static let somethingElse = "Something else"
    private static let notSure = "Not sure"

    /// A question. "Something else" and "Not sure" are always the last two answers; `seconds` makes it a timed question that moves on by
    /// itself (at least six answers).
    private static func omegaAsk(_ id: String, _ title: String, _ detail: String = "", _ answers: [String], seconds: Double? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: title, detail: detail, seconds: seconds)
        var e = DevExpect()
        e.choices = .list(answers + [somethingElse, notSure])
        s.expect = e
        return s
    }

    private static func omegaConsent(_ title: String, _ detail: String) -> DevStep {
        var s = DevStep(id: "consent", kind: .ask, title: title, detail: detail)
        s.consent = true
        return s
    }

    /// A listening window of `seconds` from its Go.
    /// `shows` names the controls of the drawing the step asks for (their ids in `omega-layout.json`), so the page lights them.
    private static func omegaWindow(_ id: String, _ title: String, _ detail: String = "", seconds: Double, shows: [String]? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .listen, title: title, detail: detail, seconds: seconds)
        s.shows = shows
        return s
    }

    /// A press step: it waits for the first press (the window opens on it and lasts 3 s). If nothing shows, it moves on by itself and
    /// that is a finding. The run core adds the sentence that says so, with the time, to the step's detail, so the detail here does not.
    private static func omegaPress(_ id: String, _ title: String, _ detail: String = "", waitSeconds: Double = 10, shows: [String]? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .listen, title: title, detail: detail, seconds: 3)
        var e = DevExpect()
        e.noPressSeconds = waitSeconds
        s.expect = e
        s.shows = shows
        return s
    }

    /// The hands-still step that learns what moves by itself. It comes before the first press step of a row.
    private static func omegaStill(_ id: String = "still") -> DevStep {
        var s = DevStep(id: id, kind: .listen, title: "Hold the controller still in your hands. Do not press anything.",
                        detail: "GDHub learns what moves by itself, so it can tell it from a press.", seconds: 5)
        var e = DevExpect()
        e.learnNoise = true
        s.expect = e
        return s
    }

    // MARK: Words

    private static let outerLeft = "the outer left paddle"
    private static let innerLeft = "the inner left paddle"
    private static let innerRight = "the inner right paddle"
    private static let outerRight = "the outer right paddle"
    private static let leftSide = "the left side button"
    private static let rightSide = "the right side button"
    /// The paddles and the side buttons: id piece, words.
    /// Each with the id of its control in the drawing.
    private static let extras: [(id: String, name: String, control: String)] = [
        ("outer-left", outerLeft, "paddle_outer_left"), ("inner-left", innerLeft, "paddle_inner_left"),
        ("inner-right", innerRight, "paddle_inner_right"), ("outer-right", outerRight, "paddle_outer_right"),
        ("side-left", leftSide, "sax_left"), ("side-right", rightSide, "sax_right")]
    private static let backNote = "The paddles are named as seen from the back."
    private static let skipRemoved = "Skip if it is removed."

    // MARK: Answers (docs/plans/omega-plan.md, "Answer lists"; the last two are added by `omegaAsk`)

    private static let lightColour = ["Off", "Red", "Green", "Blue", "White", "Yellow", "Orange", "Purple or pink"]
    private static let lightAtEnd = ["The same as at the start", "Another colour", "Off", "Blinking"]
    private static let afterKey = ["Nothing I could see", "The Mac's volume changed", "The receiver's own volume changed",
                                   "The microphone muted or unmuted", "A sound in the headset", "The light changed colour",
                                   "The light blinked", "The light went off", "The light went white", "The controller switched off",
                                   "Something on the Mac's screen changed"]
    private static let fitted = ["Fitted", "Removed"]
    private static let endCheck = ["Back as it was", "Still the other identity", "Nothing appears on the Mac", "The controller turned off"]
    private static let afterReplug = ["It worked again at once", "After pressing PS", "Only after switching off and on", "It did not work again"]
    /// The PC position's version of the places list: a digit 1 typed in a program is G1's key reaching it.
    private static let whoSeesPlace = ["Nothing reacted", "Only GDHub's pad reacted", "Only the Omega reacted", "Both reacted (two controllers)",
                                       "A digit 1 was typed in it", "Not installed or not tried", "The Omega stopped working on the Mac"]
    private static let startLightDetail = "Look at the light on the controller now. The row ends by asking you to put it back."
    private static let afterKeyTitle = "what did the Mac, the headset or the light do?"

    private static func soundOutputAsk() -> DevStep {
        omegaAsk("sound-output", "Where does the Mac play sound?", "Look in System Settings ▸ Sound, under Output.",
                 ["The Mac's own speakers", "The SCUF OMEGA receiver", "A headset or other speakers"])
    }

    // MARK: Omega 1

    static func omegaLinked() -> DevTemplate {
        var steps: [DevStep] = []
        steps.append(omegaAsk("platform-switch", "Which way is the platform switch?",
                              "The switch is behind the faceplate. Do not open the faceplate for this row. If you have not opened it, choose that answer.",
                              ["PlayStation", "PC", "I have not opened the faceplate"]))
        steps.append(omegaAsk("connection", "How is the controller connected now?",
                              "These rows need the receiver. If the controller is on the cable or Bluetooth, press Stop.",
                              ["Wireless, with the receiver", "By cable", "Bluetooth"]))
        steps.append(omegaAsk("light-now", "What is the light doing now?", "Look at the light on the controller.",
                              ["Off", "One steady colour", "Blinking", "Changing colours"]))
        steps.append(soundOutputAsk())
        steps.append(omegaAsk("vm-running", "Is Shadow or the Windows VM running?",
                              "Either one can take the receiver away from the Mac.", ["Neither", "Shadow", "The Windows VM", "Both"]))
        steps.append(omegaAsk("unit-settings", "Has this controller's own setup ever been changed?",
                              "For example its paddles, or its profiles.",
                              ["Never changed", "Changed in the SCUF app", "Paddles set on the controller itself",
                               "Bought used, I don't know its history"]))
        steps.append(omegaWindow("lying-still", "Leave the controller lying still on the desk",
                                 "Do not touch it. GDHub sees whether reports keep coming and whether anything moves.", seconds: 10))
        steps.append(omegaStill("hands-still"))
        steps.append(omegaPress("ps-once", "Press PS once", "Press it once and let go.", waitSeconds: 15, shows: ["start"]))
        steps.append(omegaWindow("tilt", "Tilt the controller slowly forward and back, then side to side", seconds: 10))
        steps.append(omegaWindow("left-circle", "Move the left stick slowly round in a full circle, twice", seconds: 10, shows: ["left_stick"]))
        steps.append(omegaWindow("right-circle", "Move the right stick slowly round in a full circle, twice", seconds: 10, shows: ["right_stick"]))
        steps.append(omegaWindow("l2-pull", "Pull L2 slowly all the way in, then let it out slowly", seconds: 8, shows: ["lt"]))
        steps.append(omegaWindow("r2-pull", "Pull R2 slowly all the way in, then let it out slowly", seconds: 8, shows: ["rt"]))
        return omegaRow("omega-linked", "Is the controller linked? (rest, hands, PS)",
                        notes: "\(listenOnly) It checks that GDHub hears the controller through its receiver: first lying still, then in your hands, "
                            + "with PS, a tilt, both sticks and both triggers. It is for finding out whether the first capture had a linked "
                            + "controller, what moves by itself, how fast reports come, and whether they keep coming while the controller is still. "
                            + "It needs the receiver, and it asks six short questions first.",
                        steps: steps)
    }

    // MARK: Omega 2

    static func omegaEveryControl() -> DevTemplate {
        var steps: [DevStep] = []
        steps.append(omegaAsk("light-start", "What colour is the light now?", startLightDetail, lightColour))
        steps.append(omegaAsk("trigger-switches", "Does the controller have trigger stop switches, and are they on?",
                              "They are small switches that shorten how far L2 and R2 pull in. If you do not have them, answer No.",
                              ["Yes, on both triggers", "On one trigger", "No"]))
        steps.append(omegaStill())

        func press(_ id: String, _ what: String, shows: String, _ detail: String = "") -> DevStep {
            omegaPress(id, "Press \(what) once, then let go", detail, shows: [shows])
        }
        for d in ["up", "right", "down", "left"] { steps.append(press("dpad-\(d)", "D-pad \(d)", shows: "dpad_\(d)")) }
        for (id, name, control) in [("cross", "✕ (Cross)", "a"), ("circle", "○ (Circle)", "b"), ("square", "□ (Square)", "x"),
                                    ("triangle", "△ (Triangle)", "y")] {
            steps.append(press(id, name, shows: control))
        }
        steps.append(press("l1", "L1", shows: "lb"))
        steps.append(press("r1", "R1", shows: "rb"))
        steps.append(omegaPress("l2", "Pull L2 all the way, then let go", shows: ["lt"]))
        steps.append(omegaPress("r2", "Pull R2 all the way, then let go", shows: ["rt"]))
        let stopDetail = "Skip if your controller has no trigger stops or you answered No."
        steps.append(omegaPress("l2-stop", "With the trigger stop switched on, pull L2 all the way, then let go", stopDetail, shows: ["lt"]))
        steps.append(omegaPress("r2-stop", "With the trigger stop switched on, pull R2 all the way, then let go", stopDetail, shows: ["rt"]))
        steps.append(omegaPress("l3", "Press the left stick in, then let go", shows: ["l3"]))
        steps.append(omegaPress("r3", "Press the right stick in, then let go", shows: ["r3"]))
        steps.append(press("create", "Create", shows: "view"))
        steps.append(press("options", "Options", shows: "menu"))
        steps.append(omegaPress("ps", "Press PS once, briefly", shows: ["start"]))
        // The touchpad has more than one physical click: one step for each half (the owner, 2026-12-05).
        steps.append(omegaPress("touchpad-left", "Press the left side of the touchpad down once", shows: ["touchpad_left"]))
        steps.append(omegaPress("touchpad-right", "Press the right side of the touchpad down once", shows: ["touchpad_right"]))
        steps.append(omegaWindow("touch-one", "Slide one finger across the touchpad", seconds: 6))
        steps.append(omegaWindow("touch-two", "Slide two fingers across the touchpad", seconds: 6))

        for (id, name, control) in extras {
            steps.append(omegaAsk("fitted-\(id)", "Is \(name) fitted?",
                                  id.hasPrefix("side") ? "It is on the edge of the controller." : backNote, fitted))
            steps.append(omegaPress("press-\(id)", "Press \(name) once", "\(skipRemoved) \(id.hasPrefix("side") ? "" : backNote)"
                .trimmingCharacters(in: .whitespaces), shows: [control]))
        }
        for n in 1...5 {
            steps.append(omegaPress("g\(n)", "Press G\(n) once", shows: ["g\(n)"]))
            steps.append(omegaAsk("after-g\(n)", "After G\(n): \(afterKeyTitle)", "Choose what you saw or heard. Choose Nothing if there was nothing.", afterKey))
        }
        steps.append(omegaAsk("other-button", "Any other button?", "Any button on the controller that this row did not ask for.",
                              ["No other button", "Yes, there is one (the next step listens to it)"]))
        steps.append(omegaPress("other-press", "Press that other button once", "Skip if there is no other button."))
        steps.append(omegaPress("profile", "Press the Profile button once", shows: ["profile"]))
        steps.append(omegaAsk("after-profile", "After the Profile button: \(afterKeyTitle)", "Choose what you saw or heard.", afterKey))
        steps.append(omegaPress("profile-back", "Press the Profile button until the light is the colour it was at the start",
                                "Press it as many times as it takes.", waitSeconds: 30, shows: ["profile"]))
        steps.append(omegaAsk("light-end", "The light at the end", "Look at the light now.", lightAtEnd))
        return omegaRow("omega-every-control", "Every control, one by one (listen only)",
                        notes: "\(listenOnly) You press each control once, one after the other, and GDHub writes down which part of the controller's "
                            + "reports changed. It is for building the table of buttons, and for finding out whether the paddles, side buttons and "
                            + "G keys have reports of their own. After each G key and the Profile button it asks what happened. The Profile "
                            + "button comes last, because each press steps the controller's own profile. At the end you press it until the light "
                            + "is the colour it was at the start.",
                        steps: steps)
    }

    // MARK: Omega 3

    static func omegaPaddlesProfiles() -> DevTemplate {
        var steps: [DevStep] = []
        steps.append(omegaAsk("light-start", "What colour is the light now?", startLightDetail, lightColour))
        steps.append(omegaStill())
        for round in 1...3 {
            for (id, name, control) in extras {
                steps.append(omegaPress("r\(round)-\(id)", "Round \(round) of 3: press \(name) once", "\(skipRemoved) \(backNote)", shows: [control]))
                steps.append(omegaWindow("r\(round)-\(id)-held", "Round \(round) of 3: hold ✕ (Cross) down, press \(name) once, then let go of both",
                                         "\(skipRemoved) \(backNote)", seconds: 6, shows: ["a", control]))
            }
            // G1 to G5 once each: with the owner's SCUF-app setting they send the keys 1 to 5; do they in this profile too?
            for n in 1...5 {
                steps.append(omegaPress("r\(round)-g\(n)", "Round \(round) of 3: press G\(n) once", "", shows: ["g\(n)"]))
            }
            if round < 3 {
                steps.append(omegaPress("r\(round)-profile", "Press the Profile button once", "This moves the controller to its next own profile.", shows: ["profile"]))
                steps.append(omegaAsk("r\(round)-light", "What colour is the light now?", "Look at the light on the controller.", lightColour))
            }
        }
        steps.append(omegaPress("profile-back", "Press the Profile button until the light is the colour it was at the start",
                                "Press it as many times as it takes.", waitSeconds: 30, shows: ["profile"]))
        steps.append(omegaAsk("light-end", "The light at the end", "Look at the light now.", lightAtEnd))
        return omegaRow("omega-paddles-profiles", "Paddles, side buttons and G-keys in each of the controller's own profiles", version: 2,
                        notes: "\(listenOnly) Nothing is programmed on the controller. You press each paddle and side button alone, then with ✕ held, "
                            + "then G1 to G5 once each, in the controller's three own profiles, stepping from one to the next with the Profile "
                            + "button. You put it back to the first colour at the end. It is for finding out whether a paddle has a report of "
                            + "its own or only sends the button it is set to, and whether G1 to G5 still send the keys 1 to 5 in the controller's "
                            + "other two profiles (the PC position, with the switch on PC).",
                        steps: steps)
    }

    // MARK: Omega 4

    static func omegaPower() -> DevTemplate {
        var steps: [DevStep] = []
        steps.append(omegaConsent("This row will ask you to switch the controller off and on, and more",
                                  "It will ask you to: hold L1 and G1 while you switch the controller off, switch it on, leave it until it goes to sleep (up to 12 minutes), "
                                      + "plug in the charging cable, unplug the receiver and plug it back in, and put the Mac to sleep. GDHub only listens. "
                                      + "Stop ends the row with nothing lost."))
        steps.append(omegaAsk("how-off", "How do you switch it off?", "Choose the way you usually do it.",
                              ["Hold PS", "A power switch or button", "It only turns off by itself"]))
        steps.append(omegaStill())
        steps.append(omegaPress("hold-l1-g1", "Press and hold L1 and G1 together. Keep holding them.", "", waitSeconds: 10,
                                shows: ["lb", "g1"]).withSeconds(4))
        steps.append(omegaAsk("off", "Keep holding L1 and G1 and switch the controller off now. Let go of both when it is off.",
                              "Press the answer when it happens. If nothing changes, the question moves on by itself after 20 s.",
                              ["Nothing changed", "The light went off", "The light blinked, then went off", "The light changed colour",
                               "The light stayed on", "It was already off when the step began"], seconds: 20))
        steps.append(omegaAsk("on", "Switch the controller on again.",
                              "Press the answer when it happens. The question moves on by itself after 60 s.",
                              ["The light came on steady", "It blinked, then went steady", "It keeps blinking", "It did not come on",
                               "It was already on"], seconds: 60))
        steps.append(omegaWindow("still-on", "Hold the controller still", "GDHub listens while it is on and still.", seconds: 10))
        steps.append(omegaAsk("sleep", "Put the controller down and wait. Answer when it goes to sleep, or after 12 minutes.",
                              "Leave it alone. Press the answer when the light changes. The question moves on by itself after 12 minutes.",
                              ["Nothing changed in 12 minutes", "The light went off", "The light dimmed", "The light blinked",
                               "The light changed colour", "It was already off"], seconds: 720))
        steps.append(omegaAsk("wake", "Press PS to wake it.", "The question moves on by itself after 60 s.",
                              ["PS woke it", "Another button was needed", "It did not wake", "It was not asleep"], seconds: 60))
        steps.append(omegaAsk("cable-in", "Plug the charging cable into the controller while it stays on the receiver.",
                              "Press the answer when it happens. The question moves on by itself after 60 s.",
                              ["Nothing changed", "A charging light came on", "The light changed colour",
                               "The controller stopped working until unplugged", "The Mac showed a new device"], seconds: 60))
        steps.append(omegaWindow("cable-presses", "Leave the cable in. Press ✕ and G1 a few times",
                                 "Take your time. The record shows which stream carries the presses: the receiver's or the cable's.",
                                 seconds: 10, shows: ["a", "g1"]))
        steps.append(omegaAsk("cable-out", "Unplug the charging cable.", "Press the answer when it is out.",
                              ["Done", "The controller turned off"]))
        steps.append(omegaAsk("replug", "Unplug the receiver, wait 5 seconds, plug it back in, then press PS.",
                              "Press the answer when you have done it. The question moves on by itself after 60 s.", afterReplug, seconds: 60))
        steps.append(omegaAsk("mac-sleep", "Put the Mac to sleep (Apple menu ▸ Sleep), wait 10 seconds, wake it, then press PS.",
                              "Press the answer when you have done it. The question moves on by itself after 2 minutes.", afterReplug, seconds: 120))
        return omegaRow("omega-power", "Off, on, sleep and wake", version: 2,
                        notes: "\(listenOnly) It asks you to hold L1 and G1 while you switch the controller off, switch it on, let it sleep for up "
                            + "to 12 minutes, plug in the charging cable and press ✕ and G1 with the cable in, unplug the receiver and plug it back "
                            + "in, and put the Mac to sleep. It opens by asking whether you agree, and Stop ends it with nothing lost. It is for "
                            + "finding out how GDHub can tell that the controller is there, whether a held button, and G1's key (1, with your "
                            + "SCUF-app setting), stays in the reports when it goes off, whether charging shows, which stream carries the presses "
                            + "when the cable is in, and what makes the receiver reappear. It is for the PC position too (the switch on PC). "
                            + "About 20 minutes.",
                        steps: steps)
    }

    // MARK: Omega 5

    static func omegaPlatformSwitch() -> DevTemplate {
        var steps: [DevStep] = []
        steps.append(omegaConsent("This row will ask you to take the faceplate off and move the PlayStation / PC switch",
                                  "It will ask you to take the faceplate off, move the switch to PC and back, and switch the controller off and on. "
                                      + "GDHub only listens. Stop ends the row with nothing lost."))
        steps.append(omegaAsk("to-pc", "Take the faceplate off, move the platform switch to PC, then switch the controller off and on.",
                              "Press the answer when it is done. The question moves on by itself after 2 minutes.",
                              ["Done, it is on PC", "I could not find the switch", "The controller did not come back on",
                               "It came back with a different light", "Nothing seems to have changed"], seconds: 120))
        steps.append(omegaStill())
        let ifNothing = "If nothing reaches the Mac in this position, the step says so by itself."
        steps.append(omegaPress("cross", "Press ✕ once", ifNothing, shows: ["a"]))
        steps.append(omegaPress("l2", "Pull L2 all the way, then let go", ifNothing, shows: ["lt"]))
        steps.append(omegaPress("paddle", "Press \(outerLeft) once", "\(ifNothing) \(backNote)", shows: ["paddle_outer_left"]))
        steps.append(omegaPress("g1", "Press G1 once", ifNothing, shows: ["g1"]))
        steps.append(omegaAsk("to-ps", "Move the platform switch back to PlayStation, switch the controller off and on, and put the faceplate back.",
                              "Press the answer when it is done. The question moves on by itself after 2 minutes.",
                              ["Done, it is on PlayStation", "I could not find the switch", "The controller did not come back on",
                               "It came back with a different light", "Nothing seems to have changed"], seconds: 120))
        steps.append(omegaAsk("as-was", "Is it as it was?", "Is the controller working on the Mac as it did before the row?", endCheck))
        return omegaRow("omega-platform-switch", "The PlayStation / PC switch",
                        notes: "\(listenOnly) It asks you to take the faceplate off, move the switch to PC, switch the controller off and on, and press "
                            + "a few controls, then to put everything back. It opens by asking whether you agree, and Stop ends it with nothing "
                            + "lost. It is for finding out what the controller looks like to the Mac in the PC position, and whether the extra "
                            + "buttons show separately there.",
                        steps: steps)
    }

    // MARK: Omega 6

    /// The PC position's check of who else opens the Omega's Xbox channel (interface 5 of the receiver). `omegaHoldersMatch` has no
    /// `usbInterfaces`, so GDHub's own tap does not hold the interface during the row, and `watchUSBHolders` makes the run write down,
    /// at the start and at the end of every step, the programs that have it open (registry only).
    static func omegaWhoSees() -> DevTemplate {
        var steps: [DevStep] = []
        steps.append(omegaConsent("Steam, Shadow and GeForce NOW may be started during this row",
                                  "It will ask you to start Steam, Shadow and GeForce NOW one after the other, and to quit each when you are done. "
                                      + "Steam can change the Omega's light by itself. GDHub only listens. Stop ends the row with nothing lost."))
        steps.append(omegaAsk("light-start", "What colour is the light now?", startLightDetail, lightColour))
        steps.append(omegaAsk("system-settings", "Open System Settings ▸ Game Controllers. Is anything listed?",
                              "Press ✕ and G1 a few times while you look. Choose what is listed.",
                              ["Nothing listed", "SCUF Omega listed", "GDHub's pad listed", "Both SCUF Omega and GDHub's pad listed", "Another controller listed"]))
        for (id, name) in [("steam", "Steam"), ("shadow", "Shadow"), ("geforce-now", "GeForce NOW")] {
            steps.append(omegaAsk("start-\(id)", "Start \(name) now and wait until it has opened", "Press the answer when it is open.",
                                  ["Started", "Not installed", "It would not start"]))
            steps.append(omegaWindow("open-\(id)", "Leave \(name) open and hold the controller still",
                                     "GDHub writes down which programs have the Omega's Xbox channel open now.", seconds: 5))
            steps.append(omegaAsk("press-\(id)", "Press ✕ and G1 a few times while you look at \(name)",
                                  "Choose what reacted. GDHub's pad is the one GDHub itself makes.", whoSeesPlace))
            steps.append(omegaAsk("quit-\(id)", "Quit \(name)", "Press the answer when it has closed.",
                                  ["Quit", "It would not quit", "I left it open"]))
        }
        steps.append(omegaAsk("light-end", "The light at the end", "Look at the light now.", lightAtEnd))
        return omegaRow("omega-who-sees", "Who else sees it or holds it (PC position: Mac, Steam, Shadow, GeForce NOW)", version: 2,
                        notes: "\(listenOnly) It is for the PC position (the switch on PC). You start Steam, Shadow and GeForce NOW one after the "
                            + "other, press ✕ and G1 in each and say which places react, then quit it. It also opens by saying that Steam may "
                            + "change the controller's light by itself. GDHub does not open the Omega's Xbox channel in this row, and writes down at "
                            + "the start and at the end of every step which programs have it open. It is for finding out which program takes the "
                            + "Xbox channel, whether input arrives twice, and whether a digit 1 reaches a program when G1 is pressed.",
                        watchUSBHolders: [xinputInterface], match: omegaHoldersMatch, steps: steps)
    }

    // MARK: Omega 7

    static func omegaCable() -> DevTemplate {
        var steps: [DevStep] = []
        steps.append(omegaConsent("This row will ask you to use the USB-C cable",
                                  "It will ask you to move the connection switch to wired and plug the controller into the Mac with the USB-C cable, "
                                      + "then to put it back. GDHub only listens. Stop ends the row with nothing lost."))
        steps.append(omegaAsk("to-cable", "Move the connection switch to wired and plug the controller into the Mac with the USB-C cable.",
                              "Press the answer when it is done. The question moves on by itself after 2 minutes.",
                              ["Done", "The controller turned off", "The Mac showed a message", "Nothing seems to have happened",
                               "I could not find the switch"], seconds: 120))
        steps.append(omegaWindow("presses", "Press ✕, pull L2, press a paddle and press G1, one after the other",
                                 "Take your time. \(backNote)", seconds: 10))
        steps.append(omegaAsk("listed", "Open System Settings ▸ Game Controllers. Is the controller listed?", "",
                              ["Listed as SCUF Omega", "Listed under another name", "Not listed"]))
        steps.append(omegaAsk("to-wireless", "Unplug the cable and move the connection switch back to wireless.",
                              "Press the answer when it is done. The question moves on by itself after 2 minutes.",
                              ["Done", "The controller turned off", "The Mac showed a message", "Nothing seems to have happened",
                               "I could not find the switch"], seconds: 120))
        steps.append(omegaAsk("as-was", "Is it as it was?", "Is the controller working on the Mac as it did before the row?", endCheck))
        return omegaRow("omega-cable", "By USB-C cable",
                        notes: "\(listenOnly) It asks you to move the connection switch to wired, plug the controller into the Mac, press a few "
                            + "controls, and check the Game Controllers list, then to put it back to wireless. It opens by asking whether you agree, "
                            + "and Stop ends it with nothing lost. It is for finding out what the controller looks like to the Mac on the cable.",
                        match: omegaCableMatch, steps: steps)
    }

    // MARK: Omega 8

    /// The G-keys and Profile, listen only, with the sound-device watch (`watchAudio`): in PlayStation mode G2, G3 and G4 are the
    /// headset's volume down, mic mute and volume up, and may show on the Mac as changes of the receiver's sound device. Every
    /// press step is a plain window that runs out by itself, because these keys show no HID press that could open one.
    static func omegaGKeys() -> DevTemplate {
        var steps: [DevStep] = []
        steps.append(omegaAsk("headset", "Is a headset plugged into the controller's 3.5 mm jack?",
                              "G2, G3 and G4 act on a headset plugged into the controller. Answer for what is plugged in now.",
                              ["No", "Yes, a wired headset"]))
        steps.append(soundOutputAsk())
        steps.append(omegaStill())
        steps.append(omegaAsk("light-start", "What colour is the light now?", startLightDetail, lightColour))
        // G4 is volume up and G2 volume down: one press, then three more, each time asking what changed.
        for (n, up, headsetWord) in [(4, "went up", "got louder"), (2, "went down", "got quieter")] {
            steps.append(omegaWindow("g\(n)-one", "Press G\(n) once, then let go", seconds: 6, shows: ["g\(n)"]))
            steps.append(omegaWindow("g\(n)-three", "Press G\(n) three more times, slowly", seconds: 8, shows: ["g\(n)"]))
            steps.append(omegaAsk("after-g\(n)", "What changed when you pressed G\(n)?", "Choose what you saw or heard. Choose Nothing if there was nothing.",
                                  ["Nothing I could see", "The Mac's volume \(up)", "The headset \(headsetWord)", "A sound in the headset",
                                   "The controller's light changed", "Something on the Mac's screen changed"]))
        }
        steps.append(omegaWindow("g3-one", "Press G3 once, then let go", seconds: 6, shows: ["g3"]))
        steps.append(omegaAsk("after-g3", "What did G3 do?", "Choose what you saw or heard. Choose Nothing if there was nothing.",
                              ["Nothing I could see", "A mute light came on", "A mute light went off", "The mic on the Mac was muted",
                               "A sound in the headset"]))
        steps.append(omegaWindow("g3-again", "Press G3 once more", "This puts the mute back as it was.", seconds: 6, shows: ["g3"]))
        steps.append(omegaAsk("mute-back", "Is the mute light as it was at the start?", "Look at the controller. If it has no mute light, say so.",
                              ["Yes, as at the start", "No, it is still on", "No, it is off now", "There is no mute light"]))
        steps.append(omegaWindow("g3-hold", "Hold G3 for 2 seconds, let go, and do that three times",
                                 "Each long press steps the headset's own voice (sidetone): off, medium, high, then off again, so it ends where it began.",
                                 seconds: 12, shows: ["g3"]))
        steps.append(omegaAsk("sidetone", "Did you hear your own voice in the headset change?", "Say something while you listen.",
                              ["No headset plugged in", "Yes, it changed", "No change"]))
        steps.append(omegaWindow("g1-once", "Press G1 once", seconds: 6, shows: ["g1"]))
        steps.append(omegaWindow("g5-once", "Press G5 once", seconds: 6, shows: ["g5"]))
        steps.append(omegaAsk("g1-g5", "Did G1 or G5 do anything?", "Choose what you saw or heard. Choose Nothing if there was nothing.",
                              ["Nothing", "G1 did something", "G5 did something", "Both did"]))
        // Profile last, because each press steps the controller's own profile. Never held: holding it starts the controller's own remap mode.
        steps.append(omegaWindow("profile-once", "Press the Profile button once, then let go", "Do not hold it.", seconds: 6, shows: ["profile"]))
        steps.append(omegaAsk("after-profile", "What changed when you pressed Profile?", "Choose what you saw or heard. Choose Nothing if there was nothing.",
                              ["Nothing I could see", "The light changed colour", "The light blinked", "A sound in the headset",
                               "Something on the Mac's screen changed"]))
        steps.append(omegaWindow("profile-back", "Press the Profile button until the light is the colour it was at the start",
                                 "Press it as many times as it takes, one short press each. Do not hold it.", seconds: 30, shows: ["profile"]))
        steps.append(omegaAsk("light-end", "Is the light as it was at the start?", "Look at the light now.", lightAtEnd))
        return omegaRow("omega-gkeys", "G-keys and Profile: what each one does (listen only)",
                        notes: "\(listenOnly) It also watches, read only, the volume and mute of the Mac's sound devices (the receiver's, and the "
                            + "current output and input) and writes down every change, so GDHub can tell whether G2, G3 and G4 show up there. "
                            + "GDHub changes nothing on the controller and nothing in the Mac's sound. You press G4, G2, G3 (once, once "
                            + "more, then held for 2 seconds three times), G1 and G5, and the Profile button last, because each Profile press "
                            + "steps the controller's own profile: at the end you press it until the light is the colour it was at the start. "
                            + "A headset plugged into the controller's 3.5 mm jack is what G2 to G4 act on.",
                        watchAudio: true, steps: steps)
    }

    // MARK: Omega 9

    /// The touchpad's touch in the PC position: does the keyboard interface's digitizer report (0x02) carry the touch position, and does the
    /// pad move the Mac's pointer? Only touching; the press windows are plain windows that run out by themselves.
    static func omegaTouchpad() -> DevTemplate {
        var steps: [DevStep] = []
        steps.append(omegaStill())
        steps.append(omegaWindow("touch-left", "Rest one finger on the left half of the touchpad without pressing, slide it a little, lift it",
                                 seconds: 5, shows: ["touchpad_left"]))
        steps.append(omegaWindow("touch-right", "Rest one finger on the right half of the touchpad without pressing, slide it a little, lift it",
                                 seconds: 5, shows: ["touchpad_right"]))
        steps.append(omegaWindow("click-left", "Press the left half of the touchpad down once", seconds: 5, shows: ["touchpad_left"]))
        steps.append(omegaWindow("click-right", "Press the right half of the touchpad down once", seconds: 5, shows: ["touchpad_right"]))
        steps.append(omegaWindow("slide", "Slide one finger from left to right across the pad", seconds: 5,
                                 shows: ["touchpad_left", "touchpad_right"]))
        steps.append(omegaAsk("pointer", "Did the Mac's pointer move while you touched the pad?", "Look at the pointer on the Mac's screen.",
                              ["It did not move", "It moved with my finger", "It jumped", "It clicked something"]))
        return omegaRow("omega-touchpad", "The touchpad's touch",
                        notes: "\(listenOnly) You touch the touchpad's left half, its right half, press each half down, and slide one finger "
                            + "across, and say whether the Mac's pointer moved. It is for finding out whether the PC position (the switch on PC) "
                            + "reports where the finger is (the keyboard interface's digitizer report 0x02), so that the two halves can be told "
                            + "apart, and whether the pad moves the Mac's pointer.",
                        steps: steps)
    }

    // MARK: Omega 10

    /// The Omega's receiver in the HID keyboard interface only: the row does not take the Xbox-protocol interface from the engine's reader (it reads
    /// nothing of it), so the engine's own key silence for the owner's bindings stays as it is while the row runs.
    private static let omegaKeyboardMatch = DevMatch(vendorId: 0x1b1c, productIds: [0x3a2a])

    /// What every question of this row lists, in the plan's order (docs/plans/omega-plan.md V3.5, P2); `omegaAsk` adds "Something else" and "Not sure".
    private static let typedAnswers = ["Nothing was typed", "\"1\" was typed once", "\"1\" kept repeating until I pressed a key",
                                       "\"1\" kept repeating after that", "The key list showed nothing"]

    private static func keyMuteOps(_ on: Bool) -> [DevControllerOpSpec] {
        on ? [DevControllerOpSpec(op: "keyMute", controls: ["g1"], device: omegaID)] : [DevControllerOpSpec(op: "keyMuteEnd", device: omegaID)]
    }

    /// The key silence's check (V3.5, P2): "Keys 1-5 switched off for G1". The only Omega row that changes something on the Mac: the engine switches
    /// G1's key off on the receiver's keyboard service, only G1's, only for the run, and puts it back at the end, on Stop, on Back past the step, when the
    /// app closes (and when the connection ends, by itself). A text box in the instruction box holds the focus so G1's key lands in it.
    static func omegaKeyMute() -> DevTemplate {
        var steps: [DevStep] = []
        steps.append(omegaConsent("This row switches a key off on the Mac for a while",
                                  "It changes a Mac setting (it is not listen-only): the key that G1 types, 1, is switched off on the Omega's receiver, only for G1 and only while the row runs. "
                                      + "GDHub puts it back at the end, on Stop, on Back past its step, and when the app closes. Your own keyboard is never touched. "
                                      + "If G1 is mapped in the Omega's profile its key is already off: say so in the first answer."))
        func box(_ id: String, _ title: String, _ detail: String = "", seconds: Double = 8, ops: [DevControllerOpSpec]? = nil) -> DevStep {
            var s = omegaWindow(id, title, detail, seconds: seconds, shows: ["g1"])
            s.controller = ops
            return s
        }
        func typed(_ id: String, _ title: String) -> DevStep {
            omegaAsk(id, title, "Look at the text box: it shows what the Mac received. Choose what happened.", typedAnswers)
        }
        steps.append(box("before", "Click the text box, then press G1 once", "Nothing is switched off yet."))
        steps.append(typed("typed-before", "What did the box get?"))
        steps.append(box("set", "GDHub has switched G1's key off. Press G1 once", "Click the text box first if it lost the focus.", ops: keyMuteOps(true)))
        steps.append(typed("typed-set", "What did the box get?"))
        steps.append(box("hold-for-set", "Press G1 and keep it held down", "Do not let go until the next screen asks you to.", seconds: 6))
        steps.append(box("set-while-held", "GDHub switches the key off now, while G1 is held. Keep holding for 3 seconds, then let go",
                         "GDHub waits for you to let go before it changes anything.", seconds: 8, ops: keyMuteOps(true)))
        steps.append(typed("typed-set-held", "What did the box get while you held G1?"))
        steps.append(box("hold-for-clear", "Press G1 and keep it held down", "Do not let go until the next screen asks you to.", seconds: 6))
        steps.append(box("clear-while-held", "GDHub puts the key back now, while G1 is held. Keep holding for 3 seconds, then let go",
                         "GDHub waits for you to let go before it changes anything.", seconds: 8, ops: keyMuteOps(false)))
        steps.append(typed("typed-clear-held", "What did the box get while you held G1?"))
        steps.append(box("after", "Press G1 once more", "The key is back as it was."))
        steps.append(typed("typed-after", "What did the box get?"))
        return omegaRow("omega-keymute", "Keys 1–5 switched off for G1 (changes a Mac setting; not listen-only)",
                        notes: "This row is not listen-only: it changes a Mac setting. The engine switches off the key that G1 types (1) on the Omega's receiver, "
                            + "only G1's and only while the row runs, then puts it back. It asks first, shows a text box that holds the keyboard focus so G1's key lands "
                            + "in it, and checks that nothing sticks down when G1 is held while the setting is made or cleared (GDHub waits for the key to be let go "
                            + "first). The setting is cleared on Stop, on Back past its step, at the end of the row and when the app closes. Needs the installed GDHub "
                            + "with its background engine. Your own keyboard is never touched, and nothing is sent to the controller.",
                        match: omegaKeyboardMatch, typingBox: true, steps: steps)
    }

    // MARK: Omega 11 (the plans call it "Omega 15", K1)

    /// The keys driver's hands-on part (docs/plans/omega-keys-driver-plan.md, K1b: K1's checks inside GDHub's own driver; Q1 to Q8, and the mapping plan's
    /// Q9 to Q19): the app arms the receiver-keys driver, the owner switches the controller off and on so the claim happens at the link, presses every control
    /// of the receiver's keyboard and game-pad channels, and says what the Mac, GDHub's mapping and GeForce NOW did. While the driver holds the receiver (from the first off/on to the second) the app's own listener gets no reports at all, so every
    /// hands-on step in between is a question, never a listen step (a listen step could never start); the disarm rides on the second off/on's entry. Each of those
    /// steps starts with a `keysProbeStatus` op, so the report holds the driver's own count at that point (who holds the interfaces, packets per byte 0 and interface, gaps,
    /// errors, events). Consent is asked once, at the start: while armed the driver takes the receiver's keys from every other program AND from GDHub's own
    /// engine (its mapping and its pad output stop), until the row disarms it and the controller is switched off and on. There is no crash step: the real
    /// driver has no crash selector. Nothing is ever sent to the controller.
    static let keysProbeTitle = "Driver probe: who gets the receiver's keys"

    static func omegaKeysProbe() -> DevTemplate {
        func op(_ name: String, buffers: Int? = nil) -> DevControllerOpSpec { DevControllerOpSpec(op: name, buffers: buffers) }
        func with(_ step: DevStep, _ ops: [DevControllerOpSpec]) -> DevStep {
            var s = step
            s.controller = ops
            return s
        }
        let status = [op("keysProbeStatus")]
        let offOnAnswers = ["Done, it came back", "It did not come back", "It came back with a different light", "It came back only after pressing PS",
                            "The Mac showed a message"]
        var steps: [DevStep] = []
        steps.append(omegaConsent("This row arms GDHub's own driver to take the receiver's keys from every other program, and from GDHub itself",
                                  "While the driver is armed and the controller is switched off and on, only the driver reads the receiver's keyboard and game-pad "
                                      + "channels. No other program gets the Omega's keys (typing, volume, GeForce NOW), and GDHub's own mapping and pad "
                                      + "output stop too: the engine loses interface 1's keys and interface 5's pad until the row disarms the driver and you switch the "
                                      + "controller off and on. They then come back. The driver only reads and sends nothing to the controller. The row disarms it at the "
                                      + "end, on Stop and when the app closes. Stop ends the row with nothing lost."))
        steps.append(with(omegaAsk("controller-on", "Is the Omega on and linked, with the switch on PC?",
                                   "GDHub reads the driver first, before arming it. If the driver does not have the receiver-keys path yet the row says so and goes on.",
                                   ["Yes, on and linked", "It is off", "The switch is on PlayStation", "The light is blinking"]), status))
        steps.append(with(omegaWindow("arm", "GDHub arms its driver now. Leave the controller alone for a moment",
                                      "The driver will take interface 1 and interface 5 of the receiver the next time the controller links.", seconds: 4),
                          [op("keysProbeArm", buffers: 2)]))
        steps.append(omegaAsk("off-on", "Switch the controller off, wait 5 seconds, then switch it on.",
                              "Press the answer when it is linked again. The question moves on by itself after 2 minutes.", offOnAnswers, seconds: 120))
        // The driver holds the receiver from the first off/on until the second one, so the app's own listener gets no reports at all in between: every
        // hands-on step there is a question (a listen step would wait for reports only the armed driver gets). The driver's count is read at each entry.
        let held = "The driver holds the receiver now, so this screen shows nothing moving; GDHub reads the driver's count instead. Answer when you have done it."
        let doneAnswers = ["Done, nothing happened on the Mac", "Done, something happened on the Mac or in GDHub", "I could not do it"]
        steps.append(with(omegaAsk("side-buttons", "Press the left side button, then the right side button, once each", held, doneAnswers), status))
        steps.append(with(omegaAsk("paddles", "Press each of the four paddles once, from the outer left to the outer right", held, doneAnswers), status))
        steps.append(with(omegaAsk("g-keys", "Press G1, G2, G3, G4 and G5 once each", held, doneAnswers), status))
        steps.append(with(omegaAsk("touchpad", "Rest a finger on the touchpad, slide it a little, lift it, then press the pad down once", held, doneAnswers), status))
        steps.append(with(omegaAsk("stick", "Move the left stick slowly round in a full circle, twice", held, doneAnswers), status))
        steps.append(with(omegaAsk("press-a", "Press A once, then let go", held, doneAnswers), status))
        steps.append(with(omegaAsk("mapping-held", "Press a side button, a paddle and a G-key. Did anything happen, in GDHub or on the Mac?",
                                   "While the driver holds the receiver, nothing should reach GDHub's mapping or any program.",
                                   ["Nothing happened", "GDHub's mapping did something", "A key was typed or a Mac key acted", "The Mac's volume or mute changed"]), status))
        steps.append(omegaAsk("volume", "Press G2 and G4 once each. Did the Mac's volume change?", "Look at the volume in the menu bar or in System Settings ▸ Sound.",
                              ["The Mac's volume did not change", "It went down on G2 and up on G4", "It changed, but not the way I pressed",
                               "The mute switched", "The headset changed instead"]))
        steps.append(omegaAsk("geforce-now", "Open GeForce NOW in a stream and press a paddle, a side button and a G-key. Did the stream get an extra key?",
                              "Look at what the game or the stream's key display shows.",
                              ["GeForce NOW is not installed or not open", "No extra key arrived", "An extra key arrived in the stream", "The stream got a key twice",
                               "GeForce NOW stopped seeing the Omega"]))
        steps.append(omegaAsk("sleep", "(Optional) Put the Mac to sleep, wake it, and wait for the controller to link again.",
                              "Skip this by answering the second one. The question moves on by itself after 5 minutes.",
                              ["Done, the controller came back", "I skipped this step", "The controller did not come back",
                               "The controller came back only after switching it off and on", "The Mac did not wake properly"], seconds: 300))
        steps.append(with(omegaAsk("after-sleep", "Press a paddle and a G-key once each",
                                   "The driver holds the receiver, so this screen shows nothing moving; GDHub reads the driver's count to see whether the claim and the reads survived the sleep. Answer when you have done it.",
                                   ["Done, nothing happened on the Mac", "Done, something happened on the Mac or in GDHub", "I skipped the sleep step"]), status))
        // the disarm runs on entry, before the owner switches off: the next link is left to Apple's driver
        steps.append(with(omegaAsk("off-on-apple", "Switch the controller off, wait 5 seconds, then switch it on.",
                                   "GDHub has just disarmed the driver. This off and on gives the receiver back to Apple's driver and to GDHub. Press the answer when it is linked again. The question moves on by itself after 2 minutes.",
                                   offOnAnswers, seconds: 120), status + [op("keysProbeDisarm")]))
        steps.append(with(omegaWindow("apple-back", "Press G1 once and a paddle once",
                                      "GDHub reads the driver: did it leave the interfaces alone this time, so that Apple's driver took them?", seconds: 8,
                                      shows: ["g1", "paddle_outer_left"]), status))
        steps.append(with(omegaAsk("mapping-back", "Press a side button, a paddle and a G-key again. Do they do their GDHub mapping again?",
                                   "The receiver is back with Apple's driver and GDHub.",
                                   ["Yes, as before", "Some do, some don't", "Nothing happens", "A key was typed or a Mac key acted instead"]), status))
        steps.append(with(omegaAsk("as-was", "Is it as it was?", "Is the controller working on the Mac as it did before the row?", endCheck), status))
        return omegaRow("omega-keys-probe", keysProbeTitle, version: 2,
                        notes: "This row is not listen-only: it arms the receiver-keys part of GDHub's own driver, which then takes the receiver's keyboard and game-pad "
                            + "channels from every other program, and from GDHub's own mapping and pad output, while it is armed. It asks first, only reads, and sends "
                            + "nothing to the controller. You switch the controller off and on so the claim happens at the link, press every control once, and say what "
                            + "the Mac, GDHub's mapping and GeForce NOW did; GDHub writes down the driver's own count at each step. Then it disarms the driver "
                            + "and you switch off and on again, which gives the keys, the mapping and the pad back. It needs the driver installed with the receiver-keys "
                            + "path and the controller in the PC position. It is for finding out whether GDHub's driver can hold the receiver's keys.",
                        match: omegaKeyboardMatch, steps: steps)
    }

    // MARK: Omega 12 (K2d)

    /// K2d of docs/plans/omega-keys-driver-plan.md: the hands-on test of the keys path the app uses for real (not the measuring row's raw arm). After the owner's yes
    /// the app switches the Omega's keys to GDHub's driver (`keysPath driver`, the `omegaKeysPath` key the engine polls); the owner switches the controller off
    /// and on so the driver takes the keys at the link; then every control is checked against GDHub's own mapping only. While the driver holds the keyboard
    /// channel the app's own listener gets nothing, so every step between the two off/ons is a question, never a listen step, and each reads the engine's
    /// word on the keys source (`keysPathStatus`). The switch goes back to shared on the second off/on's entry, on Stop, on Back past the switch step and
    /// when the app closes. Nothing is ever sent to the controller.
    static let keysOnlyTitle = "Keys only through GDHub"

    static func omegaKeysOnly() -> DevTemplate {
        func op(_ name: String, path: String? = nil) -> DevControllerOpSpec { DevControllerOpSpec(op: name, path: path) }
        func with(_ step: DevStep, _ ops: [DevControllerOpSpec]) -> DevStep {
            var s = step
            s.controller = ops
            return s
        }
        let status = [op("keysPathStatus")]
        let offOnAnswers = ["Done, it came back", "It did not come back", "It came back with a different light", "It came back only after pressing PS",
                            "The Mac showed a message"]
        let held = "GDHub's driver holds the keys now, so this screen shows nothing moving; GDHub reads what the engine says instead. Answer when you have done it."
        // The page's keys line, as the mockup words it (docs/mockups/k2-keys-status.html): rows 1, 3, 4, 5, 6 and 7. Row 4's build numbers differ from Mac to Mac.
        let lineAnswers = [OmegaKeysSituation.driver, .nextConnect, .driverTooOld(installed: nil, needed: nil), .checkingReceiver, .newFirmware, .stalled]
            .compactMap { $0.texts.page?.replacingOccurrences(of: "?", with: "…") } + ["No keys line"]
        var steps: [DevStep] = []
        steps.append(omegaConsent("This row makes GDHub's own driver take the Omega's keys from every other program",
                                  "While the switch says GDHub's driver and the controller has been switched off and on, only GDHub's driver reads the Omega's keyboard channel. "
                                      + "Only GDHub's mapping reaches the Mac: no other program gets the paddles, side buttons, G-keys or touchpad (typing, volume, GeForce NOW). "
                                      + "Nothing is sent to the controller. The row switches back to shared at the end, on Stop, on Back past the switch and when the app closes; "
                                      + "an off and on of the controller then gives the keys back to macOS."))
        steps.append(with(omegaAsk("controller-on", "Is the Omega on and linked, with the switch on PC?",
                                   "GDHub reads what the engine says of the keys first, before switching anything.",
                                   ["Yes, on and linked", "It is off", "The switch is on PlayStation", "The light is blinking"]), status))
        steps.append(with(omegaAsk("off-on-driver", "Switch the controller off, wait 5 seconds, then switch it on.",
                                   "GDHub has just switched the keys to its driver. This off and on lets the driver take them at the link. Press the answer when it is linked again. The question moves on by itself after 2 minutes.",
                                   offOnAnswers, seconds: 120), [op("keysPath", path: "driver")]))
        steps.append(with(omegaAsk("keys-line", "What does the Omega's page say on its keys line?",
                                   "Developer mode shows it under the status line of the Omega's page. Choose the words that match, or the last answer if there is no line.",
                                   lineAnswers), status))
        steps.append(with(omegaAsk("buttons", "Press the left and right side buttons, the four paddles and G1 to G5 once each. Does each do its GDHub mapping, exactly once?",
                                   held,
                                   ["Yes, each did its mapping once", "Some did nothing", "Some did their mapping twice", "A key was typed or a Mac key acted as well",
                                    "Nothing happened at all"]), status))
        steps.append(with(omegaAsk("volume", "Press G2 and G4 once each. Does the volume change as GDHub maps it, one step per press?",
                                   "Look at the volume in the menu bar or in System Settings ▸ Sound. Two steps per press means the Omega's own key leaked.",
                                   ["One step per press, as GDHub maps it", "Two steps per press (the key leaked)", "The volume did not change", "It changed, but not the way I pressed",
                                    "The mute switched", "The headset changed instead"]), status))
        steps.append(with(omegaAsk("shifters", "Hold a paddle shifter and press a face button, then hold a TrackPad Shifter and press a face button. Does the face button do the shifted mapping?",
                                   held,
                                   ["Both gave the shifted mapping", "Only the paddle shifter worked", "Only the TrackPad Shifter worked", "Neither worked",
                                    "The face button did its normal mapping", "I have no shifter set up"]), status))
        steps.append(with(omegaAsk("touchpad", "Use the touchpad as you do: rest a finger, slide it, lift it, press it down once.",
                                   held,
                                   ["It works as it did before", "The pointer jumps or lags", "Nothing happens", "A click or a scroll stuck", "It moves or clicks more than I did"]), status))
        steps.append(with(omegaAsk("hold-paddle", "Hold a paddle for 3 seconds and let go. Does anything stay held?",
                                   held,
                                   ["Nothing stayed held", "A key stayed held", "A mouse button stayed held", "The paddle's action stayed on"]), status))
        steps.append(with(omegaAsk("geforce-now", "Open GeForce NOW in a stream and press a paddle, a side button and a G-key. Does the stream get only GDHub's mapping?",
                                   "Look at what the game or the stream's key display shows. No extra key should arrive.",
                                   ["GeForce NOW is not installed or not open", "Only GDHub's mapping arrived", "An extra key arrived in the stream", "The stream got a key twice",
                                    "GeForce NOW stopped seeing the Omega"]), status))
        steps.append(with(omegaAsk("sleep", "(Optional) Put the Mac to sleep, wake it, and wait for the controller to link again.",
                                   "Skip this by answering Skipped. The question moves on by itself after 5 minutes.",
                                   ["Done, the controller came back", "Skipped", "The controller did not come back",
                                    "The controller came back only after switching it off and on", "The Mac did not wake properly"], seconds: 300), status))
        steps.append(with(omegaAsk("after-sleep", "Press a paddle and a G-key once each",
                                   "GDHub's driver holds the keys, so this screen shows nothing moving; GDHub reads what the engine says to see whether the keys survived the sleep. Answer when you have done it.",
                                   ["Each did its GDHub mapping once", "Some did nothing", "A key was typed or a Mac key acted as well", "Skipped"]), status))
        // the switch goes back to shared on entry, before the owner switches off: the next link is left to Apple's driver
        steps.append(with(omegaAsk("off-on-shared", "Switch the controller off, wait 5 seconds, then switch it on.",
                                   "GDHub has just switched the keys back to shared. This off and on gives them back to macOS and to GDHub's mapping. Press the answer when it is linked again. The question moves on by itself after 2 minutes.",
                                   offOnAnswers, seconds: 120), status + [op("keysPath", path: "shared")]))
        steps.append(with(omegaAsk("mapping-back", "Press a side button, a paddle and a G-key. Does the mapping work as before?",
                                   "The keys are back with macOS and GDHub.",
                                   ["Yes, as before", "Some do, some don't", "Nothing happens", "A key was typed or a Mac key acted instead"]), status))
        steps.append(with(omegaAsk("as-was", "Is it as it was?", "Is the controller working on the Mac as it did before the row?", endCheck), status))
        return omegaRow("omega-keys-only", keysOnlyTitle,
                        notes: "This row is not listen-only: it switches the Omega's keys to GDHub's own driver (the switch in the Driver menu), which then takes the keyboard "
                            + "channel from every other program at the next link. It asks first, only reads, and sends nothing to the controller. You switch the "
                            + "controller off and on so the driver takes the keys, check every control against GDHub's mapping alone, and say what the Omega's page, the "
                            + "volume, the shifters, the touchpad and GeForce NOW did; GDHub writes down the engine's word on the keys at each step. Then it switches back to "
                            + "shared and you switch off and on again, which gives the keys back. It needs the installed driver with the receiver-keys path and the controller "
                            + "in the PC position.",
                        match: omegaKeyboardMatch, steps: steps)
    }
}

private extension DevStep {
    func withSeconds(_ s: Double) -> DevStep {
        var c = self
        c.seconds = s
        return c
    }
}
