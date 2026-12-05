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
        // The Envision page's structure (ControllerView): pinned to the top, so that when the content is taller than the window the
        // bottom is cut off and never the Developer panel (a plain VStack inside `frame(maxHeight: .infinity)` is centred, which
        // pushed the top of an overflowing run above the window edge); the panel first in priority, the area where a drawing would be
        // in the flexible middle, the result table bounded below it, then the status line.
        VStack(alignment: .leading, spacing: 12) {
            // The same bar as the Envision's, above the page's content, with this controller's rows only.
            if developer, let dev = device.dev {
                DevPanel(session: dev, onDone: { device.endDeveloper() })
                    .layoutPriority(2)
            }
            // No drawing yet: during a listening run the step's words take its place, otherwise the plain status text.
            areaOfTheDrawing
                .frame(minHeight: developer && device.dev != nil ? 140 : 0, maxHeight: .infinity, alignment: .topLeading)
            if developer, let dev = device.dev, dev.finishedWithResults || !dev.rows.isEmpty {
                DevResultTable(session: dev)
                    .layoutPriority(1)
            }
            statusLine
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 8)
        .navigationTitle(device.displayName)
    }

    @ViewBuilder private var areaOfTheDrawing: some View {
        if developer, let dev = device.dev, dev.isRunning, dev.isListeningRun {
            // Like the drawing's GeometryReader on the Envision's page, a scroll view has no minimum height of its own, so the area
            // is as high as the window leaves it (at least 140) and the words scroll when they do not fit, never the page.
            ScrollView(.vertical) { DevListenWords(session: dev) }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("GDHub does not read this controller's buttons yet.")
                    .foregroundStyle(.secondary)
                if developer, device.dev == nil {
                    Button("Developer") { device.beginDeveloper() }
                        .help("Developer mode for this controller: the template picker and the run panel")
                        .accessibilityIdentifier("listed.developer")
                }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// The status line at the bottom, like the Envision's status strip: the dot and the words of the sidebar row.
    private var statusLine: some View {
        HStack(spacing: 8) {
            Circle().fill(device.status.dotColor).frame(width: 9, height: 9)
            Text(device.status.label)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .accessibilityIdentifier("listed.status")
    }
}

extension ListedDeviceStatus {
    /// Grey while disconnected, orange (the Envision row's "receiver idle" colour) while plugged in.
    var dotColor: Color { isPluggedIn ? .orange : .gray }
}
