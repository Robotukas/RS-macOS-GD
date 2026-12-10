import XCTest
import SwiftUI
@testable import GDHub

/// O7i-2 of docs/plans/omega-plan.md: "Learn all (guided)" and "Re-learn a control…" of a listed controller's Developer menu. They ride on the per-control
/// learn (`ListedLearnTests`). Throw-away stores in a temporary folder; nothing touches the real data folder, and nothing is sent to a controller.
@MainActor
final class ListedLearnAllTests: XCTestCase {
    private var dir: URL!
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!
    private let f13 = 0x68, f14 = 0x69, f15 = 0x6A, f16 = 0x6B, f17 = 0x6C, f18 = 0x6D, f19 = 0x6E

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-learnall-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var files: DeviceFiles { DeviceFiles.device("omega").inFolder(dir) }
    private var groups: [[String]] { omega.learnableGroups }
    private var learnedStore: LearnedKeysStore { LearnedKeysStore(files: files, groups: groups) }
    private var library: ProfilesStore { ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")) }

    private func stores() -> ListedMappingStores {
        ListedMappingStores(files: files, mapping: MappingStore(files: files), profiles: library, state: .forDevice(files), learned: learnedStore)
    }

    /// A model with the given keys already learned (group index, usage); Mapping off, the mirror up. A short pause between steps.
    private func model(learned: [(Int, Int)] = []) -> ListedMappingModel {
        var keys = LearnedKeys()
        for (g, u) in learned { keys = keys.assigning(u, to: groups[g], in: groups) }
        if !learned.isEmpty { learnedStore.save(keys) }
        let m = ListedMappingModel(description: omega, layout: layout, stores: stores())
        m.setMirror(up: true)
        m.walkPause = 0.02
        return m
    }

    /// O7n: the paddles and side buttons, then G1-G5 (the owner, 2026-12-10: "G1-G5 to F19-F23 in hardware").
    private let order = ["paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right",
                         "g1", "g2", "g3", "g4", "g5"]
    private func press(_ usage: Int) -> [EngineInputEntry] { [.usage(usage, down: true, tNs: 1)] }
    private func wait(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// Runs the loop until `condition` holds (or 3 s pass).
    private func waitUntil(_ what: String = "", _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let end = Date().addingTimeInterval(3)
        while !condition(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)", file: file, line: line)
    }

    private func hint(_ m: ListedMappingModel) -> String? { ListedMappingHint.text(m) }

    // MARK: Learn all (guided)

    func testItWalksEveryLearnableGroupInTheDrawingsOrderWithItsHintAndEndsWithTheSummary() {
        XCTAssertEqual(groups.compactMap(\.first), order, "the description lists the groups in the drawing's order")
        let m = model()
        XCTAssertFalse(m.isRemapping)
        XCTAssertTrue(m.startLearnAll(), "Mapping is turned on by it")
        XCTAssertTrue(m.isRemapping)
        let usages = [f13, f14, f15, f16, f17, f18, f19, 0x6F, 0x70, 0x71, 0x72]       // F13...F23
        for (i, id) in order.enumerated() {
            XCTAssertEqual(m.walk?.current, id)
            XCTAssertEqual(m.learning, id)
            XCTAssertEqual(hint(m), "Learn \(i + 1) of 11 · \(layout.control(id: id)!.label) — press it once…")
            m.receive(input: press(usages[i]))
            XCTAssertNil(m.learning)
            XCTAssertEqual(hint(m), "Learned: \(layout.control(id: id)!.label) sends the key \(LearnedKeyNames.name(ofUsage: usages[i])).", "the result stays on show for a moment")
            XCTAssertEqual(m.walk?.index, i, "and the walk waits for the pause")
            if i < order.count - 1 { waitUntil("step \(i + 2)") { m.walk?.index == i + 1 } }
        }
        waitUntil("the end") { m.walk == nil }
        XCTAssertEqual(hint(m), "Learn all done: 11 learned, 0 skipped, 0 kept.")
        XCTAssertEqual(learnedStore.load().keys.count, 11)
        for (i, g) in groups.enumerated() { XCTAssertEqual(m.learned.usage(ofGroup: g), usages[i]) }
        XCTAssertTrue(m.isRemapping, "Mapping stays on")
    }

    func testItIsGreyedWhenItCannotStartAndDoesNotStartThen() {
        let m = model()
        m.setMirror(up: false)
        XCTAssertFalse(m.canStartLearnAll, "the mirror is down: nothing could arrive")
        XCTAssertFalse(m.startLearnAll())
        XCTAssertNil(m.walk)
        m.setMirror(up: true)
        XCTAssertTrue(m.canStartLearnAll)
        m.displayOnly = true
        XCTAssertFalse(m.canStartLearnAll, "a copy that does not own the engine")
        m.displayOnly = false
        m.developerChanged(on: true)
        XCTAssertFalse(m.canStartLearnAll, "Developer mode is open: Mapping cannot begin")
        m.developerChanged(on: false)
        XCTAssertTrue(m.startLearnAll())
        XCTAssertFalse(m.canStartLearnAll, "greyed while it walks")
        XCTAssertFalse(m.startLearnAll())
    }

    func testSkipGoesOnBackGoesBackAndCancelEndsWhatWasLearnedStays() {
        let m = model()
        m.startLearnAll()
        m.receive(input: press(f13))                           // paddle_outer_left learned
        waitUntil("step 2") { m.walk?.index == 1 }
        XCTAssertTrue(m.walk?.canGoBack ?? false)
        m.skipWalkStep()                                       // paddle_inner_left skipped, at once
        XCTAssertEqual(m.walk?.index, 2)
        XCTAssertEqual(m.learning, "paddle_inner_right")
        XCTAssertEqual(hint(m), "Learn 3 of 11 · Paddle inner right — press it once…")
        m.backWalkStep()
        XCTAssertEqual(m.walk?.index, 1, "Back: the previous control's turn again")
        XCTAssertEqual(m.learning, "paddle_inner_left")
        m.receive(input: press(f14))
        XCTAssertEqual(m.learned.usage(ofGroup: groups[1]), f14, "the control skipped a moment ago is learned this time")
        m.skipWalkStep()                                       // during the pause: the next starts without waiting it out
        XCTAssertEqual(m.walk?.index, 2)
        XCTAssertEqual(m.learning, "paddle_inner_right")
        m.endLearnAll()                                        // Cancel
        XCTAssertNil(m.walk)
        XCTAssertNil(m.learning)
        XCTAssertNil(m.learnHint, "the hint is cleared")
        XCTAssertEqual(m.learned.keys, ["paddle_outer_left": f13, "paddle_inner_left": f14], "what was learned stays")
        m.receive(input: press(f15))
        XCTAssertEqual(m.learned.keys.count, 2, "a key after Cancel is nobody's")
        XCTAssertTrue(m.isRemapping, "Mapping stays on")
    }

    func testBackIsNotThereOnTheFirstControl() {
        let m = model()
        m.startLearnAll()
        XCTAssertFalse(m.walk?.canGoBack ?? true)
        m.backWalkStep()
        XCTAssertEqual(m.walk?.index, 0)
        XCTAssertEqual(m.learning, "paddle_outer_left")
    }

    func testARefusedStepAndATimedOutStepAdvanceAndAreCounted() {
        let m = model()
        m.learnTimeout = 0.1
        m.startLearnAll()
        m.receive(input: [.edge("g1", down: true, tNs: 1)])                       // a G-key's own: refused
        XCTAssertEqual(hint(m), "It sent G1's key. Choose another key for it in SCUF's app.")
        waitUntil("step 2") { m.walk?.index == 1 }
        XCTAssertEqual(m.learning, "paddle_inner_left")
        waitUntil("the time out") { m.learning == nil }
        XCTAssertEqual(hint(m), "Nothing arrived in 10 s.")
        waitUntil("step 3") { m.walk?.index == 2 }
        m.receive(input: press(f13))
        // The last eight (three more paddles and side buttons, G1-G5): each skipped by the button.
        waitUntil("step 4") { m.walk?.index == 3 }
        for _ in 0..<8 { m.skipWalkStep() }
        XCTAssertNil(m.walk)
        XCTAssertEqual(hint(m), "Learn all done: 1 learned, 10 skipped, 0 kept.")
    }

    func testAGroupThatHasAKeyIsStillOfferedAndKeepsItWhenSkippedRefusedOrTimedOut() {
        let m = model(learned: [(0, f13), (3, f16)])
        m.learnTimeout = 0.08
        m.startLearnAll()
        XCTAssertEqual(m.learning, "paddle_outer_left", "offered although it has F13")
        m.skipWalkStep()                                                         // kept (F13 stays)
        XCTAssertEqual(m.learned.usage(ofGroup: groups[0]), f13)
        m.receive(input: press(f14))                                             // paddle_inner_left: learned
        waitUntil("step 3") { m.walk?.index == 2 }
        m.skipWalkStep()                                                         // inner right: no key, skipped
        XCTAssertEqual(m.learning, "paddle_outer_right")
        m.receive(input: press(f17))                                             // learning again replaces F16 with F17
        XCTAssertEqual(m.learned.usage(ofGroup: groups[3]), f17)
        waitUntil("step 5") { m.walk?.index == 4 }
        for _ in 0..<7 { m.skipWalkStep() }                                      // the last side buttons and G1-G5
        XCTAssertNil(m.walk)
        XCTAssertEqual(hint(m), "Learn all done: 2 learned, 8 skipped, 1 kept.")
    }

    func testLeavingMappingOrTheMirrorGoingEndsTheWalk() {
        var m = model()
        m.startLearnAll()
        m.endRemapping()
        XCTAssertNil(m.walk)
        XCTAssertNil(m.learning)
        XCTAssertNil(m.learnHint)
        m = model()
        m.startLearnAll()
        m.setMirror(up: false)
        XCTAssertNil(m.walk)
        XCTAssertNil(m.learning)
        wait(0.1)
        XCTAssertNil(m.walk, "and nothing starts later")
        m = model()
        m.startLearnAll()
        m.receive(input: press(f13))
        m.endRemapping()                                                          // during the pause
        wait(0.1)
        XCTAssertNil(m.walk)
        XCTAssertNil(m.learning, "the pause's timer did not start a control")
    }

    func testEscapeAndAPickOfTheMenuEndTheWalk() {
        let m = model()
        m.startLearnAll()
        m.escapeLearn()
        XCTAssertNil(m.walk)
        XCTAssertNil(m.learning)
        XCTAssertTrue(m.learnToolsShown == false)
        m.startLearnAll()
        m.learnKey(for: "sax_left")                                               // "Learn its key…" chosen on a control meanwhile
        XCTAssertNil(m.walk, "the walk gives way to the pick")
        XCTAssertEqual(m.learning, "sax_left")
        m.receive(input: press(f13))
        XCTAssertEqual(m.learned.keys, ["sax_left": f13])
        wait(0.1)
        XCTAssertNil(m.learning)
    }

    func testTheHintLineShowsTheWalksButtonsOnlyWhileItWalksAndEscapeIsThere() {
        let m = model()
        XCTAssertFalse(m.learnToolsShown)
        m.startLearnAll()
        XCTAssertTrue(m.learnToolsShown)
        XCTAssertTrue(m.isWalking)
        m.endLearnAll()
        XCTAssertFalse(m.learnToolsShown)
    }

    // MARK: Re-learn a control…

    func testReLearnTurnsMappingOnSaysWhatToClickAndStartsALearnOnAClick() {
        let m = model()
        XCTAssertTrue(m.canBeginRelearn)
        XCTAssertTrue(m.beginRelearn())
        XCTAssertTrue(m.isRemapping, "Mapping is turned on")
        XCTAssertTrue(m.isRelearning)
        XCTAssertEqual(hint(m), "Click a paddle, side button or G-key to learn its key again")
        XCTAssertFalse(m.clickOpensMenu, "a click is a learn now, not a menu")
        XCTAssertFalse(m.canBeginRelearn, "it is on")
        XCTAssertFalse(m.canStartLearnAll, "the two do not run together")
        m.relearnClick("sax_left")
        XCTAssertEqual(m.learning, "sax_left")
        XCTAssertEqual(hint(m), "Press Side button left once…")
        m.receive(input: press(f13))
        XCTAssertEqual(hint(m), "Learned: Side button left sends the key F13.")
        XCTAssertTrue(m.isRelearning, "the mode stays for the next click")
        m.relearnClick("paddle_inner_left")
        XCTAssertEqual(m.learning, "paddle_inner_left")
    }

    func testAClickOnAnotherControlSaysItHasNothingToLearn() {
        let m = model()
        m.beginRelearn()
        m.relearnClick("a")
        XCTAssertNil(m.learning)
        XCTAssertEqual(hint(m), "✕ has no key to learn. Click a paddle, side button or G-key.")
        m.relearnClick("profile")
        XCTAssertEqual(hint(m), "Profile has no key to learn. Click a paddle, side button or G-key.")
        m.relearnClick("g1")                                                      // O7n: a G-key can learn its key now
        XCTAssertEqual(m.learning, "g1")
        XCTAssertEqual(hint(m), "Press G1 once…")
        m.relearnClick("sax_right")
        m.relearnClick("lb")                                                      // while a wait runs: it ends and says so
        XCTAssertNil(m.learning)
        XCTAssertEqual(hint(m), "\(layout.control(id: "lb")!.label) has no key to learn. Click a paddle, side button or G-key.")
        XCTAssertTrue(m.isRelearning)
    }

    func testEscapeTheItemAgainDoneAndLeavingMappingEndReLearn() {
        let m = model()
        m.beginRelearn()
        m.relearnClick("sax_left")
        m.escapeLearn()                                                           // Escape
        XCTAssertFalse(m.isRelearning)
        XCTAssertNil(m.learning, "the wait it started ended with it")
        XCTAssertEqual(hint(m), RemapHint.mappingOn)
        XCTAssertTrue(m.clickOpensMenu, "a click opens the menu again")
        m.beginRelearn()
        m.endRelearn()                                                            // the item again, or Done
        XCTAssertFalse(m.isRelearning)
        m.beginRelearn()
        m.endRemapping()
        XCTAssertFalse(m.isRelearning)
        m.beginRelearn()
        m.endRemapping()
        m.setMirror(up: false)
        XCTAssertFalse(m.beginRelearn(), "no mirror: nothing to learn from")
        m.setMirror(up: true)
        m.beginRelearn()
        m.setMirror(up: false)
        XCTAssertFalse(m.isRelearning, "the mirror going ends it")
    }

    func testAClickOnTheDrawingGoesToReLearnNotToTheMenu() {
        let m = model()
        m.beginRelearn()
        let presenter = RemapMenuPresenter()
        let drawing = ListedMappingDrawing(model: m, presenter: presenter, mapping: m.mapping, isMapping: m.isRemapping, selected: nil)
        drawing.click(layout.control(id: "paddle_inner_right")!, side: .front, at: .zero)
        XCTAssertEqual(m.learning, "paddle_inner_right")
        XCTAssertFalse(presenter.pending, "no menu was asked for")
        drawing.click(layout.control(id: "a")!, side: .front, at: .zero)
        XCTAssertNil(m.learning)
        XCTAssertFalse(presenter.pending)
        m.endRelearn()
        drawing.click(layout.control(id: "a")!, side: .front, at: .zero)
        XCTAssertTrue(presenter.pending, "with Re-learn off a click opens the menu as before")
    }

    func testTheWordsNameTheControlsFromTheDescriptionAndSayAGenericThingWithoutThem() {
        XCTAssertEqual(KeyLearning.relearnText(omega), "Click a paddle, side button or G-key to learn its key again")
        var plain = omega
        plain.learnableWords = nil
        XCTAssertEqual(KeyLearning.relearnText(plain), "Click a control that has a key to learn to learn its key again")
        XCTAssertEqual(KeyLearning.nothingToLearnText("A", description: plain), "A has no key to learn. Click a control that has a key to learn.")
    }

    func testGDHubDeveloperUntickedEndsBothAndMappingStays() {
        let m = model()
        m.startLearnAll()
        m.endLearnTools()
        XCTAssertNil(m.walk)
        XCTAssertTrue(m.isRemapping)
        m.beginRelearn()
        m.endLearnTools()
        XCTAssertFalse(m.isRelearning)
        XCTAssertTrue(m.isRemapping)
    }
}
