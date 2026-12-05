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

    nonisolated var id: String { description.id }
    var displayName: String { description.displayName }

    init(description: DeviceDescription) { self.description = description }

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
