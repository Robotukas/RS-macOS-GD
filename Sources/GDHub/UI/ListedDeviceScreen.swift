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
    /// GDHub ▸ Developer: while it is off nothing of Developer mode shows (hidden, not greyed).
    @AppStorage(DeveloperSetting.key) private var developer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The same bar as the Envision's, above the page's content, with this controller's rows only.
            if developer, let dev = device.dev {
                DevPanel(session: dev, onDone: { device.endDeveloper() })
                    .layoutPriority(2)
            }
            if developer, let dev = device.dev, dev.isRunning, dev.isListeningRun {
                // No drawing yet: the step's words take its place, with what GDHub has seen.
                DevListenWords(session: dev)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Circle().fill(device.status.dotColor).frame(width: 9, height: 9)
                        Text(device.status.label)
                    }
                    Text("GDHub does not read this controller's buttons yet.")
                        .foregroundStyle(.secondary)
                    if developer, device.dev == nil {
                        Button("Developer") { device.beginDeveloper() }
                            .help("Developer mode for this controller: the template picker and the run panel")
                            .accessibilityIdentifier("listed.developer")
                    }
                }
                .padding(.horizontal, 20)
            }
            Spacer()
            if developer, let dev = device.dev, dev.finishedWithResults || !dev.rows.isEmpty {
                DevResultTable(session: dev)
                    .layoutPriority(1)
            }
        }
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(device.displayName)
    }
}

extension ListedDeviceStatus {
    /// Grey while disconnected, orange (the Envision row's "receiver idle" colour) while plugged in.
    var dotColor: Color { isPluggedIn ? .orange : .gray }
}
