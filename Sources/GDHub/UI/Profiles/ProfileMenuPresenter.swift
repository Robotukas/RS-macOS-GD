import SwiftUI
import AppKit

/// Target of every item of one profiles menu. An `NSMenuItem` holds its target weakly, so whoever pops the menu keeps this alive.
@MainActor
final class ProfileMenuTarget: NSObject {
    private let handler: (ProfileAction) -> Void
    init(_ handler: @escaping (ProfileAction) -> Void) { self.handler = handler }

    @objc func choose(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? ProfileActionBox else { return }
        handler(box.action)
    }
}

final class ProfileActionBox: NSObject {
    let action: ProfileAction
    init(_ action: ProfileAction) { self.action = action }
}

/// Makes the native `NSMenu` of the profile screens from the pure rows. A `.submenu` row is a native submenu: it opens to the side.
@MainActor
enum ProfileNSMenuBuilder {
    static let noteWidth: CGFloat = 250
    static let dotSize: CGFloat = 11

    static func menu(for specs: [ProfileMenuSpec], target: ProfileMenuTarget) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.minimumWidth = 200
        for spec in specs { menu.addItem(item(for: spec, target: target)) }
        return menu
    }

    private static func item(for spec: ProfileMenuSpec, target: ProfileMenuTarget) -> NSMenuItem {
        switch spec.kind {
        case .separator:
            return .separator()
        case .header:
            let item = NSMenuItem(title: spec.title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.attributedTitle = NSAttributedString(string: spec.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor])
            return item
        case .note:
            let item = NSMenuItem(title: spec.title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.view = wrappedLabel(spec.title)
            return item
        case .submenu:
            let item = NSMenuItem(title: spec.title, action: nil, keyEquivalent: "")
            decorate(item, spec)
            let sub = menu(for: spec.children, target: target)
            sub.title = spec.title
            item.submenu = sub
            return item
        case .entry:
            let item = NSMenuItem(title: spec.title, action: #selector(ProfileMenuTarget.choose(_:)), keyEquivalent: "")
            item.target = target
            if let action = spec.action { item.representedObject = ProfileActionBox(action) }
            decorate(item, spec)
            return item
        }
    }

    /// The tick, the picture before the title, the grey detail after it and the red of a delete.
    private static func decorate(_ item: NSMenuItem, _ spec: ProfileMenuSpec) {
        item.state = spec.isOn ? .on : .off
        if let hex = spec.dot, let image = dot(hex) { item.image = image }
        else if spec.isFolder { item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Folder") }
        guard spec.detail != nil || spec.isDestructive else { return }
        let s = NSMutableAttributedString(string: spec.title, attributes: [
            .font: NSFont.menuFont(ofSize: 0), .foregroundColor: spec.isDestructive ? NSColor.systemRed : NSColor.labelColor])
        if let detail = spec.detail {
            s.append(NSAttributedString(string: "   " + detail, attributes: [
                .font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        item.attributedTitle = s
    }

    /// A round swatch in the profile's colour (an LED value, shown as `LightColors` shows it).
    static func dot(_ hex: String) -> NSImage? {
        guard let c = LightColors.color(hex, for: "a profile in a menu") else { return nil }
        let size = NSSize(width: dotSize, height: dotSize)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            NSColor(white: 0.5, alpha: 0.6).setStroke()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 0.5
            ring.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func wrappedLabel(_ text: String) -> NSView {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = noteWidth - 28
        let size = label.sizeThatFits(NSSize(width: noteWidth - 28, height: .greatestFiniteMagnitude))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: noteWidth, height: size.height + 6))
        label.frame = NSRect(x: 14, y: 3, width: noteWidth - 28, height: size.height)
        container.addSubview(label)
        container.setAccessibilityLabel(text)
        return container
    }
}

/// An invisible `NSView` a menu pops up from: it opens AT the chip or the row, not at the mouse. Flipped (its coordinates run down like SwiftUI's) and
/// never takes a click.
final class ProfileAnchorView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
}

/// Where SwiftUI put the anchor of one chip or row.
@MainActor
final class ProfileAnchorHandle {
    weak var view: ProfileAnchorView?
}

struct ProfileMenuAnchor: NSViewRepresentable {
    let handle: ProfileAnchorHandle

    func makeNSView(context: Context) -> ProfileAnchorView {
        let v = ProfileAnchorView()
        handle.view = v
        return v
    }

    func updateNSView(_ nsView: ProfileAnchorView, context: Context) { handle.view = nsView }
}

/// Opens a menu on a right-click or a control-click, as AppKit does for a view's own menu. It is on top of its neighbour only for those clicks
/// (every other click passes through), so the row below it keeps its tap and its drag.
final class ProfileContextCatcher: NSView {
    var provider: (() -> NSMenu?)?
    /// Held here: a menu item's target is weak.
    var keep: [AnyObject] = []

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let e = NSApp.currentEvent else { return nil }
        let isContext = e.type == .rightMouseDown || (e.type == .leftMouseDown && e.modifierFlags.contains(.control))
        return isContext ? super.hitTest(point) : nil
    }

    override func menu(for event: NSEvent) -> NSMenu? { provider?() }
}

struct ProfileContextMenu: NSViewRepresentable {
    /// Makes the rows and the target that carries them out.
    let make: () -> (specs: [ProfileMenuSpec], handler: (ProfileAction) -> Void)

    func makeNSView(context: Context) -> ProfileContextCatcher {
        let v = ProfileContextCatcher()
        configure(v)
        return v
    }

    func updateNSView(_ nsView: ProfileContextCatcher, context: Context) { configure(nsView) }

    private func configure(_ v: ProfileContextCatcher) {
        v.provider = { [weak v] in
            let made = make()
            guard !made.specs.isEmpty else { return nil }
            let target = ProfileMenuTarget(made.handler)
            v?.keep = [target]
            return ProfileNSMenuBuilder.menu(for: made.specs, target: target)
        }
    }
}
