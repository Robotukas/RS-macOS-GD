import SwiftUI

/// The sidebar row of a listed device: the same look as the Envision's row (a status dot, the name, the status words).
struct ListedDeviceRow: View {
    @ObservedObject var device: ListedDevice

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(device.status.dotColor).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.displayName)
                Text(device.status.label).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The page of a listed device that has no drawing and no decoding yet. It reads only the description and the status, so any
/// registered device gets it.
struct ListedDeviceScreen: View {
    @ObservedObject var device: ListedDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(device.status.dotColor).frame(width: 9, height: 9)
                Text(device.status.label)
            }
            Text("GDHub does not read this controller's buttons yet.")
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(device.displayName)
    }
}

extension ListedDeviceStatus {
    /// Grey while disconnected, orange (the Envision row's "receiver idle" colour) while plugged in.
    var dotColor: Color { isPluggedIn ? .orange : .gray }
}
