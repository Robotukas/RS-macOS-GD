import SwiftUI
import AppKit

/// The state behind the key window ("<Label> sends a key"): what is chosen, a one-line note, and what Use and Cancel do.
@MainActor
final class KeyWindowModel: ObservableObject {
    @Published var choice: KeyChoice
    @Published var note = ""
    let controlLabel: String
    /// macOS lets GDHub post keys (the warning line shows while it does not).
    let keysAllowed: Bool
    var onUse: (KeyChord) -> Void = { _ in }
    var onCancel: () -> Void = {}

    init(controlLabel: String, current: KeyChord?, keysAllowed: Bool) {
        self.controlLabel = controlLabel
        self.keysAllowed = keysAllowed
        choice = KeyChoice(chord: current)
    }

    var title: String { "\(controlLabel) sends a key" }

    static let instruction = "Click ⇧ ⌃ ⌥ ⌘ if you want them (they stay lit), then click the key. Or press the key, if macOS lets it through."
    static let keptLines = ["Keys macOS keeps for itself, like ⌘ Tab or ⌘ Space, can be clicked here.",
                            "When GDHub sends one, macOS acts on it as if you pressed it."]
    static let notAllowedLine = "Until GDHub is on in \(PostEventPermission.listName), this key is not sent."

    func click(_ key: KeyboardKey) {
        note = ""
        switch key.action {
        case .key(let u): choice.choose(usage: u)
        case .modifier(let m): choice.toggle(m)
        case .fn: note = KeyChoice.fnNote
        case .capsLock: note = KeyChoice.capsNote
        }
    }

    func clear() {
        note = ""
        choice.clear()
    }

    func use() {
        guard let chord = choice.chord else { return }
        onUse(chord)
    }

    /// A key typed on the real keyboard.
    func typed(keyCode: UInt16, held: KeyModifiers) {
        note = choice.typed(virtualKeyCode: keyCode, held: held) ?? ""
    }

    func modifiersChanged(_ held: KeyModifiers) {
        note = ""
        choice.modifiersPressed(held)
    }
}

struct KeyWindowView: View {
    @ObservedObject var model: KeyWindowModel

    private let keyColor = Color(red: 0x34 / 255.0, green: 0x34 / 255.0, blue: 0x3B / 255.0)
    private let modifierKeyColor = Color(red: 0x2C / 255.0, green: 0x2C / 255.0, blue: 0x33 / 255.0)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.title).font(.headline)
            Text(KeyWindowModel.instruction).font(.callout)
            chosen
            keyboard
            moreKeys
            VStack(alignment: .leading, spacing: 3) {
                ForEach(KeyWindowModel.keptLines, id: \.self) { Text($0) }
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(model.note).font(.caption).foregroundStyle(RemapColors.flash).frame(minHeight: 16, alignment: .leading)
            if !model.keysAllowed {
                Text(KeyWindowModel.notAllowedLine).font(.callout.weight(.semibold)).foregroundStyle(RemapColors.warning)
            }
            HStack(spacing: 8) {
                Spacer()
                if model.choice.hasAny { Button("Clear") { model.clear() } }
                Button("Cancel") { model.onCancel() }
                if model.choice.hasAny { Button("Use") { model.use() }.buttonStyle(.borderedProminent) }
            }
        }
        .padding(16)
        .frame(width: 620)
    }

    /// The chosen chord, large.
    private var chosen: some View {
        VStack(spacing: 2) {
            if let shown = model.choice.display {
                Text(shown).font(.system(size: 34, weight: .heavy)).kerning(1.4)
            } else {
                Text("Click a key").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            }
            if let wait = model.choice.waitText {
                Text(wait).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 76)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.gray.opacity(0.5)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.choice.chord?.words ?? "No key chosen")
    }

    private var keyboard: some View {
        let inset: CGFloat = 4
        let boardWidth: CGFloat = 588 - inset * 2
        let unit = boardWidth / CGFloat(KeyboardLayout.width)
        let rowHeight: CGFloat = 32
        let topRow = rowHeight * 0.7
        func py(_ y: Double) -> CGFloat { y < 1 ? CGFloat(y) * topRow : topRow + CGFloat(y - 1) * rowHeight }
        let height = topRow + rowHeight * CGFloat(KeyboardLayout.rows - 1)
        return ZStack(alignment: .topLeading) {
            ForEach(KeyboardLayout.main) { key in
                keyView(key)
                    .frame(width: CGFloat(key.width) * unit, height: py(key.y + key.height) - py(key.y))
                    .offset(x: CGFloat(key.x) * unit, y: py(key.y))
            }
        }
        .frame(width: boardWidth, height: height, alignment: .topLeading)
        .padding(inset)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color(red: 0x0E / 255.0, green: 0x0E / 255.0, blue: 0x10 / 255.0)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color(red: 0x3A / 255.0, green: 0x3A / 255.0, blue: 0x42 / 255.0)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mac keyboard")
    }

    private var moreKeys: some View {
        HStack(spacing: 3) {
            Text("More keys").font(.caption).foregroundStyle(.secondary).padding(.trailing, 2).fixedSize()
            ForEach(KeyboardLayout.more) { key in
                keyView(key, fontSize: 11).padding(.horizontal, 2).frame(height: 26).fixedSize(horizontal: true, vertical: false)
            }
            Spacer(minLength: 0)
        }
    }

    private func isLit(_ key: KeyboardKey) -> Bool {
        if case .modifier(let m) = key.action { return model.choice.modifiers.contains(m) }
        return false
    }

    private func isChosen(_ key: KeyboardKey) -> Bool {
        if case .key(let u) = key.action { return model.choice.usage == u }
        return false
    }

    private func isInert(_ key: KeyboardKey) -> Bool { key.action == .fn || key.action == .capsLock }

    private func keyView(_ key: KeyboardKey, fontSize: CGFloat = 12) -> some View {
        let lit = isLit(key), chosen = isChosen(key), inert = isInert(key)
        // The wide and special keys are a shade darker, as the mockup draws them.
        let darker: Bool = { if case .key = key.action { return key.width > 4.5 && key.id != "space" } else { return true } }()
        let fill: Color = lit ? RemapColors.selection : chosen ? RemapColors.accent : (darker ? modifierKeyColor : keyColor)
        let text: Color = lit ? Color(red: 0.02, green: 0.08, blue: 0.16) : chosen ? Color(red: 0.11, green: 0.07, blue: 0.02)
            : (inert ? Color(white: 0.5) : Color(white: 0.9))
        return Button { model.click(key) } label: {
            Text(key.cap).font(.system(size: fontSize, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 4).fill(fill))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(lit ? Color(red: 0.66, green: 0.8, blue: 1) : Color(white: 0.3)))
                .padding(1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(KeyChoice.keyHelp(for: key))
        .accessibilityLabel(KeyChoice.keyHelp(for: key))
        .accessibilityAddTraits(lit || chosen ? .isSelected : [])
    }
}

extension KeyChoice {
    /// A key's name for its tooltip and for VoiceOver ("Left arrow", "⇧ Shift", "W").
    static func keyHelp(for key: KeyboardKey) -> String {
        switch key.action {
        case .key(let u): return KeyTable.keyboardNames[u] ?? key.cap
        case .modifier(let m): return KeyModifiers.macOrder.first { $0.modifier == m }?.words ?? key.cap
        case .fn: return "fn"
        case .capsLock: return "Caps Lock"
        }
    }
}

/// Opens the key window as a sheet on a window and watches the real keyboard while it is open. A typed key (or a modifier held) lights
/// the same as a click; macOS keeps some for itself and never lets them through (⌘ Tab, ⌘ Space), which is why the keys can be clicked.
@MainActor
final class KeyWindowController: NSObject {
    private let model: KeyWindowModel
    private var panel: NSPanel?
    private weak var parent: NSWindow?
    private var monitor: Any?
    /// Called once the window is closed, whichever way (Use, Cancel).
    var onClose: (() -> Void)?

    init(model: KeyWindowModel) {
        self.model = model
        super.init()
        model.onCancel = { [weak self] in self?.close() }
    }

    /// Shows the window over `window` (as a sheet), or on its own when there is none.
    func present(over window: NSWindow?) {
        let host = NSHostingController(rootView: KeyWindowView(model: model))
        let panel = NSPanel(contentViewController: host)
        panel.styleMask = [.titled]
        panel.title = model.title
        panel.isReleasedWhenClosed = false
        self.panel = panel
        parent = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            // The event itself is not handed across: only what the window reads of it.
            let type = event.type, code = event.keyCode, flags = event.modifierFlags, isRepeat = type == .keyDown ? event.isARepeat : false
            let consumed = MainActor.assumeIsolated { self.handle(type: type, keyCode: code, flags: flags, isRepeat: isRepeat) }
            return consumed ? nil : event
        }
        if let window {
            window.beginSheet(panel)
        } else {
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard let panel else { return }
        self.panel = nil
        if let parent, parent.attachedSheet === panel { parent.endSheet(panel) }
        panel.orderOut(nil)
        onClose?()
    }

    /// The window's own keys are consumed whole: Esc and Return are keys like any other here (the way out is Cancel), and ⌘Q never quits.
    /// Returns whether the event was taken.
    private func handle(type: NSEvent.EventType, keyCode: UInt16, flags: NSEvent.ModifierFlags, isRepeat: Bool) -> Bool {
        guard let panel, panel.isKeyWindow else { return false }
        let held = Self.modifiers(of: flags)
        switch type {
        case .flagsChanged:
            if !held.isEmpty { model.modifiersChanged(held) }
        case .keyDown:
            if !isRepeat { model.typed(keyCode: keyCode, held: held) }
        default:
            return false
        }
        return true
    }

    static func modifiers(of flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var m: KeyModifiers = []
        if flags.contains(.shift) { m.insert(.shift) }
        if flags.contains(.control) { m.insert(.control) }
        if flags.contains(.option) { m.insert(.option) }
        if flags.contains(.command) { m.insert(.command) }
        return m
    }
}
