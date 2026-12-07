import Foundation
import IOKit

// What the registry says about GDHub's own pad, recorded at the start and at the end of every step of a template with `watchPad` (the PlayStation pad
// row, docs/plans/ps-pad-identity-plan.md, "The PS2 row"): the published pad's properties (VID:PID, Transport, MaxInputReportSize, `isVirtual`,
// `HIDVirtualDevice`), the classes bound below it and `isVirtual` / `HIDVirtualDevice` on its game-controller event driver, every HID device with the
// PlayStation pad's IDs and whose it is, and how many synthetic copies macOS made. Registry properties only, the way `DevUSBHolders` reads them:
// nothing is opened, nothing is sent, and no key that identifies one unit is read. The unit tests pin the file's source.

/// The pad GDHub published, as the registry shows it. Every value is text so a report keeps what was there ("absent" when the key is not).
struct DevPadRegistryPad: Codable, Equatable {
    /// "054C:0CE6".
    var ids: String
    var transport: String
    var maxInputReportSize: String
    /// The names of the registry entries below the pad (the interface, the event drivers), in the order the registry lists them.
    var below: [String]
    var isVirtual: String
    var hidVirtualDevice: String
    /// The same two keys on the `AppleGCHIDUserEventDriver` below the pad ("no such driver" when there is none).
    var gcDriverIsVirtual: String
    var gcDriverHIDVirtualDevice: String
}

/// One HID device with the PlayStation pad's IDs: GDHub's own, or another (never the real identifying value).
struct DevPadRegistryDevice: Codable, Equatable {
    /// "GDHub-1" for the pad GDHub published, "another" for anything else.
    var whose: String
    var product: String
}

/// One reading of the registry.
struct DevPadRegistryRead: Codable, Equatable {
    var pad: DevPadRegistryPad?
    var devices: [DevPadRegistryDevice] = []
    var syntheticCopies = 0
}

/// One reading of one step, at its start or at its end. `t` is ms from the run's start.
struct DevPadRegistryRecord: Codable, Equatable {
    var t: Double
    /// "start" or "end".
    var at: String
    var read: DevPadRegistryRead
}

protocol DevPadRegistryReading {
    func read() -> DevPadRegistryRead
}

enum DevPadRegistry {
    typealias Sampler = () -> DevPadRegistryRead

    /// What the own pad's entry is called in the registry (its user class), and the mark GDHub's pad and its synthetic copy carry.
    static let padName = "GDHubVirtualPad"
    static let ownMark = "GDHub-1"
    static let another = "another"
    static let absent = "absent"

    static func sampler(_ registry: DevPadRegistryReading) -> Sampler { { registry.read() } }

    static func records(_ read: DevPadRegistryRead, at: String, t: Double) -> DevPadRegistryRecord {
        DevPadRegistryRecord(t: t, at: at, read: read)
    }

    /// A value of a registry property as text.
    static func text(_ value: Any?) -> String {
        switch value {
        case nil: return absent
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
        case let s as String: return s
        default: return String(describing: value!)
        }
    }

    /// "054C:0CE6" as the report writes IDs.
    static func ids(_ vendor: Int, _ product: Int) -> String { String(format: "%04X:%04X", vendor, product) }
}

/// The real registry.
struct DevPadRegistryReader: DevPadRegistryReading {
    var vendorID = 0x054C
    var productID = 0x0CE6

    func read() -> DevPadRegistryRead {
        var r = DevPadRegistryRead()
        r.pad = readPad()
        r.devices = readDevices()
        r.syntheticCopies = countSyntheticCopies()
        return r
    }

    private func property(_ service: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private func name(_ service: io_service_t) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        IORegistryEntryGetName(service, &buffer)
        return String(cString: buffer)
    }

    /// GDHub's published pad, found by its registry name (its user class).
    private func readPad() -> DevPadRegistryPad? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching(DevPadRegistry.padName), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        let pad = IOIteratorNext(it)
        guard pad != 0 else { return nil }
        defer { IOObjectRelease(pad) }
        func text(_ key: String) -> String { DevPadRegistry.text(property(pad, key)) }
        var below: [String] = []
        var gc: (isVirtual: String, hidVirtual: String)?
        collect(below: pad, depth: 0, names: &below, gc: &gc)
        return DevPadRegistryPad(
            ids: DevPadRegistry.ids(Int(text("VendorID")) ?? 0, Int(text("ProductID")) ?? 0), transport: text("Transport"),
            maxInputReportSize: text("MaxInputReportSize"), below: below, isVirtual: text("isVirtual"), hidVirtualDevice: text("HIDVirtualDevice"),
            gcDriverIsVirtual: gc?.isVirtual ?? "no such driver", gcDriverHIDVirtualDevice: gc?.hidVirtual ?? "no such driver")
    }

    private func collect(below service: io_service_t, depth: Int, names: inout [String], gc: inout (isVirtual: String, hidVirtual: String)?) {
        guard depth < 4 else { return }
        var it: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &it) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(it) }
        while case let child = IOIteratorNext(it), child != 0 {
            defer { IOObjectRelease(child) }
            let n = name(child)
            if names.count < 24 { names.append(n) }
            if n == "AppleGCHIDUserEventDriver", gc == nil {
                gc = (DevPadRegistry.text(property(child, "isVirtual")), DevPadRegistry.text(property(child, "HIDVirtualDevice")))
            }
            collect(below: child, depth: depth + 1, names: &names, gc: &gc)
        }
    }

    /// Every HID device with the IDs. Whose it is comes from the registry name of the entry, never from a value that identifies a unit.
    private func readDevices() -> [DevPadRegistryDevice] {
        let match = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
        match["VendorID"] = vendorID
        match["ProductID"] = productID
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [DevPadRegistryDevice] = []
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            let own = name(svc) == DevPadRegistry.padName
            out.append(DevPadRegistryDevice(whose: own ? DevPadRegistry.ownMark : DevPadRegistry.another,
                                            product: (property(svc, "Product") as? String) ?? DevPadRegistry.absent))
        }
        return out.sorted { ($0.whose, $0.product) < ($1.whose, $1.product) }
    }

    /// The copies macOS' game controller code made of GDHub's pad: synthetic devices whose identifier carries GDHub's mark.
    private func countSyntheticCopies() -> Int {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleGCSyntheticDevice"), &it) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(it) }
        var n = 0
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            if let id = property(svc, "_GCSyntheticDeviceIdentifier") as? String, id.contains(DevPadRegistry.ownMark) { n += 1 }
        }
        return n
    }
}
