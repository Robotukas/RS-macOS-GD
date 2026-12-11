import XCTest
@testable import GDHub

/// K2c of docs/plans/omega-keys-driver-plan.md: the descriptor guard, the key-list decode and the touch compare, moved out of `KeyListReader` into a value
/// both sources use (`KeyboardReportDecoding`), and the proof that a report decodes the same through both: the shared reader (macOS's callback) and the
/// driver's feed. The reports are K1's own: report 1 (17 bytes, the key list) and report 2 (15 bytes, the touch).
final class KeyboardReportDecodingTests: XCTestCase {
    private let q = DispatchQueue(label: "t")

    func testThePinnedDescriptorIsTheOnlyOneDecoded() throws {
        let data = KeysFixtures.descriptorData()
        XCTAssertTrue(KeyboardReportDecoding.isPinned(data, sha256: KeysFixtures.keyList.descriptorSHA256))
        XCTAssertTrue(KeyboardReportDecoding.isPinned(data, sha256: KeysFixtures.keyList.descriptorSHA256.uppercased()), "case is ignored")
        XCTAssertEqual(KeyboardReportDecoding.sha256Hex(data), KeyListReader.sha256Hex(data), "the reader's own hash is this one")
        let d = try KeysFixtures.decoding()
        XCTAssertNotNil(d.touchLayout)
        XCTAssertEqual(d.touchReportID, 2); XCTAssertEqual(d.touchLength, 15)
        XCTAssertTrue(d.watchesKeys(reportID: 1)); XCTAssertTrue(d.watchesKeys(reportID: 3)); XCTAssertFalse(d.watchesKeys(reportID: 2))
        var other = data
        other[other.count - 2] ^= 1
        XCTAssertEqual(KeyboardReportDecoding.make(descriptor: other, pin: KeysFixtures.pin, sources: KeysFixtures.sources).failureValue, .notThePinnedDescriptor)
        XCTAssertEqual(KeyboardReportDecoding.make(descriptor: nil, pin: KeysFixtures.pin, sources: KeysFixtures.sources).failureValue, .notThePinnedDescriptor)
        XCTAssertEqual(KeyboardReportDecoding.make(descriptor: Data(), pin: KeysFixtures.pin, sources: KeysFixtures.sources).failureValue, .notThePinnedDescriptor)
        XCTAssertEqual(KeyboardReportDecoding.make(descriptor: data, pin: KeysFixtures.pin, sources: []).failureValue, .noKeyReport,
                       "pinned, but no G-key source: the description and the descriptor disagree")
        XCTAssertTrue(KeyboardReportDecoding.make(descriptor: data, pin: KeysFixtures.pin, sources: []).isPinned)
        XCTAssertFalse(KeyboardReportDecoding.make(descriptor: other, pin: KeysFixtures.pin, sources: KeysFixtures.sources).isPinned)
    }

    func testTheKeyListDecodesGKeysAndEveryKeyDown() throws {
        let d = try KeysFixtures.decoding()
        let one = try XCTUnwrap(d.keys(reportID: 1, bytes: KeysFixtures.keyReport([0x1E])))
        XCTAssertEqual(one.bits, 0b1); XCTAssertEqual(one.keys, [0x1E])
        let two = try XCTUnwrap(d.keys(reportID: 1, bytes: KeysFixtures.keyReport([0x1E, 0x68])))
        XCTAssertEqual(two.bits, 0b1); XCTAssertEqual(two.keys, [0x1E, 0x68], "the learned controls' keys are seen as the G-keys are")
        XCTAssertEqual(try XCTUnwrap(d.keys(reportID: 3, bytes: KeysFixtures.consumerReport(0x02))).bits, 0b00010, "G2's factory volume key")
        XCTAssertNil(d.keys(reportID: 2, bytes: KeysFixtures.touchReport()), "the touch report is not a key report")
    }

    func testTheTouchIsDecodedOnlyWhenABytThatMattersChanged() throws {
        var d = try KeysFixtures.decoding()
        func change(_ bytes: [UInt8]) -> TouchSample? { bytes.withUnsafeBufferPointer { d.touchChange($0) } }
        XCTAssertNotNil(change(KeysFixtures.touchReport()), "the first report differs from the all-zero start")
        XCTAssertNil(change(KeysFixtures.touchReport()), "identical: no decode, no call")
        var scan = KeysFixtures.touchReport(); scan[11] = 9; scan[12] = 9; scan[13] = 1
        XCTAssertNil(change(scan), "the scan-time counter and the contact count are never a change")
        let finger = try XCTUnwrap(change(KeysFixtures.touchReport((784, 540))))
        XCTAssertEqual(finger.first, TouchFinger(down: true, id: 2, x: 784, y: 540))
        XCTAssertNil(change(Array(KeysFixtures.touchReport((784, 540)).prefix(10))), "too short: not decoded")
        d.resetTouch()
        XCTAssertNotNil(change(KeysFixtures.touchReport()), "a new claim starts from nothing")
    }

    func testNewSourcesAreReadFromTheNextReport() throws {
        var d = try KeysFixtures.decoding()
        XCTAssertEqual(d.keys(reportID: 1, bytes: KeysFixtures.keyReport([0x6C]))?.bits, 0, "F21 is nobody's key yet")
        var learned = LearnedKeys()
        let groups = KeysFixtures.omega.learnableGroups
        _ = groups
        learned = LearnedKeys(keys: ["g3": 0x6C])
        d.setSources(GKeySources.derive(from: KeysFixtures.omega, learned: learned))
        XCTAssertEqual(d.keys(reportID: 1, bytes: KeysFixtures.keyReport([0x6C]))?.bits, 0b00100, "F21 is G3's now")
    }

    // MARK: K1's reports through both sources

    private func sharedReader() throws -> (KeyListReader, keys: () -> [String], touches: () -> [TouchSample]) {
        let cfg = KeyListReader.Config(vendorId: 0x1b1c, productId: 0x3a2a, usagePage: KeysFixtures.keyList.usagePage, usage: KeysFixtures.keyList.usage,
                                       keyListReportID: KeysFixtures.keyList.reportID, descriptorSHA256: KeysFixtures.keyList.descriptorSHA256,
                                       sources: KeysFixtures.sources, touch: KeysFixtures.keyList.touch)
        let reader = KeyListReader(queue: q, config: cfg)
        reader.install(decoding: try KeysFixtures.decoding())
        var keys: [String] = [], touches: [TouchSample] = []
        reader.onKeys = { id, bits, usages in keys.append("\(id):\(bits):\(usages)") }
        reader.onTouch = { touches.append($0) }
        return (reader, { keys }, { touches })
    }

    private func feed() throws -> (DriverKeyboardFeed, keys: () -> [String], touches: () -> [TouchSample]) {
        let feed = DriverKeyboardFeed(pin: KeysFixtures.pin, sources: KeysFixtures.sources)
        feed.setDescriptor(KeysFixtures.descriptorData())
        var keys: [String] = [], touches: [TouchSample] = []
        feed.onKeys = { id, bits, usages in keys.append("\(id):\(bits):\(usages)") }
        feed.onTouch = { touches.append($0) }
        feed.setHeld(true)
        return (feed, { keys }, { touches })
    }

    func testReport1AndReport2DecodeTheSameThroughBothSources() throws {
        let (reader, sharedKeys, sharedTouches) = try sharedReader()
        let (feed, feedKeys, feedTouches) = try feed()
        let r1 = KeysFixtures.keyReport([0x1E])                                   // 17 bytes, G1's digit down
        let r2 = KeysFixtures.touchReport((784, 540))                             // 15 bytes, one finger down
        XCTAssertEqual(r1.count, 17); XCTAssertEqual(r2.count, 15)
        var b1 = r1, b2 = r2
        b1.withUnsafeMutableBufferPointer { reader.handle(reportID: 1, report: $0.baseAddress!, length: 17) }
        b2.withUnsafeMutableBufferPointer { reader.handle(reportID: 2, report: $0.baseAddress!, length: 15) }
        feed.receive(KeysFixtures.push(reportID: 1, r1, sequence: 1))
        feed.receive(KeysFixtures.push(reportID: 2, r2, sequence: 2))
        XCTAssertEqual(sharedKeys(), ["1:1:[30]"])
        XCTAssertEqual(feedKeys(), sharedKeys(), "the key list: the same G-key bits and the same usages")
        XCTAssertEqual(sharedTouches().count, 1)
        XCTAssertEqual(feedTouches(), sharedTouches(), "the touch: the same finger")
        XCTAssertEqual(feedTouches().first?.first, TouchFinger(down: true, id: 2, x: 784, y: 540))
        // The same report again: neither source says anything (the compare is the same code); a release says the same through both.
        b2.withUnsafeMutableBufferPointer { reader.handle(reportID: 2, report: $0.baseAddress!, length: 15) }
        feed.receive(KeysFixtures.push(reportID: 2, r2, sequence: 3))
        XCTAssertEqual(sharedTouches().count, 1); XCTAssertEqual(feedTouches().count, 1)
        var up = KeysFixtures.keyReport()
        up.withUnsafeMutableBufferPointer { reader.handle(reportID: 1, report: $0.baseAddress!, length: 17) }
        feed.receive(KeysFixtures.push(reportID: 1, up, sequence: 4))
        XCTAssertEqual(sharedKeys(), ["1:1:[30]", "1:0:[]"]); XCTAssertEqual(feedKeys(), sharedKeys())
    }
}

extension Result {
    /// The failure, or nil (a test's shorthand).
    var failureValue: Failure? { if case .failure(let f) = self { return f }; return nil }
}
