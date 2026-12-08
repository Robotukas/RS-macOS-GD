import Foundation

/// The test profiles of Developer mode's rows 22 to 24 (docs/plans/app-profiles-plan.md, "Templates": "Test profiles never touch the owner's files
/// for good"). While a run holds the set, the engine composes from it instead of from the owner's profiles; the owner's profiles file is never
/// written, and everything is put back when the run ends, when the run's connection ends, and, after a crash, at the engine's next start.
enum TestProfileSet {
    /// Every test profile's id starts with this, so a state file that names one can be told from the owner's.
    static let idPrefix = "gdhub-test-"
    static let red = "gdhub-test-red"
    static let blue = "gdhub-test-blue"
    static let white = "gdhub-test-white"

    /// The three profiles: Red (nothing remapped), Blue (**B sends A**) and White (nothing remapped), so the bar's colour and the pad both say
    /// which one is in force.
    static var profiles: [Profile] {
        [Profile(id: red, name: "Test Red", colour: "#FF0000"),
         Profile(id: blue, name: "Test Blue", colour: "#0000FF", outputs: ["b": .pad(.a)]),
         Profile(id: white, name: "Test White", colour: "#FFFFFF")]
    }

    /// The set as a profiles file. With no app, every app uses Red, Blue, White in that order. With a bundle id, that app has its own list (Blue,
    /// then White) and every other app uses Red alone, so the app in front decides.
    static func file(app bundleID: String? = nil) -> ProfilesFile {
        let all = profiles
        guard let bundleID, !bundleID.isEmpty else {
            return ProfilesFile(profiles: all, otherApps: [red, blue, white])
        }
        let match = AppMatch(bundleID: bundleID, path: nil, name: nil)
        return ProfilesFile(profiles: all, apps: [ProfileApp(match: match, profiles: [blue, white])], otherApps: [red])
    }

    /// A state file whose active profile or last-used ids name a test profile was written while a set was held (it should not have been).
    static func isNamedBy(_ state: ProfilesState) -> Bool {
        (state.active?.hasPrefix(idPrefix) ?? false) || state.lastUsed.values.contains { $0.hasPrefix(idPrefix) }
    }
}

/// `state/profiles-testset.json`: left while a test set is held, with a copy of the profiles state as it was. The engine never writes the state
/// file while the set is held, so the copy changes nothing on a normal end; it is what the next start puts back after a crash (and then removes
/// the marker). With no URL it keeps the marker in memory (a test).
final class TestSetMarkerStore: @unchecked Sendable {
    static let fileName = DeviceFiles.envision.profilesTestSet
    static var standard: TestSetMarkerStore { forDevice(.envision) }

    /// The marker file of the controller `files` names.
    static func forDevice(_ files: DeviceFiles) -> TestSetMarkerStore { TestSetMarkerStore(url: files.profilesTestSetURL) }

    struct Marker: Codable, Equatable, Sendable {
        var schema = 1
        /// The profiles state (`state/profiles-state.json`) as it was before the set began.
        var state: ProfilesState
        /// The profile that was active (the composer's, so also when there was no state file) and whether the owner had a profiles file.
        var hadProfilesFile: Bool
    }

    private let url: URL?
    private let lock = NSLock()
    private var memory: Marker?

    init(url: URL? = nil) { self.url = url }

    func load() -> Marker? {
        lock.lock(); defer { lock.unlock() }
        guard let url else { return memory }
        guard let data = try? Data(contentsOf: url), let m = try? JSONDecoder().decode(Marker.self, from: data), m.schema == 1 else { return nil }
        return m
    }

    func save(_ marker: Marker) {
        lock.lock(); defer { lock.unlock() }
        memory = marker
        guard let url else { return }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? e.encode(marker) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    func remove() {
        lock.lock(); defer { lock.unlock() }
        memory = nil
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    var exists: Bool {
        lock.lock(); defer { lock.unlock() }
        if let url { return FileManager.default.fileExists(atPath: url.path) }
        return memory != nil
    }
}
