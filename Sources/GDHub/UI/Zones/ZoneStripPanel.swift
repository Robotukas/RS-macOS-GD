import SwiftUI
import AppKit

/// The strip's panel (docs/plans/omega-plan.md, O7f): a small, borderless, non-activating panel at the bottom of the Mac's main screen. It is above
/// full-screen apps and games (it joins every space and the full-screen ones, at the status-bar level, and stays when GDHub is not in front), ignores the
/// mouse, and never takes the focus or a key. It is made when the strip is first shown, and ordered out when it is let go.
@MainActor
final class ZoneStripPanel: ZoneStripPresenting {
    /// A panel that can never become key or main.
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private var panel: Panel?
    private var host: NSHostingView<ZoneStripView>?

    /// The collection behaviour that keeps it over full-screen spaces (tested).
    static let collectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    /// Above the menu bar and full-screen windows, below the screen saver.
    static let level = NSWindow.Level.statusBar

    func show(_ state: ZoneStripState) {
        let view = ZoneStripView(state: state)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if let host {
            host.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            self.host = host
            panel.contentView = host
        }
        let size = host?.fittingSize ?? NSSize(width: 360, height: 80)
        panel.setContentSize(size)
        // The bottom of the main screen (the one with the menu bar), a little above its edge, in the middle.
        let screen = NSScreen.screens.first ?? NSScreen.main
        if let frame = screen?.frame { panel.setFrameOrigin(Self.origin(of: size, onScreen: frame)) }
        panel.orderFrontRegardless()                                  // never activates GDHub, never takes the focus
    }

    func hide() { panel?.orderOut(nil) }

    /// Where the strip's bottom left goes on a screen whose frame is `screen`: in the middle, a little above the bottom edge.
    static func origin(of size: NSSize, onScreen screen: NSRect) -> NSPoint {
        NSPoint(x: screen.midX - size.width / 2, y: screen.minY + 28)
    }

    /// A panel made as the strip makes its own, not shown (the tests look at its settings and never open a window).
    func makePanelForTesting() -> NSPanel { makePanel() }

    private func makePanel() -> Panel {
        let p = Panel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 80), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = Self.level
        p.collectionBehavior = Self.collectionBehavior
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true
        p.setAccessibilityElement(false)
        return p
    }

    /// For tests: the panel's settings, without showing it.
    var panelForTesting: NSPanel? { panel }
}

/// The strip as it is drawn: the shifter's name, then the zones in rows; each cell its pick's symbol, orange and filled while pressed.
struct ZoneStripView: View {
    let state: ZoneStripState

    var body: some View {
        VStack(spacing: 4) {
            Text("\(state.shifter) · zones").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.6))
            ForEach(Array(state.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        Text(cell.label)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .frame(width: max(54, cell.w * 360), height: 34)
                            .background(cell.pressed ? Color.orange.opacity(0.85) : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(cell.pressed ? Color.orange : Color.white.opacity(0.35), lineWidth: 1))
                    }
                }
            }
        }
        .padding(10)
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
        .padding(4)
        .fixedSize()
    }
}
