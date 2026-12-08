import Foundation
import CoreGraphics

/// The third `OutputEventSink`: keys and mouse go to the driver's own keyboard (slot 1) and mouse (slot 2) as whole HID reports, so every app
/// gets them the same way (an app that reads events gets what macOS makes of a keyboard; an app that reads devices, a game stream, reads
/// the device). docs/plans/driver-keyboard-mouse-plan.md, "Engine".
///
/// It keeps what is down, so each change writes one whole report: the keys by usage with a count (two outputs holding one key keep it down
/// until both let go), the modifiers by count, the media key (one at a time: the last pressed wins, and letting go of another does not clear
/// it) and the mouse buttons. A chord's edge is two reports, as a real keyboard does it: on the way down the modifiers first and then the key,
/// on the way up the key first and then the modifiers (a report that would change nothing is not sent).
///
/// **Queues.** The poster calls it on the poster's queue, and every `DextClient` call must be on the dext's own queue (`queue`, the engine's
/// `vhidQueue`). Each report goes to an outbox under one lock, and a drain is scheduled on `queue` with `async` only: never `sync` (a `sync`
/// would deadlock on sleep: `willSleep` runs on `vhidQueue` and waits on the poster's `releaseAll(.sleep, wait: true)`). The order of the
/// outbox is the order of the calls. `drainPending()` lets a caller that is already on `queue` (the sleep step) send what is waiting at once.
final class DriverHIDSink: OutputEventSink, @unchecked Sendable {
    /// What is down. Counts, so a key two outputs hold stays down until both let go.
    private struct Held {
        var usages: [UInt16: Int] = [:]
        var modifiers: [UInt8: Int] = [:]               // HID modifier bit -> count
        var media: UInt16 = 0
        var buttons: [UInt8: Int] = [:]                 // button bit -> count
        /// The pixels of a smooth scroll that did not make a whole wheel step yet (a pixel of the page's own directions: positive right and down).
        var scrollCarryX = 0, scrollCarryY = 0

        var modifierByte: UInt8 { modifiers.reduce(0) { $1.value > 0 ? $0 | $1.key : $0 } }
        var buttonByte: UInt8 { buttons.reduce(0) { $1.value > 0 ? $0 | $1.key : $0 } }
        var usageSet: Set<UInt16> { Set(usages.filter { $0.value > 0 }.keys) }
        var keyboardReport: [UInt8] { DriverHIDReports.keyboard(modifierBits: modifierByte, usages: usageSet) }
        var isNeutral: Bool { modifierByte == 0 && usageSet.isEmpty && media == 0 && buttonByte == 0 }
    }

    private struct Report { let slot: UInt8; let bytes: [UInt8] }

    private struct Core {
        var held = Held()
        var outbox: [Report] = []
        var drainScheduled = false
    }

    private static let keyboardSlot = DextProtocol.Slot.keyboard.rawValue
    private static let pointerSlot = DextProtocol.Slot.pointer.rawValue
    /// One mouse report moves at most this much on an axis (int16).
    static let maxStep = 32767
    /// One wheel report turns at most this much (int8).
    static let maxWheel = 127

    private let queue: DispatchQueue
    private let transport: PadTransport
    private let core = Locked(Core())
    private let location: () -> CGPoint
    private let displays: () -> [CGRect]
    private let systemNatural: () -> Bool

    /// The virtual mouse's wheel is in notches, not pixels: one step of its wheel for this many pixels of a smooth scroll. A step is what macOS
    /// scrolls a few lines for, so the page moves about this far for each; the smaller it is, the finer and the faster the scroll.
    static let pixelsPerWheelStep = 12

    /// - Parameter queue: the engine's `vhidQueue`, where every call on `transport` is made.
    /// - Parameter systemNatural: the Mac's own scroll direction. macOS turns a mouse's wheel the way that setting says, so a smooth scroll sent as
    ///   wheel steps is turned back to be the direction the pad asked for.
    init(queue: DispatchQueue, transport: PadTransport,
         location: @escaping () -> CGPoint = CGEventSink.systemPointerLocation,
         displays: @escaping () -> [CGRect] = CGEventSink.systemDisplayBounds,
         systemNatural: @escaping () -> Bool = MacScrollSetting.isNatural) {
        self.queue = queue
        self.transport = transport
        self.location = location
        self.displays = displays
        self.systemNatural = systemNatural
    }

    // MARK: The outbox

    /// Changes what is down and queues the reports the change makes, in one step (any thread; the poster's, the resend's).
    private func apply(_ body: (inout Held) -> [Report]) {
        let schedule = core.update { c -> Bool in
            let reports = body(&c.held)
            guard !reports.isEmpty else { return false }
            c.outbox.append(contentsOf: reports)
            if c.drainScheduled { return false }
            c.drainScheduled = true
            return true
        }
        if schedule { queue.async { [self] in drain() } }
    }

    private func drain() {
        let items = core.update { c -> [Report] in
            c.drainScheduled = false
            defer { c.outbox = [] }
            return c.outbox
        }
        for r in items { _ = transport.post(slot: r.slot, report: r.bytes) }
    }

    /// Sends what is waiting now. On `queue` only: the sleep step calls it right after the poster's release, so the key-ups are in the driver
    /// before the Mac goes.
    func drainPending() {
        dispatchPrecondition(condition: .onQueue(queue))
        drain()
    }

    /// True while something is down (the heartbeat's cue that a re-send matters).
    var isHolding: Bool { !core.get().held.isNeutral }

    /// What is waiting in the outbox (for the tests).
    var pendingCount: Int { core.get().outbox.count }

    // MARK: Recovery (on `queue`)

    /// The process was stalled: the driver's watchdog may have let go behind our back, so what is down is sent again, whole. Nothing is sent
    /// for a device with nothing down (the watchdog's all-up is what it shows).
    func resend() {
        dispatchPrecondition(condition: .onQueue(queue))
        drain()
        let reports = core.update { c -> [Report] in
            var r: [Report] = []
            if c.held.modifierByte != 0 || !c.held.usageSet.isEmpty { r.append(Report(slot: Self.keyboardSlot, bytes: c.held.keyboardReport)) }
            if c.held.media != 0 { r.append(Report(slot: Self.keyboardSlot, bytes: DriverHIDReports.media(usage: c.held.media))) }
            if c.held.buttonByte != 0 { r.append(Report(slot: Self.pointerSlot, bytes: DriverHIDReports.mouse(buttons: c.held.buttonByte))) }
            return r
        }
        for r in reports { _ = transport.post(slot: r.slot, report: r.bytes) }
    }

    /// The devices are gone (the connection went, or a call said not ready): what was down is down no more (the driver let go when they went)
    /// and what was waiting is dropped.
    func deviceLost() {
        core.update { c in c.held = Held(); c.outbox = [] }
    }

    // MARK: OutputEventSink

    func key(_ chord: KeyChord, down: Bool) {
        if chord.isMedia { media(chord.usage, down: down); return }
        apply { held in
            var out: [Report] = []
            func keyboard() { out.append(Report(slot: Self.keyboardSlot, bytes: held.keyboardReport)) }
            let before = held.modifierByte
            let bits = KeyModifiers.names.map(\.0).filter { chord.modifiers.contains($0) }.map { DriverHIDReports.modifierBits($0) }
            if down {
                for b in bits { held.modifiers[b, default: 0] += 1 }
                if held.modifierByte != before { keyboard() }                         // the modifiers first
                if !chord.isModifierOnly {
                    let was = held.usages[chord.usage, default: 0]
                    held.usages[chord.usage] = was + 1
                    if was == 0 { keyboard() }                                        // then the key
                }
            } else {
                if !chord.isModifierOnly, let was = held.usages[chord.usage], was > 0 {
                    held.usages[chord.usage] = was - 1
                    if was == 1 { held.usages[chord.usage] = nil; keyboard() }        // the key first
                }
                let mid = held.modifierByte
                for b in bits { if let n = held.modifiers[b], n > 0 { held.modifiers[b] = n == 1 ? nil : n - 1 } }
                if held.modifierByte != mid { keyboard() }                            // then the modifiers
            }
            return out
        }
    }

    private func media(_ usage: UInt16, down: Bool) {
        apply { held in
            if down {
                held.media = usage
                return [Report(slot: Self.keyboardSlot, bytes: DriverHIDReports.media(usage: usage))]
            }
            guard held.media == usage else { return [] }                              // another media key came later: it stays
            held.media = 0
            return [Report(slot: Self.keyboardSlot, bytes: DriverHIDReports.media(usage: 0))]
        }
    }

    func mouseButton(_ button: MouseButton, down: Bool) {
        apply { held in
            let bit = DriverHIDReports.buttonBit(button)
            let before = held.buttonByte
            if down { held.buttons[bit, default: 0] += 1 }
            else if let n = held.buttons[bit], n > 0 { held.buttons[bit] = n == 1 ? nil : n - 1 }
            guard held.buttonByte != before else { return [] }
            return [Report(slot: Self.pointerSlot, bytes: DriverHIDReports.mouse(buttons: held.buttonByte))]
        }
    }

    /// The location is not used: the mouse is relative, so the move is `dx`, `dy` (in steps of at most ±32767 a report) with the buttons that are
    /// down. `dragging` is not needed either: the buttons are the sink's own.
    func movePointer(to location: CGPoint, dx: Int, dy: Int, dragging: MouseButton?) {
        guard dx != 0 || dy != 0 else { return }
        apply { held in
            var out: [Report] = []
            var rx = dx, ry = dy
            while rx != 0 || ry != 0 {
                let cx = max(-Self.maxStep, min(Self.maxStep, rx)), cy = max(-Self.maxStep, min(Self.maxStep, ry))
                out.append(Report(slot: Self.pointerSlot, bytes: DriverHIDReports.mouse(buttons: held.buttonByte, dx: Int16(cx), dy: Int16(cy))))
                rx -= cx; ry -= cy
            }
            return out
        }
    }

    /// The wheel turns `lines` (positive is up), at most ±127 a report.
    func scroll(lines: Int) {
        guard lines != 0 else { return }
        apply { held in
            var out: [Report] = []
            var left = lines
            while left != 0 {
                let c = max(-Self.maxWheel, min(Self.maxWheel, left))
                out.append(Report(slot: Self.pointerSlot, bytes: DriverHIDReports.mouse(buttons: held.buttonByte, wheel: Int8(c))))
                left -= c
            }
            return out
        }
    }

    /// A smooth scroll as wheel steps: the pixels make whole steps of `pixelsPerWheelStep` (the rest carries to the next call, and a gesture begins
    /// with none), the vertical ones on the wheel and the horizontal ones on the horizontal wheel, at most ±127 a report. The direction is turned
    /// the way macOS will turn it back: with natural scrolling on, the wheel's steps are reversed by the system, so ours are reversed first.
    func scroll(contentDX: Int, contentDY: Int, phase: ScrollPhase) {
        let natural = systemNatural()
        apply { held in
            if phase == .began { held.scrollCarryX = 0; held.scrollCarryY = 0 }
            held.scrollCarryX += contentDX; held.scrollCarryY += contentDY
            if phase == .ended { held.scrollCarryX = 0; held.scrollCarryY = 0; return [] }
            let per = Self.pixelsPerWheelStep
            var stepsDown = held.scrollCarryY / per, stepsRight = held.scrollCarryX / per
            held.scrollCarryY -= stepsDown * per
            held.scrollCarryX -= stepsRight * per
            var out: [Report] = []
            while stepsDown != 0 || stepsRight != 0 {
                let down = max(-Self.maxWheel, min(Self.maxWheel, stepsDown)), right = max(-Self.maxWheel, min(Self.maxWheel, stepsRight))
                // HID: a wheel up and a pan right are positive. The page moving down is the wheel up; the page moving right is the pan left.
                // The system reverses both under natural scrolling.
                let wheel = natural ? -down : down
                let pan = natural ? right : -right
                out.append(Report(slot: Self.pointerSlot,
                                  bytes: DriverHIDReports.mouse(buttons: held.buttonByte, wheel: Int8(wheel), pan: Int8(pan))))
                stepsDown -= down; stepsRight -= right
            }
            return out
        }
    }

    func pointerLocation() -> CGPoint { location() }
    func displayBounds() -> [CGRect] { displays() }
}
