import XCTest
@testable import GDHub

/// K2c of docs/plans/omega-keys-driver-plan.md: the mux decides which source feeds the pad. Shared to driver to shared with keys down at each switch: no
/// stuck key, and the pad hears one open and one close for each.
final class KeyboardSourceMuxTests: XCTestCase {
    private var log: [String] = []
    private func mux() -> KeyboardSourceMux {
        KeyboardSourceMux(.init(keys: { [unowned self] id, bits, u in log.append("keys \(id) \(bits) \(u)") },
                                touch: { [unowned self] s in log.append("touch \(s.first.down)") },
                                open: { [unowned self] open, ex in log.append(open ? "open ex=\(ex)" : "close") },
                                layoutKnown: { [unowned self] k in log.append("layout \(k)") }))
    }
    private func take() -> [String] { defer { log = [] }; return log }

    func testOnlyTheActiveSourceReachesThePad() {
        let m = mux()
        m.keys(from: .shared, reportID: 1, bits: 1, usages: [30])
        XCTAssertEqual(take(), [], "nothing is open")
        m.opened(.shared, exclusive: false)
        m.keys(from: .shared, reportID: 1, bits: 1, usages: [30])
        m.keys(from: .driver, reportID: 1, bits: 2, usages: [31])
        m.touch(from: .driver, TouchSample())
        XCTAssertEqual(take(), ["open ex=false", "keys 1 1 [30]"], "a source that is not the open one says nothing")
    }

    func testASwitchIsACloseAndAnOpenNeverAnOverlap() {
        let m = mux()
        m.opened(.shared, exclusive: false)
        m.keys(from: .shared, reportID: 1, bits: 1, usages: [30])
        m.opened(.driver, exclusive: true)
        XCTAssertEqual(take(), ["open ex=false", "keys 1 1 [30]", "close", "open ex=true"], "the pad is closed (every key let go) before it is on the driver")
        m.closed(.shared)
        XCTAssertEqual(take(), [], "the old source's late close does not reach the pad")
        m.keys(from: .driver, reportID: 1, bits: 4, usages: [32])
        m.closed(.driver)
        m.opened(.shared, exclusive: false)
        XCTAssertEqual(take(), ["keys 1 4 [32]", "close", "open ex=false"])
        XCTAssertEqual(m.opens, 3); XCTAssertEqual(m.closes, 2)
        m.closed(.shared)
        XCTAssertEqual(m.closes, 3)
        XCTAssertNil(m.active)
    }

    func testTheLayoutVerdictComesFromTheActiveSourceOrTheSharedReaderWhenNoneIsOpen() {
        let m = mux()
        m.layoutKnown(from: .shared, false)
        m.layoutKnown(from: .driver, true)
        XCTAssertEqual(take(), ["layout false"], "none open: the shared reader's verdict, as before the mux")
        m.opened(.driver, exclusive: true); _ = take()
        m.layoutKnown(from: .shared, false)
        m.layoutKnown(from: .driver, true)
        XCTAssertEqual(take(), ["layout true"])
    }
}
