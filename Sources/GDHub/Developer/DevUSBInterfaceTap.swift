import Foundation
import IOKit
import IOUSBHost

// The USB-interface listener of a listening run (docs/plans/omega-plan.md §8, the owner's "yes, build it" of 2026-12-05). The HID tap
// (`DevRawTap`) sees HID interfaces only; a game pad's Xbox-protocol interface (class 255, subclass 93, protocol 1) has no HID descriptor
// and no driver on the Mac, so nothing else can hear it. A listening template's `match.usbInterfaces` names the interfaces (by class
// triple) that this listener may open.
//
// It is an exception to the rule "every open is non-exclusive", and it is as narrow as that exception allows:
//   - only an interface that no driver and no other program holds is opened (the registry is looked at first; a held one is skipped and
//     the run says so, and the open itself fails if somebody else has it);
//   - only its interrupt IN endpoint is read. The endpoint is chosen by `DevUSBInterfaceSelect.readableEndpoint`, the one place that can
//     make a `DevUSBReadableEndpoint`, and the pipe is opened for that address alone, so a pipe for an OUT endpoint cannot be asked for;
//   - nothing is sent: no write to any endpoint, no request on the control endpoint, no change of configuration, no restart of the device.
//     The unit tests scan this file for the calls that would;
//   - everything is closed when the run ends, at Stop, at termination and when the mode is switched off (`stop()`).
// No product id or name is written here: the match list comes from the template.
//
// Measured on the owner's Mac, with a read-only probe (receiver in its PC position, interface 5 = class 255/93/1, no driver):
//   - IOUSBHostInterface opens with options [] and no entitlement;
//   - the endpoints are 0x84 (interrupt IN, wMaxPacketSize 32) and 0x03 (interrupt OUT, never touched);
//   - the read buffer must come from the interface's `ioData(withCapacity:)`; a plain NSMutableData gives kIOReturnBadArgument, and
//     setting `length` on that buffer throws an Objective-C exception, so the length is only ever read;
//   - `completionTimeout` must be 0 on an interrupt pipe (1.0 gives kIOReturnBadArgument, "Unable to enqueue IO");
//   - the pad streams with no start message from the Mac: about 490 packets a second, 20 bytes each, all zero at rest;
//   - kIOReturnTimeout and kIOReturnAborted (the latter on close) are not failures.

// MARK: - What the registry and the descriptors say (pure)

/// One endpoint as the interface's descriptors list it.
struct DevUSBEndpoint: Equatable {
    /// bEndpointAddress: bit 7 set = IN (device to Mac).
    var address: Int
    /// bmAttributes: the low two bits are the transfer type (0 control, 1 isochronous, 2 bulk, 3 interrupt).
    var attributes: Int
    /// wMaxPacketSize as the descriptor gives it.
    var maxPacketSize: Int

    var isIn: Bool { address & 0x80 != 0 }
    var isInterrupt: Bool { attributes & 0x03 == 3 }
    /// The packet size without the high-speed multiplier bits.
    var packetBytes: Int { maxPacketSize & 0x7ff }
}

/// An endpoint that passed the check "interrupt, IN": the only thing the real backend opens a pipe for. Only
/// `DevUSBInterfaceSelect.readableEndpoint` can make one.
struct DevUSBReadableEndpoint: Equatable {
    let address: Int
    let maxPacketSize: Int
    fileprivate init(address: Int, maxPacketSize: Int) { self.address = address; self.maxPacketSize = maxPacketSize }
}

/// One interface of a listed USB device as the registry shows it.
struct DevUSBInterfaceCandidate: Equatable {
    /// The registry entry id of the interface service: what `open(interface:)` takes.
    var id: UInt64
    var usb: DevUSBInterfaceClass
    /// The class names of the services below the interface in the registry: a driver that matched it, or another program's connection.
    /// Empty = nothing holds it.
    var heldBy: [String]

    init(id: UInt64, usb: DevUSBInterfaceClass, heldBy: [String] = []) { self.id = id; self.usb = usb; self.heldBy = heldBy }
}

/// A USB device of the template's vendor that is plugged in, with its interfaces.
struct DevUSBDeviceArrival: Equatable {
    var deviceId: UInt64
    var vendorId: Int
    var productId: Int
    var productString: String
    var bcdDevice: Int
    var interfaces: [DevUSBInterfaceCandidate]

    init(deviceId: UInt64, vendorId: Int, productId: Int, productString: String = "", bcdDevice: Int = 0,
         interfaces: [DevUSBInterfaceCandidate]) {
        self.deviceId = deviceId; self.vendorId = vendorId; self.productId = productId; self.productString = productString
        self.bcdDevice = bcdDevice; self.interfaces = interfaces
    }
}

enum DevUSBInterfaceSelect {
    /// Whether the interface's class triple is one the template lists.
    static func matches(_ i: DevUSBInterfaceClass, specs: [DevUSBInterfaceMatch]) -> Bool {
        specs.contains { $0.matches(i) }
    }

    /// The endpoint to read: the first interrupt IN endpoint with a packet size. Nothing else is ever chosen (an OUT endpoint, a bulk or
    /// isochronous one, one with no packet size), so a list with only those gives nil and the interface is not read.
    static func readableEndpoint(_ endpoints: [DevUSBEndpoint]) -> DevUSBReadableEndpoint? {
        guard let e = endpoints.first(where: { $0.isIn && $0.isInterrupt && $0.packetBytes > 0 }) else { return nil }
        return DevUSBReadableEndpoint(address: e.address, maxPacketSize: e.packetBytes)
    }

    enum Decision: Equatable {
        case open
        /// Something holds the interface (a driver or another program): it is not opened.
        case skipHeld([String])
    }

    static func decide(_ c: DevUSBInterfaceCandidate) -> Decision {
        c.heldBy.isEmpty ? .open : .skipHeld(c.heldBy)
    }

    /// "5 (class 255/93/1)".
    static func words(_ i: DevUSBInterfaceClass) -> String {
        "\(i.number) (class \(i.interfaceClass)/\(i.subClass)/\(i.interfaceProtocol))"
    }

    /// An error in words and with its code, for the run's notes.
    static func words(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.localizedDescription) (\(e.domain) \(e.code))"
    }
}

// MARK: - What a listening run reads USB interfaces from

/// The listening run's USB-interface listener: the real one, or a test's fake. Callbacks are on the main thread.
@MainActor
protocol DevUSBInterfaceTapping: AnyObject {
    /// An interface was opened (with its description) or went away, with the kernel-clock time.
    var onInterface: ((DevInterfaceChange, UInt64) -> Void)? { get set }
    /// One packet: the interface's number in this run, the id 0, the bytes as delivered and the kernel-clock time of its completion.
    var onReport: ((Int, Int, [UInt8], UInt64) -> Void)? { get set }
    /// Something the run should say (an interface held by a driver and left alone, an open that failed), with the time.
    var onNote: ((String, UInt64) -> Void)? { get set }
    func start()
    func stop()
}

/// What the tap needs of the machine: which listed devices and interfaces are there, and a way to open one. The real one is
/// `DevUSBHostBackend`; the tests use a fake.
@MainActor
protocol DevUSBInterfaceBackend: AnyObject {
    /// A device of the vendor is plugged in (or was when the watch began) and its interfaces are known.
    var onDevice: ((DevUSBDeviceArrival) -> Void)? { get set }
    /// A device went away (its `deviceId`).
    var onDeviceLeft: ((UInt64) -> Void)? { get set }
    func start(vendorId: Int)
    func stop()
    /// Opens the interface for reading. Throws when it cannot, for any reason (somebody else holds it, the system refuses).
    func open(interface id: UInt64) throws -> DevUSBOpenedInterface
}

/// An interface that is open for reading.
protocol DevUSBOpenedInterface: AnyObject {
    /// The interface's endpoints as its descriptors list them.
    var endpoints: [DevUSBEndpoint] { get }
    /// Starts reading `endpoint` and keeps reading until `close()`. `onPacket` gets the bytes and the kernel-clock time (ns) of the
    /// completion, on any thread; `onFailure` gets the text of a failure that ends the reading.
    func read(_ endpoint: DevUSBReadableEndpoint, onPacket: @escaping @Sendable ([UInt8], UInt64) -> Void,
              onFailure: @escaping @Sendable (String) -> Void) throws
    /// Stops reading and gives the interface back. Safe to call twice.
    func close()
}

// MARK: - The tap

@MainActor
final class DevUSBInterfaceTap: DevUSBInterfaceTapping {
    var onInterface: ((DevInterfaceChange, UInt64) -> Void)?
    var onReport: ((Int, Int, [UInt8], UInt64) -> Void)?
    var onNote: ((String, UInt64) -> Void)?

    /// The numbers of these interfaces start here, apart from the HID tap's, so the two never give one number to two interfaces.
    nonisolated static let firstSource = 1000

    typealias Hop = (@escaping @MainActor () -> Void) -> Void
    /// The packets come from the interface's own queue; this brings them to the main thread in order.
    nonisolated static let mainHop: Hop = { work in DispatchQueue.main.async { MainActor.assumeIsolated(work) } }

    private let match: DevMatch
    private let backend: DevUSBInterfaceBackend
    private let hop: Hop
    private(set) var nextSource: Int
    private var running = false

    private struct Entry {
        let src: Int
        let deviceId: UInt64
        let interfaceId: UInt64
        let opened: DevUSBOpenedInterface
    }
    private var entries: [Int: Entry] = [:]
    /// The registry interfaces already dealt with (opened, or skipped and said so), so an arrival seen twice is not opened twice.
    private var handled: Set<UInt64> = []

    init(match: DevMatch, backend: DevUSBInterfaceBackend, firstSource: Int = DevUSBInterfaceTap.firstSource, hop: @escaping Hop = DevUSBInterfaceTap.mainHop) {
        self.match = match
        self.backend = backend
        self.nextSource = firstSource
        self.hop = hop
    }

    var isRunning: Bool { running }
    /// How many interfaces are open now (the unit tests ask).
    var openCount: Int { entries.count }

    func start() {
        // Nothing is opened without a list of interfaces and a list of products.
        guard !running, let specs = match.usbInterfaces, !specs.isEmpty, !match.productIds.isEmpty else { return }
        running = true
        backend.onDevice = { [weak self] d in self?.handle(d) }
        backend.onDeviceLeft = { [weak self] id in self?.handleLeft(id) }
        backend.start(vendorId: match.vendorId)
    }

    func stop() {
        guard running else { return }
        running = false
        backend.onDevice = nil
        backend.onDeviceLeft = nil
        for (_, e) in entries { e.opened.close() }
        entries = [:]
        handled = []
        backend.stop()
    }

    // MARK: Devices

    private func note(_ text: String) { onNote?(text, LatencyMeter.nowNs()) }

    private func handle(_ d: DevUSBDeviceArrival) {
        guard running, let specs = match.usbInterfaces, d.vendorId == match.vendorId, match.productIds.contains(d.productId) else { return }
        for c in d.interfaces where DevUSBInterfaceSelect.matches(c.usb, specs: specs) && !handled.contains(c.id) {
            handled.insert(c.id)
            let where_ = "USB interface \(DevUSBInterfaceSelect.words(c.usb)) of \(DevRunCore.idText(d.vendorId, d.productId))"
            switch DevUSBInterfaceSelect.decide(c) {
            case .skipHeld(let by):
                note("\(where_) is held by another driver or program (\(by.joined(separator: ", "))), most likely GDHub's own engine, which reads it to run the game pad; it was not opened.")
            case .open:
                open(c, of: d, where_)
            }
        }
    }

    private func open(_ c: DevUSBInterfaceCandidate, of d: DevUSBDeviceArrival, _ where_: String) {
        let opened: DevUSBOpenedInterface
        do {
            opened = try backend.open(interface: c.id)
        } catch {
            note("\(where_) could not be opened: \(DevUSBInterfaceSelect.words(error)).")
            return
        }
        guard let endpoint = DevUSBInterfaceSelect.readableEndpoint(opened.endpoints) else {
            opened.close()
            note("\(where_) has no interrupt IN endpoint to read; it was closed again.")
            return
        }
        let src = nextSource
        nextSource += 1
        let read = DevUSBInterfaceRead(number: c.usb.number, interfaceClass: c.usb.interfaceClass, subClass: c.usb.subClass,
                                       interfaceProtocol: c.usb.interfaceProtocol, endpointAddress: endpoint.address,
                                       maxPacketSize: endpoint.maxPacketSize)
        let info = DevDeviceInterface(src: src, vendorId: d.vendorId, productId: d.productId, productString: d.productString,
                                      bcdDevice: d.bcdDevice, maxInputReportSize: endpoint.maxPacketSize, usbRead: read)
        entries[src] = Entry(src: src, deviceId: d.deviceId, interfaceId: c.id, opened: opened)
        // The interface is announced before its first packet can arrive: the packets come through `hop`, after this call has returned.
        onInterface?(.attached(info), LatencyMeter.nowNs())
        let hop = self.hop
        do {
            try opened.read(endpoint, onPacket: { [weak self] bytes, t in
                hop { self?.deliver(src: src, bytes: bytes, tNs: t) }
            }, onFailure: { [weak self] text in
                hop { self?.readFailed(src: src, where_, text) }
            })
        } catch {
            close(src)
            note("\(where_) could not be read: \(DevUSBInterfaceSelect.words(error)).")
        }
    }

    private func deliver(src: Int, bytes: [UInt8], tNs: UInt64) {
        guard running, entries[src] != nil else { return }
        onReport?(src, 0, bytes, tNs)
    }

    private func readFailed(src: Int, _ where_: String, _ text: String) {
        guard running, entries[src] != nil else { return }
        close(src)
        note("\(where_) stopped being read: \(text).")
    }

    /// Closes one interface and says it went away.
    private func close(_ src: Int) {
        guard let e = entries.removeValue(forKey: src) else { return }
        e.opened.close()
        handled.remove(e.interfaceId)
        onInterface?(.detached(src: src), LatencyMeter.nowNs())
    }

    private func handleLeft(_ deviceId: UInt64) {
        guard running else { return }
        for e in entries.values.filter({ $0.deviceId == deviceId }).sorted(by: { $0.src < $1.src }) { close(e.src) }
    }
}

// MARK: - The real backend (IOUSBHost)

/// The registry side: a notification on the USB host devices of one vendor, the same matching as `DevUSBWatcher`, and on each arrival
/// the interfaces below the device with what holds them. Opening goes through `IOUSBHostInterface`.
@MainActor
final class DevUSBHostBackend: DevUSBInterfaceBackend {
    var onDevice: ((DevUSBDeviceArrival) -> Void)?
    var onDeviceLeft: ((UInt64) -> Void)?

    private var handles: Handles?
    /// The interface services found, by registry entry id, kept (retained) until their device leaves or the backend stops.
    private var services: [UInt64: io_service_t] = [:]
    private var interfacesOfDevice: [UInt64: [UInt64]] = [:]
    /// The interfaces of a device are published a moment after the device; an arrival is read after this much, and once more later if
    /// none were there.
    static let interfaceDelay: TimeInterval = 0.4
    static let retryDelay: TimeInterval = 1.5

    init() {}

    deinit { handles?.release() }

    func start(vendorId: Int) {
        guard handles == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        if let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        let h = Handles(port: port)
        handles = h
        let me = Unmanaged.passUnretained(self).toOpaque()
        for terminated in [false, true] {
            let dict = DevUSBWatcher.matchingDictionary(vendorId: vendorId)
            var iterator: io_iterator_t = 0
            let kind = terminated ? kIOTerminatedNotification : kIOFirstMatchNotification
            let callback: IOServiceMatchingCallback = terminated ? Self.leftCallback : Self.arrivedCallback
            guard IOServiceAddMatchingNotification(port, kind, dict, callback, me, &iterator) == KERN_SUCCESS else { continue }
            h.iterators.append(iterator)
            drain(iterator, arrived: !terminated)
        }
    }

    func stop() {
        handles?.release()
        handles = nil
        for (_, s) in services { IOObjectRelease(s) }
        services = [:]
        interfacesOfDevice = [:]
    }

    private static let arrivedCallback: IOServiceMatchingCallback = { refcon, iterator in
        guard let refcon else { return }
        let backend = Unmanaged<DevUSBHostBackend>.fromOpaque(refcon).takeUnretainedValue()
        MainActor.assumeIsolated { backend.drain(iterator, arrived: true) }
    }

    private static let leftCallback: IOServiceMatchingCallback = { refcon, iterator in
        guard let refcon else { return }
        let backend = Unmanaged<DevUSBHostBackend>.fromOpaque(refcon).takeUnretainedValue()
        MainActor.assumeIsolated { backend.drain(iterator, arrived: false) }
    }

    /// Takes every service out of the iterator (that arms the next notification).
    private func drain(_ iterator: io_iterator_t, arrived: Bool) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            if arrived {
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.interfaceDelay) { [weak self] in
                    MainActor.assumeIsolated {
                        if self?.look(at: service) == false {
                            DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in
                                MainActor.assumeIsolated { _ = self?.look(at: service); IOObjectRelease(service) }
                            }
                        } else {
                            IOObjectRelease(service)
                        }
                    }
                }
            } else {
                var id: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(service, &id)
                for interface in interfacesOfDevice[id] ?? [] {
                    if let s = services.removeValue(forKey: interface) { IOObjectRelease(s) }
                }
                interfacesOfDevice[id] = nil
                if handles != nil { onDeviceLeft?(id) }
                IOObjectRelease(service)
            }
        }
    }

    // MARK: Reading the registry

    private static func number(_ service: io_service_t, _ key: String) -> Int? {
        (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
    }

    private static func text(_ service: io_service_t, _ key: String) -> String? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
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

    /// Reads a device that arrived and reports it. false when it had no interface yet (the caller looks once more later).
    @discardableResult
    private func look(at device: io_service_t) -> Bool {
        guard handles != nil, let vendor = Self.number(device, DevUSBWatcher.Keys.vendor),
              let product = Self.number(device, DevUSBWatcher.Keys.product) else { return true }
        var deviceId: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(device, &deviceId)
        var candidates: [DevUSBInterfaceCandidate] = []
        var iterator: io_iterator_t = 0
        if IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS {
            while case let child = IOIteratorNext(iterator), child != 0 {
                var id: UInt64 = 0
                if IOObjectConformsTo(child, "IOUSBHostInterface") != 0, let n = Self.number(child, DevUSBWatcher.Keys.interfaceNumber),
                   IORegistryEntryGetRegistryEntryID(child, &id) == KERN_SUCCESS {
                    let usb = DevUSBInterfaceClass(number: n, interfaceClass: Self.number(child, DevUSBWatcher.Keys.interfaceClass) ?? 0,
                                                   subClass: Self.number(child, DevUSBWatcher.Keys.interfaceSubClass) ?? 0,
                                                   interfaceProtocol: Self.number(child, DevUSBWatcher.Keys.interfaceProtocol) ?? 0)
                    candidates.append(DevUSBInterfaceCandidate(id: id, usb: usb, heldBy: Self.holders(of: child)))
                    if let old = services.updateValue(child, forKey: id) { IOObjectRelease(old) }     // kept, released with the device
                    interfacesOfDevice[deviceId, default: []].append(id)
                } else {
                    IOObjectRelease(child)
                }
            }
            IOObjectRelease(iterator)
        }
        guard !candidates.isEmpty else { return false }
        candidates.sort { $0.usb.number < $1.usb.number }
        onDevice?(DevUSBDeviceArrival(deviceId: deviceId, vendorId: vendor, productId: product,
                                      productString: Self.text(device, DevUSBWatcher.Keys.productName) ?? "",
                                      bcdDevice: Self.number(device, DevUSBWatcher.Keys.release) ?? 0, interfaces: candidates))
        return true
    }

    // MARK: Opening

    struct OpenError: Error, CustomNSError {
        let text: String
        var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: text] }
    }

    func open(interface id: UInt64) throws -> DevUSBOpenedInterface {
        guard let service = services[id] else { throw OpenError(text: "the interface is gone") }
        return try DevUSBHostOpened(service: service)
    }

    /// The port and the iterators, apart from the main-actor class so that releasing them needs no isolation.
    private final class Handles: @unchecked Sendable {
        let port: IONotificationPortRef
        var iterators: [io_iterator_t] = []
        init(port: IONotificationPortRef) { self.port = port }

        func release() {
            for i in iterators { IOObjectRelease(i) }
            iterators = []
            if let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            IONotificationPortDestroy(port)
        }
    }
}

/// One `IOUSBHostInterface`, opened and read.
final class DevUSBHostOpened: DevUSBOpenedInterface, @unchecked Sendable {
    private let interface: IOUSBHostInterface
    private let lock = NSLock()
    private var loop: ReadLoop?
    private var closed = false
    let endpoints: [DevUSBEndpoint]

    /// Opens the interface with no options (no capture of the device, no takeover: it only takes an interface nobody holds) on a queue of its own.
    init(service: io_service_t) throws {
        let queue = DispatchQueue(label: "gdhub.dev.usb-interface-read")
        let i = try IOUSBHostInterface(__ioService: service, options: [], queue: queue, interestHandler: nil)
        interface = i
        endpoints = Self.endpoints(of: i)
    }

    deinit { close() }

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

    func read(_ endpoint: DevUSBReadableEndpoint, onPacket: @escaping @Sendable ([UInt8], UInt64) -> Void,
              onFailure: @escaping @Sendable (String) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, loop == nil else { return }
        // Only the address that passed the interrupt-IN check is ever asked for.
        let pipe = try interface.copyPipe(withAddress: endpoint.address)
        // Kernel-mapped memory: its length is read, never set.
        let buffer = try interface.ioData(withCapacity: endpoint.maxPacketSize)
        let l = ReadLoop(pipe: pipe, buffer: buffer, onPacket: onPacket, onFailure: onFailure)
        loop = l
        l.submit()
    }

    func close() {
        lock.lock()
        let l = loop
        let wasClosed = closed
        loop = nil
        closed = true
        lock.unlock()
        guard !wasClosed else { return }
        l?.stop()
        // Destroying the interface ends the user client, which completes anything still pending (as aborted) and gives the interface back.
        interface.destroy()
    }
}

/// The read requests of one pipe: one is always pending; its completion hands over the packet and queues the next.
private final class ReadLoop: @unchecked Sendable {
    private let pipe: IOUSBHostPipe
    private let buffer: NSMutableData
    private let onPacket: @Sendable ([UInt8], UInt64) -> Void
    private let onFailure: @Sendable (String) -> Void
    private let lock = NSLock()
    private var stopped = false

    init(pipe: IOUSBHostPipe, buffer: NSMutableData, onPacket: @escaping @Sendable ([UInt8], UInt64) -> Void,
         onFailure: @escaping @Sendable (String) -> Void) {
        self.pipe = pipe
        self.buffer = buffer
        self.onPacket = onPacket
        self.onFailure = onFailure
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func stop() { lock.lock(); stopped = true; lock.unlock() }

    func submit() {
        guard !isStopped else { return }
        do {
            // A completion timeout of 0: the interrupt pipe refuses any other.
            try pipe.enqueueIORequest(with: buffer, completionTimeout: 0) { [self] status, count in completed(status, count) }
        } catch {
            fail(DevUSBInterfaceSelect.words(error))
        }
    }

    private func completed(_ status: IOReturn, _ count: Int) {
        let t = LatencyMeter.nanos(fromMach: mach_absolute_time())
        guard !isStopped else { return }
        if status == kIOReturnSuccess {
            let n = min(count, buffer.length)
            if n > 0 { onPacket(Array(UnsafeBufferPointer(start: buffer.bytes.assumingMemoryBound(to: UInt8.self), count: n)), t) }
            submit()
        } else if status == kIOReturnTimeout {
            submit()
        } else if status == kIOReturnAborted {
            return                                      // the interface is being closed
        } else {
            fail(String(format: "the read ended with status 0x%08x", UInt32(bitPattern: status)))
        }
    }

    private func fail(_ text: String) {
        guard !isStopped else { return }
        stop()
        onFailure(text)
    }
}
