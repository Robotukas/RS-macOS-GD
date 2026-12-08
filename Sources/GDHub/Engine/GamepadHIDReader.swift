import Foundation
import IOKit.hid
import os

/// Reads the SCUF's gamepad interface (usage page 0xFF58) straight into the pad sink. The manager's callbacks are
/// delivered on `queue` (the engine's `.userInteractive` vhidQueue): no run loop, no main thread. The device is opened
/// non-exclusively, so the GUI keeps its own read-only open for display and learning.
final class GamepadHIDReader: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")
    static let vendorID = 0x1B1C
    static let productID = 0x3A08
    static let usagePage = 0xFF58

    private let queue: DispatchQueue
    private let presence: ControllerPresence
    private let core: EngineCore
    private let stat: CallbackStat
    private var manager: IOHIDManager?
    private var cancelled = false

    /// T5: the parity sampler's ring of recent frames. Recording happens only while `ring.enabled` (SHADOW armed).
    var ring: FrameRing?
    /// T7 (F6): the engine's shadow step of the driver's output while LIVE. Fed on `queue` with every valid frame.
    var liveWatch: LiveWatch?
    /// T6 (F1 stall detection): valid controller frames seen so far. One add per frame on `queue`, read on `queue`.
    private(set) var framesSeen: UInt64 = 0
    /// C3: the release of the Profile button, seen in the frames (set before `start()`; read and stepped on `queue`). The engine
    /// hops to `ControlActor` only when it fires, so the hot path pays for two bit tests and nothing else.
    var profileEdge = ProfileReleaseEdge(controlId: nil)
    var onProfileReleased: (() -> Void)?
    /// P2, P5: software mode (report 0x06 byte 15 bit 0x02), the G1...G5 / Profile keys and the Profile combos, seen in the frames
    /// (`ControllerFrameEdges`). Set before `start()`; stepped on `queue`. The callback runs only when something changed, never per frame, and
    /// the engine hops to another queue from it. While Profile is held in software mode the pad is given the frame without the G keys.
    var frameEdges = ControllerFrameEdges()
    var onFrameEdges: ((ControllerFrameEdges.Change, ControllerFrameEdges) -> Void)?
    private var frameEdgesArmed = false
    /// K: keys and mouse (docs/plans/app-profiles-plan.md). Set before `start()`; read and stepped on `queue`. The frame the pad gets also goes to
    /// the router, which does nothing (one bool test) while no control sends a key, a mouse button or the pointer.
    var outputRouter: OutputRouter?
    /// Docs/plans/omega-plan.md §4: with another controller registered, the arbiter's gate (this reader's frames reach the router, the pad and the
    /// frame edges' switching only while it says this controller drives) and the activity check that lets the last controller pressed
    /// drive. Both nil with only this controller registered: the path is then what it always was. Set before `start()`; read on `queue`.
    var driveGate: PadDriveGate?
    var activity: ControllerActivityDetector?
    var onActivity: (() -> Void)?

    init(queue: DispatchQueue, presence: ControllerPresence, core: EngineCore, stat: CallbackStat) {
        self.queue = queue
        self.presence = presence
        self.core = core
        self.stat = stat
    }

    /// Must run on `queue`.
    func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard manager == nil else { return }
        cancelled = false
        frameEdgesArmed = onFrameEdges != nil
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: Self.vendorID, kIOHIDProductIDKey: Self.productID,
                                            kIOHIDPrimaryUsagePageKey: Self.usagePage] as CFDictionary)
        // The context stays retained until the cancel handler has run.
        let ctx = Unmanaged.passRetained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { ctx, _, _, _ in
            guard let ctx else { return }
            Unmanaged<GamepadHIDReader>.fromOpaque(ctx).takeUnretainedValue().deviceMatched()
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { ctx, _, _, _ in
            guard let ctx else { return }
            Unmanaged<GamepadHIDReader>.fromOpaque(ctx).takeUnretainedValue().deviceRemoved()
        }, ctx)
        IOHIDManagerRegisterInputReportWithTimeStampCallback(mgr, { ctx, _, _, _, reportID, report, length, timeStamp in
            // First thing: the callback entry time.
            let tC = LatencyMeter.nowNs()
            guard let ctx else { return }
            Unmanaged<GamepadHIDReader>.fromOpaque(ctx).takeUnretainedValue()
                .handle(reportID: reportID, report: report, length: length, timeStamp: timeStamp, tC: tC)
        }, ctx)
        IOHIDManagerSetDispatchQueue(mgr, queue)
        IOHIDManagerSetCancelHandler(mgr) { Unmanaged<GamepadHIDReader>.fromOpaque(ctx).release() }
        let kr = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if kr != kIOReturnSuccess {
            Self.log.error("IOHIDManagerOpen failed: 0x\(String(UInt32(bitPattern: kr), radix: 16), privacy: .public)")
        }
        IOHIDManagerActivate(mgr)
        manager = mgr
        Self.log.notice("hid reader started (page 0xFF58, non-exclusive, queue QoS userInteractive)")
    }

    /// Must run on `queue`. Cancels the manager; the report callbacks stop once the cancel handler has run.
    func stop() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let mgr = manager, !cancelled else { return }
        cancelled = true
        IOHIDManagerCancel(mgr)
        manager = nil
    }

    private func deviceMatched() {
        Self.log.notice("controller interface up")
        presence.interfaceUp()
    }

    private func deviceRemoved() {
        Self.log.notice("controller interface down")
        let silenced = frameEdges.muteWanted
        frameEdges.reset()
        activity?.reset()
        if silenced { onFrameEdges?(.mute, frameEdges) }            // the temporary silence ends with the controller
        presence.interfaceDown()
    }

    /// The hot path. Never allocates, never logs, never touches defaults or XPC.
    @inline(__always)
    private func handle(reportID: UInt32, report: UnsafeMutablePointer<UInt8>, length: CFIndex, timeStamp: UInt64, tC: UInt64) {
        guard reportID == 6,
              let frame = GamepadFrame.parse(UnsafeBufferPointer(start: report, count: length)) else { return }
        framesSeen &+= 1
        if profileEdge.isArmed {
            if profileEdge.revision != core.mappingRevision { profileEdge.bind(core.mapping, revision: core.mappingRevision) }
            if profileEdge.step(frame) { onProfileReleased?() }
        }
        var padFrame = frame
        if frameEdgesArmed {
            let change = frameEdges.step(frame, nowNs: tC)
            if !change.isEmpty { onFrameEdges?(change, frameEdges) }
            padFrame = frameEdges.padFrame(frame)
        }
        if let lw = liveWatch, lw.enabled { lw.feed(report: report, length: length) }
        if let ring, ring.enabled { ring.record(timestamp: timeStamp, report: report, length: length) }
        let tK = LatencyMeter.nanos(fromMach: timeStamp)
        stat.record(tK: tK, tC: tC)
        presence.report(atNs: tC)
        if activity != nil, activity!.step(frame) { onActivity?() }
        if let gate = driveGate, !gate.drives { return }                // another controller drives the pad: nothing of this one reaches it
        if let router = outputRouter, router.isActive { router.step(padFrame) }
        core.sink.submit(frame: padFrame, mapping: core.mapping, revision: core.mappingRevision, tK: tK, tC: tC)
    }
}
