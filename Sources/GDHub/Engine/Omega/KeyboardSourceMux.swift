import Foundation

/// K2c of docs/plans/omega-keys-driver-plan.md: the one place that decides which source feeds the pad, the shared `KeyListReader` or the
/// `DriverKeyboardFeed`. In practice only one is open at a time (the driver holds the interface, or macOS's own driver does); the mux makes the
/// transitions clean:
/// - the pad is told `keyboardOpenChanged` once per change, and only for the source that is open (a source that is not the open one says nothing to the
///   pad: its keys, touch and layout are dropped);
/// - a switch from one open source to the other is a close and then an open, so nothing the old source held down stays down in the pad;
/// - when a source closes that is not the one the pad is on, the pad is not told.
/// All on the engine's queue.
final class KeyboardSourceMux {
    enum Source: Equatable, Sendable { case shared, driver }

    /// What the pad is given. `exclusive`: the open source holds the interface exclusively (the driver always does; the shared reader says which).
    struct Sink {
        var keys: (Int, UInt8, [Int]) -> Void
        var touch: (TouchSample) -> Void
        var open: (Bool, _ exclusive: Bool) -> Void
        var layoutKnown: (Bool) -> Void
    }

    private let sink: Sink
    /// The source the pad is on now; nil while none is open.
    private(set) var active: Source?
    private var exclusive: [Source: Bool] = [:]
    /// Pad's opens and closes, for the log and the tests.
    private(set) var opens = 0
    private(set) var closes = 0

    init(_ sink: Sink) { self.sink = sink }

    /// `source` opened its interface. The pad is on it from now: a different source that was active is closed first.
    func opened(_ source: Source, exclusive isExclusive: Bool) {
        exclusive[source] = isExclusive
        if active == source {
            // The same source opened again (a new claim, a re-enumeration): the pad lets go of every key and takes it again.
            sink.open(false, false); closes += 1
        } else if active != nil {
            sink.open(false, false); closes += 1
        }
        active = source
        sink.open(true, isExclusive); opens += 1
    }

    /// `source` closed. Only the active source's close reaches the pad.
    func closed(_ source: Source) {
        exclusive[source] = nil
        guard active == source else { return }
        active = nil
        sink.open(false, false); closes += 1
    }

    func keys(from source: Source, reportID: Int, bits: UInt8, usages: [Int]) {
        guard active == source else { return }
        sink.keys(reportID, bits, usages)
    }

    func touch(from source: Source, _ sample: TouchSample) {
        guard active == source else { return }
        sink.touch(sample)
    }

    /// A source's verdict on the descriptor: the active source's reaches the pad; with none active, the shared reader's does (as before the mux, when
    /// it was the only one).
    func layoutKnown(from source: Source, _ known: Bool) {
        guard active == source || (active == nil && source == .shared) else { return }
        sink.layoutKnown(known)
    }
}
