import XCTest
import Combine
@testable import GDHub

/// O7h of docs/plans/omega-plan.md: the on-screen strip of a held TrackPad Shifter works with GDHub's window closed or the app quit, because a helper process
/// (`GDHub --strip`, its own LaunchAgent) draws it from the engine's zones-only feed. These tests are its model (behind `ZoneStripPresenting`: no window is
/// opened), who owns the strip (the app in in-app mode, the helper in engine mode, never two), the agent's plist and the app's own handling of the agent.
@MainActor
final class ZoneStripHelperTests: XCTestCase {
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!
    private let q = KeyChord.key(20)!, e = KeyChord.key(8)!
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-helper-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private final class Presenter: ZoneStripPresenting {
        var log: [String] = []
        var shown: ZoneStripState?
        func show(_ state: ZoneStripState) { shown = state; log.append("show \(state.cellCount)") }
        func hide() { shown = nil; log.append("hide") }
    }

    private final class Subscriber: ZoneSubscribing, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [String] = []
        var answer = true
        var calls: [String] { lock.lock(); defer { lock.unlock() }; return _calls }
        func subscribeZones(device: String, completion: @escaping @Sendable (Bool) -> Void) {
            lock.lock(); _calls.append("subscribe \(device)"); lock.unlock()
            completion(answer)
        }
        func unsubscribeZones(device: String) { lock.lock(); _calls.append("unsubscribe \(device)"); lock.unlock() }
    }

    private func sixZones(show: Bool = true) -> TrackpadZoneSet {
        var z = TrackpadZoneRules.preset(zones: 6)!
        let picks: [ControlOutput] = [.key(q), .key(e), .pad(.a), .mouse(.left), .wheel(.up), .nothing]
        for (i, p) in picks.enumerated() { z[i].pick = p }
        return TrackpadZoneSet(zones: z, showOnScreen: show)
    }

    private func engaged(_ set: TrackpadZoneSet?, label: String? = "Side button left", shifter: String = "y", t: UInt64 = 1) -> EngineInputEntry {
        .engaged(shifter, set: set.map(EngineZoneSet.init), label: label, tNs: t)
    }

    private func make() -> (ZoneStripHelper, Presenter, Subscriber) {
        let p = Presenter(), s = Subscriber()
        return (ZoneStripHelper(devices: ZoneStripHelper.devices(), subscriber: s, presenter: p), p, s)
    }

    // MARK: The helper's model

    func testTheHelperFollowsTheTrackPadShiftersControllersOnly() {
        XCTAssertEqual(ZoneStripHelper.devices().map(\.id), ["omega"], "a controller with TrackPad Shifters that the engine reads")
        XCTAssertTrue(ZoneStripHelper.devices().allSatisfy { $0.hasTrackpadShifters })
    }

    func testEngagedShowsTheSetsCellsZoneDownAndUpLightAndNoneHides() throws {
        let (h, p, _) = make()
        h.receive(.inputChanges(device: "omega", entries: [engaged(sixZones())]))
        XCTAssertTrue(h.feed.isShown)
        XCTAssertEqual(p.log, ["show 6"])
        let state = try XCTUnwrap(p.shown)
        XCTAssertEqual(state.shifter, "Side button left", "the label the engine sent")
        XCTAssertEqual(state.rows.map { $0.map(\.label) }, [["Q", "E", omega.padButtonNames.short(.a)], ["Left click", "Wheel up", "⊘"]],
                       "the picks drawn with the bundled names of the pad it drives, and the files' own symbols")
        XCTAssertEqual(state.rows.flatMap { $0 }.filter(\.pressed).count, 0)
        h.receive(.inputChanges(device: "omega", entries: [.zone("y", 2, down: true, tNs: 2)]))
        XCTAssertEqual(p.shown?.rows[0][1].pressed, true, "zone 2 (1-based on the wire) is the second cell")
        h.receive(.inputChanges(device: "omega", entries: [.zone("y", 5, down: true, tNs: 3)]))
        XCTAssertEqual(p.shown?.rows.flatMap { $0 }.filter(\.pressed).count, 2)
        h.receive(.inputChanges(device: "omega", entries: [.zone("y", 2, down: false, tNs: 4)]))
        XCTAssertEqual(p.shown?.rows[0][1].pressed, false)
        XCTAssertEqual(p.shown?.rows[1][1].pressed, true)
        h.receive(.inputChanges(device: "omega", entries: [.zone("", 0, down: false, tNs: 5)]))
        XCTAssertFalse(h.feed.isShown)
        XCTAssertEqual(p.log.last, "hide")
    }

    func testNothingIsShownWhenTheStripIsOffTheShifterHasNoZonesOrAnOlderEngineSentNoSet() {
        let (h, p, _) = make()
        h.receive(.inputChanges(device: "omega", entries: [engaged(sixZones(show: false))]))
        XCTAssertEqual(p.log, [], "Show zones on screen is off")
        h.receive(.inputChanges(device: "omega", entries: [.zone("y", 1, down: true, tNs: 2)]))
        XCTAssertEqual(p.log, [])
        h.receive(.inputChanges(device: "omega", entries: [.zone("", 0, down: false, tNs: 3)]))
        h.receive(.inputChanges(device: "omega", entries: [engaged(TrackpadZoneSet())]))
        XCTAssertEqual(p.log, [], "no zone, nothing to show")
        h.receive(.inputChanges(device: "omega", entries: [.zone("", 0, down: false, tNs: 4)]))
        h.receive(.inputChanges(device: "omega", entries: [.zone("y", 0, down: true, tNs: 5)]))
        XCTAssertEqual(p.log, [], "an entry with no set (an older engine) has nothing to draw")
        h.receive(.inputChanges(device: "someone-else", entries: [engaged(sixZones())]))
        XCTAssertEqual(p.log, [], "a controller the strip does not follow")
        h.receive(.profileSlot(slot: 1, tNs: 1))
        XCTAssertEqual(p.log, [])
    }

    func testAFreshEngagedWithANewSetReplacesTheStripAndTurningTheStripOffHidesIt() {
        let (h, p, _) = make()
        h.receive(.inputChanges(device: "omega", entries: [engaged(sixZones())]))
        h.receive(.inputChanges(device: "omega", entries: [.zone("y", 1, down: true, tNs: 2)]))
        // A profile switch while held: the zone is let go, then the shifter says its new zones.
        let two = TrackpadZoneSet(zones: [TrackpadZone(x: 0, y: 0, w: 0.5, h: 1, pick: .key(q)), TrackpadZone(x: 0.5, y: 0, w: 0.5, h: 1, pick: .key(e))])
        h.receive(.inputChanges(device: "omega", entries: [.zone("y", 1, down: false, tNs: 3), engaged(two, t: 3)]))
        XCTAssertEqual(p.shown?.cellCount, 2)
        XCTAssertEqual(p.shown?.rows.flatMap { $0 }.filter(\.pressed).count, 0)
        // The owner turns "Show zones on screen" off while it is held.
        var off = two
        off.showOnScreen = false
        h.receive(.inputChanges(device: "omega", entries: [engaged(off, t: 4)]))
        XCTAssertFalse(h.feed.isShown)
        XCTAssertEqual(p.log.last, "hide")
    }

    func testTheLinkGoingDownHidesTheStripAndComingBackAsksAgainAndTheSnapshotShowsItAgain() {
        let (h, p, s) = make()
        h.linkConnected()
        XCTAssertEqual(s.calls, ["subscribe omega"], "asked once the link is up, for the zones alone")
        h.receive(.inputChanges(device: "omega", entries: [engaged(sixZones()), .zone("y", 3, down: true, tNs: 2)]))
        XCTAssertTrue(h.feed.isShown)
        h.linkLost()
        XCTAssertFalse(h.feed.isShown, "the engine is gone: nothing is held as far as the strip knows")
        XCTAssertEqual(p.log.last, "hide")
        h.linkConnected()
        XCTAssertEqual(s.calls, ["subscribe omega", "subscribe omega"], "its subscription ended with the old connection")
        XCTAssertFalse(h.feed.isShown, "nothing until the engine says")
        // The snapshot of what is held now: the shifter with its zones and the zone pressed.
        h.receive(.inputChanges(device: "omega", entries: [engaged(sixZones(), t: 9), .zone("y", 3, down: true, tNs: 9)]))
        XCTAssertTrue(h.feed.isShown)
        XCTAssertEqual(p.shown?.rows[0][2].pressed, true)
        // An engine that does not take it (an older one) leaves the strip as it is: nothing.
        s.answer = false
        h.linkConnected()
        XCTAssertEqual(s.calls.count, 3)
    }

    func testTheHelperAsksForNothingButTheZonesAndNeverTheFullMirror() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/UI/Zones/ZoneStripHelper.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        for forbidden in ["subscribeInput", ".subscribe(device", "leaseBegin", "setEditing", "setDeveloperRun", "selectProfile", "controllerOp", "padTrial",
                          "releaseInterface", "setTestProfiles", "makeKeyAndOrderFront", ".activate(", "NSWindow(", "Timer.", "scheduledTimer", "DispatchSource"] {
            XCTAssertFalse(code.contains(forbidden), "the helper must not use \(forbidden)")
        }
        XCTAssertTrue(code.contains("setActivationPolicy(.accessory)"), "no Dock icon, no menu bar, never active")
        XCTAssertTrue(code.contains("subscribeZones"))
    }

    // MARK: The process

    func testTheExecutableStartsTheHelperOnTheStripFlagBesideTheEngine() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Entry.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains(#"contains("--engine")"#) && text.contains(#"contains("--strip")"#) && text.contains("StripMain.run()"))
        XCTAssertLessThan(try XCTUnwrap(text.range(of: "--engine")).lowerBound, try XCTUnwrap(text.range(of: "--strip")).lowerBound)
        // The helper never owns an ordinary (layer 0) window: the engine's front-app watcher would take it for GDHub in front and hold every key back.
        let panel = ZoneStripPanel().makePanelForTesting()
        XCTAssertGreaterThan(panel.level.rawValue, NSWindow.Level.normal.rawValue)
        XCTAssertEqual(panel.level, .statusBar)
        XCTAssertFalse(panel.canBecomeKey); XCTAssertFalse(panel.canBecomeMain); XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
    }

    func testTheEngineIsStillFreeOfAppKitAndKnowsNothingOfTheHelper() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Engine")
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 20)
        for f in files {
            let text = try String(contentsOf: f, encoding: .utf8)
            for word in ["import AppKit", "import SwiftUI", "NSApplication", "ZoneStripPanel", "ZoneStripHelper", "ZoneStripFeed"] {
                XCTAssertFalse(text.contains(word), "\(f.lastPathComponent) mentions \(word)")
            }
        }
    }

    // MARK: One owner of the strip

    private func listedDevice(_ folder: String = "d") throws -> ListedDevice {
        let sub = dir.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let f = DeviceFiles.device("omega").inFolder(sub)
        let own = ListedMappingStores(files: f, mapping: MappingStore(files: f), profiles: ProfilesStore(url: sub.appendingPathComponent("envision-pro-profiles.json")),
                                      state: .forDevice(f))
        return ListedDevice(description: omega, layout: layout, mappingStores: own)
    }

    func testTheAppMakesNoStripInEngineModeAndOneForEachControllerInInAppMode() throws {
        let d = try listedDevice()
        var made = 0
        let presenter: () -> ZoneStripPresenting = { made += 1; return Presenter() }
        XCTAssertTrue(AppModel.makeZoneStrips(mode: .engine, listed: [d], presenter: presenter).isEmpty, "the helper draws it, whether the app is open or not")
        XCTAssertTrue(AppModel.makeZoneStrips(mode: .displayOnly, listed: [d], presenter: presenter).isEmpty, "another copy's engine and helper")
        XCTAssertEqual(made, 0, "not even a presenter")
        let strips = AppModel.makeZoneStrips(mode: .inApp, listed: [d], presenter: presenter)
        XCTAssertEqual(strips.count, 1)
        XCTAssertEqual(made, 1)
        // A controller without TrackPad Shifters has none.
        let plain = ListedDevice(description: DeviceRegistry.all.first { !$0.hasTrackpadShifters }!, layout: nil)
        XCTAssertTrue(AppModel.makeZoneStrips(mode: .inApp, listed: [plain], presenter: presenter).isEmpty)
    }

    final class MirrorLog: InputMirrorSubscribing, @unchecked Sendable {
        var calls: [String] = []
        func subscribe(device: String, completion: @escaping @Sendable (Bool) -> Void) { calls.append("subscribe \(device)"); completion(true) }
        func unsubscribe(device: String) { calls.append("unsubscribe \(device)") }
    }

    func testInEngineModeTheAppAsksTheEngineForNothingForTheStripWithItsWindowClosed() throws {
        let d = try listedDevice("engine")
        let mirror = MirrorLog()
        d.appShowsStrip = false                                       // what the app does in engine mode
        d.inputMirror = mirror
        d.setEngineLink(up: true)
        let m = try XCTUnwrap(d.mapping)
        m.setOutput(.trackpadShifter, for: "y")
        m.saveZones(sixZones(), of: "y")
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        XCTAssertTrue(d.isStripWanted, "the profile has a strip to show")
        XCTAssertEqual(mirror.calls, [], "the helper has it: the full mirror (frames) is not turned on for a closed window")
        d.setPageShown(true)
        XCTAssertEqual(mirror.calls, ["subscribe omega"], "the page still asks for its own")
        d.setPageShown(false)
        XCTAssertEqual(mirror.calls, ["subscribe omega", "unsubscribe omega"])
        // In-app mode the app keeps the want, as before.
        let own = try listedDevice("inapp")
        let ownMirror = MirrorLog()
        own.inputMirror = ownMirror
        own.setEngineLink(up: true)
        let om = try XCTUnwrap(own.mapping)
        om.setOutput(.trackpadShifter, for: "y")
        om.saveZones(sixZones(), of: "y")
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        XCTAssertEqual(ownMirror.calls, ["subscribe omega"])
    }

    // MARK: The plist

    private var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    func testTheStripPlistLintsAndHasTheLabelArgumentsAndKeysAndNeverMachServices() throws {
        let url = repo.appendingPathComponent("Xcode/Engine/com.rsugd.gdhub.strip.plist")
        let data = try Data(contentsOf: url)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
        p.arguments = ["-lint", url.path]
        p.standardOutput = Pipe()
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "plutil -lint")
        let d = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(d["Label"] as? String, "com.rsugd.gdhub.strip")
        XCTAssertEqual(d["Label"] as? String, GDHubID.stripLabel)
        XCTAssertEqual(d["ProgramArguments"] as? [String], ["/Applications/GDHub.app/Contents/Helpers/GDHub Strip", "--strip"])
        XCTAssertEqual(d["ProgramArguments"] as? [String], [GDHubID.stripExecutablePath, "--strip"])
        XCTAssertNotEqual((d["ProgramArguments"] as? [String])?.first, GDHubID.appExecutablePath,
                          "never the app's own executable file: LaunchServices would hand the double-click on GDHub.app to the windowless helper")
        XCTAssertFalse(try XCTUnwrap(String(data: data, encoding: .utf8)).contains("Contents/MacOS"))
        XCTAssertEqual(d["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(d["KeepAlive"] as? Bool, true)
        XCTAssertEqual(d["ThrottleInterval"] as? Int, 5)
        XCTAssertEqual(d["LimitLoadToSessionType"] as? String, "Aqua")
        XCTAssertEqual(d["ProcessType"] as? String, "Interactive")
        XCTAssertEqual(d["AssociatedBundleIdentifiers"] as? [String], [GDHubID.appBundleID])
        XCTAssertNil(d["MachServices"], "a client of the engine: it serves nothing")
        // The engine's own plist is untouched by it.
        let engine = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: repo.appendingPathComponent("Xcode/Engine/com.interlinked.gdhub.engine.plist")), format: nil) as? [String: Any])
        XCTAssertEqual(engine["AssociatedBundleIdentifiers"] as? [String], d["AssociatedBundleIdentifiers"] as? [String])
        XCTAssertNotNil(engine["MachServices"])
    }

    func testTheBuildCarriesTheStripPlistAsAnAppResourceAndTheDriverBlockIsUntouched() throws {
        let yml = try String(contentsOf: repo.appendingPathComponent("project.yml"), encoding: .utf8)
        let app = try XCTUnwrap(yml.components(separatedBy: "  GDHubVirtualHID:").first)
        XCTAssertTrue(app.contains("path: Xcode/Engine/com.rsugd.gdhub.strip.plist\n        buildPhase: resources"), "in the app target, as the engine's is")
        let driver = try XCTUnwrap(yml.components(separatedBy: "  GDHubVirtualHID:").last)
        XCTAssertFalse(driver.contains("strip"), "nothing in the driver's block")
        XCTAssertFalse(driver.contains("rsugd"))
    }

    func testTheHelperIsASignedCopyMadeByAPostBuildPhaseOfTheAppTargetOnly() throws {
        let yml = try String(contentsOf: repo.appendingPathComponent("project.yml"), encoding: .utf8)
        let split = try XCTUnwrap(yml.range(of: "\n  GDHubVirtualHID:\n"))
        let app = String(yml[..<split.lowerBound]), driver = String(yml[split.upperBound...])
        XCTAssertTrue(app.contains("postBuildScripts:") && app.contains("name: Strip helper copy"), "a phase of the app target")
        for needle in ["Contents/Helpers", "GDHub Strip", "cp \"$SRC\" \"$DST\"", "--options runtime", "--identifier \"$PRODUCT_BUNDLE_IDENTIFIER\"",
                       "$EXPANDED_CODE_SIGN_IDENTITY", "ENABLE_DEBUG_DYLIB: NO"] {
            XCTAssertTrue(app.contains(needle), needle)
        }
        XCTAssertFalse(app.contains("--entitlements"), "no entitlements for the helper")
        XCTAssertFalse(app.contains("ln -"), "a copy, never a link")
        XCTAssertFalse(driver.contains("postBuildScripts") || driver.contains("Helpers") || driver.contains("codesign"), "nothing in the driver's block")
        let shim = try String(contentsOf: repo.appendingPathComponent("Xcode/App/BundleModule+Xcode.swift"), encoding: .utf8)
        XCTAssertTrue(shim.contains("Helpers"), "resources of the app, found from the helper's copy")
    }

    // MARK: The scripts

    private func script(_ name: String) throws -> String { try String(contentsOf: repo.appendingPathComponent("scripts/\(name)"), encoding: .utf8) }

    func testTheBuildBootsTheStripOutBeforeTheBundleIsReplacedAndBringsItBackWhereTheEngineAgentIs() throws {
        let b = try script("build-xcode.sh")
        let out = try XCTUnwrap(b.range(of: "scripts/strip-agent.sh bootout_wait")).lowerBound
        let kill = try XCTUnwrap(b.range(of: "pkill -x GDHub 2>/dev/null")).lowerBound
        let replace = try XCTUnwrap(b.range(of: "rm -rf /Applications/GDHub.app")).lowerBound
        let engineOut = try XCTUnwrap(b.range(of: "scripts/engine-agent.sh bootout_wait")).lowerBound
        XCTAssertLessThan(out, kill, "pkill -x GDHub alone is not enough: KeepAlive would relaunch it")
        XCTAssertLessThan(out, replace)
        XCTAssertLessThan(out, engineOut)
        let install = try XCTUnwrap(b.range(of: "scripts/engine-agent.sh install")).lowerBound
        XCTAssertGreaterThan(install, replace, "after the new bundle is in place")
        XCTAssertTrue(b.contains("com.rsugd.gdhub.strip.plist") && b.contains("plutil -lint \"$STRIP_PLIST\""), "--check lints the plist like the engine's")
        XCTAssertTrue(b.contains("MachServices"))
        // verify_build (so --check too): the copy exists, same identifier and team as the main executable, the whole app verifies, and it is a file of its own.
        let verify = try XCTUnwrap(b.range(of: "verify_build() {")).lowerBound
        for needle in ["strip helper copy missing", "$(sigfield \"$HELPER\" Identifier) == $(sigfield \"$MAINEXE\" Identifier)",
                       "$(sigfield \"$HELPER\" TeamIdentifier) == $(sigfield \"$MAINEXE\" TeamIdentifier)",
                       "codesign --verify --strict --deep \"$APP\"", "stat -f %i \"$HELPER\"", "stat -f %i \"$MAINEXE\"", "! -L $HELPER",
                       "Contents/Helpers/GDHub Strip"] {
            let r = try XCTUnwrap(b.range(of: needle), needle)
            XCTAssertGreaterThan(r.lowerBound, verify, "\(needle) is in verify_build")
        }
        XCTAssertTrue(b.contains("pkill -x \"GDHub Strip\""), "the helper's process is no longer named GDHub")
    }

    func testTheAgentScriptsInstallAndRemoveTheStripWithTheEngine() throws {
        let e = try script("engine-agent.sh")
        let install = try XCTUnwrap(e.range(of: "$STRIP install"))
        XCTAssertGreaterThan(install.lowerBound, try XCTUnwrap(e.range(of: "bootstrap_retry || exit 1")).lowerBound, "after the engine, which it is a client of")
        let uninstall = try XCTUnwrap(e.range(of: "$STRIP uninstall"))
        XCTAssertLessThan(uninstall.lowerBound, try XCTUnwrap(e.range(of: "bootout_wait; rc=$?")).lowerBound, "before the engine goes")
        let s = try script("strip-agent.sh")
        for verb in ["install)", "uninstall)", "restart)", "status)", "bootout_wait)", "bootstrap_retry)"] { XCTAssertTrue(s.contains(verb), verb) }
        XCTAssertTrue(s.contains("com.rsugd.gdhub.strip") && s.contains("ROLLBACK"))
        for name in ["strip-agent.sh", "engine-agent.sh", "build-xcode.sh"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-n", repo.appendingPathComponent("scripts/\(name)").path]
            try p.run(); p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, "zsh -n \(name)")
        }
    }

    // MARK: The app's own handling of the agent

    private var scratch: URL { dir }

    func testTheAppsAgentInstallsAndLoadsTheStripWithTheEngine() throws {
        let engine = scratch.appendingPathComponent("com.interlinked.gdhub.engine.plist")
        FileManager.default.createFile(atPath: engine.path, contents: Data("x".utf8))
        let bundled = scratch.appendingPathComponent("bundled.plist")
        FileManager.default.createFile(atPath: bundled.path, contents: Data("strip".utf8))
        var copied: [(URL, URL)] = []
        let shell = RecordingShell(copied: { copied.append(($0, $1)) })
        let agent = EngineAgent(shell: shell, installedPlistURL: engine, stripBundledPlistURL: bundled)
        XCTAssertEqual(agent.stripInstalledPlistURL.lastPathComponent, "com.rsugd.gdhub.strip.plist")
        XCTAssertEqual(agent.stripInstalledPlistURL.deletingLastPathComponent(), engine.deletingLastPathComponent(), "beside the engine's")
        shell.respond = { args in
            if args.first == "print" { return args[1].hasSuffix("com.interlinked.gdhub.engine") ? (0, LaunchctlSamples.running) : (113, "") }
            return (0, "")
        }
        agent.ensureLoaded()
        XCTAssertEqual(copied.count, 1, "the app's own plist is put beside the engine's")
        XCTAssertEqual(copied.first?.0, bundled)
        XCTAssertEqual(copied.first?.1, agent.stripInstalledPlistURL)
        XCTAssertEqual(shell.log.filter { $0.first == "bootstrap" }.map { $0.last ?? "" }, [agent.stripInstalledPlistURL.path], "and its job is bootstrapped; the engine's, running, is left alone")
        XCTAssertEqual(shell.log.filter { $0.first == "kickstart" || $0.first == "bootout" }.count, 0)
        // Loaded and the same plist: nothing more is done.
        shell.log = []; copied = []
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        agent.ensureLoaded()
        XCTAssertEqual(copied.count, 0, "the same file is not copied again")
        XCTAssertEqual(shell.log.filter { $0.first != "print" }.count, 0)
    }

    func testRemovingTheEngineAgentBootsTheStripOutFirstAndRemovesItsPlist() {
        let shell = FakeShell()
        let engine = scratch.appendingPathComponent("com.interlinked.gdhub.engine.plist")
        var booted = Set<String>()
        shell.respond = { args in
            if args.first == "bootout" { booted.insert(args[1]); return (0, "") }
            if args.first == "print" { return booted.contains(args[1]) ? (113, "") : (0, "") }
            return (0, "")
        }
        let agent = EngineAgent(shell: shell, installedPlistURL: engine, stripBundledPlistURL: nil)
        XCTAssertTrue(agent.uninstallAgent())
        let bootouts = shell.log.filter { $0.first == "bootout" }.map { $0[1] }
        XCTAssertEqual(bootouts, ["gui/\(getuid())/com.rsugd.gdhub.strip", "gui/\(getuid())/com.interlinked.gdhub.engine"], "the helper first")
        XCTAssertEqual(shell.removed, [agent.stripInstalledPlistURL, engine])
    }

    func testTheStripAgentIsLeftAloneWithoutItsPlistAndWhileADriverUpdateIsInFlight() {
        let shell = FakeShell()
        let engine = scratch.appendingPathComponent("com.interlinked.gdhub.engine.plist")
        FileManager.default.createFile(atPath: engine.path, contents: Data("x".utf8))
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        let agent = EngineAgent(shell: shell, installedPlistURL: engine, stripBundledPlistURL: nil)
        agent.ensureLoaded()
        XCTAssertEqual(shell.count("bootstrap"), 0, "no plist of its own: nothing to load")
        agent.updateInFlight = true
        shell.log = []
        agent.ensureLoaded()
        XCTAssertTrue(shell.log.isEmpty)
    }

    /// A shell that records what is installed.
    private final class RecordingShell: AgentShell {
        var log: [[String]] = []
        var respond: ([String]) -> (rc: Int32, out: String) = { _ in (113, "") }
        let copied: (URL, URL) -> Void
        init(copied: @escaping (URL, URL) -> Void) { self.copied = copied }
        func launchctl(_ args: [String]) -> (rc: Int32, out: String) { log.append(args); return respond(args) }
        func killEngine() {}
        func engineProcessExists() -> Bool { false }
        func sleep(_ seconds: Double) {}
        func remove(_ url: URL) {}
        func install(_ source: URL, to destination: URL) -> Bool {
            copied(source, destination)
            return (try? Data(contentsOf: source).write(to: destination)) != nil
        }
    }
}
