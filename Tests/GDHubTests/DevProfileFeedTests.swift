import XCTest
@testable import GDHub

/// How the controller's profile slot reaches Developer mode: the app passes every reading to the device, the device remembers
/// the last one and hands each to a run's tap. (What the run core does with the readings is in `DevRunCoreTests`.)
final class DevProfileFeedTests: XCTestCase {
    @MainActor
    private func device() throws -> EnvisionProDevice {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-profilefeed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return EnvisionProDevice(layout: nil, store: MappingStore(url: dir.appendingPathComponent("m.json")))
    }

    @MainActor
    func testTheDeviceRemembersTheLastReadingAndTapsEveryOneWhileARunListens() throws {
        let d = try device()
        XCTAssertNil(d.lastProfileSlot)
        d.noteProfileSlot(2)                        // before any run: remembered, nobody listens
        XCTAssertEqual(d.lastProfileSlot, 2)
        var seen: [(Int?, UInt64)] = []
        d.profileSlotTap = { slot, t in seen.append((slot, t)) }
        d.noteProfileSlot(0)
        d.noteProfileSlot(0)                        // the same value again is still a reading
        d.noteProfileSlot(nil)                      // cleared when the controller goes quiet
        XCTAssertEqual(seen.map { $0.0 }, [0, 0, nil])
        XCTAssertTrue(seen.allSatisfy { $0.1 > 0 }, "stamped on the frames' clock")
        XCTAssertTrue(seen[1].1 >= seen[0].1, "monotonic")
        XCTAssertNil(d.lastProfileSlot)
        d.profileSlotTap = nil
        d.noteProfileSlot(1)
        XCTAssertEqual(seen.count, 3)
        XCTAssertEqual(d.lastProfileSlot, 1)
    }

    @MainActor
    func testTheDeviceKnowsTheDescriptionItWasBuiltWith() throws {
        let d = try device()
        XCTAssertEqual(d.lights.profile?.slots.map(\.name), ["Blue", "Red", "Green"])
        XCTAssertEqual(d.lights.profile?.button, "profile")
    }
}
