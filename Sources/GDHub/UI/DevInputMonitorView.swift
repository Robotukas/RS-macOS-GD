import SwiftUI
import AppKit

// The Developer input monitor of a listed controller (mockup C, docs/mockups/omega-input-monitor.html): the toggle and the panel on the
// controller's page, the panel in its own window, and the menu items. Everything here shows what `DevInputMonitor` publishes; nothing
// here reads a device.

/// The identifier of the own window's scene, and the one key the toggle shares with the Envision's page.
enum DevInputMonitorWindow {
    static let id = "input-monitor"
    static let showKey = "showInputMonitor"

    static func title(_ deviceName: String) -> String { "Input monitor — \(deviceName)" }
}

// MARK: - On the page

/// What sits under a listed controller's drawing and status strip while GDHub ▸ Developer is ticked: the toggle the Envision's page has, and
/// below it the panel, or one line when the panel is open in its own window. The panel is hidden (and the monitor stopped) while the
/// device's Developer mode is on, as the Envision's is.
struct ListedInputMonitorSection: View {
    @ObservedObject var device: ListedDevice
    @ObservedObject var monitor: DevInputMonitor
    @AppStorage(DevInputMonitorWindow.showKey) private var showMonitor = true
    @Environment(\.dismissWindow) private var dismissWindow

    private var panelWanted: Bool { showMonitor && device.dev == nil }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Button {
                    showMonitor.toggle()
                } label: {
                    Label(showMonitor ? "Hide input monitor" : "Show input monitor", systemImage: showMonitor ? "chevron.down" : "chevron.up")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("listed.monitor.toggle")
                Spacer()
                // A recording goes on when the panel is hidden: its chip and Stop stay here, so that it is never running out of sight.
                if !(panelWanted && !monitor.inOwnWindow) {
                    InputRecordButton(recorder: monitor.recorder, showRecord: false,
                                      onStart: {}, onStop: { monitor.stopRecording() })
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            if panelWanted {
                if monitor.inOwnWindow {
                    HStack(spacing: 6) {
                        Text("The input monitor is open in its own window.").foregroundStyle(.secondary)
                        Button("Put it back here") {
                            monitor.setOwnWindow(false)
                            dismissWindow(id: DevInputMonitorWindow.id)
                        }
                        .buttonStyle(.link)
                        Spacer()
                    }
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("listed.monitor.inWindow")
                } else {
                    DevInputMonitorView(monitor: monitor, inWindow: false)
                        .frame(height: 220)
                        .accessibilityIdentifier("listed.monitor.panel")
                }
            }
        }
        .onAppear { monitor.setPageShowing(panelWanted) }
        .onChange(of: panelWanted) { _, on in monitor.setPageShowing(on) }
        .onDisappear { monitor.setPageShowing(false) }
    }
}

// MARK: - The panel

struct DevInputMonitorView: View {
    @ObservedObject var monitor: DevInputMonitor
    /// In its own window (the button then puts it back on the page).
    let inWindow: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        let s = monitor.snapshot
        VStack(alignment: .leading, spacing: 6) {
            header(s)
            InputRecordSavedLine(recorder: monitor.recorder)
            if !s.sources.isEmpty { chips(s) }
            ForEach(s.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            held(s)
            raw(s)
            DevMonitorLog(lines: s.log, baseNs: monitor.timeBase.ns, baseDate: monitor.timeBase.date, empty: emptyWords)
                .equatable()
        }
        .padding(10)
    }

    /// What the empty log says: why nothing is read, or what to do.
    private var emptyWords: String {
        if monitor.developerMode { return "Developer mode is on: the monitor is stopped so that a run can read the controller." }
        if !monitor.receiverPresent { return "The controller is not plugged in." }
        if monitor.snapshot.sources.isEmpty { return "Waiting for the controller's reports…" }
        return "Press any button on the controller: each change shows here."
    }

    private func header(_ s: DevInputMonitorSnapshot) -> some View {
        HStack(spacing: 8) {
            Text("Input monitor").font(.headline)
            Text([monitor.deviceName, s.connection].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            InputRecordButton(recorder: monitor.recorder, canStart: monitor.canRecord,
                              onStart: { monitor.startRecording() }, onStop: { monitor.stopRecording() })
            Button(s.paused ? "▶ Go on" : "❚❚ Pause") { monitor.togglePause() }
                .accessibilityIdentifier("monitor.pause")
            Button("Clear") { monitor.clear() }
                .accessibilityIdentifier("monitor.clear")
            if inWindow {
                Button("Put back on the page") {
                    monitor.setOwnWindow(false)
                    dismissWindow(id: DevInputMonitorWindow.id)
                }
                .accessibilityIdentifier("monitor.putBack")
            } else {
                Button("⧉ Own window") {
                    monitor.setOwnWindow(true)
                    openWindow(id: DevInputMonitorWindow.id)
                }
                .accessibilityIdentifier("monitor.ownWindow")
            }
        }
        .controlSize(.small)
    }

    /// The source chips wrap onto a second line in a narrow window (the own window's 760 pt cut the last chip off).
    private func chips(_ s: DevInputMonitorSnapshot) -> some View {
        DevFlowLayout(spacing: 6) {
            ForEach(s.sources) { src in
                HStack(spacing: 4) {
                    Text(src.title).fontWeight(.semibold)
                    Text("· \(src.detail) · \(src.rate)").foregroundStyle(.secondary)
                }
                .font(.caption)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.secondary.opacity(0.15)))
                .overlay(Capsule().stroke(src.flashing ? Color.orange : Color.secondary.opacity(0.35), lineWidth: 1))
                .help(src.detail)
            }
        }
    }

    private func held(_ s: DevInputMonitorSnapshot) -> some View {
        HStack(spacing: 5) {
            Text("Held now").font(.callout).foregroundStyle(.secondary)
            if s.held.isEmpty {
                Text("nothing").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(s.held) { h in
                    Text(h.text)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .background(Capsule().fill(Color.orange))
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 18)
        .lineLimit(1)
    }

    @ViewBuilder private func raw(_ s: DevInputMonitorSnapshot) -> some View {
        if let r = s.raw {
            Text(Self.rawText(r))
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.tail)
                .textSelection(.enabled)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.18)))
        }
    }

    /// "report 01  01 80 7f …": the changed bytes on orange, the bytes that move by themselves dim, "… 48 more bytes" at the end.
    static func rawText(_ r: DevInputMonitorSnapshot.RawLine) -> AttributedString {
        var out = AttributedString(r.label + "  ")
        out.foregroundColor = .secondary
        for (i, b) in r.bytes.enumerated() {
            var piece = AttributedString(String(b, radix: 16).leftPadded(to: 2) + " ")
            if i < r.changed.count, r.changed[i] {
                piece.foregroundColor = .black
                piece.backgroundColor = .orange
            } else if i < r.still.count, r.still[i] {
                piece.foregroundColor = Color.secondary.opacity(0.55)
            }
            out += piece
        }
        if r.more > 0 {
            var more = AttributedString("… \(r.more) more byte\(r.more == 1 ? "" : "s")")
            more.foregroundColor = .secondary
            out += more
        }
        return out
    }
}

/// The log, newest first. Only re-drawn when its lines change (the panel around it is refreshed ten times a second).
struct DevMonitorLog: View, Equatable {
    let lines: [DevInputMonitorSnapshot.Line]
    let baseNs: UInt64
    let baseDate: Date
    let empty: String

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if lines.isEmpty {
                    Text(empty).font(.callout).foregroundStyle(.secondary).padding(6)
                }
                ForEach(lines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(DevInputMonitorText.time(line.tNs, baseNs: baseNs, baseDate: baseDate)).foregroundStyle(.secondary)
                            .frame(width: 92, alignment: .leading)
                        Text(line.source).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                        Text(line.text).frame(maxWidth: .infinity, alignment: .leading)
                        Text(line.place).foregroundStyle(.secondary).frame(alignment: .trailing)
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(line.id == lines.first?.id ? Color.orange.opacity(0.08) : Color.clear)
                }
            }
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.18)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25), lineWidth: 0.5))
        .accessibilityIdentifier("monitor.log")
    }
}

// MARK: - The own window

/// The content of the own window: the panel of the device whose monitor is in it. Closing the window puts the monitor back on the page;
/// unticking GDHub ▸ Developer closes it.
struct DevInputMonitorWindowRoot: View {
    let listed: [ListedDevice]
    @AppStorage(DeveloperSetting.key) private var developer = false
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        let shown = listed.filter { $0.inputMonitor != nil }
        ZStack {
            ForEach(shown) { device in
                if let monitor = device.inputMonitor { DevInputMonitorWindowContent(device: device, monitor: monitor) }
            }
        }
        .frame(minWidth: 520, minHeight: 300)
        .onChange(of: developer) { _, on in
            if !on {
                listed.forEach { $0.inputMonitor?.setOwnWindow(false) }
                dismissWindow(id: DevInputMonitorWindow.id)
            }
        }
        .onAppear {
            // A window the system brought back at launch with nothing in it.
            if !developer || !listed.contains(where: { $0.inputMonitor?.inOwnWindow == true }) { dismissWindow(id: DevInputMonitorWindow.id) }
        }
    }
}

private struct DevInputMonitorWindowContent: View {
    @ObservedObject var device: ListedDevice
    @ObservedObject var monitor: DevInputMonitor

    var body: some View {
        if monitor.inOwnWindow {
            DevInputMonitorView(monitor: monitor, inWindow: true)
                .navigationTitle(DevInputMonitorWindow.title(device.displayName))
                .background(DevWindowCloseObserver { monitor.setOwnWindow(false) })
        }
    }
}

/// Tells when the window that holds a view is closed (the red button, ⌘W): the monitor then goes back to the page.
struct DevWindowCloseObserver: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> NSView { Watcher(onClose: onClose) }
    func updateNSView(_ view: NSView, context: Context) { (view as? Watcher)?.onClose = onClose }

    final class Watcher: NSView {
        var onClose: () -> Void
        private var token: NSObjectProtocol?

        init(onClose: @escaping () -> Void) {
            self.onClose = onClose
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let token { NotificationCenter.default.removeObserver(token) }
            token = nil
            guard let window else { return }
            token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                self?.onClose()
            }
        }

        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }
}

// MARK: - The menu

/// The Developer menu while a listed controller is selected: the same items in the same order as the Envision's (`DeveloperMenuItems`), acting on it.
/// Its own are the input monitor's two items (when it has a monitor): "Input monitor" (⌥⌘I, ticked while it is shown, wherever it is) and "Input monitor in
/// its own window" (⇧⌥⌘I). A controller with a Mapping mode also has its model observed here, so that Learn all and Re-learn are greyed and ticked as it
/// changes (the menu is rebuilt by what the views observe, and a view whose inputs are equal is not rebuilt).
struct ListedDeveloperCommands: View {
    @ObservedObject var device: ListedDevice

    var body: some View {
        if let mapping = device.mapping {
            WithMapping(device: device, mapping: mapping)
        } else {
            ListedMenuItems(device: device)
        }
    }

    private struct WithMapping: View {
        @ObservedObject var device: ListedDevice
        @ObservedObject var mapping: ListedMappingModel

        var body: some View {
            ListedMenuItems(device: device)
        }
    }
}

/// The Developer menu's items of a listed controller: Edit layout is the layout's (`ListedEditLayoutItem`), the two input monitor items the monitor's.
private struct ListedMenuItems: View {
    @ObservedObject var device: ListedDevice

    var body: some View {
        DeveloperMenuItems(host: device) { item in
            if item == .editLayout { ListedEditLayoutItem(device: device) } else { ListedMonitorItem(device: device, item: item) }
        }
    }
}

/// One of the input monitor's items (the monitor is observed here; nothing when the controller has none).
private struct ListedMonitorItem: View {
    let device: ListedDevice
    let item: DeveloperMenuItem

    var body: some View {
        if let monitor = device.inputMonitor { Item(monitor: monitor, item: item) }
    }

    private struct Item: View {
        @ObservedObject var monitor: DevInputMonitor
        let item: DeveloperMenuItem
        @AppStorage(DevInputMonitorWindow.showKey) private var showMonitor = true
        @Environment(\.openWindow) private var openWindow
        @Environment(\.dismissWindow) private var dismissWindow

        var body: some View {
            switch item {
            case .inputMonitor:
                Toggle("Input monitor", isOn: SwiftUI.Binding(
                    get: { showMonitor || monitor.inOwnWindow },
                    set: { on in
                        showMonitor = on
                        if !on, monitor.inOwnWindow {
                            monitor.setOwnWindow(false)
                            dismissWindow(id: DevInputMonitorWindow.id)
                        }
                    }))
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .accessibilityIdentifier(item.accessibilityID)
            case .inputMonitorWindow:
                Toggle("Input monitor in its own window", isOn: SwiftUI.Binding(
                    get: { monitor.inOwnWindow },
                    set: { on in
                        monitor.setOwnWindow(on)
                        if on { showMonitor = true; openWindow(id: DevInputMonitorWindow.id) } else { dismissWindow(id: DevInputMonitorWindow.id) }
                    }))
                    .keyboardShortcut("i", modifiers: [.command, .option, .shift])
                    .accessibilityIdentifier(item.accessibilityID)
            default:
                EmptyView()
            }
        }
    }
}
