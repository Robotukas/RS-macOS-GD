import SwiftUI
import AppKit
import os

/// Colours of the Mapping UI, from the approved mockup (v6).
enum RemapColors {
    /// `--accent`: a remapped label's border and "→ Y".
    static let accent = Color(red: 1.0, green: 138.0 / 255, blue: 31.0 / 255)
    /// `--accent-soft`: the fill of a remapped label.
    static let accentSoft = Color(red: 58.0 / 255, green: 42.0 / 255, blue: 23.0 / 255)
    /// `--off`: the arrow of "→ Nothing".
    static let off = Color(red: 138.0 / 255, green: 138.0 / 255, blue: 148.0 / 255)
    /// The dashed border every label gets while Mapping is on.
    static let mappingBorder = Color(red: 109.0 / 255, green: 143.0 / 255, blue: 196.0 / 255)
    /// `--warn`: the conflict note in a menu and the conflict hint line in the toolbar (mockup v7b).
    static let warning = Color(red: 232.0 / 255, green: 179.0 / 255, blue: 57.0 / 255)
    /// `--new`: the outline on the label and button whose menu is open.
    static let selection = Color(red: 76.0 / 255, green: 157.0 / 255, blue: 1.0)
    /// `.hint.flash`.
    static let flash = Color(red: 1.0, green: 217.0 / 255, blue: 138.0 / 255)
}

/// A small invisible `NSView` placed in each drawn view. The menu pops up from it, so it opens AT the clicked button or
/// label (decision 3). It is flipped (its coordinates run down like SwiftUI's) and never takes a click.
final class RemapAnchorView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
}

private final class WeakAnchor {
    weak var view: RemapAnchorView?
    init(_ view: RemapAnchorView) { self.view = view }
}

/// The anchor of one drawn view, as SwiftUI sees it.
struct RemapAnchor: NSViewRepresentable {
    let presenter: RemapMenuPresenter
    let side: ControlLayout.Side

    func makeNSView(context: Context) -> RemapAnchorView {
        let v = RemapAnchorView()
        presenter.register(v, side: side)
        return v
    }

    func updateNSView(_ nsView: RemapAnchorView, context: Context) {
        presenter.register(nsView, side: side)
    }
}

/// The anchor of the list of controls that are not on the drawing yet (Mapping shows it above the views): the menu of a
/// chip pops up from it, at the chip. A control that is not on the drawing has no view of its own to anchor to.
struct RemapStripAnchor: NSViewRepresentable {
    let presenter: RemapMenuPresenter

    func makeNSView(context: Context) -> RemapAnchorView {
        let v = RemapAnchorView()
        presenter.registerStrip(v)
        return v
    }

    func updateNSView(_ nsView: RemapAnchorView, context: Context) {
        presenter.registerStrip(nsView)
    }
}

/// Target of every item of one popped menu. Kept alive by the presenter until `popUp` returns.
@MainActor
final class RemapMenuTarget: NSObject {
    private let handler: (RemapPick) -> Void
    init(_ handler: @escaping (RemapPick) -> Void) { self.handler = handler }

    @objc func choose(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? RemapPickBox else { return }
        handler(box.pick)
    }
}

/// What a menu item carries: its pick.
final class RemapPickBox: NSObject {
    let pick: RemapPick
    init(_ pick: RemapPick) { self.pick = pick }
}

/// Makes the native `NSMenu` of the Mapping mode from the pure item list. A `.submenu` row is a native submenu: it opens to the side.
@MainActor
enum RemapNSMenuBuilder {
    static let noteWidth: CGFloat = 250
    /// The warning amber of the conflict note (`RemapColors.warning`).
    static let warningColor = NSColor(srgbRed: 232.0 / 255, green: 179.0 / 255, blue: 57.0 / 255, alpha: 1)
    /// How tall a picture in a menu row is.
    static let glyphHeight: CGFloat = 13

    static func menu(for specs: [RemapMenuItemSpec], target: RemapMenuTarget) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false           // the enabled flags are ours (header, notes, Reset)
        menu.minimumWidth = 220
        for spec in specs { menu.addItem(item(for: spec, target: target)) }
        return menu
    }

    private static func item(for spec: RemapMenuItemSpec, target: RemapMenuTarget) -> NSMenuItem {
        switch spec.kind {
        case .separator:
            return .separator()
        case .header, .section:
            let item = NSMenuItem(title: spec.title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.attributedTitle = NSAttributedString(string: spec.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: spec.kind == .header ? .semibold : .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
            return item
        case .note, .footnote, .conflict, .footer, .warning:
            let item = NSMenuItem(title: spec.title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            switch spec.kind {
            case .note: item.view = wrappedLabel(spec.title, color: .systemOrange)
            case .conflict: item.view = wrappedLabel(spec.title, color: warningColor, weight: .semibold)
            case .warning: item.view = wrappedLabel(spec.title, color: warningColor)
            default: item.view = wrappedLabel(spec.title, color: .secondaryLabelColor)
            }
            return item
        case .submenu:
            let item = NSMenuItem(title: spec.title, action: nil, keyEquivalent: "")
            item.isEnabled = spec.isEnabled
            item.state = spec.isOn ? .on : .off
            let sub = menu(for: spec.children, target: target)
            sub.title = spec.title                  // a submenu gives its title to the item that holds it
            item.submenu = sub
            if let detail = spec.detail { item.attributedTitle = titled(spec.title, tags: [], detail: detail) }
            return item
        case .entry, .reset:
            let item = NSMenuItem(title: spec.title, action: #selector(RemapMenuTarget.choose(_:)), keyEquivalent: "")
            item.target = target
            item.isEnabled = spec.isEnabled
            item.state = spec.isOn ? .on : .off
            if let pick = spec.pick { item.representedObject = RemapPickBox(pick) }
            if let glyph = spec.glyph, let image = RemapGlyphImage.image(for: glyph, height: glyphHeight) { item.image = image }
            if !spec.tags.isEmpty { item.attributedTitle = titled(spec.title, tags: spec.tags, detail: nil) }
            return item
        }
    }

    /// The row's title with grey text after it: tags ("default") or the current pick (a symbol, or a small picture).
    private static func titled(_ title: String, tags: [String], detail: RemapGlyph?) -> NSAttributedString {
        let s = NSMutableAttributedString(string: title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        let grey: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        if !tags.isEmpty { s.append(NSAttributedString(string: "   " + tags.joined(separator: "   "), attributes: grey)) }
        guard let detail else { return s }
        s.append(NSAttributedString(string: "   ", attributes: grey))
        switch detail {
        case .text(let t):
            s.append(NSAttributedString(string: t, attributes: grey))
        default:
            if let image = RemapGlyphImage.image(for: detail, height: glyphHeight - 1, color: .secondaryLabelColor) {
                let attachment = NSTextAttachment()
                attachment.image = image
                attachment.bounds = CGRect(x: 0, y: -2, width: image.size.width, height: image.size.height)
                s.append(NSAttributedString(attachment: attachment))
            }
            if let trailing = detail.trailingText { s.append(NSAttributedString(string: " " + trailing, attributes: grey)) }
        }
        return s
    }

    /// A disabled item cannot wrap its title, so a long note is a small wrapping label in a custom view.
    private static func wrappedLabel(_ text: String, color: NSColor, weight: NSFont.Weight = .regular) -> NSView {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.systemFont(ofSize: 11, weight: weight)
        label.textColor = color
        label.preferredMaxLayoutWidth = noteWidth - 28
        let size = label.sizeThatFits(NSSize(width: noteWidth - 28, height: .greatestFiniteMagnitude))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: noteWidth, height: size.height + 6))
        label.frame = NSRect(x: 14, y: 3, width: noteWidth - 28, height: size.height)
        container.addSubview(label)
        container.setAccessibilityLabel(text)
        return container
    }
}

/// What the Mapping menu asks of the page it opens on: whether Mapping is on and a click may open a menu, the layout, the mapping in force, how a
/// pick is saved, and the rows of the menu for one control. `EnvisionProDevice` is the Envision's (its own `RemapMenuModel`); a listed
/// controller's page has `ListedMappingModel` (docs/plans/omega-plan.md, O7).
@MainActor
protocol RemapHosting: AnyObject {
    var isRemapping: Bool { get }
    var mapping: ControlMapping { get }
    var remapLayout: ControlLayout? { get }
    var keysNeedNoPermission: Bool { get }
    /// A click on a label may open the menu now (the mode gate says so).
    var clickOpensMenu: Bool { get }
    func setRemapMenuControl(_ id: String?)
    func setOutput(_ output: ControlOutput, for id: String)
    func resetOutput(for id: String)
    /// "Learn its key…" was chosen for `id` (only a controller with learnable controls offers it).
    func learnKey(for id: String)
    /// A pick of the Touch menu (only a controller with a touchpad has one).
    func setTouch(_ choice: TouchChoice)
    /// The pick sends mouse events and macOS has not been told it may.
    func touchPickAsksPermission(_ choice: TouchChoice) -> Bool
    /// "Edit its zones…" was chosen for a TrackPad Shifter (docs/plans/omega-plan.md, O7f): the zone editor opens in the drawing's place.
    func editZones(for id: String)
    /// "Show zones on screen" was ticked or unticked on a TrackPad Shifter's menu.
    func setZoneStrip(_ on: Bool, for id: String)
    /// A control the layout does not draw (a zone of the zone editor): the presenter asks for it when the layout has none of that id.
    func pseudoControl(id: String) -> ControlLayout.Control?
    /// The rows of the menu for `control`; nil: no menu (the control is not on the layout).
    func menuSpecs(for control: ControlLayout.Control, recentKeys: [KeyChord]) -> [RemapMenuItemSpec]?
}

extension RemapHosting {
    /// The Envision's menu has no such row.
    func learnKey(for id: String) {}
    func setTouch(_ choice: TouchChoice) {}
    func touchPickAsksPermission(_ choice: TouchChoice) -> Bool { false }
    func editZones(for id: String) {}
    func setZoneStrip(_ on: Bool, for id: String) {}
    func pseudoControl(id: String) -> ControlLayout.Control? { nil }
}

extension EnvisionProDevice: RemapHosting {
    var remapLayout: ControlLayout? { layout }
    var clickOpensMenu: Bool { modeGate.clickAction(on: .label) == .openMenu }

    func menuSpecs(for control: ControlLayout.Control, recentKeys: [KeyChord]) -> [RemapMenuItemSpec]? {
        RemapMenuModel(controlID: control.id, label: control.label, kind: control.kind, mapping: mapping,
                       labelOf: { [layout] in layout?.control(id: $0)?.label ?? $0 },
                       developer: DeveloperSetting.isOn(), keysAllowed: keysNeedNoPermission, recentKeys: recentKeys).itemSpecs()
    }
}

/// Opens the Mapping menu for a control. Held by the controller view as a `@StateObject`; it has no published state, so a
/// pop never re-renders the screen by itself (the device's `remapMenuControl` does that, for the selection outline).
@MainActor
final class RemapMenuPresenter: ObservableObject {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "mapping-menu")
    /// Every live anchor of a side, oldest first. The same side can be drawn by more than one view over time (the
    /// normal drawing, the focused one of Developer mode, another view tab); SwiftUI does not call `updateNSView` on
    /// a view whose inputs did not change, so a single slot was left pointing at a view that had gone away.
    private var anchors: [ControlLayout.Side: [WeakAnchor]] = [:]
    private var stripAnchors: [WeakAnchor] = []
    /// A menu was asked for and is popped on the next run-loop turn.
    private(set) var pending = false
    private(set) var isOpen = false

    /// Where a menu is anchored: one of the drawn views, or the list of controls that are not on the drawing.
    enum Place: Equatable { case side(ControlLayout.Side), strip }

    func register(_ view: RemapAnchorView, side: ControlLayout.Side) {
        var list = (anchors[side] ?? []).filter { $0.view != nil && $0.view !== view }
        list.append(WeakAnchor(view))                // the newest registration is tried first
        anchors[side] = list
    }

    func registerStrip(_ view: RemapAnchorView) {
        var list = stripAnchors.filter { $0.view != nil && $0.view !== view }
        list.append(WeakAnchor(view))
        stripAnchors = list
    }

    /// The anchor view of a drawn view: the newest one that is in a window, else the newest one alive, else nil.
    func anchor(for side: ControlLayout.Side) -> RemapAnchorView? { anchor(at: .side(side)) }

    func anchor(at place: Place) -> RemapAnchorView? {
        let alive: [RemapAnchorView]
        switch place {
        case .side(let side): alive = (anchors[side] ?? []).compactMap(\.view)
        case .strip: alive = stripAnchors.compactMap(\.view)
        }
        return alive.last { $0.window != nil } ?? alive.last
    }

    /// Called from a click (or an accessibility action). The menu is popped on the next run-loop turn, in the common
    /// modes, so the tap returns first and the click that opened it is finished; a menu opened inside the click's own
    /// block would also hold back everything else that runs on the main queue while it is open.
    /// - Parameter point: where the menu's top left goes, in the coordinates of the drawn view's anchor (SwiftUI's, y down).
    func present(controlID: String, side: ControlLayout.Side, at point: CGPoint, device: any RemapHosting) {
        present(controlID: controlID, place: .side(side), at: point, device: device)
    }

    /// The same for a chip of the list of controls that are not on the drawing; `point` is in the strip's own space.
    func presentFromStrip(controlID: String, at point: CGPoint, device: any RemapHosting) {
        present(controlID: controlID, place: .strip, at: point, device: device)
    }

    private func present(controlID: String, place: Place, at point: CGPoint, device: any RemapHosting) {
        guard device.clickOpensMenu, !pending, !isOpen else { return }
        pending = true
        RunLoop.main.perform(inModes: [.common]) { [weak self, weak device] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = false
                guard let device else { return }
                self.pop(controlID: controlID, place: place, at: point, device: device)
            }
        }
    }

    private func pop(controlID: String, place: Place, at point: CGPoint, device: any RemapHosting) {
        guard device.isRemapping, !isOpen, let anchor = anchor(at: place), anchor.window != nil,
              let control = device.remapLayout?.control(id: controlID) ?? device.pseudoControl(id: controlID) else {
            let found = self.anchor(at: place)
            Self.log.error("no menu for \(controlID, privacy: .public): mapping=\(device.isRemapping) open=\(self.isOpen) anchor=\(found != nil) inWindow=\(found?.window != nil)")
            return
        }
        guard let specs = device.menuSpecs(for: control, recentKeys: RecentKeys.load()) else { return }
        let target = RemapMenuTarget { [weak self, weak device, weak anchor] pick in
            guard let self, let device else { return }
            switch pick {
            case .output(let output): Self.apply(output, for: controlID, on: device)
            case .reset: device.resetOutput(for: controlID)
            case .learnKey: DispatchQueue.main.async { [weak device] in device?.learnKey(for: controlID) }     // after the menu has closed
            case .touch(let choice):
                if device.touchPickAsksPermission(choice) { PostEventPermission.request() }
                device.setTouch(choice)
            case .editZones: DispatchQueue.main.async { [weak device] in device?.editZones(for: controlID) }          // after the menu has closed
            case .zoneStrip(let on): device.setZoneStrip(on, for: controlID)
            case .chooseKey:
                // After the menu has closed: a window opened inside the menu's own tracking would be stuck behind it.
                DispatchQueue.main.async { [weak self, weak device, weak anchor] in
                    guard let self, let device else { return }
                    self.openKeyWindow(controlID: controlID, label: control.label, device: device, over: anchor?.window)
                }
            }
        }
        let menu = RemapNSMenuBuilder.menu(for: specs, target: target)
        isOpen = true
        device.setRemapMenuControl(controlID)
        // Returns when the menu closes; the pick (if any) was delivered to `target` before that.
        menu.popUp(positioning: nil, at: point, in: anchor)
        device.setRemapMenuControl(nil)
        isOpen = false
        withExtendedLifetime(target) {}
    }

    // MARK: Picking

    /// Sets a control's output. The first pick that sends keys or the mouse while macOS has not been told it may asks macOS now (never
    /// at launch): it shows its own dialog the first time.
    static func apply(_ output: ControlOutput, for controlID: String, on device: any RemapHosting) {
        if PostEventPermission.shouldAsk(for: output, allowed: device.keysNeedNoPermission) { PostEventPermission.request() }
        device.setOutput(output, for: controlID)
    }

    // MARK: The key window

    private var keyWindow: KeyWindowController?
    /// The open key window's model (nil while none is open).
    private(set) var keyWindowModel: KeyWindowModel?

    /// "Choose on the keyboard…": the key window, as a sheet on the window the menu came from. Use sets the key and remembers it.
    func openKeyWindow(controlID: String, label: String, device: any RemapHosting, over window: NSWindow?) {
        guard keyWindow == nil else { return }
        var current: KeyChord?
        if case .key(let c) = device.mapping.effectiveOutput(controlID), !c.isMedia { current = c }
        let model = KeyWindowModel(controlLabel: label, current: current, keysAllowed: device.keysNeedNoPermission)
        let controller = KeyWindowController(model: model)
        model.onUse = { [weak self, weak device, weak controller] chord in
            if let device {
                RecentKeys.remember(chord)
                Self.apply(.key(chord), for: controlID, on: device)
            }
            controller?.close()
            self?.keyWindow = nil
            self?.keyWindowModel = nil
        }
        model.onCancel = { [weak self, weak controller] in
            controller?.close()
            self?.keyWindow = nil
            self?.keyWindowModel = nil
        }
        keyWindow = controller
        keyWindowModel = model
        controller.present(over: window ?? NSApp.keyWindow ?? NSApp.mainWindow)
    }
}
