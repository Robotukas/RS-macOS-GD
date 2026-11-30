import XCTest
import Security
@testable import GDHub

/// The wire of the engine link and the requirement both ends set on the connection.
final class EngineIPCTests: XCTestCase {
    private func roundTrip<T: Codable & Equatable>(_ v: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try EngineIPC.encode(v)
        XCTAssertEqual(try EngineIPC.decode(T.self, from: data), v, file: file, line: line)
    }

    func testEveryCommandRoundTrips() throws {
        try roundTrip(EngineCommand.hello(ipcVersion: 1))
        try roundTrip(EngineCommand.readStatus)
        try roundTrip(EngineCommand.controllerOp(opID: "op-1", name: "restore", deadlineSeconds: 10))
    }

    func testCommandKinds() {
        XCTAssertEqual(EngineCommand.hello(ipcVersion: 1).kind, .hello)
        XCTAssertEqual(EngineCommand.readStatus.kind, .read)
        XCTAssertEqual(EngineCommand.controllerOp(opID: "a", name: "b", deadlineSeconds: 1).kind, .operation)
    }

    func testRepliesRoundTrip() throws {
        var status = EngineControllerStatus()
        status.pid = 12; status.linkUp = true; status.interfaceFour.phase = .open; status.interfaceFour.replies = 5
        let hello = EngineHello(ipcVersion: 1, instance: EngineInstanceID(pid: 9, startedAtMs: 123), mayChangeController: true)
        try roundTrip(EngineReply(ok: true, hello: hello))
        try roundTrip(EngineReply(ok: true, accepted: true, opID: "x"))
        try roundTrip(EngineReply(ok: true, status: status))
        try roundTrip(EngineReply.failure("nope"))
    }

    func testEventsRoundTrip() throws {
        try roundTrip(EngineEvent.operationFinished(opID: "a", ok: true, detail: nil))
        try roundTrip(EngineEvent.operationFinished(opID: "a", ok: false, detail: "deadline"))
    }

    func testAnUnknownCommandDoesNotDecode() {
        XCTAssertThrowsError(try EngineIPC.decode(EngineCommand.self, from: Data(#"{"launchRockets":{}}"#.utf8)))
        XCTAssertThrowsError(try EngineIPC.decode(EngineCommand.self, from: Data("not json".utf8)))
    }

    func testAReplyWithMissingOptionalKeysDecodesWithDefaults() throws {
        let r = try EngineIPC.decode(EngineReply.self, from: Data(#"{"ok":true}"#.utf8))
        XCTAssertEqual(r, EngineReply(ok: true))
    }

    func testTheWireUsesSortedKeysSoItIsStable() throws {
        let s = String(decoding: try EngineIPC.encode(EngineReply(ok: true, accepted: true, opID: "z")), as: UTF8.self)
        XCTAssertEqual(s, #"{"accepted":true,"ok":true,"opID":"z"}"#)
    }

    func testTheNamesComeFromGDHubIDAndMatchThePlist() throws {
        XCTAssertEqual(EngineIPC.machService, GDHubID.engineMachService)
        XCTAssertEqual(EngineAgent.label, GDHubID.engineLabel)
        XCTAssertEqual(EngineMain.label, GDHubID.engineLabel)
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Xcode/Engine/com.interlinked.gdhub.engine.plist")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        let mach = plist?["MachServices"] as? [String: Any]
        XCTAssertNotNil(mach?[GDHubID.engineMachService], "the plist declares the Mach service the link connects to")
        XCTAssertEqual(plist?["Label"] as? String, GDHubID.engineLabel)
    }

    // MARK: Instance id

    func testTheCurrentInstanceIsThisProcessAndItsStartTime() {
        let i = EngineInstanceID.current()
        XCTAssertEqual(i.pid, getpid())
        XCTAssertGreaterThan(i.startedAtMs, 1_600_000_000_000)
        XCTAssertEqual(i, EngineInstanceID.current(), "stable for the life of the process")
        XCTAssertEqual(i.description, "\(i.pid)-\(i.startedAtMs)")
        XCTAssertNotEqual(i, EngineInstanceID(pid: i.pid, startedAtMs: i.startedAtMs + 5000), "a reused pid is another instance")
    }

    // MARK: Peer requirement

    func testTheRequirementIsBuiltFromTheTeamAndTheIdentifierOfTheSignature() {
        let info: [String: Any] = [kSecCodeInfoTeamIdentifier as String: "79XF6HYX8A", kSecCodeInfoIdentifier as String: "com.interlinked.gdhub"]
        XCTAssertEqual(PeerRequirement.outcome(signingInfo: info),
                       .requirement(#"anchor apple generic and certificate leaf[subject.OU] = "79XF6HYX8A" and identifier "com.interlinked.gdhub""#))
    }

    func testAnotherTeamGetsItsOwnRequirement() {
        let info: [String: Any] = [kSecCodeInfoTeamIdentifier as String: "ABCDE12345", kSecCodeInfoIdentifier as String: "com.rsugd.gdhub"]
        XCTAssertEqual(PeerRequirement.outcome(signingInfo: info),
                       .requirement(#"anchor apple generic and certificate leaf[subject.OU] = "ABCDE12345" and identifier "com.rsugd.gdhub""#))
    }

    func testAnUnsignedOrAdHocBinaryHasNoRequirement() {
        guard case .skipped(let why) = PeerRequirement.outcome(signingInfo: [kSecCodeInfoIdentifier as String: "a.b"]) else {
            return XCTFail("no team id must skip")
        }
        XCTAssertTrue(why.contains("team"))
        XCTAssertEqual(PeerRequirement.outcome(signingInfo: [:]), .skipped("the binary has no team identifier (unsigned or ad hoc)"))
        XCTAssertEqual(PeerRequirement.outcome(signingInfo: [kSecCodeInfoTeamIdentifier as String: "79XF6HYX8A"]),
                       .skipped("the binary has no signing identifier"))
    }

    func testCharactersThatCouldBreakOutOfTheQuotesAreNotAccepted() {
        for bad in ["79XF\" or true", "A B", "é", ""] {
            let info: [String: Any] = [kSecCodeInfoTeamIdentifier as String: bad, kSecCodeInfoIdentifier as String: "com.x.y"]
            guard case .skipped = PeerRequirement.outcome(signingInfo: info) else { return XCTFail("\(bad) was accepted") }
        }
        let info: [String: Any] = [kSecCodeInfoTeamIdentifier as String: "79XF6HYX8A", kSecCodeInfoIdentifier as String: "a\"b"]
        guard case .skipped = PeerRequirement.outcome(signingInfo: info) else { return XCTFail("quote in the identifier was accepted") }
    }

    /// Under SwiftPM the test binary is ad hoc signed (or unsigned): the answer is "skipped", with the reason for the log. A signed
    /// test host would get a requirement that it satisfies itself.
    func testTheRequirementForTheRunningBinaryIsSkippedWhenItIsNotSignedByATeam() {
        switch PeerRequirement.forSelf() {
        case .skipped(let why): XCTAssertFalse(why.isEmpty)
        case .requirement(let text): XCTAssertTrue(text.hasPrefix("anchor apple generic and certificate leaf[subject.OU] = "))
        }
    }
}
