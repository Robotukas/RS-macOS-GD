import XCTest
@testable import GDHub

/// P4: the engine's source for the app in front (`FrontAppWatcher`): change detection with a fake window list, GDHub itself left out, how an
/// executable becomes an app (bundle id, else path), and how a profile's app is matched.
final class FrontAppWatcherTests: XCTestCase {
    private final class FakeListing: WindowListing, @unchecked Sendable {
        var owner: Int32?
        var calls = 0
        func frontWindowOwner() -> Int32? { calls += 1; return owner }
    }

    private final class FakeResolver: FrontAppResolving, @unchecked Sendable {
        var apps: [Int32: FrontApp] = [:]
        func app(forPID pid: Int32) -> FrontApp? { apps[pid] }
    }

    private let game = FrontApp(bundleID: "com.example.game", path: "/Applications/Game.app", name: "Game")
    private let browser = FrontApp(bundleID: "com.example.browser", path: "/Applications/Browser.app", name: "Browser")
    private let queue = DispatchQueue(label: "test.frontapp")
    private let listing = FakeListing()
    private let resolver = FakeResolver()
    private var reported: [FrontApp] = []

    private func make(interval: TimeInterval = 1) -> FrontAppWatcher {
        resolver.apps = [10: game, 20: browser,
                         30: FrontApp(bundleID: GDHubID.appBundleID, path: "/Applications/GDHub.app", name: "GDHub")]
        let w = FrontAppWatcher(listing: listing, resolver: resolver, queue: queue, interval: interval)
        w.onChange = { [unowned self] app in reported.append(app) }
        return w
    }

    private func poll(_ w: FrontAppWatcher, owner: Int32?) {
        listing.owner = owner
        queue.sync { w.poll() }
    }

    func testAChangeIsReportedOnlyWhenTheAppChanges() {
        let w = make()
        poll(w, owner: 10)
        poll(w, owner: 10)
        poll(w, owner: 10)
        XCTAssertEqual(reported, [game])
        poll(w, owner: 20)
        poll(w, owner: 20)
        poll(w, owner: 10)
        XCTAssertEqual(reported, [game, browser, game])
    }

    func testGDHubItselfIsNeverReportedAndTheLastAppStaysInFront() {
        let w = make()
        poll(w, owner: 10)
        poll(w, owner: 30)                                  // the owner looks at GDHub
        XCTAssertEqual(reported, [game])
        poll(w, owner: 10)                                  // and goes back: not a change
        XCTAssertEqual(reported, [game])
        poll(w, owner: 30)
        poll(w, owner: 20)
        XCTAssertEqual(reported, [game, browser])
    }

    func testGDHubFirstIsNotReportedEither() {
        let w = make()
        poll(w, owner: 30)
        XCTAssertEqual(reported, [])
    }

    func testNoWindowOrAnUnknownProcessChangesNothing() {
        let w = make()
        poll(w, owner: 10)
        poll(w, owner: nil)                                 // no ordinary window on screen
        poll(w, owner: 99)                                  // a process nothing can be said about
        XCTAssertEqual(reported, [game])
        poll(w, owner: 10)
        XCTAssertEqual(reported, [game])
    }

    func testTheTimerLooksAtOnceAndEveryInterval() {
        let w = make(interval: 0.02)
        listing.owner = 10
        let first = expectation(description: "reported")
        w.onChange = { _ in first.fulfill() }
        w.start()
        wait(for: [first], timeout: 2)
        let end = Date().addingTimeInterval(2)
        while queue.sync(execute: { listing.calls }) < 4 && Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertGreaterThanOrEqual(queue.sync { listing.calls }, 4, "it looks again and again")
        w.stop()
        queue.sync {}
        let calls = queue.sync { listing.calls }
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertLessThanOrEqual(queue.sync { listing.calls }, calls + 1, "and stops")
    }

    // MARK: From an executable to an app

    private func makeBundle(in dir: URL, name: String, identifier: String?, bundleName: String? = nil) throws -> URL {
        let app = dir.appendingPathComponent("\(name).app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        var plist: [String: Any] = ["CFBundleExecutable": "tool", "CFBundlePackageType": "APPL"]
        if let identifier { plist["CFBundleIdentifier"] = identifier }
        if let bundleName { plist["CFBundleName"] = bundleName }
        try (plist as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"))
        return app
    }

    func testAnExecutableInsideAnAppBundleIsThatAppByItsBundleId() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-front-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try makeBundle(in: dir, name: "Sample", identifier: "com.example.sample", bundleName: "Sample Name")
        let found = ProcessFrontAppResolver.app(forExecutablePath: app.path + "/Contents/MacOS/tool")
        XCTAssertEqual(found.bundleID, "com.example.sample")
        XCTAssertEqual(found.path, app.path)
        XCTAssertEqual(found.name, "Sample Name")
    }

    func testABundleWithNoNameKeysUsesTheFolderName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-front-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try makeBundle(in: dir, name: "Plain", identifier: "com.example.plain")
        XCTAssertEqual(ProcessFrontAppResolver.app(forExecutablePath: app.path + "/Contents/MacOS/tool").name, "Plain")
    }

    func testTheInnermostAppFolderIsTheApp() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-front-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let outer = try makeBundle(in: dir, name: "Outer", identifier: "com.example.outer")
        let inner = try makeBundle(in: outer.appendingPathComponent("Contents/Helpers"), name: "Inner", identifier: "com.example.inner")
        XCTAssertEqual(ProcessFrontAppResolver.app(forExecutablePath: inner.path + "/Contents/MacOS/tool").bundleID, "com.example.inner")
    }

    func testAProgramOutsideAnyBundleHasNoBundleIdAndIsKnownByItsPath() {
        let found = ProcessFrontAppResolver.app(forExecutablePath: "/opt/games/bin/gamebinary")
        XCTAssertNil(found.bundleID)
        XCTAssertEqual(found.path, "/opt/games/bin/gamebinary")
        XCTAssertEqual(found.name, "gamebinary")
    }

    func testABundleThatCannotBeOpenedStillHasItsPathAndName() {
        let found = ProcessFrontAppResolver.app(forExecutablePath: "/nowhere/Missing.app/Contents/MacOS/x")
        XCTAssertNil(found.bundleID)
        XCTAssertEqual(found.path, "/nowhere/Missing.app")
        XCTAssertEqual(found.name, "Missing")
    }

    func testTheRealResolverKnowsThisProcess() {
        let r = ProcessFrontAppResolver()
        let me = r.app(forPID: getpid())
        XCTAssertNotNil(me?.path)
        XCTAssertEqual(r.app(forPID: getpid()), me, "the second ask is the kept answer")
        XCTAssertNil(r.app(forPID: -5))
    }

    func testTheRealWindowListAnswersWithoutCrashing() {
        // On a build machine with no window server this is nil; with one it is a pid. Either way it is only an answer.
        let pid = CGWindowListing().frontWindowOwner()
        if let pid { XCTAssertGreaterThan(pid, 0) }
    }

    // MARK: Which profile list an app has

    func testAnAppIsMatchedByBundleIdElseByPath() {
        let byID = AppMatch(bundleID: "com.example.game", path: "/old/place/Game.app", name: nil)
        XCTAssertTrue(byID.matches(game), "the bundle id decides when both sides have one, wherever the app lives")
        XCTAssertFalse(AppMatch(bundleID: "com.example.other", path: "/Applications/Game.app", name: nil).matches(game),
                       "another bundle id is another app, even at the same path")
        let byPath = AppMatch(bundleID: nil, path: "/opt/games/bin/gamebinary", name: nil)
        let program = FrontApp(bundleID: nil, path: "/opt/games/bin/gamebinary", name: "gamebinary")
        XCTAssertTrue(byPath.matches(program))
        XCTAssertTrue(AppMatch(bundleID: "com.example.game", path: "/opt/games/bin/gamebinary", name: nil).matches(program),
                      "a program with no bundle id falls back to its path")
        XCTAssertFalse(byPath.matches(game))
        XCTAssertFalse(AppMatch(bundleID: nil, path: nil, name: "Game").matches(game), "a name alone matches nothing")
    }

    func testTheStatusCarriesTheBundleIdAndNameOnly() {
        XCTAssertEqual(game.readout, FrontAppReadout(bundleID: "com.example.game", name: "Game"))
        var status = EngineControllerReadout()
        status.frontApp = game.readout
        let data = try? JSONEncoder().encode(status)
        XCTAssertFalse(String(decoding: data ?? Data(), as: UTF8.self).contains("/Applications"), "no path in the status")
        XCTAssertEqual(try data.map { try JSONDecoder().decode(EngineControllerReadout.self, from: $0) }?.frontApp, game.readout)
        XCTAssertNil(try JSONDecoder().decode(EngineControllerReadout.self, from: Data("{}".utf8)).frontApp, "an older engine's status has none")
    }
}
