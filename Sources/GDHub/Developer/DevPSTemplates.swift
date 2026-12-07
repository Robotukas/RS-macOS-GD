import Foundation

// "Every controller": the PlayStation pad row (docs/plans/ps-pad-identity-plan.md, "The PS2 row"). The row publishes a DualSense pad for the run only
// (nothing saved; the engine's `padTrial`), asks what each program shows, and puts the earlier pad back. It sends nothing to any controller. The words
// are plain on purpose: the owner reads every title, detail and answer. Each question lists every answer of the plan, then "Something else" and
// "Not sure".

extension DevBuiltins {
    /// The row ids of "Every controller", in picker order.
    static let everyControllerRowIDs = ["ps-pad-hosts"]

    /// The generated rows of "Every controller".
    static func everyControllerTemplates() -> [DevTemplate] { [psPadHosts()] }

    private static let psSomethingElse = "Something else"
    private static let psNotSure = "Not sure"
    private static let psPad = PadIdentity.dualSenseUSB.id

    private static func psAsk(_ id: String, _ title: String, _ detail: String, _ answers: [String], ops: [DevControllerOpSpec]? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: title, detail: detail)
        var e = DevExpect()
        e.choices = .list(answers + [psSomethingElse, psNotSure])
        s.expect = e
        s.controller = ops
        return s
    }

    /// Row "PlayStation pad: what each program shows" (plan step numbers in the ids' order: consent, publish, settings, ps, steam, geforce, shadow, back).
    static func psPadHosts() -> DevTemplate {
        var steps: [DevStep] = []
        var consent = DevStep(
            id: "consent", kind: .ask, title: "This row publishes a PlayStation pad for a while",
            detail: "GDHub makes its game pad look like a PlayStation DualSense for this run only: nothing is saved. It presses the pad's buttons in System Settings only "
                + "(and the PS button once, as its own step), and puts your earlier pad back at the end. It sends nothing to any controller. "
                + "Stop ends it with nothing lost; Back puts the earlier pad back.")
        consent.consent = true
        steps.append(consent)

        steps.append(psAsk(
            "publish", "GDHub publishes the PlayStation pad now",
            "Wait for the answer. If GDHub says another pad stands in the way, it keeps the Xbox pad and the report says why.",
            ["The PlayStation pad was published", "Another DualSense or OpenJoystickDriver is on", "I don't know why it was not published"],
            ops: [DevControllerOpSpec(op: "padTrial", pad: psPad, pattern: PadTrialPattern.off.rawValue)]))

        steps.append(psAsk(
            "system-settings", "Open System Settings ▸ Game Controllers: the pattern runs once now",
            "The pattern presses every button, the D-pad, both triggers and both sticks once, about 8 seconds, without the PS button. Look at the controller named there. "
                + "Too slow? Press Back and it runs once more.",
            ["Listed as a DualSense with PlayStation symbols", "Listed with Xbox symbols", "Not listed", "Two controllers listed", "It disconnects and reconnects"],
            ops: [DevControllerOpSpec(op: "padTrial", pad: psPad, pattern: PadTrialPattern.once.rawValue)]))

        steps.append(psAsk(
            "ps-button", "GDHub presses the PS button once now",
            "Watch the screen for a few seconds. Back presses it again.",
            ["Nothing happened", "Launchpad or the Games app opened", "Something on the screen changed"],
            ops: [DevControllerOpSpec(op: "padTrial", pad: psPad, pattern: PadTrialPattern.guideOnce.rawValue)]))

        steps.append(psAsk(
            "steam", "Steam: open its controller test page and press the buttons yourself",
            "The pattern is stopped. Use the controller test page in Steam's settings. Press a few buttons on the controller.",
            ["PlayStation buttons", "Xbox buttons", "No controller", "Two controllers", "Steam opened Big Picture or its overlay", "Steam not installed or not tried"],
            ops: [DevControllerOpSpec(op: "padTrial", pad: psPad, pattern: PadTrialPattern.off.rawValue)]))

        steps.append(psAsk(
            "geforce-now", "GeForce NOW: start a game that offers PlayStation buttons and press the buttons yourself",
            "Pick a game whose log says DualShock 4 or DualSense is on for it (the assistant reads the log after the run and says which game). Press a few buttons on the controller.",
            ["PlayStation buttons in the game", "Xbox buttons in the game", "No controller", "The controller disconnects", "GeForce NOW not tried"]))

        steps.append(psAsk(
            "shadow", "Shadow (its compatibility mode off): look at the controller in Windows",
            "Open the game controllers list in Windows, or its \"Set up USB game controllers\" window, and press a few buttons.",
            ["Windows shows a DualShock 4", "Windows shows an Xbox pad", "No controller", "Shadow took the receiver off the Mac and the controller stopped", "Shadow not tried"]))

        steps.append(psAsk(
            "earlier-pad", "GDHub puts your earlier pad back now",
            "Look at System Settings ▸ Game Controllers once more.",
            ["Back as it was", "Still the PlayStation pad", "No pad at all"],
            ops: [DevControllerOpSpec(op: "padTrialEnd")]))

        return DevTemplate(
            id: "ps-pad-hosts", version: 1, title: "PlayStation pad: what each program shows",
            notes: "GDHub's game pad becomes a PlayStation DualSense for this run only, and each program is asked what it shows: System Settings, the PS button, Steam, "
                + "GeForce NOW and Shadow. The run records, at the start and at the end of every step, what the registry says about the pad and any other pad with "
                + "the PlayStation IDs. Nothing is saved, nothing is sent to any controller, and your earlier pad comes back at the end, on Stop, on Back past the "
                + "publish step and when the app closes. Needs the installed GDHub with its background engine. About 30 to 40 minutes with GeForce NOW and Shadow.",
            device: DevTemplate.anyDevice, watchPad: true, steps: steps)
    }
}
