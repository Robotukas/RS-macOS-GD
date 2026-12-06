import Foundation
import IOKit

// Who holds a USB interface (docs/plans/omega-plan.md V3.5, P4): a listening template with `watchUSBHolders` lists interface classes
// (class, subclass, protocol), and the run records, at the start and at the end of every step, the programs that have a user client
// open on each such interface of the matched devices. Registry properties only, the way `DevRawTap` and `DevUSBInterfaceTap` read them:
// the `IOUserClientCreator` of the user clients below the interface ("pid 612, steam_osx"), kept as a process name without the pid.
// Nothing is opened, nothing is sent, and no property that identifies one unit is read. The unit tests pin the file's source.

/// One watched interface as the registry shows it at one moment.
struct DevUSBHolderRead: Equatable {
    /// The USB product id of the device the interface belongs to.
    var product: Int
    var usb: DevUSBInterfaceClass
    /// The `IOUserClientCreator` strings of the interface's user clients, as the registry has them (they may carry a pid).
    var creators: [String]

    /// "255/93/1": the interface's class, subclass and protocol as the run file writes them.
    var classText: String { "\(usb.interfaceClass)/\(usb.subClass)/\(usb.interfaceProtocol)" }

    /// The program names (no pid), each once, in the order the registry listed them.
    var holders: [String] { DevUSBHolders.names(creators) }
}

/// One watched interface of one step, at the step's start or at its end. `t` is ms from the step's window start.
struct DevUSBHolderRecord: Codable, Equatable {
    var t: Double
    /// "start" or "end".
    var at: String
    /// The product id as the run file writes ids ("0x3a2a").
    var product: String
    /// The USB interface number (5 for the Xbox-protocol interface of a receiver).
    var interfaceNumber: Int
    /// "255/93/1".
    var interface: String
    /// Program names, no pid. Empty = nobody has the interface open.
    var holders: [String]
}

/// What the registry says about the interfaces of the matched devices. The real one reads IOKit; the tests pass a fake.
protocol DevUSBHolderRegistry {
    /// The USB interfaces of every plugged-in device of `vendorId` with one of `productIds`, with the creators of their user clients.
    func interfaces(vendorId: Int, productIds: [Int]) -> [DevUSBHolderRead]
}

enum DevUSBHolders {
    /// A reading of the watched interfaces: the matched devices' interfaces that have one of the watched class triples, in product and
    /// interface-number order.
    typealias Sampler = () -> [DevUSBHolderRead]

    /// A sampler for one template: the matched devices and the class triples to watch, read through `registry` each time it is called.
    static func sampler(registry: DevUSBHolderRegistry, match: DevMatch, watch: [DevUSBInterfaceMatch]) -> Sampler {
        {
            registry.interfaces(vendorId: match.vendorId, productIds: match.productIds)
                .filter { read in watch.contains { $0.matches(read.usb) } }
                .sorted { ($0.product, $0.usb.number) < ($1.product, $1.usb.number) }
        }
    }

    /// The names of the programs in a list of creator strings: no pid, each name once, in order.
    static func names(_ creators: [String]) -> [String] {
        var out: [String] = []
        for c in creators {
            let name = DevRawTap.processName(fromCreator: c).name
            if !name.isEmpty, !out.contains(name) { out.append(name) }
        }
        return out
    }

    /// The records of one sampling, stamped `at` ("start" or "end") and `t`.
    static func records(_ reads: [DevUSBHolderRead], at: String, t: Double) -> [DevUSBHolderRecord] {
        reads.map {
            DevUSBHolderRecord(t: t, at: at, product: DevMatch.hex($0.product), interfaceNumber: $0.usb.number,
                               interface: $0.classText, holders: $0.holders)
        }
    }
}

/// The real registry: the USB host devices of the vendor, the interfaces below each, the user clients below each interface.
struct DevUSBRegistryHolders: DevUSBHolderRegistry {
    func interfaces(vendorId: Int, productIds: [Int]) -> [DevUSBHolderRead] {
        var out: [DevUSBHolderRead] = []
        var devices: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, DevUSBWatcher.matchingDictionary(vendorId: vendorId), &devices) == KERN_SUCCESS
        else { return out }
        defer { IOObjectRelease(devices) }
        while case let device = IOIteratorNext(devices), device != 0 {
            defer { IOObjectRelease(device) }
            guard let product = Self.number(device, DevUSBWatcher.Keys.product), productIds.contains(product) else { continue }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            while case let child = IOIteratorNext(children), child != 0 {
                defer { IOObjectRelease(child) }
                guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0,
                      let n = Self.number(child, DevUSBWatcher.Keys.interfaceNumber) else { continue }
                let usb = DevUSBInterfaceClass(number: n, interfaceClass: Self.number(child, DevUSBWatcher.Keys.interfaceClass) ?? 0,
                                               subClass: Self.number(child, DevUSBWatcher.Keys.interfaceSubClass) ?? 0,
                                               interfaceProtocol: Self.number(child, DevUSBWatcher.Keys.interfaceProtocol) ?? 0)
                out.append(DevUSBHolderRead(product: product, usb: usb, creators: Self.creators(below: child, depth: 0)))
            }
            IOObjectRelease(children)
        }
        return out
    }

    private static func number(_ service: io_service_t, _ key: String) -> Int? {
        (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
    }

    /// The `IOUserClientCreator` of every service below `service` that has one (the user clients of the interface and of what sits on it).
    private static func creators(below service: io_service_t, depth: Int) -> [String] {
        guard depth < 3 else { return [] }
        var out: [String] = []
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &iterator) == KERN_SUCCESS else { return out }
        defer { IOObjectRelease(iterator) }
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            let key = "IOUserClientCreator"
            if let c = IORegistryEntryCreateCFProperty(child, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
                out.append(c)
            }
            out += creators(below: child, depth: depth + 1)
        }
        return out
    }
}
