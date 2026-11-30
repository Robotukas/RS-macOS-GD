import Foundation

/// Whether a process is still the one that wrote a file (a pid and the time that process started). Shared by the controller's
/// in-flight file (`ControllerTakeover`) and Developer mode's run marker (`DevInputPathControl`). It moves into the engine with
/// the takeover (controller-in-engine-plan, C3), so it imports nothing but Foundation (which brings Darwin).
enum ProcessLiveness {
    /// True when `pid` is a running process; with `processStart`, only when it is the process that started at that time (a pid is
    /// reused, so a start more than 2 s away is another process).
    static func isAlive(pid: Int32, processStart: Double?) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) != 0 && errno != EPERM { return false }
        if let written = processStart, let now = startTime(pid: pid), abs(now - written) > 2 { return false }
        return true
    }

    /// Seconds since 1970 at which `pid` started, or nil when unknown.
    static func startTime(pid: Int32 = getpid()) -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1e6
    }
}
