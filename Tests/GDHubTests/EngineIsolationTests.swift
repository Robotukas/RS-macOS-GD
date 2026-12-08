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
                    "Mapping/Profiles.swift", "Mapping/ProfilesStore.swift", "Mapping/ProfileComposer.swift", "Mapping/ProfileSwitching.swift",
                    "HID/ConsumerKeyMute.swift", "Mapping/MapBlobEncoder.swift", "Mapping/EchoFilter.swift", "Mapping/KeyChord.swift",
                    "Devices/EnvisionPro/EnvisionProReport.swift", "Shared/ControllerStatus.swift", "Shared/GDHubID.swift",
                    // docs/plans/omega-plan.md V3.2-V3.3: the Xbox-protocol decoder, the G-key sources, the descriptor parser the key list is
                    // decoded with, and the description the engine reads (Engine/Omega/ is scanned with the rest of Engine/)
                    "Devices/Input/XInputPadDecoder.swift", "Devices/Input/GKeySources.swift", "Developer/HIDReportDescriptor.swift",
                    "Devices/DeviceDescription.swift",
                    // docs/plans/omega-plan.md §5 (O5a): every path a controller owns, and which controller may have a sender
                    "Mapping/DeviceFiles.swift", "Devices/ControlChannelSenders.swift",
                    // docs/plans/omega-plan.md O7b: the keys learned for a controller's learnable controls (the engine reads and watches the file)
                    "Mapping/LearnedKeys.swift",
                    // docs/plans/omega-plan.md O7d: the touch settings of a profile (the engine reads them) and the touchpad's report layout
                    "Mapping/TouchSettings.swift", "Devices/Input/TouchReport.swift",
                    // docs/plans/omega-plan.md O7d: what a controller's touchpad does per profile (the composer hands it to the engine)
                    "Mapping/TouchSettings.swift",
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
                  "EngineControllerStatus.swift",
                  // C3a: the controller side of the engine
                  "EngineControllerHost.swift", "ConsoleUser.swift", "ProfileReleaseEdge.swift",
                  // C3b: the lease in the engine and what it says over the link
                  "EngineControllerLease.swift", "EngineLeaseWire.swift",
                  // P2: the controller-hold, its values and files, and the frame-edge reader
                  "ControllerHold.swift", "ControllerHoldTypes.swift", "ControllerFrameEdges.swift",
                  // P4: the profiles, their file, the composer, and the engine's end of them
                  "Profiles.swift", "ProfilesStore.swift", "ProfileComposer.swift", "EngineProfiles.swift", "FileValueWatcher.swift",
                  // P4b, P5: the app in front, and switching
                  "FrontAppWatcher.swift", "ProfileSwitching.swift", "ProfileSwitcher.swift",
                  // Developer mode's test profiles (rows 22-24): the set and its marker file
                  "TestProfileSet.swift",
                  // The PlayStation pad (docs/plans/ps-pad-identity-plan.md): the trial, the conflict watch and the app's follow of the engine's identity
                  "PadTrial.swift", "PadConflictWatcher.swift", "PadIdentityFollow.swift",
                  // K: keys and mouse from the controls (Engine/Keys/, scanned with the rest of Engine/) and the chord model they share
                  "KeyChord.swift", "KeyCodes.swift", "OutputEventSink.swift", "CGEventSink.swift", "StickMath.swift", "HeldJournal.swift",
                  "OutputPoster.swift", "OutputRouter.swift",
                  // D8: the driver's keyboard and mouse (identities and reports, the sink, the devices; Engine/Keys/)
                  "DriverHIDIdentities.swift", "DriverHIDSink.swift", "KeyDevices.swift",
                  // O3a (docs/plans/omega-plan.md V3.10): the arbiter, the Omega's pad, its two readers, their backend, presence and the leases
                  "PadArbiter.swift", "OmegaPad.swift", "OmegaPadParts.swift", "XInputPresence.swift", "XInputInterfaceReader.swift",
                  "XInputUSBHostBackend.swift", "KeyListReader.swift", "EnginePadEffects.swift", "EngineInterfaceLeases.swift",
                  "XInputPadDecoder.swift", "GKeySources.swift", "HIDReportDescriptor.swift", "DeviceDescription.swift",
                  // O5a: the per-device paths and the control-channel senders
                  "DeviceFiles.swift", "ControlChannelSenders.swift",
                  // O3c: the input mirror (its wire, the engine's mirror and its subscriptions)
                  "EngineInputMirrorWire.swift", "InputMirror.swift", "EngineInputMirrors.swift",
                  // O7b: the learned keys of a controller's learnable controls
                  "LearnedKeys.swift"] {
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

    /// C3a: the engine's interface 4 endpoint sends only through the one output-report function the control's sender uses
    /// (`sendOutputReport`): exactly one output-report call in the code of the file (comments are not code), inside that function,
    /// output type only, no feature report, no seize. (C2 had no output call at all.)
    func testInterfaceFourReaderSendsOnlyThroughTheOneSenderFunction() throws {
        let text = try String(contentsOf: root.appendingPathComponent("Engine/InterfaceFourReader.swift"), encoding: .utf8)
        let code = text.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
            raw.components(separatedBy: "//").first ?? ""
        }
        let calls = code.enumerated().filter { $0.element.contains("SetReport") }
        XCTAssertEqual(calls.count, 1, "one output-report call in the file: \(calls.map { $0.offset + 1 })")
        let at = try XCTUnwrap(calls.first?.offset)
        let function = code[...at].last { $0.contains("func ") } ?? ""
        XCTAssertTrue(function.contains("func sendOutputReport"), "the call sits in `sendOutputReport`, found in: \(function)")
        XCTAssertTrue(code.joined(separator: "\n").contains("@ControlActor"), "it runs on the control's actor")
        XCTAssertEqual(code.filter { $0.contains("kIOHIDReportTypeOutput") }.count, 1)
        XCTAssertFalse(text.contains("GetReport"))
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
        // C3: the sender writes to the reference this reader opened.
        XCTAssertTrue(text.contains("sendDevice.withLock { $0 = own }"))
        XCTAssertFalse(text.contains("sendDevice.withLock { $0 = device }"))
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

extension EngineIsolationTests {
    /// P4b: the front-app source uses CoreGraphics, CoreFoundation and Darwin and nothing of the app's frameworks: no AppKit, no `NSWorkspace`
    /// or `NSRunningApplication`, and it never runs on the pad's queue.
    func testTheFrontAppSourceImportsOnlyCoreGraphicsCoreFoundationAndDarwin() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Engine/FrontAppWatcher.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        let imports = text.split(separator: "\n").filter { $0.hasPrefix("import ") }.map(String.init)
        XCTAssertEqual(Set(imports), ["import Foundation", "import CoreGraphics", "import CoreFoundation", "import Darwin"])
        for token in ["NSRunningApplication", "NSWorkspace", "AppKit", "vhidQueue", "DispatchQueue.main", "CGWindowListCreateImage"] {
            let code = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.components(separatedBy: "//").first ?? "" }
            XCTAssertFalse(code.contains { $0.contains(token) }, "FrontAppWatcher.swift uses \(token)")
        }
    }
}
