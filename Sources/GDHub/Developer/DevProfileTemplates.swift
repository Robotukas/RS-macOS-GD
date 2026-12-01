import Foundation

// Picker rows 22 to 25 (docs/plans/app-profiles-plan.md, "Templates"): the owner's checks of switching profiles and of keys and mouse.
//   22 `profiles-switch`     Profile and Profile + G1...G5, on a test set of three profiles
//   23 `profiles-front-app`  the app in front picks the profile (the test set bound to Finder)
//   24 `profiles-combo-fast` Profile + G2 as fast as you can: the volume does not move, the pad gets nothing from G2
//   25 `keys-mouse-reach`    where the engine's keys and mouse reach (TextEdit, GeForce NOW with Direct mouse input on and off, Notepad in Shadow)
// Rows 22 to 24 run under the hold (`underHold`, `requires.hold`) and begin the engine's test set with the `testSet` op (Red, Blue, White; Blue sends
// B as A), so the owner's own profiles are never touched: the set ends with the run, with the run's connection, and after a crash at the engine's next
// start. The pad is judged by the run (a recorded press), the bar by a question. Row 25 needs the engine's `keysAllowed` (`requires.keys`).
// Every question lists every outcome in plain words (the owner's rule of 2026-11-30): a "nothing happened" answer near the top, then each kind of
// result, then "Something else" and "Not sure"; the typed-answer box is part of every ask. Nothing is named by an internal id.

extension DevBuiltins {
    static func profileTests(layout: ControlLayout) -> [DevTemplate] {
        [profilesSwitch(layout: layout), profilesFrontApp(layout: layout), profilesComboFast(layout: layout), keysMouseReach()]
    }

    // MARK: Answers

    private static let closing = ["Something else", "Not sure"]
    private static let barOdd = ["Went off", "A moving rainbow", "Changed to another colour", "Blinks or flickers"]
    static let finderBundleID = "com.apple.finder"

    /// What the bar shows with nothing to compare with (the first question and the last): "nothing happened" is the owner's own colour, or none of
    /// the test ones.
    private static let barAtStart = ["Green, my own colour: the test profiles did not start", "Red", "Blue", "White", "Off", "A moving rainbow",
                                     "Another colour", "It blinks or flickers"] + closing

    /// What the bar did since the question before (every kind of change, "nothing changed" first).
    private static let barChange = ["Nothing changed: it is the colour it was", "Changed to Red", "Changed to Blue", "Changed to White",
                                    "Changed to Green, my own colour"] + barOdd + closing

    /// After the test profiles are put back.
    private static let barAtEnd = ["Still a test colour (Red, Blue or White)", "My own colour is back", "Off", "A moving rainbow", "Another colour",
                                   "It blinks or flickers"] + closing

    // MARK: Step helpers

    private static func engineAsk(_ id: String, _ title: String, _ detail: String, choices: [String], ops: [DevControllerOpSpec] = []) -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: title, detail: detail)
        var e = DevExpect()
        e.choices = .list(choices)
        s.expect = e
        if !ops.isEmpty { s.controller = ops }
        return s
    }

    /// A press judged on the pad: it must give exactly `buttons` (none: the pad stays quiet).
    private static func padPress(_ id: String, _ controls: [String], title: String, detail: String, buttons: [String], times: Int = 1,
                                 seconds: Double = 8, background: [String]? = nil, volume: DevVolumeExpectation? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .digital, controls: controls, title: title, detail: detail, seconds: seconds,
                        releaseSeconds: volume == nil ? nil : 1)
        var e = DevExpect()
        e.items = DevExpectedItems(buttons: buttons)
        e.times = times
        e.background = background
        e.volume = volume?.rawValue
        s.expect = e
        return s
    }

    /// The question about the bar after a switch.
    private static func barAsk(_ id: String, _ title: String, _ detail: String = "Look at the light bar on the controller.",
                               choices: [String] = barChange) -> DevStep {
        engineAsk(id, title, detail, choices: choices)
    }

    private static func profilePress(_ id: String, title: String = "Press Profile once, a short press", detail: String) -> DevStep {
        padPress(id, ["profile"], title: title, detail: detail, buttons: [])
    }

    private static func profileJump(_ id: String, g: String, label: String, detail: String) -> DevStep {
        padPress(id, ["profile", g], title: "Hold Profile, press \(label), let go of both",
                 detail: "Press and hold Profile first, then press \(label), let go of \(label), then let go of Profile. \(detail) The pad gets nothing from \(label).",
                 buttons: [], background: ["profile"])
    }

    private static let setNote = "The test profiles are the engine's own set (Red, Blue and White; Blue sends B as A): your own profiles, the profile in force "
        + "and your profiles file are not touched, and they come back at the end of the run, when GDHub is quit, and after a crash."

    // MARK: Row 22

    /// Row 22 `profiles-switch`: short presses step and wrap; Profile + G1 to G3 jump (G4 has no profile to jump to); each step asks what the bar
    /// shows, and the pad is judged on B (Blue sends it as A).
    static func profilesSwitch(layout: ControlLayout) -> DevTemplate {
        func label(_ id: String) -> String { layout.control(id: id)?.label ?? id }
        let steps: [DevStep] = [
            engineAsk("start", "The three test profiles are in: Red, Blue and White. What colour is the bar?",
                      "Look at the light bar on the controller. Red is the first of the three.", choices: barAtStart,
                      ops: [DevControllerOpSpec(op: "testSet")]),
            padPress("b-red", ["b"], title: "Press B once", detail: "Red is in force and sends B as it is: the pad shows B.", buttons: ["B"]),
            profilePress("step-1", detail: "It steps to the next profile, Blue. The pad gets nothing from Profile."),
            barAsk("bar-1", "What colour is the bar now?"),
            padPress("b-blue", ["b"], title: "Press B once", detail: "Blue is in force and sends B as A: the pad shows A, and B stays quiet.", buttons: ["A"]),
            profilePress("step-2", detail: "It steps to the next profile, White."),
            barAsk("bar-2", "What colour is the bar now?"),
            profilePress("step-3", detail: "It steps past the last profile and wraps round to the first, Red."),
            barAsk("bar-3", "What colour is the bar now?"),
            profileJump("jump-3", g: "g3", label: label("g3"), detail: "It jumps to the third profile, White, and Profile's release does not step on."),
            barAsk("bar-jump-3", "What colour is the bar now?"),
            profileJump("jump-2", g: "g2", label: label("g2"), detail: "It jumps to the second profile, Blue."),
            barAsk("bar-jump-2", "What colour is the bar now?"),
            profileJump("jump-1", g: "g1", label: label("g1"), detail: "It jumps to the first profile, Red."),
            barAsk("bar-jump-1", "What colour is the bar now?"),
            profileJump("jump-4", g: "g4", label: label("g4"), detail: "There is no fourth profile, so nothing changes."),
            barAsk("bar-jump-4", "What colour is the bar now?"),
            engineAsk("end", "Your own profiles are put back now. What does the bar show?", "Look at the light bar on the controller.", choices: barAtEnd,
                      ops: [DevControllerOpSpec(op: "testSetEnd")]),
        ]
        return DevTemplate(
            id: "profiles-switch", version: 1, title: "Profiles: Profile and Profile + G1…G5 (P7)",
            notes: "Run it with Controller → Let GDHub run the controller turned on (Start says so when it is not). It puts three test profiles in "
                + "(Red, Blue, White; Blue sends B as A), then checks that short presses of Profile step through them and wrap round, that Profile + "
                + "G1, G2 and G3 jump to the first, second and third, and that Profile + G4 does nothing. After every switch you say what the bar shows, "
                + "and the pad is judged on every press (Profile and the G keys send the pad nothing; B shows as B or as A). \(setNote) The sound is "
                + "not part of this test (row 24 does that). About 5 minutes. \(profilesPlanNote) (P7, row 22).",
            recordReceiver: true, underHold: true, requires: DevTemplateRequires(hold: true), steps: steps)
    }

    // MARK: Row 23

    /// Row 23 `profiles-front-app`: the test set bound to Finder (Blue then White for Finder, Red for every other app); the owner moves between
    /// Finder and other apps; the bar and the pad follow, and Finder goes back to the profile last used there.
    static func profilesFrontApp(layout: ControlLayout) -> DevTemplate {
        let leave = "Click an app that is not Finder and not GDHub (Safari, Terminal, any other), wait 2 seconds, then click back to GDHub."
        let toFinder = "Click Finder (its icon in the Dock), wait 2 seconds, then click back to GDHub."
        let steps: [DevStep] = [
            engineAsk("start", "The test profiles are in, with Finder given its own two. \(leave) What colour is the bar?",
                      "Every app but Finder uses Red alone. GDHub itself never counts as the app in front: the engine keeps the app you were in before.",
                      choices: barAtStart, ops: [DevControllerOpSpec(op: "testSet", app: finderBundleID)]),
            padPress("b-red", ["b"], title: "Press B once", detail: "Red is in force and sends B as it is: the pad shows B.", buttons: ["B"]),
            barAsk("finder", "\(toFinder) What colour is the bar now?",
                   "Finder has its own two profiles, Blue first. The bar should follow the app, not you."),
            padPress("b-blue", ["b"], title: "Press B once", detail: "Blue is in force and sends B as A: the pad shows A, and B stays quiet.", buttons: ["A"]),
            profilePress("finder-step", detail: "GDHub is in front, so the engine counts the app you were in before, Finder: it steps to White, Finder's second profile."),
            barAsk("bar-finder-step", "What colour is the bar now?"),
            barAsk("other", "\(leave) What colour is the bar now?", "Every app but Finder uses Red alone."),
            barAsk("finder-again", "\(toFinder) What colour is the bar now?",
                   "An app that has its own list goes back to the profile last used there: White."),
            engineAsk("end", "Your own profiles are put back now. What does the bar show?", "Look at the light bar on the controller.", choices: barAtEnd,
                      ops: [DevControllerOpSpec(op: "testSetEnd")]),
        ]
        return DevTemplate(
            id: "profiles-front-app", version: 1, title: "Profiles: the app in front (P7)",
            notes: "Run it with Controller → Let GDHub run the controller turned on (Start says so when it is not). It puts the same three test profiles in "
                + "(Red, Blue, White; Blue sends B as A), but gives Finder a list of its own (Blue, then White) and every other app Red alone. You click "
                + "between Finder and any other app and say what the bar shows; the pad is judged on B and on Profile. GDHub itself never counts as the "
                + "app in front, so always click another app first and come back to GDHub to answer. \(setNote) About 4 minutes. "
                + "\(profilesPlanNote) (P7, row 23).",
            recordReceiver: true, underHold: true, requires: DevTemplateRequires(hold: true), steps: steps)
    }

    // MARK: Row 24

    /// Row 24 `profiles-combo-fast`: ten fast Profile + G2 combos. The volume must not move (judged from the Mac's sound output and the controller's
    /// volume-key reports) and the pad must get nothing; then G2 and G3 alone must change the volume again (the silence is lifted).
    static func profilesComboFast(layout: ControlLayout) -> DevTemplate {
                func label(_ id: String) -> String { layout.control(id: id)?.label ?? id }
        let g2 = label("g2"), g3 = label("g3")
        var combos = padPress("combos", ["profile", "g2"], title: "Press Profile and \(g2) together, ten times, as fast as you can",
                              detail: "Press both at once, let go of both, and again, ten times in all, as fast as you can. Profile + \(g2) jumps to the second profile: "
                                  + "the Mac's sound must not move and the pad must get nothing.",
                              buttons: [], times: 10, seconds: 30, volume: .unchanged)
        combos = requiring(["g2": "built_in"], combos)
        let sound = ["Nothing: the sound did not change and no volume display showed", "The sound went down", "The sound went up", "The sound muted",
                     "A volume display showed on screen but the sound did not change", "I could not tell"] + closing
        var down = padPress("volume-g2", ["g2"], title: "Press \(g2) once", detail: "On its own it still turns the Mac's sound down: the silence of the combos must be lifted.",
                            buttons: [], volume: .changes)
        down = requiring(["g2": "built_in"], down)
        var up = padPress("volume-g3", ["g3"], title: "Press \(g3) once", detail: "On its own it turns the Mac's sound up again.", buttons: [], volume: .changes)
        up = requiring(["g3": "built_in"], up)
        let steps: [DevStep] = [
            engineAsk("start", "The test profiles are in. Set the Mac's sound to about half and not muted. What colour is the bar?",
                      "Look at the light bar on the controller. The Mac's own speakers, not a headset with its own volume wheel.", choices: barAtStart,
                      ops: [DevControllerOpSpec(op: "testSet")]),
            combos,
            barAsk("bar", "What colour is the bar now?", "Profile + \(g2) jumps to the second profile, Blue. Look at the light bar on the controller."),
            engineAsk("sound", "What did the Mac's sound do while you pressed?", "Listen, and watch the screen for a volume display.", choices: sound),
            down,
            up,
            engineAsk("end", "Your own profiles are put back now. What does the bar show?", "Look at the light bar on the controller.", choices: barAtEnd,
                      ops: [DevControllerOpSpec(op: "testSetEnd")]),
        ]
        return DevTemplate(
            id: "profiles-combo-fast", version: 1, title: "Profiles: Profile + G2 as fast as you can (P7)",
            notes: "Run it with Controller → Let GDHub run the controller turned on, the Mac's sound at about half and not muted (the Mac's own speakers: a "
                + "headset with its own volume wheel cannot be checked), and G2 and G3 at their built-in functions in Mapping. It puts three test profiles "
                + "in, then you press Profile and G2 together ten times as fast as you can. The Mac's sound must not move (the run watches the sound "
                + "output and the controller's volume-key reports) and the pad must get nothing from G2; a question asks what you heard and saw. Then G2 "
                + "and G3 on their own must change the sound again. \(setNote) About 3 minutes. \(profilesPlanNote) (P7, row 24).",
            recordReceiver: true, underHold: true, requires: DevTemplateRequires(hold: true), steps: steps)
    }

    // MARK: Row 25

    /// What can come through, every outcome in plain words (typed answers are always possible too).
    static let reachAnswers = [
        "Nothing happened",
        "All of it: gdhub typed, the pointer moved in a square, a right-click menu",
        "Typed only",
        "Pointer moved only",
        "Right-click only",
        "Typed and pointer, no right-click",
        "Typed and right-click, the pointer did not move",
        "Pointer and right-click, nothing typed",
        "Something came through but wrong letters",
        "The place was not ready / I could not open it",
        "Something else", "Not sure",
    ]

    /// Row 25 `keys-mouse-reach`: for each place the owner opens it and presses Go (the answer to the first question); then the run asks the engine to
    /// type `gdhub`, move the pointer in a square and right-click, 5 seconds later, and the next question asks what came through.
    static func keysMouseReach() -> DevTemplate {
        func place(_ key: String, _ name: String, open: String) -> [DevStep] {
            [engineAsk("open-\(key)", "Open \(name)", "\(open) Then press Go below and, within 5 seconds, click into it. After that leave the keyboard and "
                           + "the mouse alone until the question comes.",
                       choices: ["Go: it is open and I will click into it now", "I could not open it", "Something else", "Not sure"]),
             engineAsk("reach-\(key)", "What came through in \(name)?",
                       "GDHub typed gdhub, moved the pointer in a square and right-clicked, 5 seconds after Go. Say what you saw there.",
                       choices: reachAnswers, ops: [DevControllerOpSpec(op: "postTestInput")])]
        }
        var steps: [DevStep] = []
        steps += place("mac", "TextEdit on the Mac", open: "Make a new empty document and put the cursor in it.")
        steps += place("gfn-on", "a text box in a GeForce NOW game, with Direct mouse input ON",
                       open: "In GeForce NOW's settings turn Direct mouse input on, start a game and bring up a place where you can type, such as a chat or a name box.")
        steps += place("gfn-off", "a text box in a GeForce NOW game, with Direct mouse input OFF",
                       open: "In GeForce NOW's settings turn Direct mouse input off, start a game and bring up a place where you can type, such as a chat or a name box.")
        steps += place("shadow", "Notepad in Shadow PC", open: "Open Shadow, start Notepad and put the cursor in a new empty document.")
        return DevTemplate(
            id: "keys-mouse-reach", version: 1, title: "Keyboard and mouse: where they reach (K)",
            notes: "Needs GDHub turned on in System Settings → Privacy & Security → Device Control and Data Access (called Accessibility before macOS 27; Start says so when it is not). For each place in turn "
                + "(TextEdit on the Mac, a text box in a GeForce NOW game with Direct mouse input on, the same with it off, Notepad in Shadow PC) you open "
                + "it and press Go in GDHub, then click into the place within 5 seconds: the engine then types gdhub, moves the pointer in a square and "
                + "right-clicks, and you say what came through (nothing, all of it, or each part alone). GDHub sends nothing while its own window is in front, "
                + "so click into the place; nothing is changed on the controller or in your profiles. If a place does not see the keys, the way on is a "
                + "keyboard and mouse of GDHub's own driver, which is a driver update and needs your word first. About 5 minutes. \(profilesPlanNote) (K, row 25).",
            recordReceiver: nil, requires: DevTemplateRequires(keys: true), steps: steps)
    }
}
