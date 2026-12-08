import XCTest
@testable import GDHub

/// Mapping mode on the device: mode transitions through `ModeGate`, saving remaps through the store, and the one click
/// dispatch the views use (no click starts a learn any more).
@MainActor
final class RemapModeTests: XCTestCase {
    private var dir: URL!
    private var store: MappingStore!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-remapmode-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// A device with the built-in layout (needed to start a learn). Never enters Edit layout: that writes the user's files.
    private func device(displayOnly: Bool = false) throws -> EnvisionProDevice {
        let d = EnvisionProDevice(layout: try XCTUnwrap(ControlLayout.loadFromBundle()), store: store)
        d.displayOnly = displayOnly
        return d
    }

    // MARK: Modes

    func testMappingBeginsAndEnds() throws {
        let d = try device()
        XCTAssertFalse(d.isRemapping)
        XCTAssertTrue(d.beginRemapping())
        XCTAssertTrue(d.isRemapping)
        XCTAssertTrue(d.modeGate.remapping)
        XCTAssertFalse(d.beginRemapping(), "already on")
        d.endRemapping()
        XCTAssertFalse(d.isRemapping)
        XCTAssertFalse(d.modeGate.remapping)
    }

    func testMappingIsRefusedWhileEditingAndEditLayoutWhileMapping() {
        let d = EnvisionProDevice(layout: nil, store: store)     // no layout: editing writes no files
        d.beginEditingLayout()
        XCTAssertTrue(d.editor.isEditing)
        XCTAssertFalse(d.beginRemapping())
        XCTAssertFalse(d.isRemapping)
        d.editor.isEditing = false
        XCTAssertTrue(d.beginRemapping())
        d.beginEditingLayout()
        XCTAssertFalse(d.editor.isEditing, "Edit layout is refused while Mapping is on")
        d.endRemapping()
        d.beginEditingLayout()
        XCTAssertTrue(d.editor.isEditing)
    }

    // MARK: Re-learn a control… (Developer menu)

    func testReLearnBeginsEndsAndSwitchesMappingOff() throws {
        let d = try device()
        XCTAssertTrue(d.beginRemapping())
        XCTAssertTrue(d.beginRelearn())
        XCTAssertTrue(d.isRelearning)
        XCTAssertFalse(d.isRemapping, "beginning Re-learn ends Mapping")
        XCTAssertTrue(d.modeGate.relearning)
        XCTAssertTrue(d.modeGate.editingLevel, "the engine switches no profile while it is on")
        XCTAssertFalse(d.beginRelearn(), "already on")
        XCTAssertFalse(d.beginRemapping(), "no other mode meanwhile")
        XCTAssertFalse(d.modeGate.canBeginDeveloper)
        XCTAssertFalse(d.modeGate.canBeginEditing)
        d.endRelearn()
        XCTAssertFalse(d.isRelearning)
        XCTAssertFalse(d.modeGate.editingLevel)
        XCTAssertTrue(d.beginRemapping())
    }

    func testAClickInReLearnStartsThatControlsSingleLearn() throws {
        let d = try device()
        XCTAssertTrue(d.beginRelearn())
        var menuOpened = false
        let action = d.handleClick(on: .label, controlID: "g1") { menuOpened = true }
        XCTAssertEqual(action, .startLearn)
        XCTAssertFalse(menuOpened)
        XCTAssertEqual(d.relearnTarget, "g1")
        XCTAssertEqual(d.learn?.currentControl?.id, "g1")
        XCTAssertEqual(d.modeGate.learning, .single)
        // A second click while that learn runs starts nothing.
        XCTAssertEqual(d.handleClick(on: .hotspot, controlID: "g2") {}, .none)
        XCTAssertEqual(d.learn?.currentControl?.id, "g1")
        // Cancel on the bar ends the mode and the learn.
        d.endRelearn()
        XCTAssertNil(d.relearnTarget)
        XCTAssertFalse(d.isRelearning)
        XCTAssertTrue(d.learn?.isFinished ?? true, "the learn it started is cancelled")
    }

    func testReLearnIsRefusedInADisplayOnlyCopyAndWhileAGuidedLearnRuns() throws {
        XCTAssertFalse(try device(displayOnly: true).beginRelearn())
        let d = try device()
        d.startGuidedLearn()
        XCTAssertFalse(d.beginRelearn())
    }

    func testUntickingDeveloperEndsReLearnAndAGuidedLearnButNotMapping() throws {
        let d = try device()
        XCTAssertTrue(d.beginRelearn())
        d.handleClick(on: .label, controlID: "g1") {}
        d.endDeveloperTools()
        XCTAssertFalse(d.isRelearning)
        XCTAssertTrue(d.learn?.isFinished ?? true)
        d.learn?.cancel()
        let guided = try device()
        guided.startGuidedLearn()
        XCTAssertNotNil(guided.learn)
        guided.endDeveloperTools()
        XCTAssertTrue(guided.learn?.isFinished ?? true, "Learn all (guided) ends with it")
        XCTAssertTrue(d.beginRemapping())
        d.endDeveloperTools()
        XCTAssertTrue(d.isRemapping, "Mapping is not a developer mode")
    }

    func testDeveloperIsRefusedWhileMapping() throws {
        let d = try device()
        XCTAssertTrue(d.beginRemapping())
        XCTAssertFalse(d.modeGate.canBeginDeveloper)
        XCTAssertFalse(d.beginDeveloper(), "refused while Mapping (and there is no driver manager here)")
        XCTAssertNil(d.dev)
    }

    func testDisplayOnlyCopyCannotMapOrLearn() throws {
        let d = try device(displayOnly: true)
        XCTAssertFalse(d.beginRemapping())
        XCTAssertFalse(d.isRemapping)
        d.startLearn(controlId: "g1")
        d.startGuidedLearn()
        XCTAssertNil(d.learn)
        d.setOutput(.pad(.y), for: "g1")
        XCTAssertTrue(d.mapping.outputs.isEmpty, "a display-only copy changes nothing")
        d.beginEditingLayout()          // it may still edit its layout (as before)
    }

    func testARunningLearnSurvivesEnteringAndLeavingMapping() throws {
        let d = try device()
        d.startLearn(controlId: "g1")
        let session = try XCTUnwrap(d.learn)
        XCTAssertEqual(d.modeGate.learning, .single)
        XCTAssertTrue(d.beginRemapping())
        XCTAssertTrue(d.learn === session, "entering Mapping does not cancel a learn")
        XCTAssertFalse(session.isFinished)
        d.endRemapping()
        XCTAssertTrue(d.learn === session, "leaving Mapping does not cancel it either")
        XCTAssertFalse(session.isFinished)
        d.cancelLearn()
    }

    func testAGuidedLearnShowsInTheGateAndLearnCanStartInsideMapping() throws {
        let d = try device()
        XCTAssertTrue(d.beginRemapping())
        d.startGuidedLearn()
        XCTAssertNotNil(d.learn)
        XCTAssertEqual(d.modeGate.learning, .guided)
        XCTAssertFalse(d.modeGate.learnAllEnabled)
        d.cancelLearn()
    }

    func testMenuControlIsClearedWhenMappingEnds() throws {
        let d = try device()
        d.beginRemapping()
        d.setRemapMenuControl("g1")
        XCTAssertEqual(d.remapMenuControl, "g1")
        d.endRemapping()
        XCTAssertNil(d.remapMenuControl)
    }

    // MARK: Remaps

    func testSetOutputSavesThroughTheStoreAndRefreshesTheCaches() throws {
        let d = try device()
        let revision = d.mappingRevision
        d.setOutput(.pad(.y), for: "g1")
        XCTAssertEqual(d.mapping.outputs["g1"], .pad(.y))
        XCTAssertEqual(try ProfilesStore(besides: store, files: .envision).loadStrict()?.profiles[0].outputs["g1"], .pad(.y), "the didSet saved it in the active profile")
        XCTAssertTrue(try store.loadStrict().outputs.isEmpty, "and not in the mapping file")
        XCTAssertGreaterThan(d.mappingRevision, revision)
        XCTAssertEqual(d.remapSources, d.mapping.sourcesByOutput())
        XCTAssertEqual(d.remapSources[.y], ["y", "g1"])
        XCTAssertNil(d.remapLimit)

        d.setOutput(.pad(.y), for: "g2")          // three controls send Y: the driver cannot do that yet
        XCTAssertEqual(d.remapLimit, MapBlobEncoder.remapLimitInWords(d.mapping))
        XCTAssertNotNil(d.remapLimit)

        d.setOutput(.nothing, for: "g2")
        XCTAssertNil(d.remapLimit)
        XCTAssertEqual(try ProfilesStore(besides: store, files: .envision).loadStrict()?.profiles[0].outputs["g2"], ControlOutput.nothing)
    }

    func testAPickEqualToTheDefaultClearsTheRemap() throws {
        let d = try device()
        d.setOutput(.pad(.b), for: "a")
        XCTAssertTrue(d.mapping.isRemapped("a"))
        d.setOutput(.pad(.a), for: "a")
        XCTAssertFalse(d.mapping.isRemapped("a"))
        XCTAssertTrue(try store.loadStrict().outputs.isEmpty)
    }

    func testResetOutputAndResetAllRemaps() throws {
        let d = try device()
        d.setOutput(.pad(.y), for: "g1")
        d.setOutput(.nothing, for: "g2")
        d.setOutput(.pad(.rb), for: "g3")
        d.resetOutput(for: "g1")
        XCTAssertNil(d.mapping.outputs["g1"])
        XCTAssertEqual(d.mapping.outputs.count, 2)
        let learned = d.mapping.buttons
        d.resetAllRemaps()
        XCTAssertTrue(d.mapping.outputs.isEmpty)
        XCTAssertEqual(d.mapping.buttons, learned, "never touches learned buttons")
        XCTAssertTrue(try store.loadStrict().outputs.isEmpty)
        XCTAssertEqual(d.remapSources, ControlMapping.default.sourcesByOutput())
    }

    // MARK: Clicks

    func testALiveViewClickFlashesTheHintAndStartsNoLearnAndNoMenu() throws {
        let d = try device()
        var opened = 0
        for target in [ModeGate.ClickTarget.hotspot, .label] {
            XCTAssertEqual(d.handleClick(on: target, controlID: "g1") { opened += 1 }, .flashHint)
        }
        XCTAssertEqual(opened, 0)
        XCTAssertNil(d.learn, "a click in the live view starts no learn")
        XCTAssertTrue(d.remapHintFlashing)
        XCTAssertTrue(d.mapping.outputs.isEmpty)
        d.beginRemapping()
        XCTAssertFalse(d.remapHintFlashing, "the flash ends when Mapping begins")
    }

    func testAClickInMappingOpensTheMenuAndStartsNoLearn() throws {
        let d = try device()
        d.beginRemapping()
        var opened = 0
        for target in [ModeGate.ClickTarget.hotspot, .label] {
            XCTAssertEqual(d.handleClick(on: target, controlID: "g1") { opened += 1 }, .openMenu)
        }
        XCTAssertEqual(opened, 2)
        XCTAssertNil(d.learn)
        XCTAssertFalse(d.remapHintFlashing)
    }

    func testEditLayoutClickSelectsALabelAndAHotspotDoesNothing() {
        let d = EnvisionProDevice(layout: nil, store: store)
        d.beginEditingLayout()
        var opened = 0
        XCTAssertEqual(d.handleClick(on: .hotspot, controlID: "a") { opened += 1 }, .none)
        XCTAssertTrue(d.editor.selection.isEmpty)
        XCTAssertEqual(d.handleClick(on: .label, controlID: "a") { opened += 1 }, .selectLabel)
        XCTAssertEqual(d.editor.selection, ["a"])
        XCTAssertEqual(opened, 0)
        XCTAssertNil(d.learn)
    }

    func testADisplayOnlyCopyIgnoresClicks() throws {
        let d = try device(displayOnly: true)
        var opened = 0
        XCTAssertEqual(d.handleClick(on: .hotspot, controlID: "g1") { opened += 1 }, .none)
        XCTAssertEqual(d.handleClick(on: .label, controlID: "g1") { opened += 1 }, .none)
        XCTAssertEqual(opened, 0)
        XCTAssertFalse(d.remapHintFlashing)
        XCTAssertNil(d.learn)
    }

    func testNoClickStartsALearnInAnyMode() throws {
        for remapping in [false, true] {
            let d = try device()
            if remapping { d.beginRemapping() }
            for target in [ModeGate.ClickTarget.hotspot, .label] {
                for id in ["g1", "a", "left_stick", "lt"] {
                    d.handleClick(on: target, controlID: id) {}
                    XCTAssertNil(d.learn, "\(target) \(id) remapping=\(remapping)")
                }
            }
        }
    }

    // MARK: What the screen draws (remap step 2)

    private func feed(_ d: EnvisionProDevice, _ f: GamepadFrame) {
        d.handle(reportID: 6, bytes: f.rawBytes, usagePage: EnvisionProDevice.gamepadUsagePage)
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))        // the publish rate cap delivers the last frame
    }

    private func raw(hat: UInt8 = 8, buttons: UInt32 = 0, extra: UInt16 = 0) -> GamepadFrame {
        var f = GamepadFrame()
        f.hat = hat; f.buttons = buttons; f.extra = extra
        return f
    }

    func testTheScreenGetsTheCleanedFrameAndEverythingElseTheRawOne() throws {
        let d = try device()
        d.setOutput(.pad(.y), for: "paddle_outer_right")
        var tapped: [GamepadFrame] = []
        var fed: [GamepadFrame] = []
        d.frameTap = { f, _ in tapped.append(f) }
        d.onFrame = { f, _, _ in fed.append(f) }
        feed(d, raw())
        let press = raw(hat: 2, extra: 1)                               // the paddle, and the D-pad right the controller adds
        feed(d, press)
        XCTAssertEqual(d.frame.hat, 8, "the controller's own D-pad right is not drawn")
        XCTAssertEqual(d.frame.extra, 1, "the paddle itself still is")
        XCTAssertEqual(d.rawFrame, press, "the input monitor reads the report as it came")
        XCTAssertEqual(tapped.last, press, "the developer tap is raw")
        XCTAssertEqual(fed.last, press, "the pad feed gets the raw report (its own filter cleans it)")
        let levels = RemapLighting.levels(frame: d.frame, mapping: d.mapping, controls: try XCTUnwrap(d.layout).controls,
                                          sources: d.remapSources)
        XCTAssertEqual(levels, ["paddle_outer_right": .pressed, "y": .linked])
        feed(d, raw())
        XCTAssertEqual(d.frame, GamepadFrame(), "let go: nothing lit")
    }

    func testWithNothingRemappedTheScreenGetsTheRawFrame() throws {
        let d = try device()
        feed(d, raw())
        let press = raw(hat: 2, extra: 1)
        feed(d, press)
        XCTAssertEqual(d.frame, press)
    }

    func testAPickMadeWhileTheKeyIsHeldCleansTheFrameOnScreenAtOnce() throws {
        let d = try device()
        feed(d, raw())
        feed(d, raw(hat: 2, extra: 1))
        XCTAssertEqual(d.frame.hat, 2)
        d.setOutput(.pad(.y), for: "paddle_outer_right")
        XCTAssertEqual(d.frame.hat, 8, "the report on screen is cleaned again with the new parameters")
        d.resetOutput(for: "paddle_outer_right")
        XCTAssertEqual(d.frame.hat, 2, "and back")
    }

    /// The pad feed resets its state on the first report after a mapping change and steps that report first; the screen's
    /// copy must do the same, or the two split for the rest of the hold (review of S4, finding 2).
    private func assertTheScreenShowsWhatAFreshPadFeedSends(held: GamepadFrame, next: GamepadFrame,
                                                            file: StaticString = #filePath, line: UInt = #line) throws -> EnvisionProDevice {
        let d = try device()
        feed(d, raw())
        feed(d, held)
        d.setOutput(.pad(.y), for: "paddle_outer_right")                // the pick changes while `held` is on screen
        feed(d, next)
        // what the sink does: a fresh state whose first report is `next`
        var sink = EchoState()
        let sends = EchoFilter.apply(sink.step(d.mapping.echoParams, frame: next), to: next)
        XCTAssertEqual(d.frame, sends, "the screen shows what the pad sends", file: file, line: line)
        return d
    }

    func testTheScreensCopyOfTheRuleStepsTheSameFirstReportAsThePadFeed() throws {
        // D-pad left is held at the change; then the paddle goes down and the controller cancels left against its right
        let d = try assertTheScreenShowsWhatAFreshPadFeedSends(held: raw(hat: 6), next: raw(hat: 8, extra: 1))
        XCTAssertEqual(d.frame.hat, 8, "a fresh state sends nothing on that axis: the screen must not recover the left")
    }

    func testTheScreensCopyAgreesWhenTheKeyIsAlreadyHeldAtTheChange() throws {
        // the paddle (and the D-pad right the controller adds) is held at the change; next the D-pad left comes in
        let d = try device()
        feed(d, raw())
        feed(d, raw(hat: 2, extra: 1))
        d.setOutput(.pad(.y), for: "paddle_outer_right")
        XCTAssertEqual(d.frame.hat, 8, "the held report is cleaned at once")
        let next = raw(hat: 8, extra: 1)
        feed(d, next)
        var sink = EchoState()
        let sends = EchoFilter.apply(sink.step(d.mapping.echoParams, frame: next), to: next)
        XCTAssertEqual(d.frame, sends)
    }

    func testTheConflictLineNamesControlsInWords() throws {
        let d = try device()
        XCTAssertNil(d.remapConflict)
        var m = d.mapping
        m.physicalBits["dpad_right"] = 1
        m.setOutput(.pad(.y), for: "paddle_outer_right")
        d.mapping = m
        XCTAssertEqual(d.remapConflict, "D-pad right was learned with Paddle outer right's signal: re-learn D-pad right.")
        XCTAssertFalse(d.remapConflict?.contains("Driven by") ?? true)
        XCTAssertEqual(RemapHint.conflict(of: d.mapping) { $0 }, "dpad_right was learned with paddle_outer_right's signal: re-learn dpad_right.",
                       "the raw id is only the fallback for a caller with no layout")
        d.resetOutput(for: "paddle_outer_right")
        XCTAssertNil(d.remapConflict)
    }
}
