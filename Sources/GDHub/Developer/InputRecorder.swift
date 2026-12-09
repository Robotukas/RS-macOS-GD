import Foundation
import Combine

// Record in the Input monitor (docs/mockups/omega-input-monitor-record.html, mockup H): a recording of every line a controller's input monitor
// shows, from Record to Stop, saved as a plain-text file. This file is the device-neutral recorder: Foundation only (no UI, no device), its
// folder and its clock injected, so that a test can run it in a temporary folder with a fake clock.
//
// It reads nothing itself: the monitor hands it lines (`record`) and short status lines of its own (`note`). Lines are appended to the file as
// they come (a crash keeps what was recorded) and flushed at least once a second. It ends by itself at 60 minutes, at 200,000 lines, when
// Developer mode starts and when GDHub quits; the file's last line says which. Nothing is sent anywhere.

@MainActor
final class InputRecorder: ObservableObject {
    /// How a recording ended.
    enum End: Equatable {
        case stopped, minutes, lines, developerMode, quit

        /// The words of the file's last line.
        func words(maxMinutes: Int, maxLines: Int) -> String {
            switch self {
            case .stopped: return "Stopped"
            case .minutes: return "Reached \(maxMinutes) minutes"
            case .lines: return "Reached \(InputRecorder.grouped(maxLines)) lines"
            case .developerMode: return "Developer mode started"
            case .quit: return "GDHub quit"
            }
        }
    }

    /// What the recorder needs from the outside.
    struct Settings {
        /// The folder the files go to (made when missing).
        var folder: URL
        var now: () -> Date
        var timeZone: TimeZone
        /// "0.1.0 (1)" for the header.
        var version: String
        /// Lines reach the file at least this often.
        var flushInterval: TimeInterval = 1
        var maxSeconds: TimeInterval = 3600
        var maxLines = 200_000
        /// How bytes are written (a test makes this fail).
        var write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }

        /// Documents ▸ GDHub Recordings, the real clock, the app's version.
        static var real: Settings {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
            return Settings(folder: docs.appendingPathComponent(InputRecorder.folderName, isDirectory: true), now: { Date() },
                            timeZone: .current, version: InputRecorder.appVersion())
        }
    }

    /// What the line under the header tells after a recording.
    struct Saved: Equatable {
        var fileName: String
        /// nil when nothing was saved (`failure` says why).
        var url: URL?
        var lines: Int
        var seconds: Int
        var end: End
        var failure: String?
        /// "Saved "<name>" — 318 lines, 0:42", with ` — stopped by GDHub: reached 60 minutes` when GDHub ended it; or the failure in words.
        var text: String {
            if let failure { return failure }
            var out = "Saved \"\(fileName)\" — \(InputRecorder.grouped(lines)) \(lines == 1 ? "line" : "lines"), \(InputRecorder.clock(seconds))"
            switch end {
            case .stopped: break
            case .minutes: out += " — stopped by GDHub: reached 60 minutes"
            case .lines: out += " — stopped by GDHub: reached 200,000 lines"
            case .developerMode: out += " — stopped by GDHub: Developer mode started"
            case .quit: out += " — stopped by GDHub: GDHub quit"
            }
            return out
        }
    }

    nonisolated static let folderName = "GDHub Recordings"

    let controllerName: String
    /// The controller has a source column (the Omega's lines have a source and a place; the Envision's are one text).
    let hasColumns: Bool
    private(set) var settings: Settings

    /// The header's words, asked when a recording starts: the position / connection words the monitor shows, the profile in force.
    var position: () -> String = { "" }
    var profileInForce: () -> String? = { nil }
    /// Told when a recording has ended (whatever the reason).
    var onEnd: ((End) -> Void)?

    @Published private(set) var isRecording = false
    @Published private(set) var lineCount = 0
    /// Whole seconds since Record, refreshed about twice a second while recording (the chip).
    @Published private(set) var elapsedSeconds = 0
    @Published private(set) var saved: Saved?

    private var handle: FileHandle?
    private var fileURL: URL?
    private var startDate = Date()
    private var buffer = ""
    private var lastFlush = Date()
    private var timer: Timer?
    private var termination: NSObjectProtocol?

    init(controllerName: String, hasColumns: Bool = true, settings: Settings = .real) {
        self.controllerName = controllerName
        self.hasColumns = hasColumns
        self.settings = settings
    }

    deinit {
        timer?.invalidate()
        if let termination { NotificationCenter.default.removeObserver(termination) }
        try? handle?.close()
    }

    /// The words of the header's button: "● Record" while nothing records, "■ Stop" while it does.
    nonisolated static let recordTitle = "● Record"
    nonisolated static let stopTitle = "■ Stop"
    var buttonTitle: String { isRecording ? Self.stopTitle : Self.recordTitle }

    /// "● REC 0:42 · 318 lines".
    var chipText: String { "● REC \(Self.clock(elapsedSeconds)) · \(Self.grouped(lineCount)) \(lineCount == 1 ? "line" : "lines")" }

    // MARK: Start and stop

    /// Starts a recording: makes the folder, creates the file with its header. False (and `saved` says why in words) when the file cannot be made.
    @discardableResult
    func start() -> Bool {
        guard !isRecording else { return false }
        saved = nil
        let began = settings.now()
        let fm = FileManager.default
        let name = freeFileName(began)
        let url = settings.folder.appendingPathComponent(name)
        do {
            try fm.createDirectory(at: settings.folder, withIntermediateDirectories: true)
            guard fm.createFile(atPath: url.path, contents: header(at: began).data(using: .utf8)) else {
                throw CocoaError(.fileWriteUnknown)
            }
            handle = try FileHandle(forWritingTo: url)
            try handle?.seekToEnd()
        } catch {
            try? handle?.close()
            handle = nil
            saved = Saved(fileName: name, url: nil, lines: 0, seconds: 0, end: .stopped, failure: Self.failureWords(error, folder: settings.folder))
            return false
        }
        fileURL = url
        startDate = began
        lastFlush = began
        buffer = ""
        lineCount = 0
        elapsedSeconds = 0
        isRecording = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // GDHub quitting ends it and saves it, whoever else is listening (the name of NSApplication.willTerminateNotification).
        termination = NotificationCenter.default.addObserver(
            forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: .main) { [weak self] _ in
            _ = MainActor.assumeIsolated { self?.stop(.quit) }
        }
        return true
    }

    /// Ends the recording and returns the file (nil when nothing was recording, or when writing failed).
    @discardableResult
    func stop(_ reason: End = .stopped) -> URL? {
        guard isRecording else { return nil }
        return finish(reason)
    }

    // MARK: Lines

    /// One line the monitor showed. `at` is when it happened (the time of the report), else now. Ignored while nothing records.
    func record(source: String = "", text: String, place: String = "", at: Date? = nil) {
        guard isRecording else { return }
        let now = settings.now()
        if now.timeIntervalSince(startDate) >= settings.maxSeconds {
            finish(.minutes)
            return
        }
        append(offset: (at ?? now).timeIntervalSince(startDate), source: source, text: text, place: place)
        guard isRecording else { return }
        if lineCount >= settings.maxLines {
            finish(.lines)
            return
        }
        if now.timeIntervalSince(lastFlush) >= settings.flushInterval { flush(now) }
    }

    /// A line of GDHub's own in the recording (the controller fell asleep, the receiver was unplugged): not a line of the monitor.
    func note(_ text: String) {
        guard isRecording else { return }
        let prefix = hasColumns ? "" : "GDHub: "
        record(source: "gdhub", text: prefix + text)
    }

    /// The timer's beat (tests call it with their clock): the time limit, the chip's seconds, the flush.
    func tick() {
        guard isRecording else { return }
        let now = settings.now()
        if now.timeIntervalSince(startDate) >= settings.maxSeconds {
            finish(.minutes)
            return
        }
        let seconds = max(0, Int(now.timeIntervalSince(startDate)))
        if seconds != elapsedSeconds { elapsedSeconds = seconds }
        if now.timeIntervalSince(lastFlush) >= settings.flushInterval { flush(now) }
    }

    // MARK: The file

    private func append(offset: TimeInterval, source: String, text: String, place: String) {
        buffer += Self.line(offset: offset, source: source, text: text, place: place, hasColumns: hasColumns) + "\n"
        lineCount += 1
    }

    /// "+00:01.234  XInput   A = ✕ down                                      byte 3 bit 4", or without the source and place for a controller whose lines are one text.
    nonisolated static func line(offset: TimeInterval, source: String, text: String, place: String, hasColumns: Bool) -> String {
        let stamp = offsetText(offset)
        guard hasColumns else { return "\(stamp)  \(text)" }
        var out = [stamp, pad(source, 7), pad(text, 48), place].joined(separator: "  ")
        while out.last == " " { out.removeLast() }
        return out
    }

    /// `s` followed by spaces up to `width` characters (longer stays as it is).
    nonisolated private static func pad(_ s: String, _ width: Int) -> String { s.count >= width ? s : s + String(repeating: " ", count: width - s.count) }

    /// "+00:01.234" (minutes, seconds, milliseconds since Record).
    nonisolated static func offsetText(_ offset: TimeInterval) -> String {
        let ms = max(0, Int((offset * 1000).rounded()))
        return String(format: "+%02d:%02d.%03d", ms / 60_000, ms / 1000 % 60, ms % 1000)
    }

    private func header(at date: Date) -> String {
        func row(_ label: String, _ value: String) -> String { Self.pad(label + ":", 18) + value }
        var out = ["GDHub input recording",
                   row("Controller", controllerName)]
        let place = position()
        out.append(row("Position", place.isEmpty ? "not known" : place))
        if let profile = profileInForce(), !profile.isEmpty { out.append(row("Profile in force", profile)) }
        out.append(row("GDHub", settings.version))
        out.append(row("Started", Self.stamp(date, zone: settings.timeZone, dashes: ":") + " (UTC" + Self.zoneText(settings.timeZone, at: date) + ")"))
        out.append(hasColumns
                   ? "— one line for each event: time since Record · source · what the monitor said · where in the report —"
                   : "— one line for each event: time since Record · what the monitor said —")
        return out.joined(separator: "\n") + "\n"
    }

    private func freeFileName(_ date: Date) -> String {
        let safe = controllerName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let base = "\(safe) \(Self.stamp(date, zone: settings.timeZone, dashes: "."))"
        var name = base + ".txt"
        var n = 2
        while FileManager.default.fileExists(atPath: settings.folder.appendingPathComponent(name).path) {
            name = "\(base) \(n).txt"
            n += 1
        }
        return name
    }

    /// "2026-12-09 19:45:12" (the time's colons are `dashes`: ":" in the header, "." in a file name).
    nonisolated static func stamp(_ date: Date, zone: TimeZone, dashes: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd HH\(dashes)mm\(dashes)ss"
        return f.string(from: date)
    }

    /// "+02:00".
    nonisolated static func zoneText(_ zone: TimeZone, at date: Date) -> String {
        let minutes = zone.secondsFromGMT(for: date) / 60
        return String(format: "%@%02d:%02d", minutes < 0 ? "-" : "+", abs(minutes) / 60, abs(minutes) % 60)
    }

    private func flush(_ now: Date) {
        lastFlush = now
        guard !buffer.isEmpty, let handle else { return }
        let data = Data(buffer.utf8)
        buffer = ""
        do { try settings.write(handle, data) } catch { writeFailed(error) }
    }

    /// Writing failed (the disk is full, the folder went away): the recording ends here, once, and says so in words. No retry.
    private func writeFailed(_ error: Error) {
        let name = fileURL?.lastPathComponent ?? ""
        let count = lineCount
        let seconds = Int(max(0, settings.now().timeIntervalSince(startDate)))
        teardown()
        saved = Saved(fileName: name, url: nil, lines: count, seconds: seconds, end: .stopped,
                      failure: "The recording stopped because writing the file failed (\(Self.reason(error))). What was written before is in \"\(name)\".")
        onEnd?(.stopped)
    }

    @discardableResult
    private func finish(_ reason: End) -> URL? {
        let now = settings.now()
        var elapsed = max(0, now.timeIntervalSince(startDate))
        if reason == .minutes { elapsed = min(elapsed, settings.maxSeconds) }
        let seconds = Int(elapsed)
        let count = lineCount
        let name = fileURL?.lastPathComponent ?? ""
        let url = fileURL
        buffer += "— Recording ended: \(reason.words(maxMinutes: Int(settings.maxSeconds / 60), maxLines: settings.maxLines)) · length \(Self.clock(seconds)) · \(Self.grouped(count)) \(count == 1 ? "line" : "lines") —\n"
        let ok = writeAll()
        teardown()
        if ok {
            saved = Saved(fileName: name, url: url, lines: count, seconds: seconds, end: reason, failure: nil)
        } else {
            saved = Saved(fileName: name, url: nil, lines: count, seconds: seconds, end: reason,
                          failure: "The recording could not be saved: writing the file failed. What was written before is in \"\(name)\".")
        }
        onEnd?(reason)
        return ok ? url : nil
    }

    private func writeAll() -> Bool {
        guard let handle else { return false }
        let data = Data(buffer.utf8)
        buffer = ""
        do { try settings.write(handle, data); return true } catch { return false }
    }

    private func teardown() {
        isRecording = false
        timer?.invalidate()
        timer = nil
        if let termination { NotificationCenter.default.removeObserver(termination) }
        termination = nil
        try? handle?.close()
        handle = nil
        buffer = ""
    }

    // MARK: Words

    /// A failed start in words (the first save may make macOS ask for the Documents folder, which GDHub is not sandboxed against).
    nonisolated static func failureWords(_ error: Error, folder: URL) -> String {
        let ns = error as NSError
        let denied = (ns.domain == NSCocoaErrorDomain && [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(ns.code))
            || (ns.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(ns.code))
            || ((ns.userInfo[NSUnderlyingErrorKey] as? NSError).map { $0.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains($0.code) } ?? false)
        if denied {
            return "The recording could not be saved: macOS did not let GDHub write to the folder \"\(folder.lastPathComponent)\". Allow GDHub to use the Documents folder in System Settings ▸ Privacy & Security ▸ Files & Folders, then press Record again."
        }
        return "The recording could not be saved: the file could not be made in the folder \"\(folder.lastPathComponent)\" (\(reason(error))). Press Record to try again."
    }

    nonisolated static func reason(_ error: Error) -> String { (error as NSError).localizedDescription }

    /// 3 -> "0:03", 125 -> "2:05", 3600 -> "60:00".
    nonisolated static func clock(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

    /// 200000 -> "200,000" (the same words in every language of the Mac).
    nonisolated static func grouped(_ n: Int) -> String {
        var digits = String(abs(n)), out = ""
        while digits.count > 3 {
            out = "," + digits.suffix(3) + out
            digits = String(digits.dropLast(3))
        }
        return (n < 0 ? "-" : "") + digits + out
    }

    /// "0.1.0 (1)" from the app's Info.plist; "unknown" where there is none (a test run).
    nonisolated static func appVersion(_ bundle: Bundle = .main) -> String {
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        switch (short, build) {
        case let (s?, b?): return "\(s) (\(b))"
        case let (s?, nil): return s
        default: return "unknown"
        }
    }
}
