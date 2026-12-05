import Foundation
import IOKit

// The USB-level watcher of a listening run (docs/plans/omega-plan.md §8). It sees what the HID tap cannot: a USB device of the
// template's vendor that arrives, leaves or comes back as another product, including one the Mac does not drive as HID. So "nothing
// appears" can be told apart from "a device that is not a HID device".
//
// Registry only, like `USBPresenceWatcher`: a notification port with a matching and a terminated notification on the USB host devices
// of one vendor, and on each event a few properties of the service (product id, product name, release number) and, for an arrival,
// the class, subclass and protocol of each interface below it. It never opens a service and asks the device nothing. The properties it
// reads are listed in `Keys`; none of them identifies one unit. The unit tests pin the file's source.

/// What a listening run reads USB arrivals from: the real watcher, or a test's fake.
@MainActor
protocol DevUSBWatching: AnyObject {
    var onObservation: ((DevUSBObservation, UInt64) -> Void)? { get set }
    func start()
    func stop()
}

@MainActor
final class DevUSBWatcher: DevUSBWatching {
    /// What the registry says of one device, called on the main thread with the kernel-clock time the notification came.
    var onObservation: ((DevUSBObservation, UInt64) -> Void)?

    private let vendorId: Int
    private var handles: Handles?
    /// The interfaces of a device are published a moment after the device; an arrival is read after this much.
    static let interfaceDelay: TimeInterval = 0.4

    enum Keys {
        static let vendor = "idVendor"
        static let product = "idProduct"
        static let productName = "USB Product Name"
        static let release = "bcdDevice"
        static let interfaceNumber = "bInterfaceNumber"
        static let interfaceClass = "bInterfaceClass"
        static let interfaceSubClass = "bInterfaceSubClass"
        static let interfaceProtocol = "bInterfaceProtocol"
    }

    init(vendorId: Int) { self.vendorId = vendorId }

    deinit { handles?.release() }

    var isRunning: Bool { handles != nil }

    /// Arms the notifications. What is plugged in already is reported once as present (not as an arrival).
    func start() {
        guard handles == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        if let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        let h = Handles(port: port)
        handles = h
        let me = Unmanaged.passUnretained(self).toOpaque()
        for terminated in [false, true] {
            let dict = Self.matchingDictionary(vendorId: vendorId)
            var iterator: io_iterator_t = 0
            let kind = terminated ? kIOTerminatedNotification : kIOFirstMatchNotification
            let callback: IOServiceMatchingCallback = terminated ? Self.leftCallback : Self.arrivedCallback
            guard IOServiceAddMatchingNotification(port, kind, dict, callback, me, &iterator) == KERN_SUCCESS else { continue }
            h.iterators.append(iterator)
            drain(iterator, arrived: !terminated, initial: true)
        }
    }

    /// The matching dictionary of both notifications. The USB family does not accept `idVendor` alone as a top-level matching key (it
    /// matches nothing; only combinations such as idVendor with idProduct do), so the vendor goes in an `IOPropertyMatch` dictionary.
    nonisolated static func matchingDictionary(vendorId: Int) -> NSMutableDictionary {
        let dict = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        dict[kIOPropertyMatchKey] = [Keys.vendor: NSNumber(value: vendorId)] as NSDictionary
        return dict
    }

    func stop() {
        handles?.release()
        handles = nil
    }

    private static let arrivedCallback: IOServiceMatchingCallback = { refcon, iterator in
        guard let refcon else { return }
        let watcher = Unmanaged<DevUSBWatcher>.fromOpaque(refcon).takeUnretainedValue()
        MainActor.assumeIsolated { watcher.drain(iterator, arrived: true, initial: false) }
    }

    private static let leftCallback: IOServiceMatchingCallback = { refcon, iterator in
        guard let refcon else { return }
        let watcher = Unmanaged<DevUSBWatcher>.fromOpaque(refcon).takeUnretainedValue()
        MainActor.assumeIsolated { watcher.drain(iterator, arrived: false, initial: false) }
    }

    /// Takes every service out of the iterator (that arms the next notification).
    private func drain(_ iterator: io_iterator_t, arrived: Bool, initial: Bool) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            let t = LatencyMeter.nowNs()
            if arrived {
                if initial {
                    // Present at the start: read now, the interfaces are there.
                    emit(Self.observe(service, arrived: true, withInterfaces: true, present: true), at: t)
                    IOObjectRelease(service)
                } else {
                    // A device that just arrived: its interfaces appear a moment later, so the properties are read then, with the time
                    // the notification came.
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.interfaceDelay) { [weak self] in
                        MainActor.assumeIsolated {
                            self?.emit(Self.observe(service, arrived: true, withInterfaces: true), at: t)
                            IOObjectRelease(service)
                        }
                    }
                }
            } else {
                emit(Self.observe(service, arrived: false, withInterfaces: false), at: t)
                IOObjectRelease(service)
            }
        }
    }

    private func emit(_ o: DevUSBObservation?, at t: UInt64) {
        guard handles != nil, let o else { return }
        onObservation?(o, t)
    }

    // MARK: Reading the registry

    private static func number(_ service: io_service_t, _ key: String) -> Int? {
        (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
    }

    private static func text(_ service: io_service_t, _ key: String) -> String? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
    }

    private static func observe(_ service: io_service_t, arrived: Bool, withInterfaces: Bool, present: Bool = false) -> DevUSBObservation? {
        guard let vendor = number(service, Keys.vendor), let product = number(service, Keys.product) else { return nil }
        var interfaces: [DevUSBInterfaceClass] = []
        if withInterfaces {
            var iterator: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(service, kIOServicePlane, &iterator) == KERN_SUCCESS {
                while case let child = IOIteratorNext(iterator), child != 0 {
                    defer { IOObjectRelease(child) }
                    guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0, let n = number(child, Keys.interfaceNumber) else { continue }
                    interfaces.append(DevUSBInterfaceClass(number: n, interfaceClass: number(child, Keys.interfaceClass) ?? 0,
                                                           subClass: number(child, Keys.interfaceSubClass) ?? 0,
                                                           interfaceProtocol: number(child, Keys.interfaceProtocol) ?? 0))
                }
                IOObjectRelease(iterator)
            }
            interfaces.sort { $0.number < $1.number }
        }
        return DevUSBObservation(arrived: arrived, present: present, vendorId: vendor, productId: product,
                                 productString: text(service, Keys.productName), bcdDevice: number(service, Keys.release),
                                 interfaces: interfaces)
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
