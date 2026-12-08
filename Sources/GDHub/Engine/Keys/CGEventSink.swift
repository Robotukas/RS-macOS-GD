import Foundation
import CoreGraphics

/// Posts keyboard and mouse events (docs/plans/output-layer-plan.md 3.2, `CGEventSink`; app-profiles-plan.md, "K"): CGEvents from a
/// `.hidSystemState` source, tagged in `kCGEventSourceUserData` (`OutputEventTag`), posted at the HID tap. Never imports AppKit: a media key's
/// system-defined event is built from its fields, not from an `NSEvent` (`MediaKeyEventTests` compares the two).
///
/// It never checks the permission: the poster does, and posts nothing without it (an untrusted post makes macOS put up its Accessibility
/// dialog). `post` is a seam: the tests collect the events and post nothing.
final class CGEventSink: OutputEventSink {
    private let source: CGEventSource?
    private let post: (CGEvent) -> Void
    private let location: () -> CGPoint
    private let displays: () -> [CGRect]

    init(source: CGEventSource? = CGEventSource(stateID: .hidSystemState),
         post: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) },
         location: @escaping () -> CGPoint = CGEventSink.systemPointerLocation,
         displays: @escaping () -> [CGRect] = CGEventSink.systemDisplayBounds) {
        self.source = source
        self.post = post
        self.location = location
        self.displays = displays
    }

    static func systemPointerLocation() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// The active displays' rectangles in global coordinates (`CGGetActiveDisplayList`, `CGDisplayBounds`).
    static func systemDisplayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    static func flags(_ m: KeyModifiers) -> CGEventFlags {
        var f = CGEventFlags()
        if m.contains(.shift) { f.insert(.maskShift) }
        if m.contains(.control) { f.insert(.maskControl) }
        if m.contains(.option) { f.insert(.maskAlternate) }
        if m.contains(.command) { f.insert(.maskCommand) }
        return f
    }

    private func tagged(_ e: CGEvent?) {
        guard let e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: OutputEventTag.userData)
        post(e)
    }

    // MARK: Keys

    func key(_ chord: KeyChord, down: Bool) {
        if chord.isMedia { mediaKey(chord.usage, down: down); return }
        if chord.isModifierOnly { modifiersOnly(chord.modifiers, down: down); return }
        guard let code = KeyCodes.virtualKeyCode(usage: chord.usage),
              let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else { return }
        e.flags = Self.flags(chord.modifiers)
        // As a real keyboard does it: the modifier keys go down before the key and come up after it, so a game that reads the
        // keys themselves (not only the flags on the key's event) sees ⇧ held while W is down.
        if down, !chord.modifiers.isEmpty { modifiersOnly(chord.modifiers, down: true) }
        tagged(e)
        if !down, !chord.modifiers.isEmpty { modifiersOnly(chord.modifiers, down: false) }
    }

    /// A modifier alone: one flags-changed event per modifier, the flags growing as they go down and shrinking, in the reverse order, as they
    /// come up.
    private func modifiersOnly(_ modifiers: KeyModifiers, down: Bool) {
        let ordered = KeyModifiers.names.map(\.0).filter { modifiers.contains($0) }
        var now = down ? KeyModifiers() : modifiers
        for m in (down ? ordered : ordered.reversed()) {
            if down { now.insert(m) } else { now.remove(m) }
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(KeyCodes.modifierKeyCode(m)), keyDown: down) else { continue }
            e.type = .flagsChanged
            e.flags = Self.flags(now)
            tagged(e)
        }
    }

    /// The system-defined event a keyboard's media key makes. Built without `NSEvent`: a generic event, its type set to NX_SYSDEFINED and the
    /// subtype, data1 and data2 fields set (`KeyCodes.Media`); its flags word is the key state, as `NSEvent.otherEvent` sets it.
    private func mediaKey(_ usage: UInt16, down: Bool) {
        guard let type = KeyCodes.mediaKeyType(usage: usage), let e = CGEvent(source: source),
              let eventType = CGEventType(rawValue: KeyCodes.Media.eventType) else { return }
        e.type = eventType
        e.flags = CGEventFlags(rawValue: KeyCodes.Media.flags(down: down))
        e.setIntegerValueField(CGEventField(rawValue: KeyCodes.Media.subtypeField)!, value: KeyCodes.Media.subtype)
        e.setIntegerValueField(CGEventField(rawValue: KeyCodes.Media.data1Field)!, value: KeyCodes.Media.data1(keyType: type, down: down))
        e.setIntegerValueField(CGEventField(rawValue: KeyCodes.Media.data2Field)!, value: KeyCodes.Media.data2)
        tagged(e)
    }

    // MARK: Mouse

    func mouseButton(_ button: MouseButton, down: Bool) {
        let type: CGEventType
        switch button {
        case .left: type = down ? .leftMouseDown : .leftMouseUp
        case .right: type = down ? .rightMouseDown : .rightMouseUp
        case .middle, .back, .forward: type = down ? .otherMouseDown : .otherMouseUp
        }
        // Back and forward are buttons 3 and 4, which `CGMouseButton` has no case for: made as the centre button, then numbered.
        let cgButton: CGMouseButton = button == .left ? .left : (button == .right ? .right : .center)
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location(), mouseButton: cgButton) else { return }
        e.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button.number))
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        tagged(e)
    }

    func movePointer(to p: CGPoint, dx: Int, dy: Int, dragging: MouseButton?) {
        let type: CGEventType
        let cgButton: CGMouseButton
        switch dragging {
        case nil: type = .mouseMoved; cgButton = .left
        case .left?: type = .leftMouseDragged; cgButton = .left
        case .right?: type = .rightMouseDragged; cgButton = .right
        case .middle?, .back?, .forward?: type = .otherMouseDragged; cgButton = .center
        }
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: cgButton) else { return }
        if let dragging { e.setIntegerValueField(.mouseEventButtonNumber, value: Int64(dragging.number)) }
        // Games and remote-play clients read the deltas, not the place: always set, also at the edge of the screen.
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        e.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        tagged(e)
    }

    func scroll(lines: Int) {
        tagged(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: Int32(lines), wheel2: 0, wheel3: 0))
    }

    /// The raw field of the scroll phase (`kCGScrollWheelEventScrollPhase`) and its values (`CGScrollPhase`): a gesture's began, changed and ended
    /// are what a trackpad's events carry, and what makes an app treat the scroll as a gesture rather than a wheel's notches.
    static let scrollPhaseField: UInt32 = 99
    static func scrollPhaseValue(_ phase: ScrollPhase) -> Int64 {
        switch phase {
        case .began: return 1
        case .changed: return 2
        case .ended: return 4
        }
    }

    /// A pixel scroll, continuous (as a trackpad's), with the phase of its gesture. The page's directions: positive Y down, positive X right.
    func scroll(contentDX: Int, contentDY: Int, phase: ScrollPhase) {
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(clamping: contentDY),
                              wheel2: Int32(clamping: contentDX), wheel3: 0) else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        if let field = CGEventField(rawValue: Self.scrollPhaseField) { e.setIntegerValueField(field, value: Self.scrollPhaseValue(phase)) }
        tagged(e)
    }

    func pointerLocation() -> CGPoint { location() }
    func displayBounds() -> [CGRect] { displays() }
}
