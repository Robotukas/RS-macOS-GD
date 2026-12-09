import XCTest
@testable import GDHub

/// The device-neutral recorder of the Input monitor (mockup H): a temporary folder and a fake clock, nothing else. Nothing here writes outside
/// the temporary folder or reads the Documents folder.
@MainActor
final class InputRecorderTests: XCTestCase {
    /// 2027-01-15 08:00:00 UTC.
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var now = Date()
    private var root: URL!

    override func setUp() async throws {
        try await super.setUp()
        now = t0
        root = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-recorder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = root!
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    }

    /// The recordings go to a folder that does not exist yet (the recorder makes it).
    private var folder: URL { root.appendingPathComponent("Made", isDirectory: true).appendingPathComponent("GDHub Recordings", isDirectory: true) }

    private func settings(_ edit: (inout InputRecorder.Settings) -> Void = { _ in }) -> InputRecorder.Settings {
        var s = InputRecorder.Settings(folder: folder, now: { [unowned self] in now }, timeZone: TimeZone(secondsFromGMT: 7200)!, version: "9.8.7 (65)")
        edit(&s)
        return s
    }

    private func recorder(columns: Bool = true, name: String = "Test Pad", _ edit: (inout InputRecorder.Settings) -> Void = { _ in }) -> InputRecorder {
        let r = InputRecorder(controllerName: name, hasColumns: columns, settings: settings(edit))
        r.position = { "PC position · 1B1C:3A2A" }
        r.profileInForce = { "WoW" }
        return r
    }

    private func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }

    private func contents(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    private func lines(_ url: URL) throws -> [String] { try contents(url).split(separator: "\n", omittingEmptySubsequences: false).map(String.init).dropLast().map { $0 } }

    // MARK: The file

    func testRecordMakesTheFolderAndAFileNamedByControllerAndStartTime() throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let r = recorder()
        XCTAssertTrue(r.start())
        XCTAssertTrue(r.isRecording)
        XCTAssertEqual(files(), ["Test Pad 2027-01-15 10.00.00.txt"], "local time of the injected zone, colons as dots")
        let url = try XCTUnwrap(r.stop())
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, folder.standardizedFileURL)
        XCTAssertEqual(url.lastPathComponent, "Test Pad 2027-01-15 10.00.00.txt")
    }

    func testTheNameOfAControllerCannotMakeAPath() throws {
        let r = recorder(name: "A/B: C")
        XCTAssertTrue(r.start())
        XCTAssertEqual(files(), ["A-B- C 2027-01-15 10.00.00.txt"])
    }

    func testTwoRecordingsInTheSameSecondDoNotOverwriteEachOther() throws {
        let a = recorder()
        XCTAssertTrue(a.start())
        a.record(source: "pad", text: "first", place: "")
        a.stop()
        let b = recorder()
        XCTAssertTrue(b.start())
        b.stop()
        XCTAssertEqual(files(), ["Test Pad 2027-01-15 10.00.00 2.txt", "Test Pad 2027-01-15 10.00.00.txt"])
        XCTAssertTrue(try contents(folder.appendingPathComponent("Test Pad 2027-01-15 10.00.00.txt")).contains("first"))
    }

    func testTheHeaderNamesTheControllerItsPositionTheProfileTheBuildAndTheStart() throws {
        let r = recorder()
        r.start()
        let url = try XCTUnwrap(r.stop())
        let text = try lines(url)
        XCTAssertEqual(Array(text.prefix(6)), [
            "GDHub input recording",
            "Controller:       Test Pad",
            "Position:         PC position · 1B1C:3A2A",
            "Profile in force: WoW",
            "GDHub:            9.8.7 (65)",
            "Started:          2027-01-15 10:00:00 (UTC+02:00)"])
        XCTAssertTrue(text[6].hasPrefix("— one line for each event"), "then the columns' words")
    }

    func testTheProfileLineIsLeftOutWhenNothingKnowsTheProfile() throws {
        let r = recorder()
        r.profileInForce = { nil }
        r.start()
        let text = try contents(try XCTUnwrap(r.stop()))
        XCTAssertFalse(text.contains("Profile in force"))
        XCTAssertTrue(text.contains("GDHub:"))
    }

    func testEachEventIsOneLineWithTheTimeSinceRecordAndAlignedColumns() throws {
        let r = recorder()
        r.start()
        advance(1.234)
        r.record(source: "XInput", text: "A = ✕ down", place: "byte 3 bit 4")
        advance(0.766)
        r.record(source: "keys", text: "Finger 1 lifts", place: "bytes 2–6")
        advance(62)
        r.record(source: "sound", text: "Mac volume 50% → 44%", place: "CoreAudio")
        let url = try XCTUnwrap(r.stop())
        let all = try lines(url)
        let events = all.filter { $0.hasPrefix("+") }
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[0], "+00:01.234  XInput   A = ✕ down" + String(repeating: " ", count: 38) + "  byte 3 bit 4")
        XCTAssertTrue(events[1].hasPrefix("+00:02.000  keys     Finger 1 lifts"))
        XCTAssertTrue(events[2].hasPrefix("+01:04.000  sound    Mac volume 50% → 44%"))
    }

    func testThePlaceColumnStartsAtTheSameCharacterWheneverTheTextFits() throws {
        let r = recorder()
        r.start()
        r.record(source: "XInput", text: "A = ✕ down", place: "byte 3 bit 4")
        r.record(source: "keys", text: "key 6 down", place: "bytes 2–16")
        r.record(source: "sound", text: "Mac volume 50% → 44%", place: "CoreAudio")
        let events = try lines(try XCTUnwrap(r.stop())).filter { $0.hasPrefix("+") }
        let starts = zip(events, ["byte 3", "bytes 2", "CoreAudio"]).map { line, place in
            line.range(of: place).map { line.distance(from: line.startIndex, to: $0.lowerBound) }
        }
        XCTAssertEqual(Set(starts.map { $0 ?? -1 }).count, 1, "\(starts)")
    }

    func testAnEventHasTheTimeOfItsReportNotOfTheMoment() throws {
        let r = recorder()
        r.start()
        advance(5)
        r.record(source: "pad", text: "x", place: "", at: t0.addingTimeInterval(2.5))
        let url = try XCTUnwrap(r.stop())
        XCTAssertTrue(try lines(url).contains { $0.hasPrefix("+00:02.500  pad") })
    }

    func testALineWithNoPlaceHasNoTrailingSpaces() throws {
        let r = recorder()
        r.start()
        r.record(source: "gdhub", text: "hello", place: "")
        let url = try XCTUnwrap(r.stop())
        let line = try XCTUnwrap(try lines(url).first { $0.contains("hello") })
        XCTAssertFalse(line.hasSuffix(" "))
    }

    func testAControllerWithoutColumnsHasTheTimeAndTheText() throws {
        let r = recorder(columns: false, name: "Other Pad")
        r.start()
        advance(0.5)
        r.record(text: "page 0x1 id=0x06 [19]: 01 80")
        r.note("Controller status: Asleep. Recording goes on.")
        let url = try XCTUnwrap(r.stop())
        let all = try lines(url)
        XCTAssertTrue(all.contains("+00:00.500  page 0x1 id=0x06 [19]: 01 80"))
        XCTAssertTrue(all.contains { $0.hasPrefix("+00:00.500  GDHub: Controller status: Asleep") })
        XCTAssertTrue(all.contains { $0.hasPrefix("— one line for each event: time since Record · what the monitor said") })
    }

    // MARK: No cap, flushed as it goes

    func testThereIsNoCapOfFiveHundredLines() throws {
        let r = recorder()
        r.start()
        for i in 0..<5000 { r.record(source: "pad", text: "line \(i)", place: "") }
        XCTAssertEqual(r.lineCount, 5000)
        let url = try XCTUnwrap(r.stop())
        let events = try lines(url).filter { $0.hasPrefix("+") }
        XCTAssertEqual(events.count, 5000)
        XCTAssertTrue(events[0].contains("line 0"))
        XCTAssertTrue(events[4999].contains("line 4999"))
    }

    func testLinesReachTheFileAsTheyComeAtLeastOnceASecond() throws {
        let r = recorder()
        r.start()
        let url = folder.appendingPathComponent("Test Pad 2027-01-15 10.00.00.txt")
        advance(0.2)
        r.record(source: "pad", text: "early", place: "")
        XCTAssertFalse(try contents(url).contains("early"), "less than a second: still waiting to be written")
        advance(0.9)
        r.record(source: "pad", text: "second", place: "")
        let afterOne = try contents(url)
        XCTAssertTrue(afterOne.contains("early") && afterOne.contains("second"), "a second has passed: both are in the file while it still records")
        advance(0.3)
        r.record(source: "pad", text: "third", place: "")
        XCTAssertFalse(try contents(url).contains("third"))
        advance(0.8)
        r.tick()
        XCTAssertTrue(try contents(url).contains("third"), "the timer's beat flushes without a new line")
        XCTAssertTrue(r.isRecording)
    }

    func testTheChipTextCountsSecondsAndLines() throws {
        let r = recorder()
        r.start()
        XCTAssertEqual(r.chipText, "● REC 0:00 · 0 lines")
        r.record(source: "pad", text: "a", place: "")
        XCTAssertEqual(r.chipText, "● REC 0:00 · 1 line")
        advance(125.4)
        r.tick()
        XCTAssertEqual(r.chipText, "● REC 2:05 · 1 line")
        for _ in 0..<1200 { r.record(source: "pad", text: "a", place: "") }
        XCTAssertEqual(r.chipText, "● REC 2:05 · 1,201 lines")
    }

    func testNothingIsWrittenWhileNothingRecords() throws {
        let r = recorder()
        r.record(source: "pad", text: "lost", place: "")
        r.note("lost")
        XCTAssertEqual(r.lineCount, 0)
        XCTAssertNil(r.stop())
        XCTAssertTrue(files().isEmpty)
        r.start()
        r.stop()
        r.record(source: "pad", text: "after", place: "")
        XCTAssertFalse(try contents(folder.appendingPathComponent(files()[0])).contains("after"))
    }

    func testOnlyOneRecordingAtATime() throws {
        let r = recorder()
        XCTAssertTrue(r.start())
        XCTAssertFalse(r.start())
        XCTAssertEqual(files().count, 1)
    }

    // MARK: The six ways it ends

    private func lastLine(_ url: URL) throws -> String { try XCTUnwrap(try lines(url).last) }

    func testStopWritesTheLastLineWithTheLengthAndTheNumberOfLines() throws {
        let r = recorder()
        r.start()
        r.record(source: "pad", text: "a", place: "")
        r.record(source: "pad", text: "b", place: "")
        advance(42.7)
        let url = try XCTUnwrap(r.stop())
        XCTAssertEqual(try lastLine(url), "— Recording ended: Stopped · length 0:42 · 2 lines —")
        XCTAssertFalse(r.isRecording)
        XCTAssertEqual(r.saved, InputRecorder.Saved(fileName: url.lastPathComponent, url: url, lines: 2, seconds: 42, end: .stopped, failure: nil))
        XCTAssertEqual(r.saved?.text, "Saved \"Test Pad 2027-01-15 10.00.00.txt\" — 2 lines, 0:42")
    }

    func testItStopsAndSavesByItselfAtSixtyMinutes() throws {
        let r = recorder()
        var ended: [InputRecorder.End] = []
        r.onEnd = { ended.append($0) }
        r.start()
        r.record(source: "pad", text: "inside", place: "")
        advance(3599)
        r.tick()
        XCTAssertTrue(r.isRecording, "59:59")
        advance(2)
        r.tick()
        XCTAssertFalse(r.isRecording)
        XCTAssertEqual(ended, [.minutes])
        let url = try XCTUnwrap(r.saved?.url)
        XCTAssertEqual(try lastLine(url), "— Recording ended: Reached 60 minutes · length 60:00 · 1 line —")
        XCTAssertEqual(r.saved?.text, "Saved \"Test Pad 2027-01-15 10.00.00.txt\" — 1 line, 60:00 — stopped by GDHub: reached 60 minutes")
    }

    func testALineThatComesAfterSixtyMinutesEndsItAndIsNotInIt() throws {
        let r = recorder()
        r.start()
        advance(3601)
        r.record(source: "pad", text: "too late", place: "")
        XCTAssertFalse(r.isRecording)
        let url = try XCTUnwrap(r.saved?.url)
        XCTAssertFalse(try contents(url).contains("too late"))
        XCTAssertTrue(try lastLine(url).contains("Reached 60 minutes · length 60:00 · 0 lines"))
    }

    func testItStopsAndSavesByItselfAtTwoHundredThousandLines() throws {
        let r = recorder()
        r.start()
        for i in 0..<199_999 { r.record(source: "pad", text: "n\(i)", place: "") }
        XCTAssertTrue(r.isRecording)
        XCTAssertEqual(r.lineCount, 199_999)
        r.record(source: "pad", text: "the last", place: "")
        XCTAssertFalse(r.isRecording)
        XCTAssertEqual(r.lineCount, 200_000)
        let url = try XCTUnwrap(r.saved?.url)
        let text = try contents(url)
        XCTAssertEqual(text.components(separatedBy: "\n+").count - 1, 200_000, "every one of the 200,000 lines is in the file")
        XCTAssertTrue(text.contains("the last"))
        XCTAssertTrue(try lastLine(url).hasPrefix("— Recording ended: Reached 200,000 lines · length 0:00 · 200,000 lines"))
        r.record(source: "pad", text: "after the end", place: "")
        XCTAssertFalse(try contents(url).contains("after the end"))
    }

    func testDeveloperModeStartingEndsItAndSaysSo() throws {
        let r = recorder()
        var ended: [InputRecorder.End] = []
        r.onEnd = { ended.append($0) }
        r.start()
        r.record(source: "pad", text: "a", place: "")
        advance(3)
        let url = try XCTUnwrap(r.stop(.developerMode))
        XCTAssertEqual(try lastLine(url), "— Recording ended: Developer mode started · length 0:03 · 1 line —")
        XCTAssertEqual(ended, [.developerMode])
        XCTAssertEqual(r.saved?.text, "Saved \"Test Pad 2027-01-15 10.00.00.txt\" — 1 line, 0:03 — stopped by GDHub: Developer mode started")
    }

    func testGDHubQuittingEndsItAndSavesIt() throws {
        let r = recorder()
        r.start()
        r.record(source: "pad", text: "a", place: "")
        advance(7)
        NotificationCenter.default.post(name: Notification.Name("NSApplicationWillTerminateNotification"), object: nil)
        XCTAssertFalse(r.isRecording)
        let url = try XCTUnwrap(r.saved?.url)
        XCTAssertEqual(try lastLine(url), "— Recording ended: GDHub quit · length 0:07 · 1 line —")
        // The recorder has taken its observer away: a second quit does nothing.
        NotificationCenter.default.post(name: Notification.Name("NSApplicationWillTerminateNotification"), object: nil)
        XCTAssertEqual(r.saved?.end, .quit)
    }

    // MARK: Things that happen while it records

    func testNotesOfGDHubsOwnAreLinesAndTheRecordingGoesOn() throws {
        let r = recorder()
        r.start()
        advance(1)
        r.note("Receiver unplugged. Recording goes on.")
        advance(4)
        r.note("Receiver plugged in again. Recording goes on.")
        advance(1)
        r.record(source: "XInput", text: "A = ✕ down", place: "byte 3 bit 4")
        XCTAssertTrue(r.isRecording)
        let url = try XCTUnwrap(r.stop())
        let events = try lines(url).filter { $0.hasPrefix("+") }
        XCTAssertEqual(events.count, 3)
        XCTAssertTrue(events[0].hasPrefix("+00:01.000  gdhub    Receiver unplugged. Recording goes on."))
        XCTAssertTrue(events[1].hasPrefix("+00:05.000  gdhub    Receiver plugged in again."))
        XCTAssertTrue(events[2].contains("A = ✕ down"))
    }

    func testAStartRecordedAfterAStopStartsFromNothing() throws {
        let r = recorder()
        r.start()
        r.record(source: "pad", text: "a", place: "")
        r.stop()
        XCTAssertNotNil(r.saved)
        advance(10)
        r.start()
        XCTAssertNil(r.saved, "the saved line goes when a new recording starts")
        XCTAssertEqual(r.lineCount, 0)
        XCTAssertEqual(r.chipText, "● REC 0:00 · 0 lines")
    }

    // MARK: When writing fails

    func testAFolderThatCannotBeMadeGivesWordsAndNoRecording() throws {
        let blocker = root.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)
        let r = recorder { $0.folder = blocker.appendingPathComponent("inside", isDirectory: true) }
        XCTAssertFalse(r.start())
        XCTAssertFalse(r.isRecording)
        let saved = try XCTUnwrap(r.saved)
        XCTAssertNil(saved.url, "nothing to show in Finder")
        XCTAssertNotNil(saved.failure)
        XCTAssertTrue(saved.text.hasPrefix("The recording could not be saved"), saved.text)
        XCTAssertFalse(saved.text.contains(root.path), "the words name the folder, not a path of the Mac")
        r.record(source: "pad", text: "a", place: "")
        XCTAssertEqual(r.lineCount, 0, "no retry loop: nothing records until Record is pressed again")
    }

    func testADeniedFolderIsToldAsAnAccessQuestion() {
        let denied = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
        let words = InputRecorder.failureWords(denied, folder: URL(fileURLWithPath: "/x/GDHub Recordings"))
        XCTAssertTrue(words.contains("did not let GDHub write"), words)
        XCTAssertTrue(words.contains("Files & Folders"), words)
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        XCTAssertTrue(InputRecorder.failureWords(posix, folder: URL(fileURLWithPath: "/x/GDHub Recordings")).contains("did not let GDHub write"))
    }

    func testAWriteThatFailsMidwayEndsTheRecordingOnceWithWords() throws {
        var failing = false
        var writes = 0
        let r = recorder { s in
            s.write = { handle, data in
                writes += 1
                if failing { throw CocoaError(.fileWriteOutOfSpace) }
                try handle.write(contentsOf: data)
            }
        }
        var ended = 0
        r.onEnd = { _ in ended += 1 }
        r.start()
        r.record(source: "pad", text: "kept", place: "")
        advance(1.5)
        r.tick()
        failing = true
        r.record(source: "pad", text: "lost", place: "")
        advance(1.5)
        r.tick()
        XCTAssertFalse(r.isRecording)
        XCTAssertEqual(ended, 1)
        let saved = try XCTUnwrap(r.saved)
        XCTAssertNil(saved.url)
        XCTAssertTrue(saved.text.contains("writing the file failed"), saved.text)
        let before = writes
        advance(5)
        r.tick()
        r.record(source: "pad", text: "again", place: "")
        XCTAssertEqual(writes, before, "no retry")
        XCTAssertTrue(try contents(folder.appendingPathComponent(files()[0])).contains("kept"), "what was flushed before stays in the file")
    }

    func testAFailingLastWriteIsToldInWordsToo() throws {
        let r = recorder { s in s.write = { handle, data in
            if String(decoding: data, as: UTF8.self).contains("Recording ended") { throw CocoaError(.fileWriteOutOfSpace) }
            try handle.write(contentsOf: data)
        } }
        r.start()
        XCTAssertNil(r.stop())
        XCTAssertNil(r.saved?.url)
        XCTAssertTrue(r.saved?.text.hasPrefix("The recording could not be saved") ?? false)
    }

    // MARK: Words

    func testTheVersionWordsAndTheNumbers() {
        XCTAssertEqual(InputRecorder.grouped(0), "0")
        XCTAssertEqual(InputRecorder.grouped(999), "999")
        XCTAssertEqual(InputRecorder.grouped(1000), "1,000")
        XCTAssertEqual(InputRecorder.grouped(200_000), "200,000")
        XCTAssertEqual(InputRecorder.grouped(1_234_567), "1,234,567")
        XCTAssertEqual(InputRecorder.clock(5), "0:05")
        XCTAssertEqual(InputRecorder.clock(3600), "60:00")
        XCTAssertEqual(InputRecorder.offsetText(3599.9994), "+59:59.999")
        XCTAssertEqual(InputRecorder.offsetText(-1), "+00:00.000")
        XCTAssertEqual(InputRecorder.appVersion(Bundle(for: InputRecorderTests.self)).isEmpty, false)
    }
}
