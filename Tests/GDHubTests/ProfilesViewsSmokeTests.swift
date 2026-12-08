import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// P6: Profiles mode and the chip draw (a smoke test): the views lay out at a wide and a narrow width with a long library, and the NSMenu made from the
/// chip's rows has the submenus, ticks and pictures it should. Set `GDHUB_SNAPSHOT_DIR` to a folder to keep PNGs of what was drawn (for a look by eye).
@MainActor
final class ProfilesViewsSmokeTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-profviews-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func longLibrary() -> ProfilesFile {
        var f = ProfilesFile(profiles: [Profile(id: "def", name: "Default", colour: "#00FF00")], otherApps: ["def"])
        let genres = ["Racing", "Shooters", "Strategy", "Sport", "Adventure", "Streaming", "Desktop"]
        for (i, g) in genres.enumerated() {
            f.createFolder(name: g, id: "g\(i)")
            for j in 0..<3 { f.createFolder(name: "\(g) series \(j)", in: "g\(i)", id: "g\(i)s\(j)") }
        }
        for n in 0..<120 {
            let fo = "g\(n % 7)s\(n % 3)"
            f.addProfile(copyOf: "def", name: "Profile \(n) with a longer name", folder: fo, id: "p\(n)")
            f.addApp(AppMatch(bundleID: "com.example.game\(n)", path: nil, name: "A real looking game title \(n)"), in: fo, copyID: "c\(n)")
        }
        return f
    }

    private func make() throws -> (EnvisionProDevice, ControllerStatusModel, ProfilesController) {
        let store = MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json"))
        ProfilesStore(besides: store, files: .envision).save(longLibrary())
        let device = EnvisionProDevice(layout: nil, store: store)
        let control = ControllerStatusModel(lights: .bundled, remote: nil)
        var r = EngineControllerReadout()
        r.profile = ProfileReadout(id: "def", name: "Default", colour: "#00FF00")
        control.receive(r)
        return (device, control, ProfilesController(device: device, control: control))
    }

    private func render<V: View>(_ view: V, width: CGFloat, height: CGFloat, name: String) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let keep = ProcessInfo.processInfo.environment["GDHUB_SNAPSHOT_DIR"], let png = rep.representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(atPath: keep, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("\(name).png"))
        }
        return rep
    }

    private func isBlank(_ rep: NSBitmapImageRep) -> Bool {
        let first = rep.colorAt(x: 1, y: 1)
        for x in stride(from: 0, to: rep.pixelsWide, by: 7) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 7) where rep.colorAt(x: x, y: y) != first { return false }
        }
        return true
    }

    func testProfilesModeDrawsWideAndNarrowWithALongLibrary() throws {
        let (_, _, c) = try make()
        c.select(.folder("g0s0"))
        c.open = ["g0", "g1"]
        XCTAssertFalse(isBlank(try render(ProfilesModeView(controller: c), width: 900, height: 600, name: "profiles-wide-folder")))
        c.select(.anyOtherApp)
        XCTAssertFalse(isBlank(try render(ProfilesModeView(controller: c), width: 900, height: 600, name: "profiles-wide-any")))
        c.query = "game title 1"
        XCTAssertFalse(isBlank(try render(ProfilesModeView(controller: c), width: 900, height: 600, name: "profiles-wide-search")))
        c.query = ""
        c.showsContent = false
        XCTAssertFalse(isBlank(try render(ProfilesModeView(controller: c), width: 420, height: 600, name: "profiles-narrow-folders")))
        c.select(.folder("g0s0"))
        XCTAssertFalse(isBlank(try render(ProfilesModeView(controller: c), width: 420, height: 600, name: "profiles-narrow-contents")))
    }

    func testTheChipAndTheSheetsDraw() throws {
        let (_, _, c) = try make()
        XCTAssertFalse(isBlank(try render(ProfileChipView(controller: c).padding(), width: 320, height: 40, name: "chip")))
        for sheet in [ProfileSheet.newProfile(from: "def", folder: "g0s0", list: .otherApps), .renameProfile("def"), .deleteProfile("p1"), .newFolder(parent: nil),
                      .deleteFolder("g0")] {
            XCTAssertFalse(isBlank(try render(ProfileSheetView(controller: c, sheet: sheet), width: 340, height: 260, name: "sheet-\(sheet.id)")))
        }
    }

    func testTheChipMenuBecomesANativeMenuWithSidewaysSubmenusTicksAndPictures() throws {
        let (_, _, c) = try make()
        let specs = c.chipModel.menu()
        let target = ProfileMenuTarget { _ in }
        let menu = ProfileNSMenuBuilder.menu(for: specs, target: target)
        let wanted = specs.filter { $0.kind != .separator }.map(\.title)
        let shown = menu.items.map(\.title).filter { !$0.isEmpty }
        XCTAssertEqual(shown.count, wanted.count)
        for (s, w) in zip(shown, wanted) { XCTAssertTrue(s.hasPrefix(w), "\(s) / \(w)") }          // a grey detail follows the title
        let current = try XCTUnwrap(menu.items.first { $0.title.hasSuffix("Default") })
        XCTAssertEqual(current.state, .on)
        XCTAssertNotNil(current.image, "a dot in the profile's colour")
        let other = try XCTUnwrap(menu.items.first { $0.title.hasPrefix("Other profiles") })
        let racing = try XCTUnwrap(other.submenu?.items.first { $0.title == "Racing" })
        XCTAssertNotNil(racing.submenu, "folders open as submenus (sideways)")
        XCTAssertNotNil(racing.image, "with a folder picture")
        let colour = try XCTUnwrap(menu.items.first { $0.title.hasPrefix("Colour") })
        XCTAssertEqual(colour.submenu?.items.count, ProfileColours.palette.count)
        XCTAssertEqual(colour.submenu?.items.first?.state, .on, "Green is the colour of Default")
        withExtendedLifetime(target) {}
    }

    func testTheProfilesModeSourcesStayOutOfTheEngineAndTheEditingFileIsFoundationOnly() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub")
        let editing = try String(contentsOf: root.appendingPathComponent("Mapping/ProfilesEditing.swift"), encoding: .utf8)
        XCTAssertEqual(editing.split(separator: "\n").filter { $0.hasPrefix("import ") }.map(String.init), ["import Foundation"])
        let controller = try String(contentsOf: root.appendingPathComponent("UI/Profiles/ProfilesController.swift"), encoding: .utf8)
        XCTAssertTrue(controller.contains("NSWorkspace"), "the app lists the running apps (never the engine)")
    }
}
