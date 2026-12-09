import SwiftUI

// The Developer menu, one for the controller selected in the sidebar (docs/plans/omega-plan.md, O7i; the owner's rule of 2026-12-09: the Developer and
// Layout menus act on the selected controller, the same items in the same order for every controller; only the Controller menu stays per controller).
// What is the same is here: the order of the items, the grey-or-hidden rule, and the rows that are not about one controller's pages. What each
// controller does for an item is its answer to `DeveloperMenuHosting`.

/// The items of the Developer menu, in the order they stand in.
enum DeveloperMenuItem: String, CaseIterable {
    case developerMode
    /// Edit layout, for every controller that has a drawing (O7i-3). Its place is here, between Developer mode and Learn all.
    case editLayout
    case learnAll
    case relearn
    case holdTestKey
    case inputMonitor
    case inputMonitorWindow

    var accessibilityID: String {
        switch self {
        case .developerMode: return "developer.mode"
        case .editLayout: return "developer.editLayout"
        case .learnAll: return "developer.learnAll"
        case .relearn: return "developer.relearn"
        case .holdTestKey: return "developer.holdTestKey"
        case .inputMonitor: return "developer.inputMonitor"
        case .inputMonitorWindow: return "developer.inputMonitorWindow"
        }
    }
}

enum DeveloperMenuEntry: Equatable {
    case item(DeveloperMenuItem)
    case divider
}

enum DeveloperMenuPlan {
    /// The sections, divided by a line.
    static let sections: [[DeveloperMenuItem]] = [
        [.developerMode],
        [.editLayout, .learnAll, .relearn],
        [.holdTestKey],
        [.inputMonitor, .inputMonitorWindow],
    ]

    /// The menu for a controller that has these items: their order, a divider between two sections that both have any.
    static func entries(_ present: Set<DeveloperMenuItem>) -> [DeveloperMenuEntry] {
        var out: [DeveloperMenuEntry] = []
        for section in sections {
            let items = section.filter(present.contains)
            guard !items.isEmpty else { continue }
            if !out.isEmpty { out.append(.divider) }
            out += items.map { .item($0) }
        }
        return out
    }
}

/// What the Developer menu asks of the controller selected: which items it has (an item with no meaning for it is hidden), and for each whether it can
/// start now (greyed when not: a menu-bar item keeps its place) and what it does.
@MainActor
protocol DeveloperMenuHosting: AnyObject {
    var developerMenuItems: Set<DeveloperMenuItem> { get }
    var developerModeOn: Bool { get }
    var canBeginDeveloperMode: Bool { get }
    func setDeveloperMode(_ on: Bool)
    var canLearnAll: Bool { get }
    func learnAll()
    var relearnOn: Bool { get }
    var canBeginRelearnMode: Bool { get }
    func setRelearnMode(_ on: Bool)
    /// What "Hold a test key for 10 s" asks (engine mode only). The key is held by the engine; it has nothing to do with a controller.
    var developerEngine: DevEngineOps? { get }
}

extension DeveloperMenuHosting {
    /// D8c's stuck-key measurement: the engine holds F18 for 10 s through the way keys go out (the driver's keyboard), then lets go; with
    /// `kill -STOP` on the engine meanwhile, the driver's watchdog must let it go within about 2.25 s.
    func holdTestKey() {
        developerEngine?.holdTestKey(seconds: 10) { ok, why in
            if !ok { NSLog("GDHub: the test key was not held: %@", why ?? "no answer") }
        }
    }
}

/// The items of the menu, in the plan's order. The items that need a controller's own pieces (Edit layout, the input monitor's) come from `extra`.
struct DeveloperMenuItems<Host: DeveloperMenuHosting, Extra: View>: View {
    let host: Host
    @ViewBuilder let extra: (DeveloperMenuItem) -> Extra

    var body: some View {
        let entries = Array(DeveloperMenuPlan.entries(host.developerMenuItems).enumerated())
        ForEach(entries, id: \.offset) { _, entry in
            switch entry {
            case .divider:
                Divider()
            case .item(let item):
                row(item)
            }
        }
    }

    @ViewBuilder private func row(_ item: DeveloperMenuItem) -> some View {
        switch item {
        case .developerMode:
            Toggle("Developer mode", isOn: SwiftUI.Binding(get: { host.developerModeOn }, set: { host.setDeveloperMode($0) }))
                .disabled(!host.developerModeOn && !host.canBeginDeveloperMode)
                .accessibilityIdentifier(item.accessibilityID)
        case .learnAll:
            Button("Learn all (guided)") { host.learnAll() }
                .disabled(!host.canLearnAll)
                .accessibilityIdentifier(item.accessibilityID)
        case .relearn:
            Toggle("Re-learn a control…", isOn: SwiftUI.Binding(get: { host.relearnOn }, set: { host.setRelearnMode($0) }))
                .disabled(!host.relearnOn && !host.canBeginRelearnMode)
                .accessibilityIdentifier(item.accessibilityID)
        case .holdTestKey:
            Button("Hold a test key for 10 s") { host.holdTestKey() }
                .disabled(host.developerEngine == nil)
                .accessibilityIdentifier(item.accessibilityID)
        case .editLayout, .inputMonitor, .inputMonitorWindow:
            extra(item)
        }
    }
}

// MARK: The Envision

extension EnvisionProDevice: DeveloperMenuHosting {
    var developerMenuItems: Set<DeveloperMenuItem> { [.developerMode, .editLayout, .learnAll, .relearn, .holdTestKey, .inputMonitor] }
    var developerModeOn: Bool { dev != nil }
    var canBeginDeveloperMode: Bool { modeGate.canBeginDeveloper }

    func setDeveloperMode(_ on: Bool) {
        if on { _ = beginDeveloper() }
        else if let dev {
            if dev.isRunning { dev.stop() }
            endDeveloper()
        }
    }

    var canLearnAll: Bool { modeGate.learnAllEnabled }
    func learnAll() { startGuidedLearn() }
    var relearnOn: Bool { isRelearning }
    var canBeginRelearnMode: Bool { modeGate.canBeginRelearn }
    func setRelearnMode(_ on: Bool) {
        if on { _ = beginRelearn() } else { endRelearn() }
    }
}

// MARK: A listed controller

extension ListedDevice: DeveloperMenuHosting {
    /// Developer mode, Hold a test key; Edit layout only for a controller that has a drawing; Learn all and Re-learn only for a controller that has keys to
    /// learn (and a Mapping mode to learn them in); the input monitor's two items only for one that has a monitor.
    var developerMenuItems: Set<DeveloperMenuItem> {
        var items: Set<DeveloperMenuItem> = [.developerMode, .holdTestKey]
        if layoutEdit != nil { items.insert(.editLayout) }
        if let mapping, mapping.hasLearnTools { items.formUnion([.learnAll, .relearn]) }
        if inputMonitor != nil { items.formUnion([.inputMonitor, .inputMonitorWindow]) }
        return items
    }

    var developerModeOn: Bool { dev != nil }
    var canBeginDeveloperMode: Bool { dev == nil && !isEditingLayout && driverForDeveloper != nil }
    func setDeveloperMode(_ on: Bool) {
        if on { _ = beginDeveloper() } else { endDeveloper() }
    }

    var canLearnAll: Bool { mapping?.canStartLearnAll ?? false }
    func learnAll() { mapping?.startLearnAll() }
    var relearnOn: Bool { mapping?.isRelearning ?? false }
    var canBeginRelearnMode: Bool { mapping?.canBeginRelearn ?? false }
    func setRelearnMode(_ on: Bool) {
        if on { _ = mapping?.beginRelearn() } else { mapping?.endRelearn() }
    }
}
