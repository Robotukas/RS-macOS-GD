// hidcap: log every HID input report from a Corsair/SCUF receiver (default: the Envision Pro receiver, 1b1c:3a08).
// usage: hidcap [seconds] [--vid 0x1b1c] [--pid 0x3a29]   (defaults 15 s, 0x1b1c, 0x3a08; hex 0x... or decimal).
// Identical consecutive reports are collapsed. Read-only and non-exclusive: it never sends a report, never seizes the
// device, and never reads the serial number (the product id, product string and bcdDevice are printed once per device).
import Foundation
import IOKit.hid

func parseNumber(_ s: String) -> Int? {
    let t = s.lowercased()
    return t.hasPrefix("0x") ? Int(t.dropFirst(2), radix: 16) : Int(t)
}
var vid = 0x1b1c, pid = 0x3a08
var seconds = 15.0
do {
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    func fail(_ m: String) -> Never {
        FileHandle.standardError.write(Data("hidcap: \(m)\nusage: hidcap [seconds] [--vid 0x1b1c] [--pid 0x3a29]\n".utf8))
        exit(2)
    }
    while i < args.count {
        let a = args[i]
        if a == "--vid" || a == "--pid" {
            guard i + 1 < args.count, let n = parseNumber(args[i + 1]), n >= 0, n <= 0xffff else { fail("\(a) needs a number (0x... or decimal, up to 0xffff)") }
            if a == "--vid" { vid = n } else { pid = n }
            i += 2
        } else if let s = Double(a), s > 0 {
            seconds = s; i += 1
        } else {
            fail("unknown argument \(a)")
        }
    }
}
let start = Date()
func ts() -> String { String(format: "%7.3f", Date().timeIntervalSince(start)) }

final class Ctx {
    let label: String
    let buf: UnsafeMutablePointer<UInt8>
    var last: [UInt32: [UInt8]] = [:]
    var dup: [UInt32: Int] = [:]
    var total = 0
    init(label: String) { self.label = label; buf = .allocate(capacity: 4096) }
}
var ctxs: [Ctx] = []

let inputCB: IOHIDReportCallback = { context, result, sender, type, reportID, report, length in
    guard let context = context else { return }
    let ctx = Unmanaged<Ctx>.fromOpaque(context).takeUnretainedValue()
    ctx.total += 1
    let bytes = Array(UnsafeBufferPointer(start: report, count: length))
    if ctx.last[reportID] == bytes { ctx.dup[reportID, default: 0] += 1; return }
    let d = ctx.dup[reportID] ?? 0
    ctx.last[reportID] = bytes; ctx.dup[reportID] = 0
    let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
    print("\(ts()) [\(ctx.label)] id=0x\(String(format: "%02x", reportID)) len=\(length)\(d > 0 ? " (+\(d) identical before)" : ""): \(hex)")
    fflush(stdout)
}

var announced = false
let matchCB: IOHIDDeviceCallback = { _, _, _, device in
    let page = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? -1
    let usage = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? Int ?? -1
    let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString)
    let label = String(format: "if page=0x%04X", page)
    let r = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
    if !announced {
        announced = true
        let p = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? -1
        let name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "?"
        let bcd = IOHIDDeviceGetProperty(device, kIOHIDVersionNumberKey as CFString) as? Int ?? -1
        print("\(ts()) device product id=0x\(String(format: "%04x", p)) product=\"\(name)\" bcdDevice=0x\(String(format: "%04x", bcd))")
    }
    print("\(ts()) matched \(label) usage=\(usage) open=\(r == kIOReturnSuccess ? "ok" : String(format: "0x%08x", r))")
    if let pairs = pairs { print("        usage pairs: \(pairs)") }
    let ctx = Ctx(label: label); ctxs.append(ctx)
    IOHIDDeviceRegisterInputReportCallback(device, ctx.buf, 4096, inputCB, Unmanaged.passUnretained(ctx).toOpaque())
    IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    fflush(stdout)
}
let removeCB: IOHIDDeviceCallback = { _, _, _, device in
    let p = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? -1
    print("\(ts()) device removed (product id=0x\(String(format: "%04x", p)))"); fflush(stdout)
}

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: vid, kIOHIDProductIDKey: pid] as CFDictionary)
IOHIDManagerRegisterDeviceMatchingCallback(mgr, matchCB, nil)
IOHIDManagerRegisterDeviceRemovalCallback(mgr, removeCB, nil)
IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
let r = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
print("manager open: \(r == kIOReturnSuccess ? "ok" : String(format: "0x%08x", r)); capturing for \(Int(seconds))s")
fflush(stdout)
CFRunLoopRunInMode(.defaultMode, seconds, false)
for c in ctxs {
    print("[\(c.label)] total reports received: \(c.total)")
    for (id, n) in c.dup where n > 0 { print("[\(c.label)] id=0x\(String(format: "%02x", id)) ended with \(n) further identical reports") }
}
print("done")
