import XCTest
@testable import GDHub

/// The owner (2026-12-10, a screenshot with arrows at the sidebar row and the status line): "when controller is connected it should show is
/// Connected". The engine's word on the controller (on, asleep) is shown while the receiver is plugged in; otherwise the USB watch's words.
@MainActor
final class ListedDeviceConnectedTests: XCTestCase {
    private let omega = DeviceRegistry.listed[0]

    private func device() -> ListedDevice {
        ListedDevice(description: omega, layout: nil)          // no layout: no store, nothing read or written
    }

    func testConnectedAndAsleepComeFromTheEngineWhileTheReceiverIsPluggedIn() {
        let d = device()
        d.status = .pluggedIn(role: "pcMode")
        XCTAssertEqual(d.shownLabel, "Receiver plugged in", "no engine word: the USB watch's words")
        d.receive(engineControllerStatus: "active")
        XCTAssertEqual(d.shownLabel, "Connected")
        d.receive(engineControllerStatus: "asleep")
        XCTAssertEqual(d.shownLabel, "Asleep")
        d.receive(engineControllerStatus: "disconnected")
        XCTAssertEqual(d.shownLabel, "Receiver plugged in", "controller off: the receiver alone")
        d.receive(engineControllerStatus: nil)
        XCTAssertEqual(d.shownLabel, "Receiver plugged in")
    }

    func testTheEnginesWordIsNotShownWithoutTheReceiver() {
        let d = device()
        d.receive(engineControllerStatus: "active")
        d.status = .disconnected
        XCTAssertEqual(d.shownLabel, "Disconnected")
        XCTAssertNil(d.shownController)
    }
}
