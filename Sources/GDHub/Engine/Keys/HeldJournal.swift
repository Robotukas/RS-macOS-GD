import Foundation

/// What the poster holds down right now (the keys and mouse buttons), kept in `state/held-outputs.json` so that the next engine start,
/// after a crash, can let go of them (docs/plans/output-layer-plan.md 3.2, `HeldJournal`; app-profiles-plan.md, "K"). The poster writes it
/// only when the held set changes, and before a key goes down (so a crash can only cause a needless key-up, never a stuck key).
protocol HeldJournalStoring: AnyObject {
    /// The outputs the last run left held, as `ControlOutput.string`s, and the way they went down on: `events` ones are let go with posted
    /// key-ups at the next start, `driver` ones are only cleared (the driver let go when that run's connection went).
    func read() -> (route: OutputRoute, held: [String])
    /// Replaces the held set. An empty set removes the file.
    func write(_ held: [String], route: OutputRoute)
}

final class HeldJournalFile: HeldJournalStoring, @unchecked Sendable {
    static let fileName = "state/held-outputs.json"

    /// Schema 2 adds `path`; a file without it (schema 1) was written by a build that had only events.
    private struct Payload: Codable {
        var schema = 2
        var path: String?
        var held: [String]
    }

    private let url: URL

    /// The default is the data folder's file (`GDHUB_SUPPORT_DIR`, a throw-away folder under the unit tests).
    init(url: URL = MappingStore.defaultURL(fileName: HeldJournalFile.fileName)) { self.url = url }

    func read() -> (route: OutputRoute, held: [String]) {
        guard let data = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(Payload.self, from: data) else { return (.events, []) }
        return (p.path.flatMap(OutputRoute.init(rawValue:)) ?? .events, p.held)
    }

    func write(_ held: [String], route: OutputRoute) {
        if held.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        guard let data = try? e.encode(Payload(path: route.rawValue, held: held)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
