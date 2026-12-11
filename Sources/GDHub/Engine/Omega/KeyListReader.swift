import Foundation
import IOKit
import IOKit.hid
import os

/// The engine's reader of a receiver's HID keyboard interface, where a controller's G-keys arrive as keys (docs/plans/omega-plan.md V3.3).
/// It never sends: input reports only. Matching always carries vendor, product and the usage pair (page 1, usage 6), all from the device's
/// description, so the owner's own keyboard (or a second device of the same maker) can never be opened by it.
///
/// - **Opened exclusively first** (docs/plans/omega-plan.md, O7m; the owner's word, 2026-12-10 09:09, "Yes, engine first": the one seize in GDHub, and
///   this file is the only one that may name it, which the source scans pin). With the receiver's keyboard interface seized, nothing else receives its raw
///   reports (macOS's window server, whose game-controller keyboard path games and GeForce NOW read, SteelSeries GG and Engine), and GDHub sends every key
///   itself. If macOS refuses the exclusive open, the reader logs one notice with the refusal in words and opens the interface **non-exclusively
///   exactly as before** (`kIOHIDOptionsTypeNone`), and the key silence (`KeyMute`) stays the way keys are held back. The choice is made again at every
///   open (the receiver re-enumerates when the controller wakes), `isExclusive` says which one this open got, and nothing persists: the seize ends with
///   the engine process, and an older build opens shared.
/// - Scheduled on the engine's `vhidQueue`, on a reference of its own
///   (`IOHIDDeviceCreate`), as `InterfaceFourReader` does: a callback registered on the manager's activated reference crashes the engine
///   (the C2 install of 2026-11-30).
/// - Its callback returns at once for any report that cannot carry a G-key or a key (`KeyListDecoder.watchedMask`: the key list, and the report
///   with the factory Consumer usages; the touch pad's report runs at about 900 a second), before any decode, log or allocation. Every usage of
///   the keyboard page in a watched report is passed on, so a learned control's key (docs/plans/omega-plan.md, O7b) is seen as the G-keys are.
/// - The key list is decoded only when the interface's report descriptor hashes to the one the description names; otherwise the device is
///   not decoded and `layoutKnown` is false ("unknown layout").
/// - **The touchpad** (docs/plans/omega-plan.md, O7c): the same interface's report with the touch (a precision touchpad, ~760 a second even with no
///   finger) is read on the same reference. It is decoded only under the same pinned descriptor, and its callback path is the cheapest of all: the
///   report id is tested first, then only the bytes that can change what the pad says (`TouchLayout.significantBytes`: the fingers' flags and
///   positions and the click, never the scan-time counter) are compared with the last ones, and an unchanged report returns with no decode, no
///   allocation and no call. A change calls `onTouch` with a plain value.
/// - macOS gates a HID keyboard behind Input Monitoring; the engine logs `IOHIDCheckAccess` and the open result at its start (P1). A
///   refused open keeps this reader closed and nothing else is affected.
final class KeyListReader: @unchecked Sendable {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")

    struct Config: Equatable {
        var vendorId: Int
        var productId: Int
        var usagePage: Int
        var usage: Int
        var keyListReportID: Int
        var descriptorSHA256: String
        var sources: [GKeySource]
        /// The touch report's layout (the description's), or nil when no touchpad is read.
        var touch: TouchLayout? = nil
        /// Try the exclusive open first (O7m). Off (2026-12-10): macOS refuses the engine ("not privileged", 0xe00002c1), and after that
        /// refusal the shared open on the same device reference delivered no input reports at all (the engine counted 0 key reports from
        /// 09:41 to 10:45 while the owner pressed; 264 before O7m), so the shifters went dead. Shared only, exactly as before O7m; the
        /// exclusive source is the driver's (Plan K, docs/plans/omega-keys-driver-plan.md).
        var exclusive = false

        /// What the description pins, for the shared decode.
        var pin: KeyboardReportDecoding.Pin { KeyboardReportDecoding.Pin(descriptorSHA256: descriptorSHA256, keyListReportID: keyListReportID, touch: touch) }
    }

    /// What opening the keyboard interface came to (`openKeyboard`).
    struct KeyboardOpen: Equatable {
        /// The result of the open that counts: the exclusive one when it worked, else the shared one.
        var result: IOReturn
        /// The interface is held exclusively.
        var exclusive: Bool
        /// The exclusive open's refusal, when there was one (the shared open followed).
        var refused: IOReturn?

        var isOpen: Bool { result == kIOReturnSuccess }
    }

    /// The one place the open's options are chosen: exclusive first (when `tryExclusive`), then, on any refusal, shared. `open` is the IOKit call
    /// (a fake in tests); it is called at most twice, never with the exclusive option after a refusal.
    static func openKeyboard(tryExclusive: Bool, _ open: (IOOptionBits) -> IOReturn) -> KeyboardOpen {
        var refused: IOReturn?
        if tryExclusive {
            let r = open(IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
            if r == kIOReturnSuccess { return KeyboardOpen(result: r, exclusive: true, refused: nil) }
            refused = r
        }
        return KeyboardOpen(result: open(IOOptionBits(kIOHIDOptionsTypeNone)), exclusive: false, refused: refused)
    }

    /// The notice for a refused exclusive open: the refusal in words, and what the engine does instead.
    static func refusedNotice(_ refusal: IOReturn) -> String {
        "omega: keyboard interface: exclusive open refused (\(InterfaceFourReader.describe(refusal))); reading it shared, the key silence stays on"
    }

    private let queue: DispatchQueue
    private var config: Config
    private var manager: IOHIDManager?
    private var context: DeviceContext?
    /// The manager's reference of the device that was opened (its own reference is `context.device`).
    private var matchedKey: ObjectIdentifier?
    private var stopped = false
    /// The descriptor guard, the key-list decode and the touch compare (`KeyboardReportDecoding`, shared with the driver's feed); nil until a pinned
    /// descriptor was opened.
    private var decoding: KeyboardReportDecoding?
    private(set) var layoutKnown = true
    private(set) var isOpen = false
    /// The open interface is held exclusively (O7m): nothing else receives its reports. False when it is shared, and while it is not open.
    private(set) var isExclusive = false
    /// The IOKit open call (a test's fake). Called on `queue` with the open's options.
    var openDevice: (IOHIDDevice, IOOptionBits) -> IOReturn = { IOHIDDeviceOpen($0, $1) }
    /// Report counts, for the log: the callback counts only what it decoded.
    private(set) var decodedReports: UInt64 = 0
    /// Touch reports that changed something (the log's count; the rest are not counted).
    private(set) var touchChanges: UInt64 = 0
    /// Whether the touch report is decoded (the descriptor is the pinned one and has the report).
    var touchKnown: Bool { decoding?.touchLayout != nil }

    /// Called on `queue` with what one watched report says: its id, the G-keys down (bit 0 = G1) and every usage on the keyboard page (7) that is
    /// down (keys and modifiers, ascending): the learned controls' keys among them (docs/plans/omega-plan.md, O7b).
    var onKeys: ((Int, UInt8, [Int]) -> Void)?
    /// Called on `queue` with what the touch report says, each time a byte that matters changed (docs/plans/omega-plan.md, O7c).
    var onTouch: ((TouchSample) -> Void)?
    /// Called on `queue` with true when the keyboard interface is open for input, false when it is gone or refused. `isExclusive` already says how it
    /// was opened when this is called with true.
    var onOpenChanged: ((Bool) -> Void)?
    /// Called on `queue` each time the interface's report descriptor was read (before any open), with what the engine's firmware memory records (K2c).
    var onDescriptorSeen: ((DescriptorObservation) -> Void)?

    /// What the reader saw of the receiver's keyboard interface when it matched: the receiver's firmware (`bcdDevice` of its USB device, nil when the
    /// registry did not say), the report descriptor's bytes (nil when it has none) and whether they hash to the pin.
    struct DescriptorObservation: Equatable, Sendable {
        var bcdDevice: Int?
        var descriptor: Data?
        var pinned: Bool
    }

    init(queue: DispatchQueue, config: Config) {
        self.queue = queue
        self.config = config
    }

    /// On `queue`. The G-key sources changed (a key learned for a G-key, O7n): the decoder is built again over the descriptor it already has, so the next
    /// report is read with the new sources, and the watched reports follow (a G-key learned off its factory Consumer usage no longer watches that report).
    /// A decoder that cannot be built (no report carries a source) is left as it was.
    func setSources(_ sources: [GKeySource]) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard sources != config.sources else { return }
        config.sources = sources
        decoding?.setSources(sources)
    }

    /// SHA-256 as lowercase hex.
    static func sha256Hex(_ data: Data) -> String { KeyboardReportDecoding.sha256Hex(data) }

    /// On `queue`.
    func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard manager == nil, !stopped else { return }
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: config.vendorId, kIOHIDProductIDKey: config.productId,
                                            kIOHIDPrimaryUsagePageKey: config.usagePage, kIOHIDPrimaryUsageKey: config.usage] as CFDictionary)
        let ctx = Unmanaged.passRetained(self).toOpaque()              // released by the manager's cancel handler
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<KeyListReader>.fromOpaque(ctx).takeUnretainedValue().deviceMatched(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<KeyListReader>.fromOpaque(ctx).takeUnretainedValue().deviceRemoved(device)
        }, ctx)
        IOHIDManagerSetDispatchQueue(mgr, queue)
        IOHIDManagerSetCancelHandler(mgr) { Unmanaged<KeyListReader>.fromOpaque(ctx).release() }
        IOHIDManagerActivate(mgr)
        manager = mgr
        Self.log.notice("omega: key list reader started (page 0x\(String(self.config.usagePage, radix: 16), privacy: .public) usage \(self.config.usage), \(self.config.exclusive ? "exclusive first, shared if refused" : "shared", privacy: .public)); input monitoring: \(InterfaceFourReader.inputMonitoringAccess(), privacy: .public)")
    }

    /// On `queue`. Cancels the device and the manager; no callback runs after the cancel handlers.
    func stop() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !stopped else { return }
        stopped = true
        closeDevice()
        if let mgr = manager { IOHIDManagerCancel(mgr); manager = nil }
    }

    private func closeDevice() {
        context?.cancel()
        context = nil
        matchedKey = nil
        decoding?.dropTouch()
        isExclusive = false
        if isOpen {
            isOpen = false
            onOpenChanged?(false)
        }
    }

    private func deviceMatched(_ device: IOHIDDevice) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !stopped, context == nil else { return }
        guard let own = IOHIDDeviceCreate(kCFAllocatorDefault, IOHIDDeviceGetService(device)) else {
            Self.log.error("omega: keyboard interface: IOHIDDeviceCreate failed")
            return
        }
        // The layout guard: the key list is decoded only for the descriptor the description names.
        let descriptor = IOHIDDeviceGetProperty(own, kIOHIDReportDescriptorKey as CFString) as? Data
        let made = KeyboardReportDecoding.make(descriptor: descriptor, pin: config.pin, sources: config.sources)
        onDescriptorSeen?(DescriptorObservation(bcdDevice: Self.bcdDevice(of: IOHIDDeviceGetService(own)), descriptor: descriptor, pinned: made.isPinned))
        let built: KeyboardReportDecoding
        switch made {
        case .failure(.notThePinnedDescriptor):
            layoutKnown = false
            Self.log.error("omega: keyboard interface: report descriptor is not the one described: unknown layout, key list and touch not decoded")
            return
        case .failure(.noKeyReport):
            layoutKnown = false
            Self.log.error("omega: keyboard interface: no report carries the G-key usages: unknown layout, key list not decoded")
            return
        case .success(let d):
            built = d
        }
        layoutKnown = true
        matchedKey = ObjectIdentifier(device)
        let opened = Self.openKeyboard(tryExclusive: config.exclusive) { [openDevice] options in openDevice(own, options) }
        if let refusal = opened.refused { Self.log.notice("\(Self.refusedNotice(refusal), privacy: .public)") }
        let r = opened.result
        let text = InterfaceFourReader.describe(r)
        guard r == kIOReturnSuccess else {
            Self.log.error("omega: keyboard interface: open failed: \(text, privacy: .public) (input monitoring: \(InterfaceFourReader.inputMonitoringAccess(), privacy: .public)); the G-keys are not read")
            matchedKey = nil
            return
        }
        decoding = built
        armTouchNotice(built)
        let c = DeviceContext(owner: self, device: own)
        context = c
        // Retained until the device's cancel handler has run; the buffer lives as long as the context. Register, queue, cancel handler,
        // then activate, in that order, on the reader's own reference.
        let raw = Unmanaged.passRetained(c).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(own, c.buffer, DeviceContext.bufferSize, { ctx, _, _, _, reportID, report, length in
            guard let ctx else { return }
            Unmanaged<DeviceContext>.fromOpaque(ctx).takeUnretainedValue().owner?.handle(reportID: reportID, report: report, length: length)
        }, raw)
        IOHIDDeviceSetDispatchQueue(own, queue)
        IOHIDDeviceSetCancelHandler(own) { Unmanaged<DeviceContext>.fromOpaque(raw).release() }
        IOHIDDeviceActivate(own)
        isOpen = true
        isExclusive = opened.exclusive
        Self.log.notice("omega: keyboard interface open for input (\(text, privacy: .public)), \(opened.exclusive ? "exclusive: nothing else receives its keys" : "shared", privacy: .public); input monitoring: \(InterfaceFourReader.inputMonitoringAccess(), privacy: .public); watching reports \(built.decoder.watchedReportIDs.map(String.init).joined(separator: ","), privacy: .public)")
        onOpenChanged?(true)
    }

    /// The touch layout to decode with, or nil: the interface's descriptor must be the pinned one (the key list's guard) and must have the touch report
    /// the layout names. Pure; a descriptor that is not the described one decodes no touch.
    static func touchLayout(forDescriptor data: Data, config: Config) -> TouchLayout? {
        KeyboardReportDecoding.touchLayout(forDescriptor: data, pin: config.pin)
    }

    /// The touch report is decoded only under the pinned descriptor (`touchLayout(forDescriptor:config:)`); otherwise it is logged and left alone.
    private func armTouchNotice(_ built: KeyboardReportDecoding) {
        guard let wanted = config.touch else { return }
        if let layout = built.touchLayout {
            Self.log.notice("omega: keyboard interface: touch report \(layout.reportID) decoded")
        } else {
            Self.log.error("omega: keyboard interface: no touch report \(wanted.reportID) under the described descriptor: touch not decoded")
        }
    }

    /// The receiver's firmware: `bcdDevice` of the USB device above the HID service (the registry's, as the driver reads it), or nil.
    static func bcdDevice(of service: io_service_t) -> Int? {
        guard service != 0 else { return nil }
        let value = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "bcdDevice" as CFString, kCFAllocatorDefault,
                                                    IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
        return (value as? NSNumber)?.intValue
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard context != nil, matchedKey == ObjectIdentifier(device) else { return }
        Self.log.notice("omega: keyboard interface removed")
        closeDevice()
    }

    /// An input report. The first test is the mask: every report that cannot carry a G-key is dropped before anything else.
    func handle(reportID: UInt32, report: UnsafeMutablePointer<UInt8>, length: CFIndex) {
        guard decoding != nil else { return }
        if reportID == decoding!.touchReportID { handleTouch(report, length: length); return }
        guard decoding!.watchesKeys(reportID: reportID) else { return }
        let bytes = Array(UnsafeBufferPointer(start: report, count: Int(length)))
        guard let decoded = decoding!.keys(reportID: Int(reportID), bytes: bytes) else { return }
        decodedReports &+= 1
        onKeys?(Int(reportID), decoded.bits, decoded.keys)
    }

    /// A test's seam: the decoding the reader would have built from an opened, pinned descriptor, without an IOHID device.
    func install(decoding built: KeyboardReportDecoding) { decoding = built }

    /// The touch report (hundreds a second, nearly all of them identical in the bytes that matter): compared in place, decoded only on a change.
    private func handleTouch(_ report: UnsafeMutablePointer<UInt8>, length: CFIndex) {
        guard let sample = decoding!.touchChange(UnsafeBufferPointer(start: report, count: Int(length))) else { return }
        touchChanges &+= 1
        onTouch?(sample)
    }

    /// Keeps the report buffer and the device alive for the callbacks; cancelled once.
    private final class DeviceContext {
        static let bufferSize = 256
        weak var owner: KeyListReader?
        let device: IOHIDDevice
        let buffer: UnsafeMutablePointer<UInt8>
        private var cancelled = false

        init(owner: KeyListReader, device: IOHIDDevice) {
            self.owner = owner
            self.device = device
            buffer = .allocate(capacity: Self.bufferSize)
            buffer.initialize(repeating: 0, count: Self.bufferSize)
        }

        func cancel() {
            guard !cancelled else { return }
            cancelled = true
            owner = nil
            IOHIDDeviceCancel(device)
        }

        deinit { buffer.deallocate() }
    }
}
