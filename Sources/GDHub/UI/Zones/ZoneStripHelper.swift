import Foundation
import AppKit
import os

// The strip's helper (docs/plans/omega-plan.md, O7h): the on-screen strip of a held TrackPad Shifter works with GDHub's window closed or the app quit, because
// it is drawn by a small process of its own, `GDHub Strip --strip` (its own signed copy of the executable, in Contents/Helpers, a LaunchAgent of its own, no Dock icon, no menu bar, no window but the
// strip's non-activating panel). It is a client of the engine's link like the app, subscribed to the TrackPad Shifters' zones alone (`subscribeZones`: the
// engine encodes no frame for it), and it never takes a lease, never sets the editing level, never touches the controller.
//
// Why a copy: LaunchServices identifies a running app by its executable FILE (a hard link and a symlink count as the same file). A helper running the app's own
// Contents/MacOS/GDHub would take the double-click on GDHub.app (the reopen event goes to the windowless helper and no window opens); a copy does not (measured with
// a probe on 2026-12-09). The build makes and signs it (`project.yml`, with the app's identifier and team, so the engine's peer requirement passes unchanged).
// In a copy there, `Bundle.main` is the Helpers folder: `Xcode/App/BundleModule+Xcode.swift` points `Bundle.module` at the enclosing app.
//
// Hard rule: the helper never owns an ordinary (layer 0) window. The engine's front-app watcher reads the first layer-0 window's owner, and would take the
// helper for "GDHub in front" and hold every key back. The panel is a status-bar-level, non-activating, mouse-ignoring panel (`ZoneStripPanel`).

/// What the helper has of one controller's TrackPad Shifters, from the zones-only entries: which shifter decides, with its zones and label (the engine sends
/// them with the entry that says it decides), and which zones are pressed.
struct ZoneStripLive: Equatable {
    /// The shifter that decides and the zones pressed (0-based), as the page's mirror keeps them.
    private(set) var live = EngineInputLive()
    /// The decider's zones and the label of its control, from the engine (nil: none decides, or an older engine did not say).
    private(set) var set: TrackpadZoneSet?
    private(set) var label = ""

    var isNeutral: Bool { live.isNeutral && set == nil }

    mutating func apply(_ entries: [EngineInputEntry]) {
        for e in entries {
            guard let shifter = e.zoneShifter, let zone = e.zone else { continue }
            if zone == 0 {
                if e.down == true {
                    set = e.zoneSet?.trackpadZoneSet
                    label = e.zoneLabel ?? shifter
                } else {
                    set = nil
                    label = ""
                }
            }
            live.apply([e])
        }
    }

    /// The strip for these, nil when nothing is to be shown (no shifter decides, no zones came with it, the owner turned the strip off).
    func state(names: PadButtonNames) -> ZoneStripState? {
        guard live.zoneShifter != nil, let set else { return nil }
        return ZoneStrip.state(shifter: label, set: set, pressed: live.zonesPressed, names: names)
    }
}

/// The helper's model: the zones-only entries of every controller that has TrackPad Shifters, to the one strip. Behind `ZoneStripPresenting`, so a test opens no
/// window. When more than one controller holds a shifter, the one that began to decide last is shown.
@MainActor
final class ZoneStripFeed {
    private let controller: ZoneStripController
    private let names: [String: PadButtonNames]
    private var lives: [String: ZoneStripLive] = [:]
    /// The controllers that decide now, the one that began last at the end.
    private var order: [String] = []

    init(devices: [DeviceDescription], presenter: ZoneStripPresenting) {
        controller = ZoneStripController(presenter: presenter)
        names = Dictionary(devices.map { ($0.id, $0.padButtonNames) }, uniquingKeysWith: { first, _ in first })
    }

    /// The controllers whose TrackPad Shifters the strip follows.
    var deviceIDs: [String] { names.keys.sorted() }
    var isShown: Bool { controller.isShown }
    var shown: ZoneStripState? { controller.current }

    /// What the engine says of controller `device` (`EngineEvent.inputChanges`, the zones-only feed and its snapshot).
    func receive(device: String, entries: [EngineInputEntry]) {
        guard names[device] != nil else { return }
        var next = lives[device] ?? ZoneStripLive()
        next.apply(entries)
        if next.live.zoneShifter != nil {
            // It began to decide (or decides again with other zones): it goes to the end, so the strip is its.
            if entries.contains(where: { $0.zone == 0 && $0.down == true }) { order.removeAll { $0 == device }; order.append(device) }
            else if !order.contains(device) { order.append(device) }
        } else {
            order.removeAll { $0 == device }
        }
        lives[device] = next.isNeutral ? nil : next
        refresh()
    }

    /// The link to the engine went (it quit, restarted, or the connection broke): nothing is held any more as far as the strip knows, so it goes away.
    func linkDown() {
        lives = [:]
        order = []
        refresh()
    }

    func stop() { linkDown() }

    private func refresh() {
        var chosen: ZoneStripState?
        for id in order.reversed() {
            if let state = lives[id]?.state(names: names[id] ?? .xbox) { chosen = state; break }
        }
        controller.update(chosen)
    }
}

/// The helper: the feed, and what keeps it subscribed. `linkConnected` (the link is up, again after the engine restarted: its subscriptions ended with the old
/// connection) asks the engine for the zones of every controller the strip follows, and the snapshot that comes back puts the strip right; `linkLost` puts it away.
@MainActor
final class ZoneStripHelper {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "strip")
    let feed: ZoneStripFeed
    private let subscriber: ZoneSubscribing

    init(devices: [DeviceDescription], subscriber: ZoneSubscribing, presenter: ZoneStripPresenting) {
        self.subscriber = subscriber
        feed = ZoneStripFeed(devices: devices, presenter: presenter)
    }

    /// The controllers that have TrackPad Shifters and that the engine reads (the strip has nothing to follow on another).
    static func devices(from descriptions: [DeviceDescription] = DeviceRegistry.all) -> [DeviceDescription] {
        descriptions.filter { $0.hasTrackpadShifters && $0.engineRead != nil }
    }

    func linkConnected() {
        for device in feed.deviceIDs {
            subscriber.subscribeZones(device: device) { ok in
                if !ok { Self.log.notice("strip: the engine did not take the zones of \(device, privacy: .public)") }
            }
        }
    }

    func linkLost() {
        feed.linkDown()
    }

    func receive(_ event: EngineEvent) {
        guard case .inputChanges(let device, let entries) = event else { return }
        feed.receive(device: device, entries: entries)
    }
}

/// `GDHub Strip --strip`: the helper process. An accessory application (no Dock icon, no menu bar, never activated), whose one window is the strip's panel.
enum StripMain {
    @MainActor private static var helper: ZoneStripHelper?
    @MainActor private static var link: EngineLink?

    static func run() -> Never {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let requirement = PeerRequirement.forSelf()
            let link = EngineLink(makeTransport: { XPCEngineTransport(requirement: requirement) })
            let client = EngineInputMirrorClient(link: link)
            let helper = ZoneStripHelper(devices: ZoneStripHelper.devices(), subscriber: client, presenter: ZoneStripPanel())
            Self.helper = helper
            Self.link = link
            // The link's callbacks come on its own queue: the strip is the main thread's.
            link.onEvent = { event in
                DispatchQueue.main.async { MainActor.assumeIsolated { Self.helper?.receive(event) } }
            }
            link.onSignal = { signal in
                switch signal {
                case .connected: DispatchQueue.main.async { MainActor.assumeIsolated { Self.helper?.linkConnected() } }
                case .lost: DispatchQueue.main.async { MainActor.assumeIsolated { Self.helper?.linkLost() } }
                case .engineRestarted, .versionMismatch: break
                }
            }
            link.start()                          // retries quietly (1, 2, 4, 8, 15 s apart) while the engine is down
            app.run()
        }
        exit(0)
    }
}
