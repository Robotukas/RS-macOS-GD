import Foundation
import IOKit
import IOKit.hid
import CryptoKit

// The listening tap of Developer mode (docs/plans/omega-plan.md §8). It reads every HID interface of the products a listening template
// names, without decoding anything, and it exists only while a listening run is active: the session creates it at Start and closes it
// at the end, at Stop and at termination.
//
// It only listens. Every open is non-exclusive (`kIOHIDOptionsTypeNone`), reports are taken from the input-report callback with the
// kernel timestamp, and each interface is described once from properties the registry already holds. Report sizes come from the size
// properties and the descriptor, never from reading an element. Nothing is sent to the device and no value is read from it; the
// source scan in the unit tests pins both. No product id or name is written here: the match list comes from the template.

/// What a listening run reads from: the real tap, or a test's fake. Callbacks are on the main thread.
@MainActor
protocol DevRawTapping: AnyObject {
    /// An interface attached (with its first description) or went away, with the kernel-clock time it was seen.
    var onInterface: ((DevInterfaceChange, UInt64) -> Void)? { get set }
    /// One input report: the interface's number in this run, the report id, the bytes as delivered and the kernel timestamp.
    var onReport: ((Int, Int, [UInt8], UInt64) -> Void)? { get set }
    func start()
    func stop()
}

@MainActor
final class DevRawTap: DevRawTapping {
    var onInterface: ((DevInterfaceChange, UInt64) -> Void)?
    var onReport: ((Int, Int, [UInt8], UInt64) -> Void)?

    private let match: DevMatch
    /// The number the next attaching interface gets. The session passes where the previous run stopped, so numbers stay unique over
    /// a session's re-runs.
    private(set) var nextSource: Int
    private var manager: IOHIDManager?
    private var contexts: [ObjectIdentifier: Context] = [:]
    /// IOKit may still hold a context's buffer after the device is closed; the few bytes are kept for the life of the process.
    private static var retired: [Context] = []
    private let ownPid = Int(getpid())

    init(match: DevMatch, firstSource: Int = 0) {
        self.match = match
        self.nextSource = firstSource
    }

    var isRunning: Bool { manager != nil }

    /// Per-interface state kept alive for the callbacks.
    final class Context {
        let src: Int
        let buffer: UnsafeMutablePointer<UInt8>
        let size: Int
        weak var tap: DevRawTap?
        /// Dropped by `retire()`: a device reference still held here keeps IOKit's user client (the open handle) alive.
        private(set) var device: IOHIDDevice?

        init(src: Int, size: Int, device: IOHIDDevice?, tap: DevRawTap) {
            self.src = src
            self.size = size
            self.device = device
            self.tap = tap
            buffer = .allocate(capacity: size)
            buffer.initialize(repeating: 0, count: size)
        }

        /// Called once the device is unregistered, unscheduled and (when it was ours to close) closed. Releases the device so IOKit can free
        /// its user client; only the object itself (its address is the callback context) and the buffer stay for a late callback.
        func retire() {
            tap = nil
            device = nil
        }
    }

    // MARK: Matching (pure)

    /// Whether an interface of a listed product is read: with no `usagePages` every interface is, otherwise one whose primary page or one
    /// of whose usage pairs is listed.
    nonisolated static func accepts(usagePages: [Int]?, primaryPage: Int, pairs: [DevUsagePair]) -> Bool {
        guard let usagePages else { return true }
        return usagePages.contains(primaryPage) || pairs.contains { usagePages.contains($0.usagePage) }
    }

    /// "pid 612, Some Helper" -> (612, "Some Helper"); text without the prefix is the name as it stands.
    nonisolated static func processName(fromCreator text: String) -> (pid: Int?, name: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("pid "), let comma = t.firstIndex(of: ",") else { return (nil, t) }
        let pid = Int(t[t.index(t.startIndex, offsetBy: 4)..<comma].trimmingCharacters(in: .whitespaces))
        let name = t[t.index(after: comma)...].trimmingCharacters(in: .whitespaces)
        return (pid, name)
    }

    /// The names (no pids) of the other programs in a list of creator strings: this process left out, each name once, in order.
    nonisolated static func otherPrograms(creators: [String], ownPid: Int) -> [String] {
        var out: [String] = []
        for c in creators {
            let p = processName(fromCreator: c)
            if p.pid == ownPid || p.name.isEmpty || out.contains(p.name) { continue }
            out.append(p.name)
        }
        return out
    }

    // MARK: Start and stop

    func start() {
        // An empty list would match every HID device on the Mac (a keyboard among them): with no product listed nothing is opened.
        guard manager == nil, !match.productIds.isEmpty else { return }
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // The vendor and each listed product; the usage pages are checked when an interface arrives.
        let dicts: [[String: Any]] = match.productIds.map { [kIOHIDVendorIDKey: match.vendorId, kIOHIDProductIDKey: $0] }
        IOHIDManagerSetDeviceMatchingMultiple(mgr, dicts as CFArray)
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { ctx, _, _, device in
            guard let ctx else { return }
            let tap = Unmanaged<DevRawTap>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { tap.handleMatched(device) }
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { ctx, _, _, device in
            guard let ctx else { return }
            let tap = Unmanaged<DevRawTap>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { tap.handleRemoved(device) }
        }, me)
        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        manager = mgr
        _ = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    func stop() {
        guard let mgr = manager else { return }
        manager = nil
        for (_, c) in contexts {
            if let device = c.device {
                IOHIDDeviceRegisterInputReportWithTimeStampCallback(device, c.buffer, c.size, nil, nil)
                IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
                IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            }
            c.retire()
            Self.retired.append(c)
        }
        contexts = [:]
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, nil, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    // MARK: Interfaces

    private func handleMatched(_ device: IOHIDDevice) {
        let key = ObjectIdentifier(device)
        guard manager != nil, contexts[key] == nil else { return }
        var info = Self.describe(device, src: nextSource, ownPid: ownPid)
        // Only the listed products, whatever the manager's matching let through.
        guard info.vendorId == match.vendorId, match.productIds.contains(info.productId),
              Self.accepts(usagePages: match.usagePages, primaryPage: info.primaryUsagePage, pairs: info.usagePairs) else { return }
        info.src = nextSource
        nextSource += 1
        let size = max(info.maxInputReportSize, info.descriptor?.inputs.values.map(\.byteCount).max() ?? 0, 64) + 8
        let ctx = Context(src: info.src, size: size, device: device, tap: self)
        contexts[key] = ctx
        // Non-exclusive: other programs keep reading the device as before.
        _ = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDDeviceRegisterInputReportWithTimeStampCallback(device, ctx.buffer, ctx.size, { context, _, _, _, reportID, report, length, timeStamp in
            guard let context else { return }
            let ctx = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
            let tK = LatencyMeter.nanos(fromMach: timeStamp)
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            MainActor.assumeIsolated { ctx.tap?.deliver(src: ctx.src, id: Int(reportID), bytes: bytes, tNs: tK) }
        }, Unmanaged.passUnretained(ctx).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        onInterface?(.attached(info), LatencyMeter.nowNs())
    }

    private func handleRemoved(_ device: IOHIDDevice) {
        let key = ObjectIdentifier(device)
        guard let ctx = contexts[key] else { return }
        contexts[key] = nil
        IOHIDDeviceRegisterInputReportWithTimeStampCallback(device, ctx.buffer, ctx.size, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        ctx.retire()
        Self.retired.append(ctx)
        onInterface?(.detached(src: ctx.src), LatencyMeter.nowNs())
    }

    private func deliver(src: Int, id: Int, bytes: [UInt8], tNs: UInt64) {
        onReport?(src, id, bytes, tNs)
    }

    // MARK: Describing an interface (registry properties only)

    private static func int(_ device: IOHIDDevice, _ key: String) -> Int {
        (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? 0
    }

    private static func describe(_ device: IOHIDDevice, src: Int, ownPid: Int) -> DevDeviceInterface {
        let pairs = (IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] ?? []).map {
            DevUsagePair(usagePage: ($0[kIOHIDDeviceUsagePageKey] as? Int) ?? 0, usage: ($0[kIOHIDDeviceUsageKey] as? Int) ?? 0)
        }
        var descriptor: HIDReportDescriptor?
        var hash = ""
        var descriptorHex = ""
        if let data = IOHIDDeviceGetProperty(device, kIOHIDReportDescriptorKey as CFString) as? Data {
            descriptor = HIDReportDescriptor.parse([UInt8](data))
            hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            descriptorHex = data.map { String(format: "%02x", $0) }.joined()
        }
        var creators: [String] = []
        let service = IOHIDDeviceGetService(device)
        if service != 0 { collectCreators(of: service, depth: 0, into: &creators) }
        return DevDeviceInterface(
            src: src,
            vendorId: int(device, kIOHIDVendorIDKey),
            productId: int(device, kIOHIDProductIDKey),
            productString: IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "",
            bcdDevice: int(device, kIOHIDVersionNumberKey),
            primaryUsagePage: int(device, kIOHIDPrimaryUsagePageKey),
            primaryUsage: int(device, kIOHIDPrimaryUsageKey),
            usagePairs: pairs,
            maxInputReportSize: int(device, kIOHIDMaxInputReportSizeKey),
            maxOutputReportSize: int(device, kIOHIDMaxOutputReportSizeKey),
            maxFeatureReportSize: int(device, kIOHIDMaxFeatureReportSizeKey),
            descriptorSha256: hash,
            otherPrograms: otherPrograms(creators: creators, ownPid: ownPid),
            descriptor: descriptor, descriptorHex: descriptorHex)
    }

    /// The `IOUserClientCreator` strings of the user clients below `service` in the service plane (the clients of the HID device and of
    /// its event service): who else holds the interface open. Registry properties only; nothing is opened.
    private static func collectCreators(of service: io_service_t, depth: Int, into out: inout [String]) {
        guard depth < 4 else { return }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            if IOObjectConformsTo(child, "IOHIDLibUserClient") != 0 || IOObjectConformsTo(child, "IOHIDEventServiceUserClient") != 0 {
                if let c = IORegistryEntryCreateCFProperty(child, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
                    out.append(c)
                }
            }
            collectCreators(of: child, depth: depth + 1, into: &out)
        }
    }
}
