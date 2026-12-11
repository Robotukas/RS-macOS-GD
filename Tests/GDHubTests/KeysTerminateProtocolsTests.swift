import XCTest
@testable import GDHub

/// K2f finding 1 (client half): terminate goes out after a hello whatever protocol the keys driver answers (build 27 answers 1, a later one may answer 3),
/// which every other call still refuses. Only an authorization refusal stops it. The hello is a fake; nothing is opened.
final class KeysTerminateProtocolsTests: XCTestCase {
    private func run(answer protocolAnswer: UInt64, anyProtocol: Bool, helloKr: Int32 = 0) -> (reply: KeysProbeReply, ran: Int) {
        var ran = 0
        let reply = KeysProbeClient.greeted(hello: { (helloKr, helloKr == 0 ? [protocolAnswer, 27] : []) },
                                            then: { ran += 1; return KeysProbeReply(kr: 0) }, anyProtocol: anyProtocol)
        return (reply, ran)
    }

    func testTerminateIsSentAfterAHelloOfProtocol1And2And3() {
        for answered: UInt64 in [1, 2, 3] {
            let r = run(answer: answered, anyProtocol: true)
            XCTAssertTrue(r.reply.ok, "protocol \(answered)"); XCTAssertEqual(r.ran, 1, "protocol \(answered): terminate was sent")
        }
    }

    func testEveryOtherCallStillRefusesAnotherProtocol() {
        XCTAssertEqual(run(answer: 2, anyProtocol: false).ran, 1)
        for answered: UInt64 in [1, 3] {
            let r = run(answer: answered, anyProtocol: false)
            XCTAssertEqual(r.ran, 0); XCTAssertFalse(r.reply.ok); XCTAssertTrue(r.reply.note?.contains("protocol \(answered)") ?? false)
        }
    }

    func testOnlyAnAuthorizationRefusalStopsATerminate() {
        let refused = run(answer: 0, anyProtocol: true, helloKr: Int32(bitPattern: 0xE000_02E2))
        XCTAssertEqual(refused.ran, 0); XCTAssertFalse(refused.reply.ok); XCTAssertTrue(refused.reply.note?.contains("not signed") ?? false)
        let other = run(answer: 0, anyProtocol: true, helloKr: Int32(bitPattern: 0xE000_02C7))
        XCTAssertEqual(other.ran, 1, "any other hello trouble still lets the terminate go out")
        XCTAssertEqual(run(answer: 0, anyProtocol: false, helloKr: Int32(bitPattern: 0xE000_02C7)).ran, 0, "but never another call")
    }

    func testTheClientsTerminateUsesItsOwnCallAndTheRestUseTheOther() {
        var seen: [String] = []
        let client = KeysProbeClient(call: { s, _, _, _ in seen.append("call \(s)"); return KeysProbeReply(kr: 0) },
                                     terminateCall: { s, _, _, _ in seen.append("terminate \(s)"); return KeysProbeReply(kr: 0) })
        _ = client.terminate(); _ = client.disarm()
        XCTAssertEqual(seen, ["terminate \(KeysProbeProtocol.Selector.terminate)", "call \(KeysProbeProtocol.Selector.disarm)"])
    }
}
