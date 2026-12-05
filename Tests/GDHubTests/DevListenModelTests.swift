import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// The `listen` step kind in the template model (docs/plans/omega-plan.md §8): its words, defaults and validation, `expect.learnNoise`,
/// the new attempt and header keys left out of a file when absent, and the old `noPressSeconds` meaning for listen steps.
final class DevListenModelTests: XCTestCase {
    private typealias F = ListenFixtures
    private let layout = ControlLayout.loadFromBundle()!

    func testAListenStepTakesNoControlsAndRunsTenSecondsByDefault() {
        XCTAssertEqual(DevKind.listen.defaultSeconds, 10)
        XCTAssertFalse(DevKind.listen.isDialogue, "it has a gate and a window, unlike a question")
        let s = DevStep(id: "l", kind: .listen, title: "T")
        XCTAssertEqual(s.effectiveSeconds, 10)
        XCTAssertEqual(DevStep(id: "l", kind: .listen, title: "T", seconds: 500).effectiveSeconds, DevTemplate.maxSeconds)
        XCTAssertEqual(DevStep(id: "l", kind: .listen, title: "T", seconds: 0).effectiveSeconds, 1)
        XCTAssertEqual(DevKind.listen.fitsDescription, "no control")
        XCTAssertFalse(DevKind.listen.fits(.button))
    }

    func testAListeningTemplateOfAskAndListenStepsIsValid() {
        XCTAssertEqual(DevTemplate.listeningKinds, [.ask, .listen])
        XCTAssertEqual(F.template([F.ask(), F.listen(), F.listen("b", learn: true), F.listen("c", noPress: 5)]).validate(layout: nil), [])
    }

    func testAListenStepIsRefusedOutsideAListeningTemplateAndWithControls() {
        let plain = DevTemplate(id: "plain", title: "Plain", steps: [DevStep(id: "l", kind: .listen, title: "L")])
        XCTAssertEqual(plain.validate(layout: layout), ["plain.json step 1: a listen step belongs to a listening template (one with a match block)"])
        var withControl = F.listen()
        withControl.controls = ["a"]
        let errors = F.template([withControl]).validate(layout: nil)
        XCTAssertEqual(errors.first, "listen-test.json step 1: a listen step takes no controls")
        XCTAssertFalse(errors.contains { $0.contains("needs at least one control") })
    }

    func testLearnNoiseAndNoPressSecondsAreChecked() {
        var wrongKind = F.ask(); wrongKind.expect?.learnNoise = true
        XCTAssertEqual(F.template([wrongKind]).validate(layout: nil), ["listen-test.json step 1: expect learnNoise only applies to listen steps"])
        let both = F.listen("l", learn: true, noPress: 5)
        XCTAssertEqual(F.template([both]).validate(layout: nil), ["listen-test.json step 1: a learnNoise step records from its start; noPressSeconds is ignored"])
        XCTAssertEqual(F.template([F.listen("l", noPress: 0)]).validate(layout: nil),
                       ["listen-test.json step 1: expect noPressSeconds 0 must be between 1 and 120"])
        var record = DevStep(id: "r", kind: .digital, controls: ["a"], title: "R")
        var e = DevExpect(); e.noPressSeconds = 3; record.expect = e
        XCTAssertEqual(DevTemplate(id: "x", title: "X", steps: [record]).validate(layout: layout),
                       ["x.json step 1: expect noPressSeconds only applies to record steps"], "an Envision row's message is as it was")
        var inListening = F.ask(); inListening.expect?.noPressSeconds = 3
        XCTAssertEqual(F.template([inListening]).validate(layout: nil),
                       ["listen-test.json step 1: expect noPressSeconds only applies to record and listen steps"])
    }

    func testLearnNoiseIsLeftOutOfAFileWhenNil() throws {
        let plain = F.template([F.listen("l"), F.listen("still", learn: true)])
        let text = String(decoding: try plain.encoded(), as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: "\"learnNoise\"").count - 1, 1, "only the hands-still step carries it")
        let back = try DevTemplate.decode(try plain.encoded())
        XCTAssertEqual(back, plain)
        XCTAssertNil(back.steps[0].expect?.learnNoise)
        XCTAssertEqual(back.steps[1].expect?.learnNoise, true)
        // An Envision row's file does not gain the key.
        let envision = DevBuiltins.generate(layout: layout)
        for t in envision { XCTAssertFalse(String(decoding: try t.encoded(), as: UTF8.self).contains("learnNoise"), t.id) }
    }

    func testTheDeviceKeysAreLeftOutOfAnAttemptAndAHeaderWhenAbsent() throws {
        let attempt = String(decoding: try JSONEncoder().encode(DevAttempt()), as: UTF8.self)
        for key in ["deviceReports", "deviceReportsDropped", "deviceSummary", "usbEvents", "interfaceEvents", "learnedNoise"] {
            XCTAssertFalse(attempt.contains(key), key)
        }
        let header = String(decoding: try JSONEncoder().encode(DevRunHeader()), as: UTF8.self)
        XCTAssertFalse(header.contains("usbDevice"))
        // A report written by an older build (without the keys) still reads, and the keys survive a round trip.
        var a = DevAttempt()
        a.deviceReports = [DevDeviceReport(n: 3, t: -1.5, src: 1, id: 0, hex: "01 02")]
        a.deviceReportsDropped = 4
        a.deviceSummary = [DevDeviceSummary(src: 1, id: 0, reports: 9, bytes: [DevDeviceByte(byte: 0, changes: 1, min: 0, max: 3, first: 0, last: 3)],
                                            firstReports: ["01"], lastReports: ["02"])]
        a.usbEvents = [DevUSBEvent(t: 1, event: "left", vendorId: "0x1b1c", productId: "0x3a29", product: nil, bcdDevice: nil, interfaces: [], listed: true)]
        a.interfaceEvents = [DevInterfaceEvent(t: 2, event: "attached", src: 1, productId: "0x3a29", usagePage: "0x0001", usage: "0x0005")]
        a.learnedNoise = [DevNoiseEntry(src: 1, id: 0, mask: "00 ff")]
        XCTAssertEqual(try JSONDecoder().decode(DevAttempt.self, from: try JSONEncoder().encode(a)), a)
        XCTAssertEqual(try JSONDecoder().decode(DevAttempt.self, from: Data("{}".utf8)), DevAttempt())
    }

    func testTheListeningVerdictIsRecordedNeverAFailure() {
        let step = F.listen()
        let o = DevJudge.judge(DevJudge.Input(step: step, entryState: nil, reports: [], windowStartNs: 0, windowEndNs: 1, endNs: 1, matchedCount: 0))
        XCTAssertEqual(o.verdict, .recorded("nothing was judged"))
    }
}

// MARK: - The listening screen

/// The live line of a listening run (mockup omega-discovery, section 2): its words, and the longest real "what moved" line laid out at the
/// narrowest width the window allows.
@MainActor
final class DevListenViewTests: XCTestCase {
    private func live(moved: String) -> DevListenLive {
        var l = DevListenLive()
        l.product = "SCUF OMEGA WIRELESS RECEIVER"
        l.ids = "1B1C:3A29"
        l.interfaces = 2
        l.reportsPerSecond = 249.7
        l.holders = 3
        l.whatMoved = moved
        return l
    }

    func testTheLiveLineHasTheFiveItemsAndTheMovedLine() {
        let items = DevListenStripContent.items(live(moved: ""))
        XCTAssertEqual(items.map(\.name), ["listening", "ids", "interfaces", "reports in", "others holding it"])
        XCTAssertEqual(items.map(\.value), ["SCUF OMEGA WIRELESS RECEIVER", "1B1C:3A29", "2", "250/s", "3"])
        XCTAssertEqual(DevListenStripContent.movedText(live(moved: "")), "nothing yet")
        XCTAssertEqual(DevListenStripContent.movedText(live(moved: "byte 8 bit 5 (Button 2) on → off")), "byte 8 bit 5 (Button 2) on → off")
        XCTAssertEqual(DevListenStripContent.items(DevListenLive()).first?.value, "–")
        XCTAssertEqual(DevListenWords.position(index: 2, of: 9), "step 3 of 9")
        XCTAssertNil(DevListenWords.position(index: nil, of: 9))
    }

    /// The longest line a real run makes: three press changes in one report (a hat, a button and a vendor bit), then every byte range that
    /// moves by itself on a 64-byte report. At the narrowest the window has it wraps onto more lines and stays inside the width.
    func testTheLongestWhatMovedLineWrapsAndStaysInsideTheWidth() {
        let press = "byte 8 bit 5 (Button 2) on → off · byte 10 bit 2 (vendor 0x21 bit 0) off → on · byte 8 low nibble (Hat) none → NE"
        let noise = "bytes 7, 16–27, 28–31, 33, 37, 40–63 move by themselves"
        let long = press + " · " + noise
        func fit(_ text: String, width: CGFloat) -> NSSize {
            let host = NSHostingView(rootView: DevListenStripContent(live: live(moved: text)).frame(width: width))
            host.frame = NSRect(x: 0, y: 0, width: width, height: 1000)
            host.layoutSubtreeIfNeeded()
            return host.fittingSize
        }
        for width in [360.0, 480.0, 700.0] {
            let short = fit("byte 8 bit 5 (Button 2) on → off", width: width)
            let wide = fit(long, width: width)
            XCTAssertLessThanOrEqual(wide.width, width + 0.5, "the strip never grows past its width (\(width))")
            XCTAssertGreaterThan(wide.height, short.height + 10, "the long line wraps onto more lines at \(width)")
            XCTAssertLessThan(wide.height, 220, "and stays a few lines (\(width)): \(wide.height)")
        }
    }

    func testTheWordsOfTheStepShowNoDrawingAndTheSeenList() {
        // The page's words are the step's title, "step n of m" and the seen list; the strings are the ones the core fills in.
        var l = DevListenLive()
        l.seen = DevListenText.seen({
            var r = DevListenRecord()
            r.pressed = [.init(name: "Button 2", down: 1, up: 1)]
            return r
        }())
        XCTAssertEqual(l.seen, ["Button 2: went on 1 time, off 1"])
    }
}
