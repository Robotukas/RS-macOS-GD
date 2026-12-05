import Foundation
import IOKit

/// A USB vendor/product pair.
struct USBID: Hashable, Sendable {
    var vendor: Int
    var product: Int
}

/// How many services of each pair are present: a matched service adds one, a terminated one takes one away.
struct USBPresenceCounter: Equatable {
    private(set) var counts: [USBID: Int] = [:]

    var present: Set<USBID> { Set(counts.filter { $0.value > 0 }.keys) }

    mutating func added(_ id: USBID) { counts[id, default: 0] += 1 }

    mutating func removed(_ id: USBID) {
        guard let n = counts[id] else { return }
        if n <= 1 { counts[id] = nil } else { counts[id] = n - 1 }
    }
}

/// Which USB devices of the given pairs are plugged in, read from the I/O Registry only: a notification port with a matching
/// and a terminated notification per pair, and on each event the `idVendor` and `idProduct` properties of the service. It never
/// opens a service and asks the device nothing, so it is safe beside every other program that uses the device (the Omega plan's
/// safety rule 1; a source scan pins the file). Created and used on the main thread: the port is scheduled on the main run loop.
@MainActor
final class USBPresenceWatcher {
    /// Called on the main thread with the pairs present, after the first look and after every change of the set.
    var onChange: ((Set<USBID>) -> Void)?
    private(set) var present: Set<USBID> = []

    private let ids: [USBID]
    private var counter = USBPresenceCounter()
    private var handles: Handles?

    init(ids: [USBID]) {
        self.ids = Array(Set(ids)).sorted { ($0.vendor, $0.product) < ($1.vendor, $1.product) }
    }

    deinit { handles?.release() }

    /// Arms the notifications and learns what is already plugged in. A second call does nothing.
    func start() {
        guard handles == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        if let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        let h = Handles(port: port)
        handles = h
        let me = Unmanaged.passUnretained(self).toOpaque()
        for id in ids {
            for terminated in [false, true] {
                // The matching dictionary is consumed by the call: one per notification.
                let dict = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
                dict["idVendor"] = NSNumber(value: id.vendor)
                dict["idProduct"] = NSNumber(value: id.product)
                var iterator: io_iterator_t = 0
                let kind = terminated ? kIOTerminatedNotification : kIOFirstMatchNotification
                let callback: IOServiceMatchingCallback = terminated ? Self.terminatedCallback : Self.matchedCallback
                guard IOServiceAddMatchingNotification(port, kind, dict, callback, me, &iterator) == KERN_SUCCESS else { continue }
                h.iterators.append(iterator)
                drain(iterator, added: !terminated, notify: false)    // arms it, and counts what is there already
            }
        }
        publish(force: true)
    }

    /// Releases the iterators and the port. The watcher can be started again.
    func stop() {
        handles?.release()
        handles = nil
        counter = USBPresenceCounter()
        present = []
    }

    private static let matchedCallback: IOServiceMatchingCallback = { refcon, iterator in
        guard let refcon else { return }
        let watcher = Unmanaged<USBPresenceWatcher>.fromOpaque(refcon).takeUnretainedValue()
        MainActor.assumeIsolated { watcher.drain(iterator, added: true, notify: true) }
    }

    private static let terminatedCallback: IOServiceMatchingCallback = { refcon, iterator in
        guard let refcon else { return }
        let watcher = Unmanaged<USBPresenceWatcher>.fromOpaque(refcon).takeUnretainedValue()
        MainActor.assumeIsolated { watcher.drain(iterator, added: false, notify: true) }
    }

    /// Takes every service out of the iterator (that arms the next notification), reading only its two id properties.
    private func drain(_ iterator: io_iterator_t, added: Bool, notify: Bool) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let vendor = Self.number(service, "idVendor"), let product = Self.number(service, "idProduct") else { continue }
            let id = USBID(vendor: vendor, product: product)
            if added { counter.added(id) } else { counter.removed(id) }
        }
        if notify { publish(force: false) }
    }

    private func publish(force: Bool) {
        let now = counter.present
        guard force || now != present else { return }
        present = now
        onChange?(now)
    }

    private static func number(_ service: io_service_t, _ key: String) -> Int? {
        let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (value as? NSNumber)?.intValue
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
