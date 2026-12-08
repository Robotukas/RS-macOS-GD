import Foundation

/// What a template needs from the mapping before Start is worth pressing. Pure: a template, the mapping in force and the
/// layout in, owner-readable words out. It reuses the comparison the runner skips steps with
/// (`DevResolvedStep.requirementMisses`), so the two can never disagree about what "unmet" means.
enum DevRequirementCheck {
    /// Every `requires.mapping` entry the mapping does not meet, across all steps, once each, in the owner's words
    /// ("G1 → Y", "G2 → Nothing", "G4 at its built-in function"), in step order and control order within a step.
    static func unmet(template: DevTemplate, mapping: ControlMapping, layout: ControlLayout) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for step in template.steps {
            for miss in DevResolvedStep.requirementMisses(step, mapping: mapping) {
                let item = describe(miss, layout: layout)
                if seen.insert(item).inserted { out.append(item) }
            }
        }
        return out
    }

    /// True when every step of the template would be skipped for an unmet mapping requirement, so a run would record
    /// nothing but skips. A template with a step that has no requirement, or a met one, is not blocked.
    static func everyStepUnmet(template: DevTemplate, mapping: ControlMapping) -> Bool {
        !template.steps.isEmpty && template.steps.allSatisfy { !DevResolvedStep.requirementMisses($0, mapping: mapping).isEmpty }
    }

    /// The Start block for a template whose every step would be skipped for the mapping; nil otherwise (some steps unmet
    /// still run, and the others are recorded as skipped with their reason).
    static func startBlock(template: DevTemplate, mapping: ControlMapping, layout: ControlLayout) -> String? {
        guard everyStepUnmet(template: template, mapping: mapping) else { return nil }
        let needs = unmet(template: template, mapping: mapping, layout: layout)
        guard !needs.isEmpty else { return nil }
        return "Needs \(needs.joined(separator: "; ")): set it in Mapping first (leave Developer mode, press Mapping, pick, Done)"
    }

    /// The Start block of a template that asks the controller for something: no step may be skipped for the mapping (a skipped
    /// step would leave its questions unasked), so a single unmet `requires.mapping` blocks Start. Names every need, once.
    static func controllerStartBlock(template: DevTemplate, mapping: ControlMapping, layout: ControlLayout) -> String? {
        guard template.hasControllerOps else { return nil }
        let needs = unmet(template: template, mapping: mapping, layout: layout)
        guard !needs.isEmpty else { return nil }
        return "Needs \(needs.joined(separator: "; ")): set it in Mapping first (leave Developer mode, press Mapping, pick, Done)"
    }

    /// The Start block of a template with `requires.hold` (row 21): the engine's controller-hold has to be on and holding, as the app's mirror of
    /// the engine status says; nil when it is, or when the template does not ask. The reason is in the owner's words and names what to do.
    static func holdBlock(template: DevTemplate, hold: HoldReadout, mode: GUIMode) -> String? {
        guard template.requires?.hold == true else { return nil }
        guard mode == .engine else {
            return "This test needs GDHub to hold the controller, which only the installed app with its background engine does."
        }
        guard hold.setting else {
            return "Turn on Controller → Let GDHub run the controller first: this test checks that GDHub holds the controller."
        }
        let colour = hold.colourName ?? HoldParameters().barColourName
        switch hold.state {
        case .held: return nil
        // Not "wait until the bar is Green": a bar the controller keeps dark would make that wait for ever (row 21, 2026-11-30).
        case .settingUp: return "GDHub is still setting up its hold on the controller: wait a few seconds, then press Start again."
        case .paused, .stopped:
            return (hold.menuLine ?? "GDHub is not holding the controller") + ". Turn Let GDHub run the controller off and on again, then press Start."
        case .off:
            return "GDHub is not holding the controller yet (it waits for the controller to be on and awake): wait until the bar is \(colour), then press Start."
        }
    }

    /// The Start block of a template with asks of the engine (the test profiles, the keys test): they go over the link, so only the installed app
    /// with its background engine can run it. nil when it can, or when the template has none.
    static func engineBlock(template: DevTemplate, mode: GUIMode, linked: Bool) -> String? {
        guard template.hasEngineOps else { return nil }
        guard mode == .engine, linked else {
            return "This test needs the installed GDHub with its background engine (the engine holds the test profiles, sends the keys and the mouse, publishes a trial pad and switches a key off)."
        }
        return nil
    }

    /// The Start block of a template with `requires.keys` (row 24): the engine may post keyboard and mouse events only when macOS has GDHub turned on
    /// under Privacy & Security, `PostEventPermission.listName` (`keysAllowed` in the engine status, as the app's mirror has it). nil when it may, or when the template
    /// does not ask.
    static func keysBlock(template: DevTemplate, keysAllowed: Bool, mode: GUIMode) -> String? {
        guard template.requires?.keys == true else { return nil }
        guard mode == .engine else {
            return "This test needs the installed GDHub with its background engine: the engine sends the keys and the mouse."
        }
        guard keysAllowed else {
            return "Turn GDHub on in \(PostEventPermission.settingsPath) first: macOS lets GDHub type and click only then. Then press Start again."
        }
        return nil
    }

    private static func describe(_ miss: DevResolvedStep.RequirementMiss, layout: ControlLayout) -> String {
        let who = DevResolvedStep.label(miss.control, layout)
        guard let output = miss.output else { return "\(who) → \"\(miss.value)\"" }
        if output == .builtIn { return "\(who) \(RemapMenuModel.builtInRequirement(for: miss.control))" }
        return "\(who) → \(DevResolvedStep.label(output, layout))"
    }
}
