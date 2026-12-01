import Foundation

/// GDHub ▸ Developer: a tick in the app menu, off at first (docs/plans/app-profiles-plan.md, "UI (P6)"). While it is off the menu bar is
/// GDHub, Edit, Controller, Window, Help; while it is on, Controller is followed by Developer, Driver and Layout, and everything made for
/// developers shows in the window (the input monitor and its button, the "App drives" tags and footnote, "Driven by", the label check line).
/// Hidden, not greyed. Unticking it also ends Developer mode, Edit layout and Re-learn (`EnvisionProDevice.endDeveloperTools`).
enum DeveloperSetting {
    /// The `@AppStorage` key.
    static let key = "developerTools"

    static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }

    /// The menus of the menu bar that belong to the setting, in order, after the app menu and Edit: Controller always, then Developer, Driver and
    /// Layout while it is ticked.
    static func menuNames(developer: Bool) -> [String] {
        developer ? ["Controller", "Developer", "Driver", "Layout"] : ["Controller"]
    }

    /// The wording of the tick item.
    static let menuItemTitle = "Developer"

    /// What the window shows only while it is ticked.
    struct Visibility: Equatable {
        var inputMonitor: Bool
        var driverWording: Bool
        var labelCheck: Bool
        init(developer: Bool) {
            inputMonitor = developer
            driverWording = developer
            labelCheck = developer
        }
    }
}

/// The Controller menu's "Turn off after ▸": today's sleep presets, ticked on the current one, under the same rules as the sleep items were
/// (hidden while the controller is changed by a run or another copy; each item greyed while the setting is unknown, a change is under way or
/// this copy may not change the controller).
struct TurnOffAfterMenu: Equatable {
    struct Item: Equatable {
        var title: String
        var setting: SleepSetting
        var isOn: Bool
    }

    var isHidden: Bool
    var isEnabled: Bool
    var items: [Item]
    /// The controller holds a value that is not a preset: shown as a disabled line ("Custom (7 min)").
    var customLine: String?
    /// The row's own title: the current value on it, as the mockup shows ("Turn off after: 15 min").
    var rowTitle: String

    static let title = "Turn off after"

    init(setting: SleepSetting?, hidden: Bool, busy: Bool, canChange: Bool) {
        isHidden = hidden
        isEnabled = setting != nil && !busy && canChange
        items = SleepSetting.presets.map { Item(title: $0.presetLabel, setting: $0, isOn: $0 == setting) }
        customLine = setting.flatMap { $0.isPreset ? nil : $0.displayText }
        rowTitle = setting.map { "\(Self.title): \($0.displayText)" } ?? Self.title
    }
}
