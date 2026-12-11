import Foundation

/// K1b (docs/plans/omega-keys-driver-plan.md): `GDHub --keys-probe <command>` is the owner's and the developer's way to talk to the receiver-keys
/// driver (the keys root in the second process of GDHub's own driver) from a terminal. A launch mode of its own, like `--engine`: no GUI, no engine,
/// no `DriverManager`. It needs the signed copy in /Applications (the driver checks the team), and the driver installed with this build's keys root.
///
///     GDHub --keys-probe status                           one status line (and the keys process's pid)
///     GDHub --keys-probe watch [--seconds N] [--buffers N] [--no-arm] [--disarm-at-end]
///                                                         arm (unless --no-arm, renewed every 2 s), then one line a second
///     GDHub --keys-probe arm [--buffers N] [--for S]      the next Start of interface 1 or 5 claims it; the 10 s lease is renewed every 2 s for S
///                                                         seconds (default 60), then no more
///     GDHub --keys-probe disarm                           the next Start declines (nothing claimed is let go)
///     GDHub --keys-probe terminate                        interface services and the keys root end, so the keys process can exit
///
/// There is no crash command: the driver has no crash selector. Exit status: 0 done, 1 the driver did not answer or refused, 64 usage.
enum KeysProbeCLI {
    enum Command: Equatable {
        case status
        case watch(seconds: Int?, buffers: Int, arm: Bool, disarmAtEnd: Bool)
        case arm(buffers: Int, seconds: Int)
        case disarm
        case terminate
    }

    enum Parse: Equatable {
        case notRequested               // no `--keys-probe`: the normal launch paths go on
        case run(Command)
        case usage(String)
    }

    static let flag = "--keys-probe"
    static let defaultBuffers = 2
    static let defaultArmSeconds = 60
    static let usageText = """
        usage: GDHub --keys-probe status
               GDHub --keys-probe watch [--seconds N] [--buffers 1-4] [--no-arm] [--disarm-at-end]
               GDHub --keys-probe arm [--buffers 1-4] [--for SECONDS]
               GDHub --keys-probe disarm
               GDHub --keys-probe terminate
        """

    static func parse(arguments: [String]) -> Parse {
        guard let i = arguments.firstIndex(of: flag) else { return .notRequested }
        let rest = Array(arguments[(i + 1)...])
        guard let word = rest.first else { return .usage(usageText) }
        let options = Array(rest.dropFirst())

        /// `--name value` (nil when absent); `.some(nil)` when the value is missing or not a number in range.
        func number(_ name: String, in range: ClosedRange<Int>) -> Int?? {
            guard let k = options.firstIndex(of: name) else { return .none }
            guard k + 1 < options.count, let n = Int(options[k + 1]), range.contains(n) else { return .some(nil) }
            return .some(n)
        }
        func onlyKnown(_ known: Set<String>, valued: Set<String> = []) -> Bool {
            var k = 0
            while k < options.count {
                if valued.contains(options[k]) { k += 2; continue }
                guard known.contains(options[k]) else { return false }
                k += 1
            }
            return true
        }

        switch word {
        case "status", "disarm", "terminate":
            guard options.isEmpty else { return .usage(usageText) }
            return .run(word == "status" ? .status : word == "disarm" ? .disarm : .terminate)
        case "arm":
            guard onlyKnown([], valued: ["--buffers", "--for"]) else { return .usage(usageText) }
            let buffers = number("--buffers", in: 1...KeysProbeProtocol.maxBuffers)
            let seconds = number("--for", in: 1...86_400)
            if case .some(nil) = buffers { return .usage(usageText) }
            if case .some(nil) = seconds { return .usage(usageText) }
            return .run(.arm(buffers: (buffers ?? nil) ?? defaultBuffers, seconds: (seconds ?? nil) ?? defaultArmSeconds))
        case "watch":
            guard onlyKnown(["--no-arm", "--disarm-at-end"], valued: ["--seconds", "--buffers"]) else { return .usage(usageText) }
            let seconds = number("--seconds", in: 1...86_400)
            let buffers = number("--buffers", in: 1...KeysProbeProtocol.maxBuffers)
            if case .some(nil) = seconds { return .usage(usageText) }
            if case .some(nil) = buffers { return .usage(usageText) }
            return .run(.watch(seconds: seconds ?? nil, buffers: (buffers ?? nil) ?? defaultBuffers, arm: !options.contains("--no-arm"),
                               disarmAtEnd: options.contains("--disarm-at-end")))
        default:
            return .usage(usageText)
        }
    }

    static func printUsageAndExit(_ text: String) -> Never {
        FileHandle.standardError.write(Data((text + "\n").utf8))
        exit(64)
    }

    static func run(_ command: Command) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        let code = execute(command, probe: KeysProbeClient(), out: { print($0) }, sleep: { Thread.sleep(forTimeInterval: $0) })
        exit(code)
    }

    /// Does the command and says what happened. `sleep` is the seam for the one-second poll. Returns the exit status.
    @discardableResult
    static func execute(_ command: Command, probe: KeysProbeControlling, out: (String) -> Void, sleep: (TimeInterval) -> Void) -> Int32 {
        func fail(_ r: KeysProbeReply, _ what: String) -> Int32 {
            out("\(what) failed: \(r.note ?? "0x" + String(UInt32(bitPattern: r.kr), radix: 16))")
            return 1
        }
        func status() -> KeysProbeStatus? {
            let (r, s) = probe.status()
            guard let s else { _ = fail(r, "status"); return nil }
            return s
        }
        switch command {
        case .status:
            guard let s = status() else { return 1 }
            out(KeysProbeWords.summary(s))
            out("events: " + KeysProbeWords.events(s, last: 8))
            out("keys process: pid \(s.pid) (it should be a process of its own, com.interlinked.gdhub.VirtualHID.keys: compare `ps -axo pid,comm | grep VirtualHID`)")
            return 0
        case .arm(let buffers, let seconds):
            let r = probe.armForProbe(buffers: buffers)
            guard r.ok else { return fail(r, "arm") }
            out("armed interfaces 1 and 5 with \(buffers) buffer\(buffers == 1 ? "" : "s"), firmware not checked: renewing the \(KeysProbeProtocol.leaseMaxMs / 1000) s lease every \(KeysProbeProtocol.renewSeconds) s for \(seconds) s (switch the controller off and on now)")
            var elapsed = 0
            while elapsed < seconds {
                let step = min(KeysProbeProtocol.renewSeconds, seconds - elapsed)
                sleep(TimeInterval(step))
                elapsed += step
                guard elapsed < seconds else { break }
                let renewal = probe.armForProbe(buffers: buffers)
                guard renewal.ok else { return fail(renewal, "renewing the lease") }
            }
            out("not renewing any more: the lease runs out within \(KeysProbeProtocol.leaseMaxMs / 1000) s, and a claimed interface stays claimed until the controller is switched off and on")
            return 0
        case .disarm:
            let r = probe.disarm()
            guard r.ok else { return fail(r, "disarm") }
            out("disarmed: the next Start declines (a claimed interface stays claimed until the controller is switched off and on)")
            return 0
        case .terminate:
            let r = probe.terminate()
            guard r.ok else { return fail(r, "terminate") }
            out("terminate sent: the interface services and the keys root end" + (r.note.map { " (\($0))" } ?? ""))
            return 0
        case .watch(let seconds, let buffers, let arm, let disarmAtEnd):
            if arm {
                let r = probe.armForProbe(buffers: buffers)
                guard r.ok else { return fail(r, "arm") }
                out("armed with \(buffers) buffer\(buffers == 1 ? "" : "s") (the lease is renewed every \(KeysProbeProtocol.renewSeconds) s); watching" + (seconds.map { " for \($0) s" } ?? " until stopped"))
            }
            var previous: KeysProbeStatus?
            var tick = 0
            while true {
                if arm && tick > 0 && tick % KeysProbeProtocol.renewSeconds == 0 {
                    let renewal = probe.armForProbe(buffers: buffers)
                    guard renewal.ok else { return fail(renewal, "renewing the lease") }
                }
                guard let s = status() else { return 1 }
                out(String(format: "%4d s  ", tick) + KeysProbeWords.summary(s, since: previous))
                previous = s
                if let seconds, tick >= seconds { break }
                sleep(1)
                tick += 1
            }
            if disarmAtEnd {
                let r = probe.disarm()
                out(r.ok ? "disarmed" : "disarm failed: \(r.note ?? "")")
            }
            return 0
        }
    }
}
