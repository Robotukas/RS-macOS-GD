import Foundation
import os

/// An sRGB colour as the lights description gives it (`#rrggbb`), kept free of SwiftUI so the colour model is pure.
struct LightRGB: Equatable {
    var r: Double
    var g: Double
    var b: Double

    /// Reads `#rgb`, `#rrggbb` or `#rrggbbaa` (the alpha is ignored; the leading `#` and surrounding spaces are optional).
    /// Anything else is nil.
    static func parse(_ hex: String) -> LightRGB? {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard [3, 6, 8].contains(s.count), s.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let digits = Array(s)
        func byte(_ i: Int) -> Double {
            let pair = digits.count == 3 ? String([digits[i], digits[i]]) : String(digits[(2 * i)..<(2 * i + 2)])
            return Double(Int(pair, radix: 16) ?? 0) / 255
        }
        return LightRGB(r: byte(0), g: byte(1), b: byte(2))
    }
}

/// How a lit light moves.
enum LightBlink: Equatable {
    case none
    /// On and off every `LightBlink.halfPeriod`.
    case fast

    static let halfPeriod: TimeInterval = 0.5

    /// Whether a light that blinks like this is shown at `date` (always, when it does not blink).
    func isOn(at date: Date) -> Bool {
        guard self == .fast else { return true }
        return Int((date.timeIntervalSinceReferenceDate / Self.halfPeriod).rounded(.down)) % 2 == 0
    }
}

/// What one light shows right now.
struct LightPaint: Equatable {
    var color: LightRGB
    /// The state in words, lower case: "green" (a profile slot), "medium" (a battery level), "muted".
    var state: String
    var blink: LightBlink
}

/// A light of the picture that is lit: the light as the layout places it, and what it shows.
struct LitLight: Equatable, Identifiable {
    var control: ControlLayout.Control
    var paint: LightPaint
    var id: String { control.id }

    /// The tooltip: "Profile light (G3): green".
    var help: String { "\(control.label): \(paint.state)" }
    /// The accessibility label: "Profile light (G3), green".
    var accessibilityText: String { "\(control.label), \(paint.state)" }
    var accessibilityID: String { "lights.\(control.id)" }
}

/// The profile as the strip and the Controller menu show it.
struct ProfileDisplay: Equatable {
    var name: String
    var color: LightRGB?
    /// The colour is the one GDHub's controller-hold keeps on the bar (the onboard slot is not read meanwhile), not the controller's own
    /// profile.
    var isHeld = false
    /// "Green profile" (the strip); "Green bar" while GDHub holds the controller.
    var stripText: String { isHeld ? "\(name) bar" : "\(name) profile" }
    /// "Profile: Green" (the Controller menu); "Bar colour: Green" while GDHub holds the controller.
    var menuText: String { isHeld ? "Bar colour: \(name)" : "Profile: \(name)" }
}

/// What every light of a device's description shows, from the controller's state and the Mac's mute. Pure: the views hand
/// it values and draw what it returns.
enum LightColors {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")
    private static let warned = OSAllocatedUnfairLock(initialState: Set<String>())

    /// A colour, or nil (logged once per distinct value, since the views ask on every redraw).
    static func color(_ hex: String, for what: String) -> LightRGB? {
        if let c = LightRGB.parse(hex) { return c }
        let first = warned.withLock { $0.insert("\(what)|\(hex)").inserted }
        if first { log.error("the lights description has an unusable colour '\(hex)' for \(what); that light is not drawn") }
        return nil
    }

    /// The state of every light that shows something now, by light id. A light that is absent is not drawn.
    ///
    /// - `profile` and `battery` lights show only while the controller is active; the Mac's mute follows the Mac.
    /// - `profileSlot` outside the description's slots, an unknown source, a colour that cannot be read, and a battery below
    ///   every level all give no entry.
    static func paints(description d: LightsDescription, isActive: Bool, profileSlot: Int?, batteryPercent: Double?,
                       outputMuted: Bool?, hold: HoldReadout? = nil) -> [String: LightPaint] {
        var out: [String: LightPaint] = [:]
        // While the controller-hold keeps the bar in its colour the profile light shows that (the onboard slot is not read).
        let held = isActive ? hold.flatMap { h in h.isOn ? h.colour.flatMap { color($0, for: "the hold's bar colour") }.map { ($0, h.colourName ?? "held") } : nil } : nil
        let slot = isActive ? profileSlot.flatMap { d.profile?.slots.indices.contains($0) == true ? d.profile?.slots[$0] : nil } : nil
        let level = isActive ? batteryPercent.flatMap { batteryLevel(d.batteryLevels, percent: $0) } : nil
        for light in d.lights {
            switch light.source {
            case .profile:
                if let held {
                    out[light.id] = LightPaint(color: held.0, state: "\(held.1.lowercased()), held by GDHub", blink: .none)
                    continue
                }
                guard let slot, let c = color(slot.color, for: "profile slot \(slot.name)") else { continue }
                out[light.id] = LightPaint(color: c, state: slot.name.lowercased(), blink: .none)
            case .battery:
                guard let level, let c = color(level.color, for: "battery level \(level.name)") else { continue }
                out[light.id] = LightPaint(color: c, state: level.name, blink: level.blink?.lowercased() == "fast" ? .fast : .none)
            case .hostMute:
                guard outputMuted == true, let hex = light.color, let c = color(hex, for: light.name) else { continue }
                out[light.id] = LightPaint(color: c, state: "muted", blink: .none)
            case .unknown:
                continue
            }
        }
        return out
    }

    /// The first level (highest threshold first, whatever order the description lists them in) whose `atLeast` is not above
    /// the percentage; nil for a percentage below every level or not a number.
    static func batteryLevel(_ levels: [LightsDescription.BatteryLevel], percent: Double) -> LightsDescription.BatteryLevel? {
        guard !percent.isNaN else { return nil }
        return levels.sorted { $0.atLeast > $1.atLeast }.first { Double($0.atLeast) <= percent }
    }

    /// The lights a view draws: described, placed on that view and lit, in layout order.
    static func lit(layout: ControlLayout, side: ControlLayout.Side, paints: [String: LightPaint]) -> [LitLight] {
        guard !paints.isEmpty else { return [] }
        return layout.describedLights.compactMap { l in
            guard l.view == side, l.isPlaced, let p = paints[l.id] else { return nil }
            return LitLight(control: l, paint: p)
        }
    }

    // MARK: The profile in the strip and the menu

    /// The profile slot as the strip and the menu name it; nil for no slot or a slot the description does not have.
    static func profileDisplay(description d: LightsDescription, slot: Int?) -> ProfileDisplay? {
        guard let slot, let p = d.profile, p.slots.indices.contains(slot) else { return nil }
        let s = p.slots[slot]
        return ProfileDisplay(name: s.name, color: LightRGB.parse(s.color))
    }

    /// The same, while the controller-hold is on: the bar shows the hold's colour and the onboard slot is not read, so the strip and the
    /// menu show that colour instead of the slot. Without a hold (off, or none) it is the slot's.
    static func profileDisplay(description d: LightsDescription, slot: Int?, hold: HoldReadout?) -> ProfileDisplay? {
        guard let hold, hold.isOn, let hex = hold.colour, let c = color(hex, for: "the hold's bar colour") else {
            return profileDisplay(description: d, slot: slot)
        }
        return ProfileDisplay(name: hold.colourName ?? "Held", color: c, isHeld: true)
    }

    /// The strip item's tooltip: what the profile is, and which button steps through which colours. The colours come from
    /// the description's slots (in slot order) and the button's word from its label in the layout.
    static func profileHelp(description d: LightsDescription, buttonLabel: String?) -> String {
        let names = (d.profile?.slots ?? []).map { $0.name.lowercased() }
        let button = (buttonLabel?.isEmpty ?? true) ? "the profile button" : buttonLabel!
        var s = "The controller's onboard profile: the colour of its Profile light."
        if !names.isEmpty { s += " Press \(button) on the controller to step through \(list(names))." }
        return s
    }

    /// "blue", "blue and red", "blue, red and green".
    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }
}
