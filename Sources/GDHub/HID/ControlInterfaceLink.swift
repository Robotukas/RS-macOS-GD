import Foundation
import IOKit.hid
import os

/// The linked controller's control interface (interface 4's Bragi collection) as the control channel's sender needs it. The
/// HID monitor finds the device on the main thread; the control sends on its own actor, so the device is handed over behind a
/// lock. `IOHIDDeviceSetReport` is thread-safe for a device object, so the send needs no run loop thread.
final class ControlInterfaceLink: @unchecked Sendable {
    private let device = OSAllocatedUnfairLock<IOHIDDevice?>(uncheckedState: nil)

    /// Called (on the main thread) whenever the monitor's device list changed; nil when there is no control interface.
    func set(_ d: IOHIDDevice?) { device.withLock { $0 = d } }

    /// Sends a 64-byte output report (report ID first). False when there is no control interface or the send failed.
    @ControlActor
    func send(_ packet: [UInt8]) -> Bool {
        guard let dev = device.withLock({ $0 }) else { return false }
        return IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, CFIndex(BragiPacket.outputReportID), packet, packet.count)
            == kIOReturnSuccess
    }
}
