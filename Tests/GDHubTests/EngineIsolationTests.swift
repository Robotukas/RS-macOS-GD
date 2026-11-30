import XCTest
@testable import GDHub

/// The engine must never create an application object or join RunningBoard (engine-agent-plan §3.4): a source scan of
/// the engine files and the shared files they use. The control channel (`EnvisionProControl`, `ControlActor`), the takeover
/// guard and what it reads (`ControllerTakeover`, `ControllerInflight`, `ProcessLiveness`, `HardwareDescription`,
/// `LightsDescription`) are scanned too: they move into the engine in C3 of the controller-in-engine plan, and they already run
/// on their own actor in the app.
final class EngineIsolationTests: XCTestCase {
    private static let forbidden = ["import SwiftUI", "import AppKit", "import GameController", "@MainActor",
                                    "NSApplication", "NSApp", "NSWorkspace", "beginActivity", "PadActivity"]

    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GDHub")
    }

    private func swiftFiles(in dir: URL) -> [URL] {
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
        return (e?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    }

    private func files() -> [URL] {
        var urls = swiftFiles(in: root.appendingPathComponent("Engine"))
        urls += swiftFiles(in: root.appendingPathComponent("Output/VirtualPad"))
        for rel in ["Output/VirtualHID/DextClient.swift", "Output/VirtualHID/DextControlling.swift",
                    "Output/VirtualHID/DextProtocol.swift", "Output/VirtualHID/DextStatusPoller.swift",
                    "Output/VirtualHID/HIDReportSizer.swift", "Mapping/ControlMapping.swift", "Mapping/MappingStore.swift",
                    "HID/ConsumerKeyMute.swift", "Mapping/MapBlobEncoder.swift", "Mapping/EchoFilter.swift",
                    "Devices/EnvisionPro/EnvisionProReport.swift", "Shared/ControllerStatus.swift", "Shared/GDHubID.swift",
                ] + Self.controllerFiles {
            urls.append(root.appendingPathComponent(rel))
        }
        return urls
    }

    /// The controller's channel and guard, as they will be in the engine (controller-in-engine-plan, C3).
    private static let controllerFiles = [
        "Devices/EnvisionPro/ControlActor.swift", "Devices/EnvisionPro/EnvisionProControl.swift",
        "Devices/EnvisionPro/ControllerTakeover.swift", "Devices/EnvisionPro/ControllerInflight.swift",
        "Devices/EnvisionPro/ProcessLiveness.swift", "Mapping/HardwareDescription.swift", "Mapping/LightsDescription.swift",
    ]

    func testEngineFilesExistAndAreScanned() {
        let names = Set(files().map(\.lastPathComponent))
        for n in ["EngineMain.swift", "EngineService.swift", "EngineCore.swift", "GamepadHIDReader.swift",
                  "ControllerPresence.swift", "PowerObserver.swift", "ThrottleCheck.swift", "MappingWatcher.swift",
                  "DextClient.swift", "VirtualPadSink.swift", "ControlMapping.swift",
                  "ConsumerKeyMute.swift", "MapBlobEncoder.swift", "EchoFilter.swift",
                  "ControlActor.swift", "EnvisionProControl.swift", "ControllerTakeover.swift", "ControllerInflight.swift",
                  "ProcessLiveness.swift", "HardwareDescription.swift", "LightsDescription.swift",
                  // C2: the link and interface 4 (every file under Engine/ is scanned, IPC/ included)
                  "EngineIPC.swift", "EngineRouter.swift", "EngineLinkHost.swift", "EngineXPCListener.swift", "ConnectionScopedState.swift",
                  "EnginePeer.swift", "PeerRequirement.swift", "IPCSupport.swift", "InterfaceFourReader.swift",
                  "EngineControllerStatus.swift"] {
            XCTAssertTrue(names.contains(n), "\(n) is not in the scanned set")
        }
    }

    func testNoForbiddenTokens() throws {
        for url in files() {
            let text = try String(contentsOf: url, encoding: .utf8)
            for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = raw.components(separatedBy: "//").first ?? ""          // comments may name the rules
                for token in Self.forbidden where code.contains(token) {
                    XCTFail("\(url.lastPathComponent):\(i + 1) contains \"\(token)\"")
                }
            }
        }
    }

    /// The control channel and the takeover have no UI state and no main thread in them (the screens read a copy,
    /// `ControllerStatusModel`, that their status sinks feed). The engine list above bans the main actor's attribute; these are what else would tie it to the app.
    func testControlChannelHasNoUIStateAndNoMainThread() throws {
        let extra = ["import Combine", "import SwiftUI", "@Published", "ObservableObject", "RunLoop.main", "DispatchQueue.main",
                     "MainActor", "Timer("]
        for rel in Self.controllerFiles {
            let url = root.appendingPathComponent(rel)
            let text = try String(contentsOf: url, encoding: .utf8)
            for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                // `Timer(` is Foundation's timer; a name that ends in it (`cancelHeartbeatTimer(`) is not.
                let code = (raw.components(separatedBy: "//").first ?? "")
                    .replacingOccurrences(of: "[A-Za-z0-9_]Timer\\(", with: "", options: .regularExpression)
                for token in extra where code.contains(token) {
                    XCTFail("\(url.lastPathComponent):\(i + 1) contains \"\(token)\"")
                }
            }
        }
    }

    /// `ControlActor.swift` imports nothing but Foundation and Dispatch (it moves into the engine as it is).
    func testControlActorFileImportsOnlyFoundationAndDispatch() throws {
        let text = try String(contentsOf: root.appendingPathComponent("Devices/EnvisionPro/ControlActor.swift"), encoding: .utf8)
        let imports = text.split(separator: "\n").filter { $0.hasPrefix("import ") }.map(String.init)
        XCTAssertEqual(imports.sorted(), ["import Dispatch", "import Foundation"])
    }

    /// The process-liveness helpers (shared by the in-flight file and Developer mode's run marker) import Foundation only.
    func testProcessLivenessImportsOnlyFoundation() throws {
        let text = try String(contentsOf: root.appendingPathComponent("Devices/EnvisionPro/ProcessLiveness.swift"), encoding: .utf8)
        let imports = text.split(separator: "\n").filter { $0.hasPrefix("import ") }.map(String.init)
        XCTAssertEqual(imports, ["import Foundation"])
    }

    /// The takeover and its file import Foundation and `os` only: no Combine, no AppKit.
    func testTakeoverFilesImportOnlyFoundationAndOS() throws {
        for rel in ["Devices/EnvisionPro/ControllerTakeover.swift", "Devices/EnvisionPro/ControllerInflight.swift"] {
            let text = try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
            let imports = text.split(separator: "\n").filter { $0.hasPrefix("import ") }.map(String.init)
            XCTAssertTrue(Set(imports).isSubset(of: ["import Foundation", "import os"]), "\(rel): \(imports)")
        }
    }

    /// C2: the engine's interface 4 reader receives and sends nothing: no output-report call anywhere in the file (the plain
    /// text, comments included, so even a mention would show).
    func testInterfaceFourReaderHasNoSetReport() throws {
        let text = try String(contentsOf: root.appendingPathComponent("Engine/InterfaceFourReader.swift"), encoding: .utf8)
        XCTAssertFalse(text.contains("SetReport"))
        XCTAssertFalse(text.contains("kIOHIDReportTypeOutput"))
        XCTAssertFalse(text.contains("kIOHIDReportTypeFeature"))
        XCTAssertFalse(text.contains("SeizeDevice"), "never seized")
        XCTAssertTrue(text.contains("kIOHIDOptionsTypeNone"), "opened non-exclusively")
        XCTAssertTrue(text.contains("IOHIDManagerSetDispatchQueue") || text.contains("IOHIDDeviceSetDispatchQueue"), "on its own queue, no run loop")
        XCTAssertFalse(text.contains("ScheduleWithRunLoop"))
    }

    /// The C2 install of 2026-11-30 crashed the engine at launch: IOKit asserts "Device has already been activated/cancelled"
    /// when a callback is registered on the device reference the activated manager hands out. Every per-device call goes to
    /// the reader's own reference (`own`, from IOHIDDeviceCreate), never to the manager's `device`.
    func testInterfaceFourReaderSchedulesItsOwnDeviceReference() throws {
        let text = try String(contentsOf: root.appendingPathComponent("Engine/InterfaceFourReader.swift"), encoding: .utf8)
        XCTAssertTrue(text.contains("IOHIDDeviceCreate(kCFAllocatorDefault, IOHIDDeviceGetService(device))"))
        for call in ["IOHIDDeviceOpen(", "IOHIDDeviceRegisterInputReportCallback(", "IOHIDDeviceSetDispatchQueue(",
                     "IOHIDDeviceSetCancelHandler(", "IOHIDDeviceActivate("] {
            XCTAssertFalse(text.contains(call + "device"), "\(call) on the manager's reference")
            XCTAssertTrue(text.contains(call + "own"), "\(call) on the reader's own reference")
        }
    }

    /// C2: the link runs on its own queue and the actor: no main thread, no main run loop, never the pad's queue.
    func testLinkFilesUseNeitherTheMainThreadNorVhidQueue() throws {
        let banned = ["vhidQueue", "RunLoop.main", "DispatchQueue.main", "CFRunLoopGetMain", "MainActor", "dispatchMain"]
        for url in swiftFiles(in: root.appendingPathComponent("Engine/IPC")) + [root.appendingPathComponent("Engine/InterfaceFourReader.swift"),
                                                                                    root.appendingPathComponent("Engine/EngineControllerStatus.swift")] {
            let text = try String(contentsOf: url, encoding: .utf8)
            for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = raw.components(separatedBy: "//").first ?? ""
                for token in banned where code.contains(token) { XCTFail("\(url.lastPathComponent):\(i + 1) contains \"\(token)\"") }
            }
        }
    }

    /// C2: the engine-side link files import system frameworks only (Foundation, os, Security, IOKit): no UI, no Combine.
    func testLinkFilesImportNoUIFrameworks() throws {
        let allowed: Set<String> = ["import Foundation", "import os", "import Security", "import IOKit", "import IOKit.hid"]
        for url in swiftFiles(in: root.appendingPathComponent("Engine/IPC")) + [root.appendingPathComponent("Engine/InterfaceFourReader.swift"),
                                                                                    root.appendingPathComponent("Engine/EngineControllerStatus.swift")] {
            let text = try String(contentsOf: url, encoding: .utf8)
            let imports = text.split(separator: "\n").filter { $0.hasPrefix("import ") }.map(String.init)
            XCTAssertTrue(Set(imports).isSubset(of: allowed), "\(url.lastPathComponent): \(imports)")
        }
    }
}
