import XCTest
@testable import GDHub

/// O1c of docs/plans/omega-plan.md §8: Developer mode per controller. The template fields `device` and `match`, their validation,
/// loading one controller's list, the picker's sections and numbers, the run header's `device`, and `DevSession` on a listed host.
/// Every folder is a throw-away one under the unit tests' own; the owner's dev-scripts folder is never read or written.
@MainActor
final class DevPerDeviceTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    /// A registered controller that is not the Envision (whichever the bundle lists; no id is written in this file's logic).
    private var other: DeviceDescription { DeviceRegistry.listed[0] }
    private var otherID: String { other.id }
    private var work: URL!
    private var listedDevices: [ListedDevice] = []
    private var sessions: [DevSession] = []

    override func setUp() async throws {
        try await super.setUp()
        work = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("perdevice-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for s in sessions { s.shutDown() }
        sessions = []
        listedDevices = []
        try? FileManager.default.removeItem(at: work)
        try await super.tearDown()
    }

    // MARK: Fixtures

    private func ask(_ id: String = "q") -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: "Which light is lit?")
        var e = DevExpect(); e.choices = .list(["Red", "Blue"]); s.expect = e
        return s
    }

    private func digital(_ id: String = "a1") -> DevStep { DevStep(id: id, kind: .digital, controls: ["a"], title: "Press A") }

    private func listening(_ id: String = "listen", device: String? = nil, productIds: [Int] = [0x3a29], steps: [DevStep]? = nil) -> DevTemplate {
        DevTemplate(id: id, title: "Listen \(id)", device: device ?? otherID,
                    match: DevMatch(vendorId: 0x1b1c, productIds: productIds, usagePages: [0x0001, 0xff42]), steps: steps ?? [ask()])
    }

    private func folder(_ templates: [DevTemplate]) throws -> URL {
        let dir = work.appendingPathComponent("scripts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for t in templates { try t.encoded().write(to: dir.appendingPathComponent("\(t.id).json")) }
        return dir
    }

    private func jsonText(_ t: DevTemplate) throws -> String { String(decoding: try t.encoded(), as: UTF8.self) }

    // MARK: The model

    func testDeviceAndMatchAreLeftOutOfAFileWhenNil() throws {
        let plain = DevTemplate(id: "plain", title: "Plain", steps: [ask()])
        let text = try jsonText(plain)
        XCTAssertFalse(text.contains("\"device\""))
        XCTAssertFalse(text.contains("\"match\""))
        XCTAssertNil(try DevTemplate.decode(Data(text.utf8)).device)
        XCTAssertEqual(plain.deviceID, DeviceRegistry.envisionID, "no device = the Envision's")
        // Every built-in the generator writes keeps its bytes: none of them carries either field.
        for t in DevBuiltins.generate(layout: layout) {
            let s = try jsonText(t)
            XCTAssertFalse(s.contains("\"device\""), t.id)
            XCTAssertFalse(s.contains("\"match\""), t.id)
        }
    }

    func testDeviceAndMatchRoundTripAsHexStrings() throws {
        let t = listening()
        let text = try jsonText(t)
        XCTAssertTrue(text.contains("\"device\" : \"\(otherID)\""))
        XCTAssertTrue(text.contains("\"0x1b1c\""))
        XCTAssertTrue(text.contains("\"0x3a29\""))
        XCTAssertTrue(text.contains("\"0x0001\""))
        XCTAssertTrue(text.contains("\"0xff42\""))
        let back = try DevTemplate.decode(Data(text.utf8))
        XCTAssertEqual(back, t)
        XCTAssertTrue(back.isListening)
        XCTAssertEqual(back.match, DevMatch(vendorId: 0x1b1c, productIds: [0x3a29], usagePages: [0x1, 0xff42]))
    }

    func testMatchReadsHexStringsAndIntegersAndLeavesUsagePagesOut() throws {
        let json = """
        {"id":"x","title":"X","device":"\(otherID)","match":{"vendorId":7004,"productIds":["0x3A29","3a2a",15018]},"steps":[]}
        """
        let t = try DevTemplate.decode(Data(json.utf8))
        XCTAssertEqual(t.match, DevMatch(vendorId: 7004, productIds: [0x3a29, 0x3a2a, 15018], usagePages: nil))
        XCTAssertFalse(try jsonText(t).contains("usagePages"), "left out when nil")
        let bad = #"{"id":"x","device":"d","match":{"vendorId":"0x1b1c","productIds":["zz"]},"steps":[]}"#
        XCTAssertThrowsError(try DevTemplate.decode(Data(bad.utf8)), "a malformed match is a broken file, not a template without one")
    }

    func testTheRunHeaderNamesTheDeviceOnlyForOtherControllers() throws {
        var header = DevRunHeader()
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(header), as: UTF8.self).contains("\"device\""))
        header.device = otherID
        let data = try JSONEncoder().encode(header)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"device\":\"\(otherID)\""))
        XCTAssertEqual(try JSONDecoder().decode(DevRunHeader.self, from: data).device, otherID)
        XCTAssertNil(try JSONDecoder().decode(DevRunHeader.self, from: Data("{}".utf8)).device)
    }

    // MARK: Validation

    func testUnknownDeviceIsRefused() {
        var t = DevTemplate(id: "x", title: "X", device: "no-such-pad", steps: [ask()])
        XCTAssertEqual(t.validate(layout: layout), ["x.json: device \"no-such-pad\" is not a registered controller (use its id, or \"any\" for every controller)"])
        t.device = DeviceRegistry.envisionID
        XCTAssertEqual(t.validate(layout: layout), [], "the Envision may also be named")
        t.device = "any"
        XCTAssertEqual(t.validate(layout: layout), [])
    }

    func testAListeningTemplateOfAskStepsIsValidAgainstNoLayout() {
        XCTAssertEqual(listening().validate(layout: nil), [])
        XCTAssertEqual(listening().validate(layout: layout), [])
    }

    func testAListeningTemplateMustNameOneConcreteControllerAndAProduct() {
        var t = listening()
        t.device = nil
        XCTAssertEqual(t.validate(layout: nil), ["listen.json: a listening template (match) must name one controller in device, not leave it out"])
        t.device = "any"
        XCTAssertEqual(t.validate(layout: nil), ["listen.json: a listening template (match) must name one controller in device, not \"any\""])
        XCTAssertEqual(listening(productIds: []).validate(layout: nil), ["listen.json: match lists no product ids"])
        var big = listening(); big.match?.vendorId = 0x10000
        XCTAssertEqual(big.validate(layout: nil), ["listen.json: match has an id out of range (0 to 0xffff)"])
        var pages = listening(); pages.match?.usagePages = []
        XCTAssertEqual(pages.validate(layout: nil), ["listen.json: match usagePages is empty (leave it out to read every interface)"])
    }

    func testAListeningTemplateMayOnlyHaveTheListeningKindsAndNoControls() {
        XCTAssertEqual(DevTemplate.listeningKinds, [.ask, .listen], "the questions and the listening record step, and nothing else")
        let t = listening(steps: [ask("q1"), digital("d1"), DevStep(id: "r1", kind: .rest, title: "Rest"),
                                  DevStep(id: "p1", kind: .power, title: "Power"), DevStep(id: "rec", kind: .record, controls: ["a"], title: "Rec")])
        XCTAssertEqual(t.validate(layout: nil), [
            "listen.json step 2: a listening template may only have ask or listen steps, not digital",
            "listen.json step 2: a listening template's steps take no controls (it names them in words)",
            "listen.json step 3: a listening template may only have ask or listen steps, not rest",
            "listen.json step 4: a listening template may only have ask or listen steps, not power",
            "listen.json step 5: a listening template may only have ask or listen steps, not record",
            "listen.json step 5: a listening template's steps take no controls (it names them in words)",
        ])
        // With a layout the controls are still refused for a listening template (no layout is used for it).
        var withControl = ask(); withControl.controls = ["a"]
        let errors = listening(steps: [withControl]).validate(layout: layout)
        XCTAssertEqual(errors, ["listen.json step 1: an ask step takes no controls"])
    }

    func testAListeningTemplateAsksTheControllerForNothingAndSwitchesNoPath() {
        var step = ask()
        step.controller = [DevControllerOpSpec(op: "softwareMode")]
        XCTAssertTrue(listening(steps: [step]).validate(layout: nil).contains("listen.json step 1: a listening template asks the controller and the engine for nothing"))
        var paths = listening(); paths.paths = ["engine"]
        XCTAssertTrue(paths.validate(layout: nil).contains("listen.json: a listening template switches no input path (leave paths out)"))
    }

    func testADecodedTemplateOfAnotherControllerIsRefusedForNow() {
        let t = DevTemplate(id: "x", title: "X", device: otherID, steps: [ask()])
        XCTAssertEqual(t.validate(layout: layout),
                       ["x.json: GDHub cannot decode device \"\(otherID)\" yet, so only a listening template (match) may name it"])
    }

    // MARK: Loading one controller's list

    func testTheEnvisionsListIsUnchanged() throws {
        let entries = DevTemplates.load(folder: try folder([]), layout: layout)
        XCTAssertEqual(entries.map(\.id), DevTemplates.builtInOrder + DevBuiltins.everyControllerRowIDs, "its 24 own rows, then Every controller's")
        XCTAssertEqual(entries.count, 25)
        XCTAssertEqual(entries.prefix(24).map(\.id), DevTemplates.builtInOrder, "rows 1-24 are unchanged")
        XCTAssertTrue(entries.allSatisfy { $0.source == .builtIn && $0.isRunnable })
        XCTAssertEqual(DevTemplates.load(device: DeviceRegistry.envisionID, folder: try folder([]), layout: layout), entries, "the default is the Envision")
        XCTAssertEqual(DevTemplates.builtInOrder(for: DeviceRegistry.envisionID), DevTemplates.builtInOrder)
        XCTAssertEqual(DevTemplates.builtInOrder(for: otherID), DevBuiltins.omegaRowIDs, "the other controller's own seven rows")
        XCTAssertEqual(DevTemplates.builtInOrder(for: DevTemplate.anyDevice), DevBuiltins.everyControllerRowIDs, "the PlayStation pad row")
        XCTAssertEqual(DevBuiltins.generate(device: otherID, layout: layout).map(\.id), DevBuiltins.omegaRowIDs)
        XCTAssertEqual(DevBuiltins.generate(device: DevTemplate.anyDevice, layout: layout).map(\.id), DevBuiltins.everyControllerRowIDs)
        XCTAssertEqual(DevBuiltins.generate(device: DeviceRegistry.envisionID, layout: layout), DevBuiltins.generate(layout: layout))
    }

    func testLocalTemplatesGoToTheirOwnControllersList() throws {
        let envisionLocal = DevTemplate(id: "mine", title: "Mine", steps: [ask()])
        let otherLocal = listening("hear")
        let everyone = DevTemplate(id: "all", title: "All", device: "any", steps: [ask()])
        let dir = try folder([envisionLocal, otherLocal, everyone])

        let envision = DevTemplates.load(folder: dir, layout: layout)
        XCTAssertEqual(envision.map(\.id), DevTemplates.builtInOrder + DevBuiltins.everyControllerRowIDs + ["all", "mine"], "own rows, Every controller (the built-in first), then local")
        XCTAssertFalse(envision.contains { $0.id == "hear" }, "another controller's local file is not in the Envision's list")

        let list = DevTemplates.load(device: otherID, folder: dir, layout: layout)
        XCTAssertEqual(list.map(\.id), DevBuiltins.omegaRowIDs + ["hear"], "its own rows, then local; Every controller rows decode input, so a controller GDHub cannot decode does not list them")
        XCTAssertEqual(list.map(\.source), Array(repeating: .builtIn, count: DevBuiltins.omegaRowIDs.count) + [.local])
        XCTAssertTrue(list.allSatisfy(\.isRunnable), "\(list.map(\.problems))")
        XCTAssertEqual(list.last?.template?.match?.productIds, [0x3a29])
    }

    func testALocalFileOnlyOverridesABuiltInOfItsOwnController() throws {
        var sameID = listening("full")
        sameID.title = "Not the Envision's full check"
        let dir = try folder([sameID])
        let envision = DevTemplates.load(folder: dir, layout: layout)
        XCTAssertEqual(envision.first { $0.id == "full" }?.source, .builtIn, "the Envision's Full check is not replaced")
        XCTAssertEqual(envision.count, 25)
        let list = DevTemplates.load(device: otherID, folder: dir, layout: layout)
        XCTAssertEqual(list.map(\.id), DevBuiltins.omegaRowIDs + ["full"])
        XCTAssertEqual(list.last?.source, .local, "not an override: the other controller has no such built-in")
    }

    func testAFileThatDoesNotDecodeIsOnlyInTheEnvisionsList() throws {
        let dir = try folder([])
        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("broken.json"))
        XCTAssertEqual(DevTemplates.load(folder: dir, layout: layout).last?.id, "broken")
        XCTAssertEqual(DevTemplates.load(device: otherID, folder: dir, layout: layout).map(\.id), DevBuiltins.omegaRowIDs, "only its own rows")
    }

    func testAListeningFileIsValidatedAgainstNoLayoutAndAnotherDecodedFileIsRefused() throws {
        let refused = DevTemplate(id: "decode-me", title: "Decode", device: otherID, steps: [digital()])
        let dir = try folder([listening("hear"), refused])
        let list = DevTemplates.load(device: otherID, folder: dir, layout: nil)
        XCTAssertEqual(list.map(\.id), DevBuiltins.omegaRowIDs + ["decode-me", "hear"])
        let n = DevBuiltins.omegaRowIDs.count
        XCTAssertFalse(list[n].isRunnable)
        XCTAssertTrue(list[n].errors.contains { $0.contains("cannot decode device") }, "\(list[n].errors)")
        XCTAssertTrue(list[n + 1].isRunnable, "a listening file needs no layout: \(list[n + 1].errors)")
    }

    // MARK: The picker

    private func entry(_ id: String, _ source: DevTemplateSource, device: String? = nil) -> DevTemplateEntry {
        DevTemplateEntry(id: id, template: DevTemplate(id: id, title: id, device: device, steps: []), source: source,
                         url: URL(fileURLWithPath: "/tmp/\(id).json"))
    }

    func testThePickerSectionsAreTheControllersRowsThenEveryControllerThenLocalAndHideWhenEmpty() {
        let entries = [entry("own1", .builtIn), entry("own2", .builtIn), entry("over", .localOverride), entry("all-b", .builtIn, device: "any"),
                       entry("all-l", .local, device: "any"), entry("mine", .local)]
        let sections = DeveloperBar.sections(entries, controllerName: "SCUF Test")
        XCTAssertEqual(sections.map(\.title), ["SCUF Test", "Every controller", "Local"])
        XCTAssertEqual(sections.map { $0.entries.map(\.id) }, [["own1", "own2", "over"], ["all-b", "all-l"], ["mine"]])
        XCTAssertEqual(DeveloperBar.numbers(entries), ["own1": 1, "own2": 2, "over": 3, "all-b": 4, "all-l": 5, "mine": 6])
        XCTAssertEqual(DeveloperBar.sections([entry("only", .local)], controllerName: "SCUF Test").map(\.title), ["Local"])
        XCTAssertEqual(DeveloperBar.sections([entry("only", .builtIn)], controllerName: "SCUF Test").map(\.title), ["SCUF Test"])
        XCTAssertEqual(DeveloperBar.sections([], controllerName: "SCUF Test").count, 0)
    }

    func testEachControllersListIsNumberedFromOne() throws {
        let dir = try folder([listening("hear"), listening("hear-more"), DevTemplate(id: "all", title: "All", device: "any", steps: [ask()])])
        let list = DevTemplates.load(device: otherID, folder: dir, layout: layout)
        var want = Dictionary(uniqueKeysWithValues: DevBuiltins.omegaRowIDs.enumerated().map { ($0.element, $0.offset + 1) })
        let rows = DevBuiltins.omegaRowIDs.count
        want["hear"] = rows + 1; want["hear-more"] = rows + 2
        XCTAssertEqual(DeveloperBar.numbers(list), want, "its own rows from 1, then its local rows")
        XCTAssertEqual(DeveloperBar.sections(list, controllerName: other.displayName).map(\.title), [other.displayName, "Local"],
                       "the Every controller group is hidden, not empty, on a controller GDHub cannot decode")
    }

    /// The Envision's picker as today: rows 1 to 24 in the built-in order with today's titles, then the owner's local row 25.
    func testTheEnvisionsNumberedListIsPinned() throws {
        let local = DevTemplate(id: "my-own-check", title: "My own check", steps: [ask()])
        let entries = DevTemplates.load(folder: try folder([local]), layout: layout)
        let numbers = DeveloperBar.numbers(entries)
        let sections = DeveloperBar.sections(entries, controllerName: DeviceRegistry.envision.displayName)
        XCTAssertEqual(sections.map(\.title), ["SCUF Envision Pro", "Every controller", "Local"])
        let drawn = sections.flatMap(\.entries).map { DeveloperBar.rowLabel($0, number: numbers[$0.id]) }
        XCTAssertEqual(drawn, [
            "1. Full check",
            "2. Sticks check",
            "3. G keys, Profile and Start",
            "4. Paddles and SAX echo (App, then Driver)",
            "5. Remap check: G1 sent to Y (App, then Driver)",
            "6. Remap check: A and B swapped (App, then Driver)",
            "7. Volume keys under a remap: G2, G3, G4 (App, then Driver)",
            "8. Hold RT while the app switches App ↔ Driver (T7)",
            "9. Latency: controller to pad, per press (App, then Driver) — T8 gate",
            "10. Paddles and SAX: what the controller adds (survey)",
            "11. Remap check: paddles and SAX (App, then Driver)",
            "12. Remap check: triggers and three sources (App, then Driver)",
            "13. Controller settings: read only (H1)",
            "14. Controller lights: which LED is which (H2)",
            "15. Controller software mode: how long it lasts (H3)",
            "16. Controller keys: Profile handed to the app (H4)",
            "17. Controller keys: G2, G3, G4 set the other way (H5)",
            "18. Controller keys: after switching off (H6)",
            "19. Controller lights: how long a colour stays (P1)",
            "20. Controller keys: every control in software mode (P1)",
            "21. GDHub holds the controller (P3)",
            "22. Profiles: Profile and Profile + G1…G5 (P7)",
            "23. Profiles: the app in front (P7)",
            "24. Keyboard and mouse: where they reach (K)",
            "25. PlayStation pad: what each program shows",
            "26. My own check",
        ])
    }

    // MARK: DevSession on a listed host

    private func driver() -> DriverManager {
        let plist = work.appendingPathComponent("agent-\(UUID().uuidString).plist")
        FileManager.default.createFile(atPath: plist.path, contents: Data("x".utf8))
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        return DriverManager(mode: .inApp, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist),
                             embeddedBuild: "17", arguments: [])
    }

    private func listedSession(_ templates: [DevTemplate]) throws -> (ListedDevice, DevSession) {
        let host = ListedDevice(description: other)
        listedDevices.append(host)
        let defaults = UserDefaults(suiteName: "gdhub-perdevice-\(UUID().uuidString)")!
        let session = DevSession(listed: host, driver: driver(), defaults: defaults, templateFolder: try folder(templates),
                                 reportDirectory: work.appendingPathComponent("reports", isDirectory: true))
        sessions.append(session)
        return (host, session)
    }

    func testASessionOnAListedHostLoadsItsRowsAndAListeningRowCanStart() throws {
        let envisionLocal = DevTemplate(id: "mine", title: "Mine", steps: [ask()])
        let (_, session) = try listedSession([listening("hear"), envisionLocal])
        XCTAssertTrue(session.isListed)
        XCTAssertEqual(session.deviceID, otherID)
        XCTAssertEqual(session.deviceName, other.displayName)
        XCTAssertEqual(session.templates.map(\.id), DevBuiltins.omegaRowIDs + ["hear"], "only this controller's rows, never the Envision's 24")
        XCTAssertEqual(session.selectedTemplateID, DevBuiltins.omegaRowIDs[0])
        session.selectedTemplateID = "hear"
        XCTAssertEqual(session.pathsNote, "Listening only")
        XCTAssertTrue(session.targets.isEmpty, "a listening row switches no input path")
        XCTAssertNil(session.startBlockReason, "a listening row can run on its own controller's page (the tap is a fake in tests)")
        XCTAssertTrue(session.canStart)
        XCTAssertEqual(session.state, .idle)
    }

    func testAListedSessionsRunHeaderNamesItsController() throws {
        let (_, session) = try listedSession([listening("hear")])
        let template = try XCTUnwrap(session.selectedEntry?.template)
        XCTAssertEqual(session.makeHeader(template: template, mapping: ControlMapping()).device, otherID)
    }

    func testAListedHostWithNoLocalRowsListsItsOwnBuiltInRows() throws {
        let (_, session) = try listedSession([])
        XCTAssertEqual(session.templates.map(\.id), DevBuiltins.omegaRowIDs)
        XCTAssertEqual(session.selectedTemplateID, DevBuiltins.omegaRowIDs[0])
        XCTAssertNil(session.startBlockReason)
        XCTAssertEqual(session.pathsNote, "Listening only", "the words are the mode's, not the row's")
    }

    func testARowThatNeedsDecodingCannotStartOnAListedHost() throws {
        let decode = DevTemplate(id: "decode-me", title: "Decode", device: otherID, steps: [digital()])
        let (_, session) = try listedSession([decode])
        XCTAssertEqual(session.templates.map(\.id), DevBuiltins.omegaRowIDs + ["decode-me"])
        session.selectedTemplateID = "decode-me"
        XCTAssertNotNil(session.startBlockReason, "its own file says it cannot be run: only a listening row may name this controller")
        XCTAssertFalse(session.canStart)
    }

    /// "Every controller" rows decode the controller's input: a controller GDHub cannot decode does not list them. Hidden, not greyed, so
    /// they are not in its list at all and the picker has no such section. The Envision, which GDHub decodes, still lists them; the switch
    /// is `DevTemplates.decodableDevices`.
    func testEveryControllerRowsAreHiddenOnAControllerGDHubCannotDecode() throws {
        let everyone = DevTemplate(id: "all", title: "All", device: "any", steps: [digital()])
        let (_, session) = try listedSession([everyone, listening("hear")])
        XCTAssertEqual(session.templates.map(\.id), DevBuiltins.omegaRowIDs + ["hear"])
        XCTAssertFalse(DevTemplates.decodableDevices.contains(otherID))
        XCTAssertEqual(DeveloperBar.sections(session.templates, controllerName: session.deviceName).map(\.title), [session.deviceName, "Local"])
        let envision = DevTemplates.load(folder: try folder([everyone]), layout: layout)
        XCTAssertTrue(envision.contains { $0.id == "all" }, "the Envision lists it")
    }

    func testListedDeveloperModeBeginsAndEndsWithoutTouchingTheEnvision() throws {
        let envision = EnvisionProDevice(layout: layout, store: MappingStore(url: work.appendingPathComponent("mapping.json")))
        let host = ListedDevice(description: other)
        XCTAssertFalse(host.beginDeveloper(), "no driver manager yet")
        host.driverForDeveloper = driver()
        host.developerTemplateFolder = try folder([listening("hear")])
        host.developerReportDirectory = work.appendingPathComponent("reports", isDirectory: true)
        host.developerDefaults = UserDefaults(suiteName: "gdhub-perdevice-\(UUID().uuidString)")!
        XCTAssertTrue(host.beginDeveloper())
        XCTAssertFalse(host.beginDeveloper(), "already on")
        XCTAssertNotNil(host.dev)
        XCTAssertNil(envision.dev, "the Envision's Developer mode is not the listed page's")
        host.endDeveloper()
        XCTAssertNil(host.dev)
        XCTAssertNil(envision.dev, "and the Envision's stays as it was")
        host.endDeveloper()                         // already off: nothing happens
    }

    func testTheListedSessionRemembersItsRowUnderItsOwnKey() throws {
        let defaults = UserDefaults(suiteName: "gdhub-perdevice-\(UUID().uuidString)")!
        let host = ListedDevice(description: other)
        listedDevices.append(host)
        let dir = try folder([listening("one"), listening("two")])
        let session = DevSession(listed: host, driver: driver(), defaults: defaults, templateFolder: dir, reportDirectory: work)
        sessions.append(session)
        session.selectedTemplateID = "two"
        XCTAssertEqual(defaults.string(forKey: DevSession.lastTemplateKey + "." + otherID), "two")
        XCTAssertNil(defaults.string(forKey: DevSession.lastTemplateKey), "the Envision's key is not written")
    }

    /// Nothing opens a device in this step: the listed session never opens the pad reader or builds a run.
    func testTheListedSessionNeverOpensTheReader() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Developer/DevSession.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "init(listed: ListedDevice"))
        let end = try XCTUnwrap(source.range(of: "private func subscribe()"))
        let body = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertFalse(body.contains("reader.open()"))
        XCTAssertFalse(body.contains("subscribe()"))
        XCTAssertFalse(body.contains("IOHID"))
    }
}
