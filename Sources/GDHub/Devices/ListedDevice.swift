import Foundation
import Combine

/// What the list says of a device GDHub only watches in the I/O Registry (nothing is opened): there or not, and through which
/// identity. "Connected" and "Asleep" need the device's own presence rule, so they come later from the engine.
enum ListedDeviceStatus: Equatable, Sendable {
    case disconnected
    case pluggedIn(role: String)

    var isPluggedIn: Bool {
        if case .pluggedIn = self { return true }
        return false
    }

    /// The words of the row. "Disconnected" is the Envision row's word.
    var label: String {
        switch self {
        case .disconnected: return ControllerStatus.disconnected.label
        case .pluggedIn(let role): return role == "cable" ? "Plugged in by cable" : "Receiver plugged in"
        }
    }

    /// The role to report when several identities are present: "linked" first, then "pcMode", then any other (in the
    /// description's order).
    static func from(present: Set<USBID>, description: DeviceDescription) -> ListedDeviceStatus {
        let here = description.identities.filter { present.contains($0.usbID) }
        for role in ["linked", "pcMode"] {
            if let i = here.first(where: { $0.role == role }) { return .pluggedIn(role: i.role) }
        }
        if let i = here.first { return .pluggedIn(role: i.role) }
        return .disconnected
    }
}

/// A device that is listed in the sidebar and has no decoding yet: its description and its status from the USB watch.
@MainActor
final class ListedDevice: ObservableObject, Identifiable {
    let description: DeviceDescription
    @Published var status: ListedDeviceStatus = .disconnected

    /// Developer mode on this device's page (GDHub ▸ Developer must be on): the picker of its own rows, "Driven by Listening only",
    /// Start / Stop. nil while the mode is off. The Envision's mode lives on `EnvisionProDevice.dev` and is not touched by this one.
    @Published private(set) var dev: DevSession?
    /// What a session runs against (the app's driver manager; set once by `AppModel`). Without it the mode cannot begin.
    var driverForDeveloper: DriverManager?
    /// Where this device's session reads templates and writes reports; nil = the support folder (tests pass their own).
    var developerTemplateFolder: URL?
    var developerReportDirectory: URL?
    var developerDefaults: UserDefaults = .standard
    /// How the session is made. nil = the real one; tests set it to give the session fakes for the raw tap and the USB watcher.
    var developerSessionFactory: (@MainActor (ListedDevice, DriverManager) -> DevSession)?

    nonisolated var id: String { description.id }
    var displayName: String { description.displayName }

    init(description: DeviceDescription) { self.description = description }

    /// Switches Developer mode on for this device. Refused (false) while it is on or when there is no driver manager.
    @discardableResult
    func beginDeveloper() -> Bool {
        guard dev == nil, let driver = driverForDeveloper else { return false }
        dev = developerSessionFactory?(self, driver)
            ?? DevSession(listed: self, driver: driver, defaults: developerDefaults, templateFolder: developerTemplateFolder,
                          reportDirectory: developerReportDirectory)
        return true
    }

    /// Switches Developer mode off: stops a run (its report is written), drops the session. Like the Envision's `endDeveloper`.
    func endDeveloper() {
        guard let session = dev else { return }
        if session.isRunning { session.stop() }
        session.shutDown()
        dev = nil
    }

    /// The pairs now present on USB.
    func update(present: Set<USBID>) {
        let s = ListedDeviceStatus.from(present: present, description: description)
        if s != status { status = s }
    }
}

/// Which device the sidebar has selected.
enum DeviceSelection {
    /// The `@AppStorage` key that holds the selected device's id.
    static let key = "selectedDevice"

    /// The stored id if it names the Envision or a listed device, otherwise the Envision.
    static func resolved(_ stored: String, listed: [String]) -> String {
        stored == DeviceRegistry.envisionID || listed.contains(stored) ? stored : DeviceRegistry.envisionID
    }
}
