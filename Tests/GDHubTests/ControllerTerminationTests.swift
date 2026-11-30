import XCTest
@testable import GDHub

/// Phase K1, plan rule 6: Cmd-Q waits for the restore, at most 3 s. The delegate itself is one `switch` that posts to the
/// control's actor; the logic behind it is `ControllerTerminationGate` (on that actor), driven here with a fake clock and a fake
/// controller.
@ControlActor
final class ControllerTerminationTests: ControllerTakeoverTestCase {
    private var gate: ControllerTerminationGate!
    private var replies: [Bool] = []

    override func setUp() async throws {
        try await super.setUp()
        gate = ControllerTerminationGate(takeover: takeover, scheduler: clock.scheduler, deadline: 3)
        replies = []
    }

    private func requestQuit() -> ControllerTerminationGate.Decision {
        gate.requestTermination { [unowned self] in self.replies.append($0) }
    }

    func testQuitsAtOnceWhenNothingIsChanged() async throws {
        await activate()
        XCTAssertEqual(requestQuit(), .now)
        let lease = try beginLease()
        _ = await lease.perform(.readMode)
        XCTAssertEqual(requestQuit(), .now, "a lease that changed nothing does not hold the quit")
        XCTAssertEqual(replies, [])
    }

    func testWaitsForTheRestoreThenReplies() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights(allColours))
        XCTAssertEqual(requestQuit(), .later)
        XCTAssertEqual(replies, [], "not yet")
        await clock.advance(0.5)
        XCTAssertEqual(replies, [true], "the restore finished well inside the deadline")
        XCTAssertEqual(device.mode, 1)
        XCTAssertFalse(store.exists)
        await clock.advance(10)
        XCTAssertEqual(replies, [true], "the deadline timer was cancelled: one reply only")
    }

    func testRepliesAtTheDeadlineWhenTheControllerDoesNotAnswerAndKeepsTheFile() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        device.silent = true
        XCTAssertEqual(requestQuit(), .later)
        await clock.advance(2.9)
        XCTAssertEqual(replies, [], "still inside the 3 s")
        await clock.advance(0.2)
        XCTAssertEqual(replies, [true], "the app quits at the deadline")
        XCTAssertTrue(store.exists, "the file stays for the next launch")
        XCTAssertTrue(takeover.isChanged)
        await clock.advance(30)                          // the restore gives up by itself
        XCTAssertEqual(replies, [true])
        XCTAssertTrue(store.exists)
    }

    func testDoesNotWaitWhenTheControllerCannotBeReached() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        control.statusChanged(active: false)
        XCTAssertEqual(requestQuit(), .now, "waiting would not help; the file stays")
        XCTAssertTrue(store.exists)
    }

    func testDoesNotWaitOnAnotherCopysController() async throws {
        alivePids = [777]
        try writeFile(pid: 777, state: ControllerChangeState(softwareMode: true))
        takeover = await makeTakeover()
        gate = ControllerTerminationGate(takeover: takeover, scheduler: clock.scheduler, deadline: 3)
        await activate()
        XCTAssertEqual(requestQuit(), .now)
    }
}
