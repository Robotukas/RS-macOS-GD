import Foundation
import Combine

// The shell of the Developer input monitor of one listed controller (docs/plans/omega-plan.md, mockup C): it owns the three listening taps
// (the HID tap, the USB-interface tap for the Xbox-protocol interface, the sound watch), starts them only while somebody looks at the
// monitor, and stops every one of them, closing the Xbox-protocol interface, the moment nobody does. The decoding and naming are
// `DevInputMonitorCore`'s; this file only wires and throttles (the XInput channel is about 490 packets a second; the screen is told about
// ten times a second).
//
// One monitor per listed device (owned by `ListedDevice`), shared by the page's panel and the own window, so an interface is never opened
// twice. The monitor reads when (the page shows it, or its own window is open), the device's Developer mode is off (a Developer run must
// find the interface free), and the receiver is there. It writes no file and sends nothing to the controller or the receiver; the taps
// only listen.

/// What the drawing reads of the monitor: the controls to light. A separate small object, so the drawing is redrawn only when the lighting
/// changes and not for every refresh of the log.
@MainActor
final class DevInputMonitorLights: ObservableObject {
    @Published private(set) var lit: [String: DevLit] = [:]

    func set(_ new: [String: DevLit]) {
        if new != lit { lit = new }
    }

    /// For a device that has no monitor.
    static let none = DevInputMonitorLights()
}

@MainActor
final class DevInputMonitor: ObservableObject {
    /// How the taps are made: the real ones, or a test's fakes.
    struct Factories {
        var rawTap: @MainActor (DevMatch, Int) -> DevRawTapping
        var usbTap: @MainActor (DevMatch, Int) -> DevUSBInterfaceTapping
        var audio: @MainActor () -> DevAudioWatching
        var nowNs: () -> UInt64

        static var real: Factories {
            Factories(rawTap: { DevRawTap(match: $0, firstSource: $1) },
                      usbTap: { DevUSBInterfaceTap(match: $0, backend: DevUSBHostBackend(), firstSource: $1) },
                      audio: { DevAudioWatcher(backend: CoreAudioReadOnlyBackend()) },
                      nowNs: { LatencyMeter.nowNs() })
        }
    }

    let profile: DevInputMonitorProfile
    let deviceName: String
    let lights = DevInputMonitorLights()
    private let factories: Factories

    /// What the panel shows; replaced at most about ten times a second, and only when it differs.
    @Published private(set) var snapshot = DevInputMonitorSnapshot.empty
    /// The taps are open (or being opened) now.
    @Published private(set) var isRunning = false
    /// The monitor is shown in its own window (the page then shows one line instead of the panel).
    @Published private(set) var inOwnWindow = false
    @Published private(set) var isPaused = false

    private(set) var pageShowing = false
    /// The device's Developer mode is on (the monitor is then stopped, and its panel says so).
    @Published private(set) var developerMode = false
    @Published private(set) var receiverPresent = false

    private var core: DevInputMonitorCore
    private var rawTap: DevRawTapping?
    private var usbTap: DevUSBInterfaceTapping?
    private var audio: DevAudioWatching?
    private var timer: Timer?
    private var dirty = false
    private var wall: (ns: UInt64, date: Date) = (0, Date())

    /// The refresh rate of the panel.
    static let flushInterval: TimeInterval = 0.1

    init(profile: DevInputMonitorProfile, deviceName: String, factories: Factories = .real) {
        self.profile = profile
        self.deviceName = deviceName
        self.factories = factories
        self.core = DevInputMonitorCore(profile: profile)
    }

    /// The device's monitor, or nil when its description has no `listen` (the Envision's page has its own).
    convenience init?(description: DeviceDescription, layout: ControlLayout?, factories: Factories = .real) {
        guard let profile = DevInputMonitorProfile(description: description, layout: layout) else { return nil }
        self.init(profile: profile, deviceName: description.displayName, factories: factories)
    }

    // MARK: When it reads

    /// The taps run while somebody looks, the Developer mode is off and the receiver is there.
    var shouldRun: Bool { (pageShowing || inOwnWindow) && !developerMode && receiverPresent }

    /// The page shows the panel (GDHub ▸ Developer ticked, the toggle on, the page on screen, no Developer mode).
    func setPageShowing(_ on: Bool) {
        guard on != pageShowing else { return }
        pageShowing = on
        reconcile()
    }

    func setOwnWindow(_ on: Bool) {
        guard on != inOwnWindow else { return }
        inOwnWindow = on
        reconcile()
    }

    /// The device's Developer mode began or ended. It begins before the run's own taps are made.
    func setDeveloperMode(_ on: Bool) {
        guard on != developerMode else { return }
        developerMode = on
        reconcile()
    }

    /// The receiver (or the controller on a cable) is plugged in or not.
    func setReceiverPresent(_ on: Bool) {
        guard on != receiverPresent else { return }
        receiverPresent = on
        reconcile()
    }

    /// Everything is closed for good (the app is quitting).
    func shutDown() {
        pageShowing = false
        inOwnWindow = false
        receiverPresent = false
        reconcile()
    }

    private func reconcile() {
        if shouldRun { startReading() } else { stopReading() }
    }

    // MARK: Pause and clear

    func togglePause() {
        isPaused.toggle()
        core.setPaused(isPaused)
        if isRunning { flush() } else { snapshot.paused = isPaused }
    }

    func clear() {
        core.clearLog()
        flush()
    }

    // MARK: Time

    /// A kernel time and the date taken together when the taps started: the log's time column is worked out from them.
    var timeBase: (ns: UInt64, date: Date) { wall }

    /// "14:03:21.482" for a kernel time a line carries.
    func timeText(_ tNs: UInt64) -> String { DevInputMonitorText.time(tNs, baseNs: wall.ns, baseDate: wall.date) }

    // MARK: Taps

    private func startReading() {
        guard !isRunning else { return }
        isRunning = true
        core = DevInputMonitorCore(profile: profile)
        core.setPaused(isPaused)
        wall = (factories.nowNs(), Date())
        let match = profile.match
        let raw = factories.rawTap(match, 0)
        raw.onInterface = { [weak self] change, t in self?.core.interface(change, tNs: t); self?.dirty = true }
        raw.onReport = { [weak self] src, id, bytes, t in self?.core.report(src: src, id: id, bytes: bytes, tNs: t); self?.dirty = true }
        rawTap = raw
        if !profile.usbInterfaces.isEmpty {
            let usb = factories.usbTap(match, DevUSBInterfaceTap.firstSource)
            usb.onInterface = { [weak self] change, t in self?.core.interface(change, tNs: t); self?.dirty = true }
            usb.onReport = { [weak self] src, id, bytes, t in self?.core.report(src: src, id: id, bytes: bytes, tNs: t); self?.dirty = true }
            usb.onNote = { [weak self] text, _ in self?.core.note(text); self?.dirty = true }
            usbTap = usb
        }
        let sound = factories.audio()
        sound.onDevices = { [weak self] blocks, _ in self?.core.audio(devices: blocks); self?.dirty = true }
        sound.onChange = { [weak self] event, t in self?.core.audio(change: event, tNs: t); self?.dirty = true }
        audio = sound
        raw.start()
        usbTap?.start()
        sound.start()
        timer = Timer.scheduledTimer(withTimeInterval: Self.flushInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        flush()
    }

    private func stopReading() {
        guard isRunning else { return }
        isRunning = false
        timer?.invalidate()
        timer = nil
        if let raw = rawTap { raw.stop(); raw.onInterface = nil; raw.onReport = nil }
        if let usb = usbTap { usb.stop(); usb.onInterface = nil; usb.onReport = nil; usb.onNote = nil }
        if let sound = audio { sound.stop(); sound.onDevices = nil; sound.onChange = nil }
        rawTap = nil
        usbTap = nil
        audio = nil
        dirty = false
        var empty = DevInputMonitorSnapshot.empty
        empty.paused = isPaused
        snapshot = empty
        lights.set([:])
    }

    // MARK: Refresh

    private var ticks = 0

    private func tick() {
        ticks += 1
        // The rates and the flashing of the chips change with time, not only with reports: once a second is enough for them.
        if dirty || ticks % 10 == 0 { flush() }
    }

    /// Publishes what the core has now (tests call it instead of waiting for the timer).
    func flush() {
        dirty = false
        guard isRunning else { return }
        let s = core.snapshot(nowNs: factories.nowNs())
        if s != snapshot { snapshot = s }
        lights.set(s.lit)
    }
}
