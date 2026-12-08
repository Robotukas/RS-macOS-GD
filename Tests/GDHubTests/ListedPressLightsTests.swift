import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// A fake of the page's side of the mirror's subscription: what it was asked, and the answers it gives (at once, or when the test says).
final class FakeInputMirror: InputMirrorSubscribing, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var waiting: [@Sendable (Bool) -> Void] = []
    var answerAtOnce: Bool? = true
    var calls: [String] { lock.lock(); defer { lock.unlock() }; return log }

    func subscribe(device: String, completion: @escaping @Sendable (Bool) -> Void) {
        lock.lock(); log.append("subscribe \(device)"); let now = answerAtOnce; if now == nil { waiting.append(completion) }; lock.unlock()
        if let now { completion(now) }
    }

    func unsubscribe(device: String) {
        lock.lock(); log.append("unsubscribe \(device)"); lock.unlock()
    }

    func answerPending(_ ok: Bool) {
        lock.lock(); let all = waiting; waiting = []; lock.unlock()
        for c in all { c(ok) }
    }
}

/// What the Omega's page does with the engine's mirror (docs/plans/omega-plan.md O3c): it asks for the input only while it is shown and the link is
/// up, lights what the mirror says is held by the Envision's own rules (`RemapLighting`), and lights nothing without the mirror.
@MainActor
final class ListedPressLightsTests: XCTestCase {
    private var dir: URL!
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-press-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func stores() -> ListedMappingStores {
        let files = DeviceFiles.device("omega").inFolder(dir)
        return ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                   profiles: ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files))
    }

    private func device(_ description: DeviceDescription? = nil) -> ListedDevice {
        ListedDevice(description: description ?? omega, layout: layout, mappingStores: stores())
    }

    /// Lets the main queue run what the subscription's answer queued.
    private func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }

    private func light(_ entries: [EngineInputEntry], mapping: ControlMapping = .default, alone: Bool = false) -> PressLighting {
        var live = EngineInputLive(); live.apply(entries)
        return PressLighting.make(live: live, shown: true, mapping: mapping, controls: layout.controls, alone: alone)
    }

    private func down(_ ids: String...) -> [EngineInputEntry] { ids.map { .edge($0, down: true, tNs: 1) } }

    // MARK: When it asks

    func testItAsksOnlyWhileThePageIsShownAndTheLinkIsUp() {
        let d = device(), m = FakeInputMirror()
        d.inputMirror = m
        d.setPageShown(true)
        XCTAssertEqual(m.calls, [], "the link is not up")
        d.setEngineLink(up: true)
        XCTAssertEqual(m.calls, ["subscribe omega"])
        settle()
        XCTAssertTrue(d.pressLights.isUp)
        d.setPageShown(false)
        XCTAssertEqual(m.calls, ["subscribe omega", "unsubscribe omega"])
        XCTAssertFalse(d.pressLights.isUp)
        d.setPageShown(true)
        XCTAssertEqual(m.calls.last, "subscribe omega")
    }

    func testALinkThatGoesAndComesBackAsksAgain() {
        let d = device(), m = FakeInputMirror()
        d.inputMirror = m
        d.setEngineLink(up: true); d.setPageShown(true); settle()
        d.receive(inputChanges: down("a"))
        XCTAssertFalse(d.pressLights.live.isNeutral)
        d.setEngineLink(up: false)
        XCTAssertTrue(d.pressLights.live.isNeutral, "what was held is forgotten with the link")
        XCTAssertFalse(d.pressLights.isUp)
        d.setEngineLink(up: true)
        XCTAssertEqual(m.calls.filter { $0 == "subscribe omega" }.count, 2, "the engine's subscription ended with the old connection")
    }

    func testAPageShownBeforeTheLinkIsUpSubscribesWhenItComes() {
        let d = device(), m = FakeInputMirror()
        d.inputMirror = m
        d.setPageShown(true)
        d.setEngineLink(up: true)
        XCTAssertEqual(m.calls, ["subscribe omega"])
    }

    func testARefusalOrALateAnswerLightsNothing() {
        let d = device(), m = FakeInputMirror()
        m.answerAtOnce = nil
        d.inputMirror = m
        d.setEngineLink(up: true); d.setPageShown(true)
        m.answerPending(false); settle()
        XCTAssertFalse(d.pressLights.isUp, "the engine said no")
        d.receive(inputChanges: down("a"))
        XCTAssertTrue(d.pressLights.live.isNeutral)
        // An answer that comes after the page went away is not the current one's.
        d.setPageShown(false); d.setPageShown(true)
        d.setPageShown(false)
        m.answerPending(true); settle()
        XCTAssertFalse(d.pressLights.isUp)
    }

    func testEventsAfterThePageWentAreIgnored() {
        let d = device(), m = FakeInputMirror()
        d.inputMirror = m
        d.setEngineLink(up: true); d.setPageShown(true); settle()
        d.setPageShown(false)
        d.receive(inputChanges: down("a"))
        XCTAssertTrue(d.pressLights.live.isNeutral)
    }

    func testWithoutALinkTheEnvisionStyleAppAsksNothing() {
        let d = device()
        d.setEngineLink(up: true); d.setPageShown(true)
        XCTAssertFalse(d.inputMirrorWanted)
        d.receive(inputChanges: down("a"))
        XCTAssertTrue(d.pressLights.live.isNeutral)
    }

    func testADeviceTheEngineDoesNotReadNeverSubscribes() {
        var other = omega
        other.engineRead = nil
        let d = ListedDevice(description: other, layout: layout)             // no Mapping mode (it needs engineRead): no files are touched
        let m = FakeInputMirror()
        d.inputMirror = m
        d.setEngineLink(up: true); d.setPageShown(true)
        XCTAssertEqual(m.calls, [])
    }

    func testTheLinkSourceWiresTheSubscriptionAndTheEventOfTheMirror() throws {
        // The page's onAppear/onDisappear and the app's routing of `inputChanges` and of the link's signals are what make the above happen for real.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/GDHub")
        let screen = try String(contentsOf: root.appendingPathComponent("UI/ListedDeviceScreen.swift"), encoding: .utf8)
        XCTAssertTrue(screen.contains(".onAppear { device.setPageShown(true) }") && screen.contains(".onDisappear { device.setPageShown(false) }"))
        let app = try String(contentsOf: root.appendingPathComponent("App.swift"), encoding: .utf8)
        XCTAssertTrue(app.contains("case .inputChanges(let device, let entries)") && app.contains("receive(inputChanges: entries)"))
        XCTAssertTrue(app.contains("setEngineLink(up: true)") && app.contains("setEngineLink(up: false)") && app.contains("EngineInputMirrorClient(link: link)"))
    }

    // MARK: What lights

    func testWhatTheMirrorSaysTurnsBackIntoTheFrameItCameFrom() {
        let map = InputMirrorMap()
        for id in map.digitals {
            var live = EngineInputLive(); live.apply(down(id))
            XCTAssertTrue(ControlMapping.default.isActive(id, live.frame()), "\(id) is active in the frame its entry makes")
        }
        var live = EngineInputLive(); live.apply(down("dpad_up", "dpad_right"))
        XCTAssertEqual(live.frame().hat, 1)
        live.apply([.edge("dpad_up", down: false, tNs: 2)])
        XCTAssertEqual(live.frame().hat, 2)
        live = EngineInputLive(); live.apply([.stick("left_stick", x: 12000, y: -9000, tNs: 1), .stick("right_stick", x: -4000, y: 2000, tNs: 1),
                                              .trigger("rt", down: nil, value: 300, tNs: 1)])
        let f = live.frame()
        XCTAssertEqual([f.x, f.y, f.z, f.rz], [12000, -9000, -4000, 2000]); XCTAssertEqual(f.rt, 300)
    }

    func testAPressedControlIsPressedAndReleaseClearsIt() {
        XCTAssertEqual(light(down("a")).levels, ["a": .pressed])
        XCTAssertEqual(light(down("g1")).levels, ["g1": .pressed], "G1 from a key-list edge")
        var live = EngineInputLive(); live.apply(down("a", "b")); live.apply([.edge("a", down: false, tNs: 2)])
        XCTAssertEqual(PressLighting.make(live: live, shown: true, mapping: .default, controls: layout.controls, alone: false).levels, ["b": .pressed])
        live.apply([.edge("b", down: false, tNs: 3)])
        XCTAssertTrue(PressLighting.make(live: live, shown: true, mapping: .default, controls: layout.controls, alone: false).levels.isEmpty)
    }

    func testARemappedControlLightsItselfAndWhatItSendsAsTheEnvisionsPageDoes() {
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "g1")
        XCTAssertEqual(light(down("g1"), mapping: m).levels, ["g1": .pressed, "y": .linked], "G1 set to Y lights G1 (pressed) and Y (linked)")
        XCTAssertEqual(light(down("y"), mapping: m).levels, ["y": .pressed, "g1": .linked], "and the other way round")
        // The same call the Envision's page makes.
        var live = EngineInputLive(); live.apply(down("g1"))
        XCTAssertEqual(light(down("g1"), mapping: m).levels,
                       RemapLighting.levels(frame: live.frame(), mapping: m, controls: layout.controls))
        XCTAssertEqual(light(down("g1"), mapping: m, alone: true).levels, ["g1": .pressed], "Developer mode draws no linked")
    }

    func testTriggersAndSticksAreDrawnAsTheEnvisionDrawsThem() {
        let p = light([.trigger("lt", down: nil, value: 512, tNs: 1), .stick("left_stick", x: 32767, y: 0, tNs: 1)])
        XCTAssertEqual(try XCTUnwrap(p.triggers["lt"]), 512.0 / 1023.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(p.sticks["left_stick"]).x, 1, accuracy: 0.001)
        XCTAssertEqual(p.levels["lt"], .pressed, "a trigger is pressed above 100 of 1023, as on the Envision's page")
        XCTAssertEqual(p.levels["left_stick"], .pressed, "a stick past half its travel")
        XCTAssertEqual(light([.trigger("lt", down: nil, value: 90, tNs: 1)]).levels["lt"], nil)
        XCTAssertEqual(light([.trigger("lt", down: nil, value: 90, tNs: 1)]).triggers["lt"] ?? 0, 90.0 / 1023.0, accuracy: 0.001)
    }

    func testWithoutTheMirrorNothingIsLitNotEvenARestingStick() {
        var live = EngineInputLive(); live.apply(down("a"))
        XCTAssertEqual(PressLighting.make(live: live, shown: false, mapping: .default, controls: layout.controls, alone: false), .none)
        XCTAssertTrue(light([]).sticks.keys.contains("left_stick"), "with it, a stick at rest has its dot in the middle, as on the Envision's page")
    }
}
