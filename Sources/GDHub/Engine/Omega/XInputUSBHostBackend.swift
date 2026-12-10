import Foundation
import IOKit
import IOUSBHost
import Darwin
import os

// The one engine file with IOUSBHost calls: the real backend of `XInputInterfaceReader` (docs/plans/omega-plan.md V3.3). It opens a game
// pad's Xbox-protocol interface (class 255/93/1) for reading its interrupt IN endpoint and nothing else.
//
// IN endpoint only. The calls below are the whole of what it does to the device: the interface is opened with no options (no capture of
// the device, no takeover: it only takes an interface nobody holds); one pipe is asked for, for the address of an endpoint that
// `DevUSBInterfaceSelect.readableEndpoint` passed as interrupt IN; read requests are queued on that pipe with the interface's own buffer
// and no timeout; and the interface is closed by destroying it. No write to any pipe, no request on the control endpoint, no change of
// configuration, no restart of the device. `ListeningSafetyTests` scan this file for the calls that would.
//
// Written apart from the app's `DevUSBHostBackend` (main actor, main run loop; the engine runs `dispatchMain()` and never runs the main
// run loop): the notifications come on the engine's queue (`IONotificationPortSetDispatchQueue`), the interface is made with that queue
// and an interest handler for its termination, and nothing here is main-actor. Measured on the owner's Mac, with a read-only probe
// (receiver in its PC position): IOUSBHostInterface opens with options [] and no entitlement; the endpoints are 0x84 (interrupt IN, 32
// bytes) and 0x03 (interrupt OUT, never touched); the read buffer must come from `ioData(withCapacity:)` and its length is only ever read
// (setting it raises an exception); `completionTimeout` must be 0 on an interrupt pipe; the pad streams with no start message.

final class XInputUSBHostBackend: XInputUSBBackend, @unchecked Sendable {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")

    /// The registry properties read, all of them the ones the app's watcher reads: nothing that names a unit.
    enum Keys {
        static let vendor = "idVendor"
        static let product = "idProduct"
        static let interfaceNumber = "bInterfaceNumber"
        static let interfaceClass = "bInterfaceClass"
        static let interfaceSubClass = "bInterfaceSubClass"
        static let interfaceProtocol = "bInterfaceProtocol"
        /// Set on an `IOUSBHostInterface` while a user client holds it exclusively (read only: it names who).
        static let exclusiveOwner = "UsbExclusiveOwner"
    }

    /// The interfaces of a device are published a moment after the device; an arrival is read after this much, and again every `retryDelayNs`
    /// for as long as the device is registered and none were there (O7o: it used to be once more, and then never until the next re-enumeration).
    static let interfaceDelayNs: UInt64 = 400_000_000
    static let retryDelayNs: UInt64 = 1_500_000_000

    private let queue: DispatchQueue
    /// Other products of the same vendor that are only noticed and logged ("seen, not read").
    private let seenNotRead: [Int]
    var onInterface: ((XInputInterfaceInfo) -> Void)?
    var onDeviceLeft: ((UInt64) -> Void)?

    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    /// The interface services found, by registry entry id, retained until their device leaves or the backend stops.
    private var services: [UInt64: io_service_t] = [:]
    private var interfacesOfDevice: [UInt64: [UInt64]] = [:]
    /// The devices that arrived and have shown no interface yet (registry entry ids): `look(at:)` goes on every `retryDelayNs` for each, until one
    /// shows, the device leaves, or the backend stops (`epoch`).
    private var lookingAt: Set<UInt64> = []
    private var epoch = 0

    init(queue: DispatchQueue, seenNotRead: [Int] = []) {
        self.queue = queue
        self.seenNotRead = seenNotRead
    }

    deinit { releaseAll() }

    // MARK: Watching (all on the queue)

    func start(vendorId: Int, productId: Int) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard port == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(p, queue)
        port = p
        epoch += 1
        let me = Unmanaged.passUnretained(self).toOpaque()
        for (wanted, read) in [(productId, true)] + seenNotRead.map({ ($0, false) }) {
            for terminated in [false, true] {
                // A "seen, not read" product is only noticed arriving.
                if terminated && !read { continue }
                let dict = Self.matchingDictionary(vendorId: vendorId, productId: wanted)
                var iterator: io_iterator_t = 0
                let kind = terminated ? kIOTerminatedNotification : kIOFirstMatchNotification
                let callback: IOServiceMatchingCallback
                if read { callback = terminated ? Self.leftCallback : Self.arrivedCallback } else { callback = Self.noticedCallback }
                guard IOServiceAddMatchingNotification(p, kind, dict, callback, me, &iterator) == KERN_SUCCESS else { continue }
                iterators.append(iterator)
                if read { drain(iterator, arrived: !terminated) } else { notice(iterator, product: wanted) }
            }
        }
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(queue))
        releaseAll()
    }

    private func releaseAll() {
        epoch += 1
        for i in iterators { IOObjectRelease(i) }
        iterators = []
        if let p = port { IONotificationPortDestroy(p); port = nil }
        for (_, s) in services { IOObjectRelease(s) }
        services = [:]
        interfacesOfDevice = [:]
        lookingAt = []
    }

    /// The matching dictionary: USB host devices of one vendor and product (the USB family matches idVendor only together with another key,
    /// so both go in an `IOPropertyMatch` dictionary, as the app's watcher does for the vendor).
    static func matchingDictionary(vendorId: Int, productId: Int) -> NSMutableDictionary {
        let dict = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        dict[kIOPropertyMatchKey] = [Keys.vendor: NSNumber(value: vendorId), Keys.product: NSNumber(value: productId)] as NSDictionary
        return dict
    }

    private static let arrivedCallback: IOServiceMatchingCallback = { refcon, iterator in
        guard let refcon else { return }
        Unmanaged<XInputUSBHostBackend>.fromOpaque(refcon).takeUnretainedValue().drain(iterator, arrived: true)
    }

    private static let leftCallback: IOServiceMatchingCallback = { refcon, iterator in
        guard let refcon else { return }
        Unmanaged<XInputUSBHostBackend>.fromOpaque(refcon).takeUnretainedValue().drain(iterator, arrived: false)
    }

    private static let noticedCallback: IOServiceMatchingCallback = { refcon, iterator in
        guard let refcon else { return }
        let me = Unmanaged<XInputUSBHostBackend>.fromOpaque(refcon).takeUnretainedValue()
        me.notice(iterator, product: nil)
    }

    /// A product that is only logged. Takes every service out of the iterator (that arms the next notification).
    private func notice(_ iterator: io_iterator_t, product: Int?) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            let p = product ?? Self.number(service, Keys.product) ?? 0
            Self.log.notice("xinput: USB device 1B1C:\(String(format: "%04X", p), privacy: .public) seen, not read")
            IOObjectRelease(service)
        }
    }

    /// Takes every service out of the iterator (that arms the next notification).
    private func drain(_ iterator: io_iterator_t, arrived: Bool) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            if arrived {
                let e = epoch
                var id: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(service, &id)
                lookingAt.insert(id)
                queue.asyncAfter(deadline: .now() + .nanoseconds(Int(Self.interfaceDelayNs))) { [weak self] in
                    self?.lookAgain(service, id: id, epoch: e)
                }
            } else {
                var id: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(service, &id)
                for interface in interfacesOfDevice[id] ?? [] {
                    if let s = services.removeValue(forKey: interface) { IOObjectRelease(s) }
                }
                interfacesOfDevice[id] = nil
                lookingAt.remove(id)
                IOObjectRelease(service)
                onDeviceLeft?(id)
            }
        }
    }

    /// Reads an arrived device (and releases it when done); when it shows no interface yet, once more after `retryDelayNs`, for as long as it is
    /// registered and this is the same run of the backend.
    private func lookAgain(_ service: io_service_t, id: UInt64, epoch e: Int) {
        guard epoch == e, lookingAt.contains(id) else { IOObjectRelease(service); return }
        if look(at: service) {
            lookingAt.remove(id)
            IOObjectRelease(service)
        } else {
            queue.asyncAfter(deadline: .now() + .nanoseconds(Int(Self.retryDelayNs))) { [weak self] in
                self?.lookAgain(service, id: id, epoch: e)
            }
        }
    }

    // MARK: Reading the registry

    private static func number(_ service: io_service_t, _ key: String) -> Int? {
        (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
    }

    /// Who holds the interface exclusively, as the registry says it (a read-only property read, nothing sent to the device): the owner's name, or the
    /// name of the process when it is given as a process id.
    func exclusiveHolder(ofInterface id: UInt64) -> String? {
        dispatchPrecondition(condition: .onQueue(queue))
        let key = Keys.exclusiveOwner
        guard let service = services[id] else { return nil }
        guard let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
        if let text = value as? String { return text.isEmpty ? nil : text }
        if let n = value as? NSNumber {
            var name = [CChar](repeating: 0, count: 256)
            if proc_name(n.int32Value, &name, UInt32(name.count)) > 0 { return String(cString: name) + " (pid \(n.int32Value))" }
            return "pid \(n.int32Value)"
        }
        return nil
    }

    /// The class names of the services below `service` (what holds it), registry only.
    private static func holders(of service: io_service_t) -> [String] {
        var names: [String] = []
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &iterator) == KERN_SUCCESS else { return names }
        while case let child = IOIteratorNext(iterator), child != 0 {
            names.append(IOObjectCopyClass(child)?.takeRetainedValue() as String? ?? "unknown")
            IOObjectRelease(child)
        }
        IOObjectRelease(iterator)
        return names
    }

    /// Reads a device that arrived and reports its interfaces. false when it had no interface yet (the caller looks once more later).
    @discardableResult
    private func look(at device: io_service_t) -> Bool {
        guard port != nil else { return true }
        var deviceId: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(device, &deviceId)
        var found: [XInputInterfaceInfo] = []
        var iterator: io_iterator_t = 0
        if IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS {
            while case let child = IOIteratorNext(iterator), child != 0 {
                var id: UInt64 = 0
                if IOObjectConformsTo(child, "IOUSBHostInterface") != 0, let n = Self.number(child, Keys.interfaceNumber),
                   IORegistryEntryGetRegistryEntryID(child, &id) == KERN_SUCCESS {
                    let usb = DevUSBInterfaceClass(number: n, interfaceClass: Self.number(child, Keys.interfaceClass) ?? 0,
                                                   subClass: Self.number(child, Keys.interfaceSubClass) ?? 0,
                                                   interfaceProtocol: Self.number(child, Keys.interfaceProtocol) ?? 0)
                    found.append(XInputInterfaceInfo(interfaceID: id, deviceID: deviceId, usb: usb, heldBy: Self.holders(of: child)))
                    if let old = services.updateValue(child, forKey: id) { IOObjectRelease(old) }      // kept, released with the device
                    interfacesOfDevice[deviceId, default: []].append(id)
                } else {
                    IOObjectRelease(child)
                }
            }
            IOObjectRelease(iterator)
        }
        guard !found.isEmpty else { return false }
        for info in found.sorted(by: { $0.usb.number < $1.usb.number }) { onInterface?(info) }
        return true
    }

    // MARK: Opening

    struct OpenError: Error, CustomNSError {
        let text: String
        var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: text] }
    }

    func open(interface id: UInt64, onEvent: @escaping (XInputUSBEvent) -> Void) throws -> XInputUSBOpened {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let service = services[id] else { throw OpenError(text: "the interface is gone") }
        return try XInputUSBHostOpened(service: service, queue: queue, onEvent: onEvent)
    }
}

/// One `IOUSBHostInterface`, opened and read. Everything on the engine's queue (the interface is made with it, so its completions and its
/// interest handler arrive there).
final class XInputUSBHostOpened: XInputUSBOpened, @unchecked Sendable {
    /// What the interest handler reaches before `self` exists.
    private final class Hooks { var onMessage: ((UInt32) -> Void)? }

    private let interface: IOUSBHostInterface
    private let queue: DispatchQueue
    private let onEvent: (XInputUSBEvent) -> Void
    private var pipe: IOUSBHostPipe?
    private var buffer: NSMutableData?
    private var onPacket: ((UnsafeBufferPointer<UInt8>, UInt64) -> Void)?
    private var destroyed = false
    let endpoints: [DevUSBEndpoint]

    /// The interest message of a service that is going away (IOMessage.h: iokit_common_msg(0x010)).
    private static let serviceIsTerminated: UInt32 = 0xE000_0010

    /// Opens the interface with no options.
    init(service: io_service_t, queue: DispatchQueue, onEvent: @escaping (XInputUSBEvent) -> Void) throws {
        let hooks = Hooks()
        let i = try IOUSBHostInterface(__ioService: service, options: [], queue: queue, interestHandler: { _, message, _ in hooks.onMessage?(message) })
        interface = i
        self.queue = queue
        self.onEvent = onEvent
        endpoints = Self.endpoints(of: i)
        hooks.onMessage = { [weak self] message in
            guard let self, !self.destroyed, message == Self.serviceIsTerminated else { return }
            self.onEvent(.terminated)
        }
    }

    deinit { destroy() }

    /// The endpoints in the interface's descriptors.
    private static func endpoints(of i: IOUSBHostInterface) -> [DevUSBEndpoint] {
        var out: [DevUSBEndpoint] = []
        let config = i.configurationDescriptor
        let descriptor = i.interfaceDescriptor
        var previous: UnsafePointer<IOUSBDescriptorHeader>?
        while out.count < 32, let ep = IOUSBGetNextEndpointDescriptor(config, descriptor, previous) {
            out.append(DevUSBEndpoint(address: Int(ep.pointee.bEndpointAddress), attributes: Int(ep.pointee.bmAttributes),
                                      maxPacketSize: Int(ep.pointee.wMaxPacketSize)))
            previous = UnsafeRawPointer(ep).assumingMemoryBound(to: IOUSBDescriptorHeader.self)
        }
        return out
    }

    func read(_ endpoint: DevUSBReadableEndpoint, onPacket: @escaping (UnsafeBufferPointer<UInt8>, UInt64) -> Void) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !destroyed, pipe == nil else { return }
        // Only the address that passed the interrupt-IN check is ever asked for.
        let pipe = try interface.copyPipe(withAddress: endpoint.address)
        // Kernel-mapped memory: its length is read, never set.
        let buffer = try interface.ioData(withCapacity: endpoint.maxPacketSize)
        self.pipe = pipe
        self.buffer = buffer
        self.onPacket = onPacket
        submit()
    }

    private func submit() {
        guard !destroyed, let pipe, let buffer else { return }
        do {
            // A completion timeout of 0: the interrupt pipe refuses any other.
            try pipe.enqueueIORequest(with: buffer, completionTimeout: 0) { [self] status, count in completed(status, count) }
        } catch {
            onEvent(.failed(DevUSBInterfaceSelect.words(error)))
        }
    }

    /// A completion: the packet is decoded in place from the buffer, then the next read is queued.
    private func completed(_ status: IOReturn, _ count: Int) {
        guard !destroyed, let buffer else { return }
        if status == kIOReturnSuccess {
            let n = min(count, buffer.length)
            if n > 0, let deliver = onPacket {
                let t = LatencyMeter.nanos(fromMach: mach_absolute_time())
                deliver(UnsafeBufferPointer(start: buffer.bytes.assumingMemoryBound(to: UInt8.self), count: n), t)
            }
            submit()
        } else if status == kIOReturnTimeout {
            submit()
        } else if status == kIOReturnAborted {
            onEvent(.aborted)                           // not by us: `destroy()` sets the flag first, so our own end never gets here
        } else {
            onEvent(.failed(String(format: "the read ended with status 0x%08x", UInt32(bitPattern: status))))
        }
    }

    func destroy() {
        guard !destroyed else { return }
        destroyed = true
        onPacket = nil
        // Destroying the interface ends the user client, which completes anything still pending (as aborted) and gives the interface back.
        interface.destroy()
    }
}
