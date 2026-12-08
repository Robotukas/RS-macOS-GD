import XCTest
import SwiftUI
import AppKit
import Combine
@testable import GDHub

/// O7f of docs/plans/omega-plan.md (mockup E v2 section 4 and question 3): what the owner sees of a held TrackPad Shifter. The drawing's Live view shows its
/// zones over the touchpad and lights the pressed one; the strip on the Mac's screen (the app's, from the engine's mirror, with the window closed too) shows
/// them in rows with their picks' symbols, lights the pressed ones, goes away on release, and is hidden when the owner turned "Show zones on screen" off. The
/// panel is behind a protocol: no test opens a window.
@MainActor
final class TrackpadZoneStripTests: XCTestCase {
    private var dir: URL!
    private var suite: UserDefaults!
    private var windows: [NSWindow] = []
    private var bag: Set<AnyCancellable> = []
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!
    private let q = KeyChord.key(20)!, e = KeyChord.key(8)!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-strip-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        suite = UserDefaults(suiteName: "gdhub-strip-\(UUID().uuidString)")!
    }

    override func tearDown() {
        for w in windows { w.contentView = nil }
        windows = []
        bag = []
        try? FileManager.default.removeItem(at: dir)
    }

    private final class Presenter: ZoneStripPresenting {
        var log: [String] = []
        var shown: ZoneStripState?
        func show(_ state: ZoneStripState) { shown = state; log.append("show \(state.cellCount)") }
        func hide() { shown = nil; log.append("hide") }
    }

    private func zones(_ picks: [ControlOutput] = [.key(KeyChord.key(20)!), .key(KeyChord.key(8)!), .pad(.a), .mouse(.left), .wheel(.up), .nothing]) -> TrackpadZoneSet {
        var z = TrackpadZoneRules.preset(zones: 6)!
        for (i, p) in picks.enumerated() where i < z.count { z[i].pick = p }
        return TrackpadZoneSet(zones: z)
    }

    private func mapping(_ set: TrackpadZoneSet? = nil, show: Bool = true) -> ControlMapping {
        var m = ControlMapping.default
        m.outputs = ["y": .trackpadShifter]
        var s = set ?? zones()
        s.showOnScreen = show
        m.zones = ["y": s]
        return m
    }

    private func live(shifter: String? = "y", pressed: [Int] = []) -> EngineInputLive {
        var l = EngineInputLive()
        var entries: [EngineInputEntry] = []
        if let shifter { entries.append(.zone(shifter, 0, down: true, tNs: 1)); for k in pressed { entries.append(.zone(shifter, k + 1, down: true, tNs: 1)) } }
        l.apply(entries)
        return l
    }

    // MARK: The strip's state

    func testTheStripShowsTheZonesInRowsWithTheirSymbolsAndLightsThePressedOnes() throws {
        let state = try XCTUnwrap(ZoneStrip.state(live: live(pressed: [1, 4]), mapping: mapping(), names: omega.padButtonNames, controlLabel: { "Label \($0)" }))
        XCTAssertEqual(state.shifter, "Label y")
        XCTAssertEqual(state.rows.count, 2, "three across and two down: two rows")
        XCTAssertEqual(state.rows.map { $0.map(\.label) }, [["Q", "E", omega.padButtonNames.short(.a)], ["Left click", "Wheel up", "⊘"]])
        XCTAssertEqual(state.rows.map { $0.map(\.pressed) }, [[false, true, false], [false, true, false]])
        XCTAssertEqual(state.cellCount, 6)
        XCTAssertTrue(state.rows[0].allSatisfy { $0.y == 0 }, "reading order: the top row first, left to right")
    }

    func testTheStripIsHiddenWithNoShifterWhenTheSettingIsOffWhenThereAreNoZonesAndForAControlThatIsNoShifter() {
        let n = omega.padButtonNames
        XCTAssertNil(ZoneStrip.state(live: live(shifter: nil), mapping: mapping(), names: n, controlLabel: { $0 }), "nothing held")
        XCTAssertNil(ZoneStrip.state(live: live(), mapping: mapping(show: false), names: n, controlLabel: { $0 }), "Show zones on screen is off")
        XCTAssertNil(ZoneStrip.state(live: live(), mapping: mapping(TrackpadZoneSet()), names: n, controlLabel: { $0 }), "a shifter with no zone has nothing to show")
        XCTAssertNil(ZoneStrip.state(live: live(shifter: "x"), mapping: mapping(), names: n, controlLabel: { $0 }), "not a TrackPad Shifter in this profile")
        var plain = mapping(); plain.outputs = [:]
        XCTAssertNil(ZoneStrip.state(live: live(), mapping: plain, names: n, controlLabel: { $0 }), "the button is plain again")
    }

    func testTheStripsRowsFollowTheZonesPlacesWhateverTheirOrderInTheList() throws {
        let set = TrackpadZoneSet(zones: [TrackpadZone(x: 0.6, y: 0.5, w: 0.4, h: 0.5, pick: .key(e)), TrackpadZone(x: 0, y: 0, w: 1, h: 0.5, pick: .key(q)),
                                          TrackpadZone(x: 0, y: 0.5, w: 0.6, h: 0.5, pick: .mouse(.right))])
        let state = try XCTUnwrap(ZoneStrip.state(live: live(pressed: [0]), mapping: mapping(set), names: omega.padButtonNames, controlLabel: { $0 }))
        XCTAssertEqual(state.rows.map { $0.map(\.label) }, [["Q"], ["Right click", "E"]])
        XCTAssertEqual(state.rows[1].map(\.pressed), [false, true], "zone 1 of the list is the lower right one")
    }

    // MARK: The controller

    func testTheControllerShowsOnHoldUpdatesOnPressAndHidesOnRelease() {
        let p = Presenter()
        let c = ZoneStripController(presenter: p)
        let n = omega.padButtonNames
        func state(_ l: EngineInputLive, _ m: ControlMapping? = nil) -> ZoneStripState? { ZoneStrip.state(live: l, mapping: m ?? mapping(), names: n, controlLabel: { $0 }) }
        c.update(state(live(shifter: nil)))
        XCTAssertEqual(p.log, [], "nothing held, nothing done")
        c.update(state(live()))
        XCTAssertTrue(c.isShown)
        XCTAssertEqual(p.log, ["show 6"])
        c.update(state(live()))
        XCTAssertEqual(p.log, ["show 6"], "an equal state is not shown again")
        c.update(state(live(pressed: [2])))
        XCTAssertEqual(p.log, ["show 6", "show 6"])
        XCTAssertEqual(p.shown?.rows[0][2].pressed, true)
        c.update(state(live(shifter: nil)))
        XCTAssertEqual(p.log, ["show 6", "show 6", "hide"])
        XCTAssertFalse(c.isShown)
        c.update(nil)
        XCTAssertEqual(p.log.count, 3, "hiding twice is one hide")
    }

    private func device(folder: String = "d") throws -> (ListedDevice, FakeInputMirror, ListedMappingModel) {
        let sub = dir.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let f = DeviceFiles.device("omega").inFolder(sub)
        let own = ListedMappingStores(files: f, mapping: MappingStore(files: f), profiles: ProfilesStore(url: sub.appendingPathComponent("envision-pro-profiles.json")),
                                      state: .forDevice(f))
        let d = ListedDevice(description: omega, layout: layout, mappingStores: own)
        let mirror = FakeInputMirror()
        d.inputMirror = mirror
        d.setEngineLink(up: true)
        return (d, mirror, try XCTUnwrap(d.mapping))
    }

    private func spin() { RunLoop.current.run(until: Date().addingTimeInterval(0.15)) }

    func testTheStripFollowsTheMirrorAndTheProfileThroughTheDeviceWithTheWindowClosed() throws {
        let (d, mirror, m) = try device()
        m.setOutput(.trackpadShifter, for: "y")
        m.saveZones(zones(), of: "y")
        let p = Presenter()
        let c = ZoneStripController(presenter: p)
        c.follow(lights: d.pressLights, mapping: m)
        spin()
        XCTAssertEqual(mirror.calls, ["subscribe omega"], "the page was never shown: the strip's want asks the engine for the input by itself")
        // The engine says the shifter is held, then a zone is pressed, then it all lets go.
        d.receive(inputChanges: [.zone("y", 0, down: true, tNs: 1)]); spin()
        XCTAssertEqual(p.log, ["show 6"])
        d.receive(inputChanges: [.zone("y", 3, down: true, tNs: 2)]); spin()
        XCTAssertEqual(p.shown?.rows[0][2].pressed, true)
        d.receive(inputChanges: [.zone("y", 3, down: false, tNs: 3), .zone("", 0, down: false, tNs: 3)]); spin()
        XCTAssertEqual(p.log.last, "hide")
        // "Show zones on screen" turned off: the next hold shows nothing, and the mirror is let go of (the page is not shown either).
        m.setZoneStrip(false, for: "y"); spin()
        XCTAssertEqual(mirror.calls.last, "unsubscribe omega")
        p.log = []
        d.receive(inputChanges: [.zone("y", 0, down: true, tNs: 4)]); spin()
        XCTAssertEqual(p.log, [], "an event after the want went is not lit")
        m.setZoneStrip(true, for: "y"); spin()
        XCTAssertEqual(mirror.calls.last, "subscribe omega")
        d.receive(inputChanges: [.zone("y", 0, down: true, tNs: 5)]); spin()
        XCTAssertEqual(p.log, ["show 6"])
        // The mirror going away (the link, the engine) puts the strip out: nothing is held any more.
        d.setEngineLink(up: false); spin()
        XCTAssertEqual(p.log.last, "hide")
        c.stop()
    }

    func testAShifterWithTheStripOffOrNoShifterMakesTheDeviceAskForNothingWhilePageIsClosed() throws {
        let (d, mirror, m) = try device()
        spin()
        XCTAssertEqual(mirror.calls, [], "no TrackPad Shifter: the page is not shown, nothing is asked")
        m.setOutput(.trackpadShifter, for: "y")
        spin()
        XCTAssertEqual(mirror.calls, [], "a shifter with no zone has no strip to show")
        m.saveZones(zones(), of: "y"); spin()
        XCTAssertEqual(mirror.calls, ["subscribe omega"])
        XCTAssertTrue(d.isStripWanted)
        d.setPageShown(true); d.setPageShown(false); spin()
        XCTAssertEqual(mirror.calls, ["subscribe omega"], "the page coming and going does not drop what the strip needs")
        m.resetOutput(for: "y"); spin()
        XCTAssertEqual(mirror.calls.last, "unsubscribe omega")
        XCTAssertFalse(d.isStripWanted)
    }

    func testAZonesEntryNeverEndsAWaitingLearn() {
        let learn = KeyLearning(control: "paddle_outer_left", description: omega, label: { $0 })
        XCTAssertEqual(learn.step(.zone("y", 0, down: true, tNs: 1), learned: .empty), .keepWaiting)
        XCTAssertEqual(learn.step(.zone("y", 3, down: true, tNs: 1), learned: .empty), .keepWaiting)
        XCTAssertEqual(learn.step([.zone("y", 0, down: true, tNs: 1), .zone("y", 1, down: true, tNs: 1)], learned: .empty), .keepWaiting)
    }

    func testZoneEntriesAreEdgesThatDoNotTouchAnyControlsLightOrTheHeldShifters() throws {
        let (d, _, m) = try device()
        m.setOutput(.shifter(1), for: "g5")
        m.setOutput(.trackpadShifter, for: "y")
        d.setPageShown(true); spin()
        d.receive(inputChanges: [.zone("y", 0, down: true, tNs: 1), .zone("y", 1, down: true, tNs: 1)])
        XCTAssertEqual(m.heldShifters, [], "a TrackPad Shifter's zone is no Button Shifter held")
        XCTAssertTrue(d.pressLights.live.down.isEmpty, "and no control is lit by it")
        XCTAssertEqual(d.pressLights.live.zoneShifter, "y")
        XCTAssertEqual(d.pressLights.live.zonesPressed, [0])
        for e in [EngineInputEntry.zone("y", 0, down: true, tNs: 1), .zone("y", 2, down: false, tNs: 1)] { XCTAssertTrue(e.isEdge); XCTAssertTrue(e.isZone) }
        // The wire: an older app reads the same JSON and finds an entry with no control and no finger.
        let data = try JSONEncoder().encode(EngineInputEntry.zone("y", 2, down: true, tNs: 7))
        let back = try JSONDecoder().decode(EngineInputEntry.self, from: data)
        XCTAssertEqual(back, .zone("y", 2, down: true, tNs: 7))
        XCTAssertEqual(back.control, "")
    }

    // MARK: The panel

    func testThePanelIsANonActivatingMouseIgnoringPanelAboveFullScreenAppsOnEverySpaceAndNeverKey() {
        let panel = ZoneStripPanel().makePanelForTesting()
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.isFloatingPanel)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertEqual(panel.level, .statusBar)
        XCTAssertGreaterThan(panel.level.rawValue, NSWindow.Level.floating.rawValue, "above ordinary floating windows")
        for part in [NSWindow.CollectionBehavior.canJoinAllSpaces, .fullScreenAuxiliary, .stationary] {
            XCTAssertTrue(panel.collectionBehavior.contains(part), "\(part)")
        }
        XCTAssertFalse(panel.isVisible, "made, not shown")
        XCTAssertEqual(ZoneStripPanel.collectionBehavior, [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle])
        XCTAssertFalse(panel.isOpaque)
        XCTAssertFalse(panel.hasShadow)
    }

    func testThePanelSitsInTheMiddleAtTheBottomOfTheMainScreen() {
        let origin = ZoneStripPanel.origin(of: NSSize(width: 300, height: 80), onScreen: NSRect(x: 0, y: 0, width: 1440, height: 900))
        XCTAssertEqual(origin, NSPoint(x: 570, y: 28))
        let other = ZoneStripPanel.origin(of: NSSize(width: 300, height: 80), onScreen: NSRect(x: -1920, y: 100, width: 1920, height: 1080))
        XCTAssertEqual(other, NSPoint(x: -1920 + 960 - 150, y: 128))
    }

    func testTheStripViewIsHostedAndLightsAPressedCell() throws {
        let n = omega.padButtonNames
        let calm = try XCTUnwrap(ZoneStrip.state(live: live(), mapping: mapping(), names: n, controlLabel: { _ in "△" }))
        let lit = try XCTUnwrap(ZoneStrip.state(live: live(pressed: [0]), mapping: mapping(), names: n, controlLabel: { _ in "△" }))
        func picture(_ s: ZoneStripState) throws -> Data {
            let host = NSHostingView(rootView: ZoneStripView(state: s))
            let size = host.fittingSize
            XCTAssertGreaterThan(size.width, 100)
            XCTAssertLessThan(size.height, 200, "a small strip")
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.contentView = host
            windows.append(window)
            for _ in 0..<3 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        XCTAssertNotEqual(try picture(calm), try picture(lit), "the pressed zone is lit")
    }

    // MARK: Live view

    func testTheLightingPutsTheHeldShifterZonesOverThePadAndLightsThePressedOnes() {
        let m = mapping()
        let l = live(pressed: [1])
        let up = PressLighting.make(live: l, shown: true, mapping: m, controls: layout.controls, alone: false, touch: omega.touchLayout, names: omega.padButtonNames)
        XCTAssertEqual(up.zones.count, 6)
        XCTAssertEqual(up.zones.map(\.pressed), [false, true, false, false, false, false])
        XCTAssertEqual(up.zones[0].label, "Q")
        XCTAssertEqual(up.zones[0].w, 0.333, accuracy: 1e-9)
        XCTAssertEqual(up.fingerPad, ["touchpad_left", "touchpad_right"], "over the same area as the fingers")
        XCTAssertFalse(up.isEmpty)
        XCTAssertTrue(PressLighting.make(live: live(shifter: nil), shown: true, mapping: m, controls: layout.controls, alone: false, touch: omega.touchLayout).zones.isEmpty,
                      "no shifter held: no zone is drawn")
        XCTAssertTrue(PressLighting.make(live: l, shown: false, mapping: m, controls: layout.controls, alone: false, touch: omega.touchLayout).isEmpty, "without the mirror nothing")
        XCTAssertTrue(PressLighting.make(live: l, shown: true, mapping: .default, controls: layout.controls, alone: false, touch: omega.touchLayout).zones.isEmpty,
                      "a button that is no TrackPad Shifter in this profile has none")
        XCTAssertTrue(PressLighting.make(live: l, shown: true, mapping: m, controls: layout.controls, alone: false).zones.isEmpty, "a controller without a touchpad draws none")
    }

    private func place(_ d: ListedDevice) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(ListedDeviceScreen(device: d).defaultAppStorage(suite).frame(width: 1100, height: 760)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        windows.append(window)
        return hosting
    }

    private func picture(_ host: NSView) throws -> Data {
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testTheDrawingShowsTheHeldShiftersZonesAndTheOnePressedAndLosesThemOnRelease() throws {
        let (d, _, m) = try device()
        m.setOutput(.trackpadShifter, for: "y")
        m.saveZones(zones(), of: "y")
        let host = place(d)
        d.setPageShown(true)
        spin()
        let idle = try picture(host)
        d.receive(inputChanges: [.zone("y", 0, down: true, tNs: 1)])
        let held = try picture(host)
        XCTAssertNotEqual(held, idle, "the zones are on the touchpad (Live view, no Mapping, no change of tab)")
        d.receive(inputChanges: [.zone("y", 2, down: true, tNs: 2)])
        let pressed = try picture(host)
        XCTAssertNotEqual(pressed, held, "and the pressed one is lit")
        d.receive(inputChanges: [.zone("y", 2, down: false, tNs: 3)])
        XCTAssertEqual(try picture(host), held)
        d.receive(inputChanges: [.zone("y", 0, down: false, tNs: 4), .zone("", 0, down: false, tNs: 4)])
        XCTAssertEqual(try picture(host), idle, "let go: the drawing is as it was")
        // The same in Mapping (the picture of the labels is another, but the zones come and go there too).
        XCTAssertTrue(m.beginRemapping())
        let mapping = try picture(host)
        d.receive(inputChanges: [.zone("y", 0, down: true, tNs: 5)])
        XCTAssertNotEqual(try picture(host), mapping)
    }
}
