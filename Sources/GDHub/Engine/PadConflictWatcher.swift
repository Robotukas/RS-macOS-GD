import Foundation
import IOKit
import os

/// What the engine does after a PlayStation pad is published (docs/plans/ps-pad-identity-plan.md, D4, "Never two pads with one identity"): it
/// watches for another HID device with the pad's VID:PID and another serial, and says so. It never unpublishes by itself.
protocol PadConflictWatching: AnyObject {
    /// Starts watching for `identity`'s VID:PID (replacing any watch before), or stops watching (nil). `onConflict` gets a short description of
    /// the other device (its product; the serial is masked), from any queue.
    func watch(identity: PadIdentity?, onConflict: @escaping @Sendable (String) -> Void)
}

/// The IOKit first-match watch behind `PadConflictWatching`: registry only, nothing is opened or sent, nothing polls. Notifications come on its
/// own utility queue.
final class PadConflictWatcher: PadConflictWatching, @unchecked Sendable {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "vhid")
    private let queue = DispatchQueue(label: "com.interlinked.gdhub.padconflict", qos: .utility)
    private var port: IONotificationPortRef?
    private var iterator: io_iterator_t = 0
    private var ownSerial = PadIdentity.serial
    private var callback: (@Sendable (String) -> Void)?
    private var reported = Set<UInt64>()

    deinit { stopLocked() }

    /// The serial as it is told to a person: GDHub's own, or "another" (never the real serial).
    static func maskedSerial(_ serial: String?, own: String) -> String { serial == own ? own : "another" }

    /// True when a device with `serial` is a conflict for a pad with `own`: any other serial, or none.
    static func isConflict(serial: String?, own: String) -> Bool { serial != own }

    func watch(identity: PadIdentity?, onConflict: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            stopLocked()
            guard let identity else { return }
            ownSerial = identity.serialNumber
            callback = onConflict
            guard let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
            port = p
            IONotificationPortSetDispatchQueue(p, queue)
            let match = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
            match["VendorID"] = Int(identity.vendorID)
            match["ProductID"] = Int(identity.productID)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let kr = IOServiceAddMatchingNotification(p, kIOFirstMatchNotification, match,
                { ref, iter in Unmanaged<PadConflictWatcher>.fromOpaque(ref!).takeUnretainedValue().drain(iter) },
                refcon, &iterator)
            guard kr == KERN_SUCCESS else {
                Self.log.error("pad conflict watch: IOServiceAddMatchingNotification failed (\(kr))")
                stopLocked()
                return
            }
            drain(iterator)
        }
    }

    private func stopLocked() {
        if iterator != 0 { IOObjectRelease(iterator); iterator = 0 }
        if let p = port { IONotificationPortSetDispatchQueue(p, nil); IONotificationPortDestroy(p); port = nil }
        callback = nil
        reported.removeAll()
    }

    private func drain(_ iter: io_iterator_t) {
        while case let svc = IOIteratorNext(iter), svc != 0 {
            defer { IOObjectRelease(svc) }
            var entryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(svc, &entryID) == KERN_SUCCESS, !reported.contains(entryID) else { continue }
            func prop(_ key: String) -> String? {
                IORegistryEntryCreateCFProperty(svc, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            }
            let serial = prop("SerialNumber")
            guard Self.isConflict(serial: serial, own: ownSerial) else { continue }
            reported.insert(entryID)
            let product = prop("Product") ?? "HID device"
            let text = "\(product), serial \(Self.maskedSerial(serial, own: ownSerial))"
            Self.log.error("pad conflict: another device appeared with the published pad's IDs: \(text, privacy: .public)")
            callback?(text)
        }
    }
}
