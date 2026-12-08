import Foundation

/// What a pad's buttons are called where the Mapping menu and the labels name an output (docs/plans/ps-pad-identity-plan.md, D4, "For everyday
/// use": the menu names outputs as that controller's pad shows them, while profiles keep identity-neutral output ids). Pure data: a pad
/// identity carries one, so no screen tests which controller it is looking at.
struct PadButtonNames: Equatable, Sendable {
    let id: String
    /// After the arrow of a label ("→ ○") and on a G key's symbol.
    private let shortNames: [PadOutput: String]
    /// In the Controller ▸ submenu.
    private let menuTitles: [PadOutput: String]

    init(id: String, shortNames: [PadOutput: String], menuTitles: [PadOutput: String]) {
        self.id = id
        self.shortNames = shortNames
        self.menuTitles = menuTitles
    }

    func short(_ output: PadOutput) -> String { shortNames[output] ?? output.shortName }
    func menu(_ output: PadOutput) -> String { menuTitles[output] ?? shortNames[output] ?? output.menuTitle }

    /// This pad has the output: every output but the touchpad's click, which only a pad whose names give it a word has (hidden, not greyed).
    func offers(_ output: PadOutput) -> Bool { output != .touchpad || shortNames[.touchpad] != nil }

    /// The Xbox names the Envision's menu has always shown (`PadOutput.shortName`, `PadOutput.menuTitle`): no table, the enum itself.
    static let xbox = PadButtonNames(id: "xbox", shortNames: [:], menuTitles: [:])

    /// A PlayStation pad's: ✕ ○ □ △, L1 R1 L2 R2 L3 R3, Create, Options, PS, the touchpad's click.
    static let playStation = PadButtonNames(
        id: "playstation",
        shortNames: [.a: "✕", .b: "○", .x: "□", .y: "△", .lb: "L1", .rb: "R1", .lt: "L2", .rt: "R2", .l3: "L3", .r3: "R3",
                     .view: "Create", .menu: "Options", .guide: "PS", .touchpad: "▭"],
        menuTitles: [.a: "✕ Cross", .b: "○ Circle", .x: "□ Square", .y: "△ Triangle", .touchpad: "Touchpad click"])
}

extension DeviceDescription {
    /// The names for the Mapping menu and labels of this controller: those of the pad it drives (`padIdentity`; without one, the engine's default).
    var padButtonNames: PadButtonNames { (declaredPadIdentity ?? PadIdentity.default).buttonNames }
}
