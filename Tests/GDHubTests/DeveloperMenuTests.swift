import XCTest
import SwiftUI
@testable import GDHub

/// O7i-1 of docs/plans/omega-plan.md: the Developer menu is one for the controller selected: the same items in the same order, each greyed when it cannot
/// start now and hidden when it has no meaning for the controller. Throw-away folders; no controller is touched.
@MainActor
final class DeveloperMenuTests: XCTestCase {
    private var work: URL!
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!

    override func setUp() {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-devmenu-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: work) }

    private func driver() -> DriverManager {
        let plist = work.appendingPathComponent("agent-\(UUID().uuidString).plist")
        FileManager.default.createFile(atPath: plist.path, contents: Data("x".utf8))
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        return DriverManager(mode: .inApp, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist),
                             embeddedBuild: "17", arguments: [])
    }

    private func omegaDevice() -> ListedDevice {
        let files = DeviceFiles.device("omega").inFolder(work)
        let own = ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                      profiles: ProfilesStore(url: work.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files),
                                      learned: LearnedKeysStore(files: files, groups: omega.learnableGroups))
        let d = ListedDevice(description: omega, layout: layout, mappingStores: own)
        d.developerTemplateFolder = work.appendingPathComponent("scripts")
        d.developerReportDirectory = work.appendingPathComponent("reports")
        d.developerDefaults = UserDefaults(suiteName: "gdhub-devmenu-\(UUID().uuidString)")!
        return d
    }

    private func envision() -> EnvisionProDevice {
        EnvisionProDevice(layout: nil, store: MappingStore(url: work.appendingPathComponent("mapping.json")))
    }

    private typealias E = DeveloperMenuEntry

    // MARK: The order

    func testTheEnvisionsMenuIsAsItWas() {
        XCTAssertEqual(DeveloperMenuPlan.entries(envision().developerMenuItems),
                       [.item(.developerMode), .divider, .item(.editLayout), .item(.learnAll), .item(.relearn), .divider, .item(.holdTestKey), .divider,
                        .item(.inputMonitor)])
    }

    func testTheOmegasMenuHasTheSameItemsInTheSameOrderAsTheEnvisionsAndItsOwnInputMonitor() {
        let d = omegaDevice()
        XCTAssertNotNil(d.inputMonitor)
        XCTAssertNotNil(d.layoutEdit)
        XCTAssertEqual(DeveloperMenuPlan.entries(d.developerMenuItems),
                       [.item(.developerMode), .divider, .item(.editLayout), .item(.learnAll), .item(.relearn), .divider, .item(.holdTestKey), .divider,
                        .item(.inputMonitor), .item(.inputMonitorWindow)])
        XCTAssertEqual(DeveloperMenuItem.allCases.map(\.rawValue), ["developerMode", "editLayout", "learnAll", "relearn", "holdTestKey", "inputMonitor", "inputMonitorWindow"],
                       "Edit layout has its place between Developer mode and Learn all")
        XCTAssertEqual(DeveloperMenuPlan.sections.flatMap { $0 }, DeveloperMenuItem.allCases)
    }

    func testAnItemWithNoMeaningForAControllerIsHiddenAndNoDividerIsLeftOver() {
        let bare = ListedDevice(description: DeviceDescription(id: "x", displayName: "X",
                                                               identities: [DeviceIdentity(vendorId: 1, productId: 2, role: "linked")]), layout: nil)
        XCTAssertNil(bare.inputMonitor)
        XCTAssertNil(bare.mapping)
        XCTAssertEqual(DeveloperMenuPlan.entries(bare.developerMenuItems), [.item(.developerMode), .divider, .item(.holdTestKey)],
                       "no keys to learn and no monitor: only what means something, and no divider at an end")
        XCTAssertEqual(DeveloperMenuPlan.entries([]), [])
    }

    // MARK: What each item does for a listed controller

    func testDeveloperModeIsGreyedWithNoDriverAndTogglesTheListedSession() {
        let d = omegaDevice()
        XCTAssertFalse(d.developerModeOn)
        XCTAssertFalse(d.canBeginDeveloperMode, "no driver manager: greyed")
        d.driverForDeveloper = driver()
        XCTAssertTrue(d.canBeginDeveloperMode)
        let env = envision()
        d.setDeveloperMode(true)
        XCTAssertTrue(d.developerModeOn)
        XCTAssertNotNil(d.dev)
        XCTAssertNil(env.dev, "the Envision's mode is not touched")
        XCTAssertFalse(d.canBeginDeveloperMode, "on: the item stays ticked and enabled (it is how to turn it off)")
        d.setDeveloperMode(false)
        XCTAssertFalse(d.developerModeOn)
        XCTAssertNil(d.dev)
    }

    func testDeveloperModeEndsMappingAndLearnAllAndReLearnAreGreyedThen() {
        let d = omegaDevice()
        d.driverForDeveloper = driver()
        let m = d.mapping!
        m.setMirror(up: true)
        XCTAssertTrue(d.canLearnAll)
        XCTAssertTrue(d.canBeginRelearnMode)
        d.learnAll()
        XCTAssertTrue(m.isWalking)
        XCTAssertTrue(m.isRemapping)
        XCTAssertFalse(d.canLearnAll, "greyed while it walks")
        XCTAssertFalse(d.canBeginRelearnMode)
        d.setDeveloperMode(true)
        XCTAssertFalse(m.isRemapping, "Developer mode and Mapping exclude each other")
        XCTAssertNil(m.walk, "so the walk ended")
        XCTAssertFalse(d.canLearnAll)
        XCTAssertFalse(d.canBeginRelearnMode)
        d.setDeveloperMode(false)
        XCTAssertTrue(d.canLearnAll)
    }

    func testReLearnTicksAndTurnsOffThroughTheItem() {
        let d = omegaDevice()
        let m = d.mapping!
        m.setMirror(up: true)
        XCTAssertFalse(d.relearnOn)
        d.setRelearnMode(true)
        XCTAssertTrue(d.relearnOn)
        XCTAssertTrue(m.isRemapping)
        XCTAssertFalse(d.canBeginRelearnMode)
        d.setRelearnMode(false)
        XCTAssertFalse(d.relearnOn)
    }

    func testTheItemsAreGreyedWhileTheEnginesMirrorIsDown() {
        let d = omegaDevice()
        XCTAssertFalse(d.canLearnAll)
        XCTAssertFalse(d.canBeginRelearnMode)
        let bare = ListedDevice(description: DeviceDescription(id: "x", displayName: "X",
                                                               identities: [DeviceIdentity(vendorId: 1, productId: 2, role: "linked")]), layout: nil)
        XCTAssertFalse(bare.canLearnAll)
        XCTAssertFalse(bare.canBeginRelearnMode)
        bare.learnAll()
        bare.setRelearnMode(true)
        XCTAssertFalse(bare.relearnOn)
    }

    // MARK: Hold a test key for 10 s

    private final class FakeEngine: DevEngineOps, @unchecked Sendable {
        var held: [Double] = []
        func setTestProfiles(on: Bool, app: String?, completion: @escaping @Sendable (Bool, String?) -> Void) { completion(true, nil) }
        func postTestInput(completion: @escaping @Sendable (Bool, String?) -> Void) { completion(true, nil) }
        func holdTestKey(seconds: Double, completion: @escaping @Sendable (Bool, String?) -> Void) { held.append(seconds); completion(true, nil) }
    }

    func testHoldATestKeyAsksTheEnginesOpThroughTheListedDeviceAndIsGreyedWithoutOne() {
        let d = omegaDevice()
        XCTAssertNil(d.developerEngine, "no engine: the item is greyed")
        d.holdTestKey()                                           // nothing to ask: nothing happens
        let engine = FakeEngine()
        d.developerEngine = engine
        d.holdTestKey()
        XCTAssertEqual(engine.held, [10], "the same call the Envision's item makes")
        let env = envision()
        env.developerEngine = engine
        env.holdTestKey()
        XCTAssertEqual(engine.held, [10, 10])
    }

    // MARK: The Envision's answers are its mode gate's

    func testTheEnvisionsItemsAreItsModeGatesAnswers() {
        let env = envision()
        XCTAssertEqual(env.canBeginDeveloperMode, env.modeGate.canBeginDeveloper)
        XCTAssertEqual(env.canLearnAll, env.modeGate.learnAllEnabled)
        XCTAssertEqual(env.canBeginRelearnMode, env.modeGate.canBeginRelearn)
        XCTAssertFalse(env.developerModeOn)
        XCTAssertFalse(env.relearnOn)
    }
}
