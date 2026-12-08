import Foundation

// What a controller's touchpad does, set per profile (docs/plans/omega-plan.md, O7d; mockup E v2, docs/mockups/omega-trackpad.html). Foundation
// only, pure: the app writes it into a profile and the engine reads it back, so both processes compile this.

/// The touch settings of one profile of a controller that has a touchpad.
///
/// - **Mode.** `trackpad` (the default): the pad moves the Mac's pointer as a trackpad does and the pad's click is a click. `playstation`: the
///   fingers go to the game pad's own touchpad (O7c's behaviour). `off`: the fingers do nothing (the halves' click still does what Mapping says).
/// - **Pointer speed**, **tap to click**, **two-finger scroll**, **natural scrolling** matter only in `trackpad` mode.
/// - **Natural scrolling** is "as the Mac's own setting" (nil) until the owner picks On or Off.
///
/// Stored only when it differs from `standard` (`Profile.touch`), and only for a controller that is not the Envision, so the Envision's profiles
/// stay byte for byte. Never part of the mapping file.
struct TouchSettings: Equatable, Hashable, Sendable {
    enum Mode: String, CaseIterable, Sendable {
        case trackpad, playstation, off

        /// The words of the Touch menu.
        var title: String {
            switch self {
            case .trackpad: return "Trackpad (moves the Mac's pointer)"
            case .playstation: return "PlayStation touchpad (for games that read it)"
            case .off: return "Off"
            }
        }

        /// The name in the label's tooltip.
        var name: String {
            switch self {
            case .trackpad: return "Trackpad"
            case .playstation: return "PlayStation touchpad"
            case .off: return "Off"
            }
        }

        /// The words of the Touch label's tooltip after its name and the mode's.
        var tooltipWords: String {
            switch self {
            case .trackpad: return "the touchpad moves the Mac's pointer"
            case .playstation: return "games that read the PlayStation pad's touchpad get your fingers"
            case .off: return "your fingers do nothing"
            }
        }

        /// The symbol the Touch label shows (mockup E v2: a pointer-like mark for Trackpad, a pad for the PlayStation touchpad, a bar for Off).
        var symbol: String {
            switch self {
            case .trackpad: return "⌖"
            case .playstation: return "▭"
            case .off: return "⊘"
            }
        }
    }

    /// The header of the Touch menu, and what a touchpad half's "As the controller sends it" is in Trackpad mode (docs/plans/omega-plan.md, O7d).
    static let menuHeader = "Touch (your fingers on the touchpad)"
    static let trackpadClickWords = "left click, as a trackpad"
    static let trackpadClickTooltip = "a left click, or a right click with two fingers on the pad"

    enum Speed: String, CaseIterable, Sendable {
        case slow, medium, fast, faster

        var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

        /// How much of the base gain (`TrackpadTuning.pixelsPerCount`) the pointer gets (mockup E v2: 0.6, 1, 1.6, 2.4).
        var gain: Double {
            switch self {
            case .slow: return 0.6
            case .medium: return 1.0
            case .fast: return 1.6
            case .faster: return 2.4
            }
        }
    }

    /// What "Natural scrolling" is set to in the menu.
    enum NaturalChoice: String, CaseIterable, Sendable {
        /// The Mac's own setting (System Settings, Trackpad, "Natural scrolling").
        case mac, on, off

        var title: String {
            switch self {
            case .mac: return "As my Mac's"
            case .on: return "On"
            case .off: return "Off"
            }
        }
    }

    var mode: Mode = .trackpad
    var speed: Speed = .medium
    var tapToClick = true
    var twoFingerScroll = true
    /// nil: follow the Mac's own setting.
    var naturalScrolling: Bool?

    static let standard = TouchSettings()

    var isStandard: Bool { self == .standard }

    var natural: NaturalChoice {
        get { naturalScrolling.map { $0 ? .on : .off } ?? .mac }
        set { naturalScrolling = newValue == .mac ? nil : newValue == .on }
    }

    init(mode: Mode = .trackpad, speed: Speed = .medium, tapToClick: Bool = true, twoFingerScroll: Bool = true, naturalScrolling: Bool? = nil) {
        self.mode = mode
        self.speed = speed
        self.tapToClick = tapToClick
        self.twoFingerScroll = twoFingerScroll
        self.naturalScrolling = naturalScrolling
    }

    /// The scroll direction in force: the owner's choice, else the Mac's.
    func isNatural(macNatural: Bool) -> Bool { naturalScrolling ?? macNatural }
}

// MARK: What the Touch menu picks

/// One pick of the Touch menu (mockup E v2, section 3): what it sets in the profile's touch settings.
enum TouchChoice: Equatable, Sendable {
    case mode(TouchSettings.Mode)
    case speed(TouchSettings.Speed)
    case tapToClick(Bool)
    case twoFingerScroll(Bool)
    case natural(TouchSettings.NaturalChoice)

    func applied(to settings: TouchSettings) -> TouchSettings {
        var t = settings
        switch self {
        case .mode(let m): t.mode = m
        case .speed(let s): t.speed = s
        case .tapToClick(let on): t.tapToClick = on
        case .twoFingerScroll(let on): t.twoFingerScroll = on
        case .natural(let n): t.natural = n
        }
        return t
    }
}

// MARK: Stored form

extension TouchSettings: Codable {
    private enum CodingKeys: String, CodingKey { case mode, speed, tap, scroll, natural }

    /// Reads what is there and takes the default for anything missing or not known (a newer build's value, a hand-edited file): a field never
    /// makes a profile unreadable.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        if let s = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? nil, let v = Mode(rawValue: s) { mode = v }
        if let s = (try? c.decodeIfPresent(String.self, forKey: .speed)) ?? nil, let v = Speed(rawValue: s) { speed = v }
        if let v = (try? c.decodeIfPresent(Bool.self, forKey: .tap)) ?? nil { tapToClick = v }
        if let v = (try? c.decodeIfPresent(Bool.self, forKey: .scroll)) ?? nil { twoFingerScroll = v }
        if let s = (try? c.decodeIfPresent(String.self, forKey: .natural)) ?? nil, let v = NaturalChoice(rawValue: s) { natural = v }
    }

    /// Only what differs from the default is written, so a profile that changed one thing holds one small field.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let d = TouchSettings.standard
        if mode != d.mode { try c.encode(mode.rawValue, forKey: .mode) }
        if speed != d.speed { try c.encode(speed.rawValue, forKey: .speed) }
        if tapToClick != d.tapToClick { try c.encode(tapToClick, forKey: .tap) }
        if twoFingerScroll != d.twoFingerScroll { try c.encode(twoFingerScroll, forKey: .scroll) }
        if natural != .mac { try c.encode(natural.rawValue, forKey: .natural) }
    }
}

/// The Mac's own scroll direction (System Settings, Trackpad, "Natural scrolling": `com.apple.swipescrolldirection` in the global domain; the
/// Mac's default, natural, when it is not written). CoreFoundation only: the engine reads it too.
enum MacScrollSetting {
    static let key = "com.apple.swipescrolldirection"

    static func isNatural() -> Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let value = CFPreferencesCopyAppValue(key as CFString, kCFPreferencesAnyApplication)
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return true
    }
}
