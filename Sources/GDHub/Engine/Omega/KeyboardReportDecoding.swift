import Foundation
import CryptoKit

/// K2c of docs/plans/omega-keys-driver-plan.md: what the engine does with the reports of a receiver's keyboard interface, whoever delivers them.
/// `KeyListReader` (macOS's own HID callback, shared) and `DriverKeyboardFeed` (the keys driver's pushes) both hold one of these and call the same
/// functions, so a report decodes the same through both. Moved out of `KeyListReader` with its behaviour unchanged:
///
/// - **The descriptor guard.** The key list and the touch are decoded only for the interface report descriptor whose SHA-256 is the one the description
///   pins; any other descriptor is "unknown layout" and nothing is decoded.
/// - **The key list.** `KeyListDecoder` over the parsed descriptor: the G-keys down (bit 0 = G1) and every keyboard-page usage down.
/// - **The touch compare.** The touch report runs at about 760 a second even with no finger: only the bytes that can change what the pad says
///   (`TouchLayout.significantBytes`) are compared with the last ones, an unchanged report returns with no decode and no allocation, and a change
///   gives a `TouchSample`.
///
/// Reports are as the HID callback delivers them: byte 0 is the report ID (the driver's pushes carry it in byte 0 too). A struct, mutated in place by
/// its one owner on the engine's queue; nothing here opens or sends anything.
struct KeyboardReportDecoding: Sendable {
    /// What the description pins: the descriptor's hash, the report that holds the key list, and the touch layout (nil: no touchpad is read).
    struct Pin: Equatable, Sendable {
        var descriptorSHA256: String
        var keyListReportID: Int
        var touch: TouchLayout? = nil
    }

    /// Why a descriptor is not decoded.
    enum Refusal: Error, Equatable, Sendable {
        /// The descriptor (or its absence) does not hash to the pin.
        case notThePinnedDescriptor
        /// It is the pinned one, but no report carries the G-key usages the sources name (the description and the descriptor disagree).
        case noKeyReport
    }

    private(set) var decoder: KeyListDecoder
    let pin: Pin
    /// The decoder's mask, read first by a callback (no struct copy, no allocation).
    private(set) var watchedMask: UInt64
    /// The touchpad: its layout once the descriptor has the report (nil: no touch is decoded), the report id the callback tests first (`UInt32.max`:
    /// none), the report's length and the bytes that matter, with what they were in the last report that mattered.
    private(set) var touchLayout: TouchLayout?
    private(set) var touchLength = Int.max
    private(set) var touchReportID = UInt32.max
    private var touchSignificant: [Int] = []
    private var touchLast: [UInt8] = []

    // MARK: Building

    /// SHA-256 as lowercase hex.
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The descriptor hashes to the pin (case ignored).
    static func isPinned(_ descriptor: Data, sha256 pin: String) -> Bool { sha256Hex(descriptor) == pin.lowercased() }

    /// The touch layout to decode with, or nil: the descriptor must be the pinned one and must have the touch report the layout names. Pure.
    static func touchLayout(forDescriptor data: Data, pin: Pin) -> TouchLayout? {
        guard let layout = pin.touch, isPinned(data, sha256: pin.descriptorSHA256),
              HIDReportDescriptor.parse([UInt8](data)).layout(forReport: layout.reportID) != nil else { return nil }
        return layout
    }

    /// The decoding for `descriptor`, or why there is none. The touch is armed too when the descriptor has its report; `touchLayout` says whether it did.
    static func make(descriptor: Data?, pin: Pin, sources: [GKeySource]) -> Result<KeyboardReportDecoding, Refusal> {
        guard let descriptor, isPinned(descriptor, sha256: pin.descriptorSHA256) else { return .failure(.notThePinnedDescriptor) }
        let parsed = HIDReportDescriptor.parse([UInt8](descriptor))
        guard let d = KeyListDecoder(descriptor: parsed, sources: sources, keyListReportID: pin.keyListReportID) else { return .failure(.noKeyReport) }
        var out = KeyboardReportDecoding(decoder: d, pin: pin, watchedMask: d.watchedMask)
        if let layout = touchLayout(forDescriptor: descriptor, pin: pin) {
            out.touchLayout = layout
            out.touchLength = layout.length
            out.touchReportID = UInt32(layout.reportID)
            out.touchSignificant = layout.significantBytes
            out.touchLast = [UInt8](repeating: 0, count: layout.length)
        }
        return .success(out)
    }

    private init(decoder: KeyListDecoder, pin: Pin, watchedMask: UInt64) {
        self.decoder = decoder
        self.pin = pin
        self.watchedMask = watchedMask
    }

    /// The G-key sources changed (a key learned for a G-key, O7n): the decoder is built again over the descriptor it already has. A decoder that cannot
    /// be built (no report carries a source) is left as it was.
    mutating func setSources(_ sources: [GKeySource]) {
        guard let d = KeyListDecoder(descriptor: decoder.descriptor, sources: sources, keyListReportID: pin.keyListReportID) else { return }
        decoder = d
        watchedMask = d.watchedMask
    }

    // MARK: Decoding

    /// Whether `reportID` is one the key list decode wants (the callback's first test).
    @inline(__always)
    func watchesKeys(reportID: UInt32) -> Bool { reportID < 64 && watchedMask & (1 << UInt64(reportID)) != 0 }

    /// The G-keys down and every keyboard-page usage down in one watched report; nil when it says nothing about the keys (as `KeyListDecoder.decode`).
    func keys(reportID: Int, bytes: [UInt8]) -> (bits: UInt8, keys: [Int])? { decoder.decode(reportID: reportID, bytes: bytes) }

    /// The touch report (hundreds a second, nearly all of them identical in the bytes that matter): compared in place, decoded only on a change. nil for
    /// no change, a report that is too short, or no touch layout.
    mutating func touchChange(_ report: UnsafeBufferPointer<UInt8>) -> TouchSample? {
        guard report.count >= touchLength else { return nil }
        var changed = false
        for i in touchSignificant where report[i] != touchLast[i] { changed = true; break }
        guard changed else { return nil }
        for i in touchSignificant { touchLast[i] = report[i] }
        guard let layout = touchLayout else { return nil }
        return layout.sample(report)
    }

    /// The touch compare starts from nothing again (a new claim of the interface).
    mutating func resetTouch() {
        if touchLayout != nil { touchLast = [UInt8](repeating: 0, count: touchLast.count) }
    }

    /// Touch is not decoded any more (the device went away).
    mutating func dropTouch() {
        touchLayout = nil
        touchLength = Int.max
        touchReportID = UInt32.max
    }
}

extension Result where Success == KeyboardReportDecoding, Failure == KeyboardReportDecoding.Refusal {
    /// The descriptor was the pinned one (a decoding was made, or only the G-key usages were missing).
    var isPinned: Bool {
        if case .failure(.notThePinnedDescriptor) = self { return false }
        return true
    }
}
