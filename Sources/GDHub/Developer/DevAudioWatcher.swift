import Foundation
import CoreAudio

// The sound-device watch of a listening run (a template with `watchAudio: true`; docs/protocol/developer-mode-files.md, "Listening runs").
// Some keys of a controller never show in its HID reports and may act on the Mac's sound instead (volume, mute). This watch asks one
// question: did the volume, the mute or the data source of a sound device change while the owner pressed a key?
//
// It only listens. CoreAudio property listeners and property reads, nothing else: no property of any audio device is ever set, and the
// source scans in the unit tests pin the calls this file may make. Nothing here names a controller. The devices to watch are found
// by name: the current default output and default input, and every device whose name equals or contains the product string of the
// USB device the run matched (the session passes those strings as the tap and the USB watcher learn them).
//
// Layers, so each can be tested alone: `DevAudioBackend` is the seam to CoreAudio (a test's fake counts every listener it hands out and
// takes back), `DevAudioWatcher` decides what to watch and turns a notification into a change only when the value really differs, and
// `DevAudioText` says it in words.

// MARK: - What goes into the report

enum DevAudioScope: String, Codable, Equatable, CaseIterable {
    case output, input
}

enum DevAudioKind: String, Codable, Equatable {
    case volume, mute, dataSource
    /// A change of the system's default device for the scope (not a property of a device); `value` is 1 and `device` the new default.
    case defaultDevice = "default"
}

/// A property the watch listens to on one device: the scope, the kind and the channel (0 = the main element, 1... = a channel).
struct DevAudioProperty: Hashable {
    var scope: DevAudioScope
    var kind: DevAudioKind
    var channel: Int
}

/// What one property said: a volume scalar 0...1, a mute 0 or 1, or a data source's number.
struct DevAudioReading: Codable, Equatable {
    var scope: DevAudioScope
    var property: DevAudioKind
    var channel: Int
    var value: Double
}

/// One real change. `t` is ms from the step's window start (the run core fills it in); `from` is the value before, absent when not known.
struct DevAudioEvent: Codable, Equatable {
    var t: Double
    var device: String
    var scope: DevAudioScope
    var property: DevAudioKind
    var channel: Int
    var value: Double
    var from: Double?

    init(t: Double = 0, device: String, scope: DevAudioScope, property: DevAudioKind, channel: Int = 0, value: Double, from: Double? = nil) {
        self.t = t; self.device = device; self.scope = scope; self.property = property; self.channel = channel
        self.value = value; self.from = from
    }
}

/// A sound device in the run header: what it is called, why it is watched, its channels and what it said when the watch began on it.
/// No identifier of the unit is kept: `index` is only the order the run met it.
struct DevAudioDeviceBlock: Codable, Equatable {
    var index: Int
    var name: String
    /// "matched" (its name has the USB product's name), "default output", "default input".
    var roles: [String]
    var inputChannels: Int
    var outputChannels: Int
    var atStart: [DevAudioReading]
    /// ms from the run's start to the moment the watch began on this device (about 0 for the devices found at the start).
    var addedMs: Double?
    /// CoreAudio's id of the device, which tells two devices with the same name apart within one run. Never written to the file (not
    /// in `CodingKeys`) and not part of equality: a block read back from a file has none.
    var objectId: UInt32?

    private enum CodingKeys: String, CodingKey { case index, name, roles, inputChannels, outputChannels, atStart, addedMs }

    init(index: Int = 0, name: String, roles: [String], inputChannels: Int, outputChannels: Int, atStart: [DevAudioReading], addedMs: Double? = nil,
         objectId: UInt32? = nil) {
        self.index = index; self.name = name; self.roles = roles; self.inputChannels = inputChannels
        self.outputChannels = outputChannels; self.atStart = atStart; self.addedMs = addedMs; self.objectId = objectId
    }

    static func == (a: DevAudioDeviceBlock, b: DevAudioDeviceBlock) -> Bool {
        a.index == b.index && a.name == b.name && a.roles == b.roles && a.inputChannels == b.inputChannels
            && a.outputChannels == b.outputChannels && a.atStart == b.atStart && a.addedMs == b.addedMs
    }
}

// MARK: - Words

enum DevAudioText {
    static func number(_ v: Double) -> String { String(format: "%.2f", v) }

    private static func flag(_ v: Double) -> String { v != 0 ? "on" : "off" }

    /// "Some Receiver output volume 0.40 → 0.46" (the live line puts "sound: " before it).
    static func words(_ e: DevAudioEvent) -> String {
        if e.property == .defaultDevice { return "the default \(e.scope.rawValue) is now \(e.device)" }
        let place = e.channel == 0 ? "" : " (channel \(e.channel))"
        func show(_ v: Double) -> String {
            switch e.property {
            case .volume: return number(v)
            case .mute: return flag(v)
            default: return String(Int(v))
            }
        }
        let what = e.property == .dataSource ? "data source" : e.property.rawValue
        let change = e.from.map { "\(show($0)) → \(show(e.value))" } ?? "now \(show(e.value))"
        return "\(e.device) \(e.scope.rawValue) \(what)\(place) \(change)"
    }

    static func line(_ e: DevAudioEvent) -> String { "sound: " + words(e) }
}

/// Which sound devices belong to the run's USB product: a name that equals the product string or contains it, ignoring case.
enum DevAudioMatch {
    static func matches(device: String, products: [String]) -> Bool {
        let d = device.trimmingCharacters(in: .whitespaces).lowercased()
        guard !d.isEmpty else { return false }
        return products.contains {
            let p = $0.trimmingCharacters(in: .whitespaces).lowercased()
            return !p.isEmpty && (d == p || d.contains(p))
        }
    }
}

// MARK: - The seam

enum DevAudioSystemEvent: Equatable {
    case defaultOutput, defaultInput, devices
}

/// What the watch needs from CoreAudio. The real one reads and listens only; handlers are called on the main thread.
@MainActor
protocol DevAudioBackend: AnyObject {
    func deviceIDs() -> [UInt32]
    func name(_ device: UInt32) -> String?
    func channels(_ device: UInt32, _ scope: DevAudioScope) -> Int
    func defaultDevice(_ scope: DevAudioScope) -> UInt32?
    /// The properties the device has, in the order they are watched.
    func properties(_ device: UInt32) -> [DevAudioProperty]
    func read(_ device: UInt32, _ property: DevAudioProperty) -> Double?
    /// A listener on one property of a device; a token to take it back with, nil when the system refused.
    func listen(_ device: UInt32, _ property: DevAudioProperty, _ handler: @escaping @MainActor () -> Void) -> Int?
    func listenSystem(_ event: DevAudioSystemEvent, _ handler: @escaping @MainActor () -> Void) -> Int?
    func removeListener(_ token: Int)
}

/// What a listening run reads sound changes from: the real watcher, or a test's fake. Callbacks are on the main thread.
@MainActor
protocol DevAudioWatching: AnyObject {
    /// Devices that began to be watched (the first call has the ones found at the start), with the kernel-clock time.
    var onDevices: (([DevAudioDeviceBlock], UInt64) -> Void)? { get set }
    /// A real change, with the kernel-clock time the notification came (`t` of the event is 0, the run core places it in its step).
    var onChange: ((DevAudioEvent, UInt64) -> Void)? { get set }
    func start()
    /// The product string of a USB device the run matched: sound devices whose name has it are watched too.
    func addProductName(_ name: String)
    func stop()
}

// MARK: - The watch

@MainActor
final class DevAudioWatcher: DevAudioWatching {
    var onDevices: (([DevAudioDeviceBlock], UInt64) -> Void)?
    var onChange: ((DevAudioEvent, UInt64) -> Void)?

    /// Most devices watched at once: the defaults, the matched ones, and the few a changing default may add.
    static let maxDevices = 8
    /// Smaller steps than this are the same value (CoreAudio scalars are 32-bit floats).
    static let epsilon = 1e-6

    private struct Watched {
        var index: Int
        var name: String
        var tokens: [Int]
    }

    private struct Key: Hashable {
        var device: UInt32
        var property: DevAudioProperty
    }

    private let backend: DevAudioBackend
    private var running = false
    private var products: [String] = []
    private var watched: [UInt32: Watched] = [:]
    private var order: [UInt32] = []
    private var last: [Key: Double] = [:]
    private var defaults: [DevAudioScope: UInt32] = [:]
    private var systemTokens: [Int] = []
    private var met = 0

    init(backend: DevAudioBackend) { self.backend = backend }

    var isRunning: Bool { running }
    /// The devices watched now, in the order the run met them.
    var watchedNames: [String] { order.compactMap { watched[$0]?.name } }

    func start() {
        guard !running else { return }
        running = true
        defaults[.output] = backend.defaultDevice(.output)
        defaults[.input] = backend.defaultDevice(.input)
        for (event, scope) in [(DevAudioSystemEvent.defaultOutput, DevAudioScope.output), (.defaultInput, .input)] {
            if let t = backend.listenSystem(event, { [weak self] in self?.defaultChanged(scope) }) { systemTokens.append(t) }
        }
        if let t = backend.listenSystem(.devices, { [weak self] in self?.devicesChanged() }) { systemTokens.append(t) }
        rescan()
    }

    func stop() {
        guard running else { return }
        running = false
        for t in systemTokens { backend.removeListener(t) }
        systemTokens = []
        for w in watched.values { for t in w.tokens { backend.removeListener(t) } }
        watched = [:]
        order = []
        last = [:]
        defaults = [:]
    }

    func addProductName(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !products.contains(n) else { return }
        products.append(n)
        if running { rescan() }
    }

    // MARK: What to watch

    private func roles(of device: UInt32, name: String) -> [String] {
        var out: [String] = []
        if DevAudioMatch.matches(device: name, products: products) { out.append("matched") }
        if defaults[.output] == device { out.append("default output") }
        if defaults[.input] == device { out.append("default input") }
        return out
    }

    /// Looks for devices that should be watched and are not, and starts on them. The blocks of the new ones go out together.
    private func rescan() {
        guard running else { return }
        var wanted: [UInt32] = []
        for scope in DevAudioScope.allCases { if let d = defaults[scope], !wanted.contains(d) { wanted.append(d) } }
        for d in backend.deviceIDs() where !wanted.contains(d) {
            if let n = backend.name(d), DevAudioMatch.matches(device: n, products: products) { wanted.append(d) }
        }
        let now = LatencyMeter.nowNs()
        var blocks: [DevAudioDeviceBlock] = []
        for d in wanted where watched[d] == nil && watched.count < Self.maxDevices {
            if let b = watch(d) { blocks.append(b) }
        }
        if !blocks.isEmpty { onDevices?(blocks, now) }
    }

    private func watch(_ device: UInt32) -> DevAudioDeviceBlock? {
        guard let rawName = backend.name(device), !rawName.isEmpty else { return nil }
        let name = displayName(device, rawName)
        let props = backend.properties(device)
        var readings: [DevAudioReading] = []
        for p in props {
            guard let v = backend.read(device, p) else { continue }
            last[Key(device: device, property: p)] = v
            readings.append(DevAudioReading(scope: p.scope, property: p.kind, channel: p.channel, value: v))
        }
        var tokens: [Int] = []
        for p in props {
            if let t = backend.listen(device, p, { [weak self] in self?.fired(device, p) }) { tokens.append(t) }
        }
        let index = met
        met += 1
        watched[device] = Watched(index: index, name: name, tokens: tokens)
        order.append(device)
        return DevAudioDeviceBlock(index: index, name: name, roles: roles(of: device, name: rawName), inputChannels: backend.channels(device, .input),
                                   outputChannels: backend.channels(device, .output), atStart: readings, objectId: device)
    }

    /// The name shown for a device. A receiver can be two sound devices with one name (an output and the controller's microphone):
    /// when another device of the system has the same name, the direction is added, "Name (output)" or "Name (input)" (from the
    /// channel counts), and a number if even that repeats one already watched.
    private func displayName(_ device: UInt32, _ name: String) -> String {
        guard backend.deviceIDs().contains(where: { $0 != device && backend.name($0) == name }) else { return name }
        let i = backend.channels(device, .input), o = backend.channels(device, .output)
        let direction = o > 0 && i == 0 ? "output" : i > 0 && o == 0 ? "input" : i > 0 ? "input and output" : "no channels"
        let base = "\(name) (\(direction))"
        var candidate = base, n = 2
        while watched.contains(where: { $0.key != device && $0.value.name == candidate }) { candidate = "\(base) \(n)"; n += 1 }
        return candidate
    }

    // MARK: Notifications

    private func fired(_ device: UInt32, _ p: DevAudioProperty) {
        guard running, let w = watched[device] else { return }
        let t = LatencyMeter.nowNs()
        guard let value = backend.read(device, p) else { return }
        let key = Key(device: device, property: p)
        let before = last[key]
        if let before, abs(before - value) < Self.epsilon { return }      // a notification with nothing changed
        last[key] = value
        onChange?(DevAudioEvent(device: w.name, scope: p.scope, property: p.kind, channel: p.channel, value: value, from: before), t)
    }

    private func defaultChanged(_ scope: DevAudioScope) {
        guard running else { return }
        let t = LatencyMeter.nowNs()
        let now = backend.defaultDevice(scope)
        guard now != defaults[scope] else { return }
        defaults[scope] = now
        rescan()
        guard let now, let name = watched[now]?.name ?? backend.name(now) else { return }
        onChange?(DevAudioEvent(device: name, scope: scope, property: .defaultDevice, value: 1), t)
    }

    private func devicesChanged() {
        guard running else { return }
        rescan()
    }
}

// MARK: - The real backend

/// Reads and listens to CoreAudio. Nothing is ever set: the only calls into the audio objects are the reads, the existence checks and the
/// adding and removing of listeners (the unit tests list them). Listeners run on the main queue.
@MainActor
final class CoreAudioReadOnlyBackend: DevAudioBackend {
    private struct Registered {
        var object: AudioObjectID
        var address: AudioObjectPropertyAddress
        var block: AudioObjectPropertyListenerBlock
    }

    private var registered: [Int: Registered] = [:]
    private var nextToken = 1
    /// More channels than this are not listened to one by one (the main element is).
    static let maxChannels = 8

    init() {}

    /// Listeners added and not yet taken back (the unit tests of the real watcher read it).
    var listenerCount: Int { registered.count }

    private static var system: AudioObjectID { AudioObjectID(kAudioObjectSystemObject) }

    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func scopeValue(_ scope: DevAudioScope) -> AudioObjectPropertyScope {
        scope == .output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
    }

    private static func selector(_ kind: DevAudioKind) -> AudioObjectPropertySelector? {
        switch kind {
        case .volume: return kAudioDevicePropertyVolumeScalar
        case .mute: return kAudioDevicePropertyMute
        case .dataSource: return kAudioDevicePropertyDataSource
        case .defaultDevice: return nil
        }
    }

    private static func address(_ p: DevAudioProperty) -> AudioObjectPropertyAddress? {
        selector(p.kind).map { address($0, scope: scopeValue(p.scope), element: AudioObjectPropertyElement(p.channel)) }
    }

    // MARK: Reading

    func deviceIDs() -> [UInt32] {
        var a = Self.address(kAudioHardwarePropertyDevices)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(Self.system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(Self.system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    func name(_ device: UInt32) -> String? {
        var a = Self.address(kAudioObjectPropertyName)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    func channels(_ device: UInt32, _ scope: DevAudioScope) -> Int {
        var a = Self.address(kAudioDevicePropertyStreamConfiguration, scope: Self.scopeValue(scope))
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    func defaultDevice(_ scope: DevAudioScope) -> UInt32? {
        var a = Self.address(scope == .output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(Self.system, &a, 0, nil, &size, &device) == noErr, device != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return device
    }

    func properties(_ device: UInt32) -> [DevAudioProperty] {
        var out: [DevAudioProperty] = []
        for scope in DevAudioScope.allCases {
            let n = channels(device, scope)
            guard n > 0 else { continue }
            for kind in [DevAudioKind.volume, .mute] {
                for channel in 0...min(n, Self.maxChannels) {
                    let p = DevAudioProperty(scope: scope, kind: kind, channel: channel)
                    if var a = Self.address(p), AudioObjectHasProperty(device, &a) { out.append(p) }
                }
            }
            let source = DevAudioProperty(scope: scope, kind: .dataSource, channel: 0)
            if var a = Self.address(source), AudioObjectHasProperty(device, &a) { out.append(source) }
        }
        return out
    }

    func read(_ device: UInt32, _ property: DevAudioProperty) -> Double? {
        guard var a = Self.address(property) else { return nil }
        if property.kind == .volume {
            var v = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            return AudioObjectGetPropertyData(device, &a, 0, nil, &size, &v) == noErr ? Double(v) : nil
        }
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, &v) == noErr else { return nil }
        return property.kind == .mute ? (v != 0 ? 1 : 0) : Double(v)
    }

    // MARK: Listening

    private func add(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ handler: @escaping @MainActor () -> Void) -> Int? {
        var a = address
        let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { handler() } }
        guard AudioObjectAddPropertyListenerBlock(object, &a, DispatchQueue.main, block) == noErr else { return nil }
        let token = nextToken
        nextToken += 1
        registered[token] = Registered(object: object, address: a, block: block)
        return token
    }

    func listen(_ device: UInt32, _ property: DevAudioProperty, _ handler: @escaping @MainActor () -> Void) -> Int? {
        guard let a = Self.address(property) else { return nil }
        return add(device, a, handler)
    }

    func listenSystem(_ event: DevAudioSystemEvent, _ handler: @escaping @MainActor () -> Void) -> Int? {
        let selector: AudioObjectPropertySelector
        switch event {
        case .defaultOutput: selector = kAudioHardwarePropertyDefaultOutputDevice
        case .defaultInput: selector = kAudioHardwarePropertyDefaultInputDevice
        case .devices: selector = kAudioHardwarePropertyDevices
        }
        return add(Self.system, Self.address(selector), handler)
    }

    func removeListener(_ token: Int) {
        guard var r = registered.removeValue(forKey: token) else { return }
        AudioObjectRemovePropertyListenerBlock(r.object, &r.address, DispatchQueue.main, r.block)
    }
}
