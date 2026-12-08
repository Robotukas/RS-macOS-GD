import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// 2026-12-08 16:18: on the Omega's page the switch said Mapping but the labels kept the live style and a click opened no menu until the view tab was
/// changed. The page is hosted for real here (a window, SwiftUI's own updates) and what the drawing got is read from what it exposes to
/// accessibility: a button zone and its identifier exist only while the drawing was handed Mapping, a label says what the model's mapping says.
/// Stores are throw-away folders; nothing touches the real data folder.
@MainActor
final class ListedMappingRedrawTests: XCTestCase {
    private var dir: URL!
    private var suite: UserDefaults!
    private var windows: [NSWindow] = []
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-redraw-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        suite = UserDefaults(suiteName: "gdhub-redraw-\(UUID().uuidString)")!
    }

    override func tearDown() {
        for w in windows { w.contentView = nil }
        windows = []
        try? FileManager.default.removeItem(at: dir)
    }

    private func device() -> ListedDevice {
        let files = DeviceFiles.device("omega").inFolder(dir)
        let stores = ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                         profiles: ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files))
        return ListedDevice(description: omega, layout: layout, mappingStores: stores)
    }

    private func place(_ device: ListedDevice) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(ListedDeviceScreen(device: device).defaultAppStorage(suite).frame(width: 1100, height: 760)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        windows.append(window)
        settle(hosting)
        return hosting
    }

    private func settle(_ host: NSView) {
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// The page as drawn now.
    private func picture(_ host: NSView) throws -> Data {
        settle(host)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// A page that is changed while it is on screen must look like a page that was opened in that state: the drawing follows the model by
    /// itself, with no change of tab or anything else to redraw it.
    private func makeDevice(_ state: (ListedMappingModel) -> Void) -> ListedDevice {
        let d = device()
        state(d.mapping!)
        return d
    }

    private func fresh(_ state: (ListedMappingModel) -> Void) throws -> Data {
        // A second folder of its own, so that the two pages never share a file.
        let saved = dir
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-redraw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir); dir = saved }
        return try picture(place(makeDevice(state)))
    }

    func testSwitchingToMappingRedrawsTheDrawingWithNoChangeOfTab() throws {
        let d = device()
        let host = place(d)
        let live = try picture(host)
        XCTAssertNotEqual(live, try fresh { $0.beginRemapping() }, "(the two styles do look different)")
        XCTAssertTrue(d.mapping?.beginRemapping() ?? false)
        XCTAssertEqual(try picture(host), try fresh { $0.beginRemapping() }, "labels in the Mapping style (dashed), as a page opened in Mapping")
        d.mapping?.endRemapping()
        XCTAssertEqual(try picture(host), live, "and back to the live view")
    }

    func testAPickShowsOnItsLabelAtOnce() throws {
        let d = device()
        let host = place(d)
        d.mapping?.beginRemapping()
        let before = try picture(host)
        d.mapping?.setOutput(.key(KeyChord.key(20)!), for: "g1")
        let after = try picture(host)
        XCTAssertNotEqual(before, after, "the pick shows (the label turns orange and says its symbol)")
        XCTAssertEqual(after, try fresh { $0.setOutput(.key(KeyChord.key(20)!), for: "g1"); $0.beginRemapping() })
    }

    func testTheSelectionOutlineShowsWhileAMenuIsOpen() throws {
        let d = device()
        let host = place(d)
        d.mapping?.beginRemapping()
        let plain = try picture(host)
        d.mapping?.setRemapMenuControl("g1")
        let outlined = try picture(host)
        XCTAssertNotEqual(outlined, plain, "the control whose menu is open is outlined")
        XCTAssertEqual(outlined, try fresh { $0.beginRemapping(); $0.setRemapMenuControl("g1") })
        d.mapping?.setRemapMenuControl(nil)
        XCTAssertEqual(try picture(host), plain)
    }

    // MARK: O7b: Learn (docs/plans/omega-plan.md, mockup D v2)

    /// Mapping on, the engine's mirror up, Learn chosen for the paddle and its key arriving: the state a page is in after "Learn its key…".
    private func learned(_ m: ListedMappingModel, pick: Bool = false) {
        m.beginRemapping()
        m.setMirror(up: true)
        m.learnKey(for: "paddle_outer_left")
        m.receive(input: [.usage(0x68, down: true, tNs: 1)])
        if pick { m.setOutput(.key(KeyChord.key(20)!), for: "paddle_outer_left") }
    }

    func testALearnResultShowsOnTheLabelAndTheHintAtOnceWithNoChangeOfTab() throws {
        let d = device()
        let host = place(d)
        d.mapping?.beginRemapping()
        d.mapping?.setMirror(up: true)
        let before = try picture(host)
        d.mapping?.learnKey(for: "paddle_outer_left")
        let waiting = try picture(host)
        XCTAssertNotEqual(before, waiting, "the hint says Press Paddle outer left once…")
        XCTAssertEqual(waiting, try fresh { $0.beginRemapping(); $0.setMirror(up: true); $0.learnKey(for: "paddle_outer_left") })
        d.mapping?.receive(input: [.usage(0x68, down: true, tNs: 1)])
        let after = try picture(host)
        XCTAssertNotEqual(waiting, after, "Learned: ... and the label is a mappable control's now, not a note's")
        XCTAssertEqual(after, try fresh { self.learned($0) }, "as a page opened in that state: the drawing follows the model and its roles by itself")
    }

    func testAPickOnALearnedControlShowsItsSymbolAtOnce() throws {
        let d = device()
        let host = place(d)
        learned(d.mapping!)
        let learnedOnly = try picture(host)
        d.mapping?.setOutput(.key(KeyChord.key(20)!), for: "paddle_outer_left")
        let picked = try picture(host)
        XCTAssertNotEqual(learnedOnly, picked, "the label turns orange and says its symbol, as a G-key's does")
        XCTAssertEqual(picked, try fresh { self.learned($0, pick: true) })
    }
}
