import Foundation

/// The one source of every path a controller owns in the data folder (docs/plans/omega-plan.md §5, "Files per device"). Foundation only: the
/// app and the engine both compile it.
///
/// - **The Envision's names are exactly today's**, byte for byte, as literal strings (a test pins each one). Nothing is derived from the
///   device id for it.
/// - **Any other controller** keeps its files under `devices/<id>/` (`layout.json`, `layout.before-edit.json`, `layout-backups/`,
///   `mapping.json`, `mapping-backups/`, `learned-keys.json`, `learned-keys-backups/`, `state/...`). No path of it is a path of another controller, except the shared ones below.
/// - **One profile library** (V3-Q2, the owner, 2026-12-07): the Envision's `envision-pro-profiles.json`, its backups and its migration copy
///   are the library of every controller. Each profile carries the id of the controller it was created for (`Profile.device`); a controller
///   sees only its own. What each controller keeps apart is its *state* (the active profile, the profile last used in each app), its hold and
///   its in-flight file, because each controller has its own active profile.
/// - Shared by all, in a folder of their own: `dev-runs/` reports, `dev-scripts/`, the engine's status files.
///
/// The 2026-11-10 incident this guards against: with the Envision's fixed names, one device's pre-edit recovery put another device's
/// snapshot into its own layout.
struct DeviceFiles: Equatable, Sendable {
    let deviceID: String
    /// nil: the data folder (`MappingStore.defaultURL`: `GDHUB_SUPPORT_DIR`, a throw-away folder under the unit tests, else the real one).
    /// A test that wants two devices side by side in a folder of its own gives it here.
    private let root: URL?

    init(deviceID: String, root: URL? = nil) {
        self.deviceID = deviceID
        self.root = root
    }

    static let envision = DeviceFiles(deviceID: DeviceRegistry.envisionID)

    /// The files of controller `id` in the data folder.
    static func device(_ id: String) -> DeviceFiles { DeviceFiles(deviceID: id) }

    /// The same device's files under another folder (tests).
    func inFolder(_ folder: URL) -> DeviceFiles { DeviceFiles(deviceID: deviceID, root: folder) }

    var isEnvision: Bool { deviceID == DeviceRegistry.envisionID }

    /// Whether `id` can be part of a path (letters, digits, "-" and "_"): a description with any other id is not used, so no id can name a
    /// parent folder or another device's file.
    static func isPlainID(_ id: String) -> Bool {
        !id.isEmpty && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }
    }

    // MARK: Paths relative to the data folder

    /// `devices/<id>/` for any controller but the Envision; nothing for the Envision.
    private var folder: String { isEnvision ? "" : "devices/\(deviceID)/" }

    var layout: String { isEnvision ? "envision-pro-layout.json" : folder + "layout.json" }
    /// The layout as it was when Edit layout began; on disk only while editing.
    var layoutBeforeEdit: String { isEnvision ? "envision-pro-layout.before-edit.json" : folder + "layout.before-edit.json" }
    static let layoutBackupsName = "layout-backups"
    var layoutBackups: String { folder + Self.layoutBackupsName }
    var mapping: String { isEnvision ? "envision-pro-mapping.json" : folder + "mapping.json" }
    /// Beside the mapping file, whichever folder it is in (`MappingStore.backupsDirectory`).
    static let mappingBackupsName = "mapping-backups"
    var mappingBackups: String { folder + Self.mappingBackupsName }

    /// The keyboard keys GDHub learned for this controller's learnable controls (`DeviceDescription.learnableControls`), control id -> usage on
    /// page 7 (`LearnedKeysStore`). Only a controller whose description lists learnable controls ever has one; the Envision's name exists only so
    /// that no other controller's keys could ever be put in one of the Envision's files.
    var learnedKeys: String { isEnvision ? "envision-pro-learned-keys.json" : folder + "learned-keys.json" }
    /// What the engine remembers of the receiver's firmware and its keyboard interface's report descriptor (K2c, docs/plans/omega-keys-driver-plan.md): the
    /// `bcdDevice` and the descriptor bytes the shared reader saw under the pinned descriptor, which the driver mode decodes with and arms against.
    var receiverFirmware: String { isEnvision ? "state/receiver-firmware.json" : folder + "state/receiver-firmware.json" }
    /// The previous learned-keys file, kept each time it is replaced.
    static let learnedKeysBackupsName = "learned-keys-backups"
    var learnedKeysBackups: String { folder + Self.learnedKeysBackupsName }

    /// The profile library: one file for every controller (the Envision's).
    static let sharedProfiles = "envision-pro-profiles.json"
    static let sharedProfileBackups = "profile-backups"
    var profiles: String { Self.sharedProfiles }
    var profileBackups: String { Self.sharedProfileBackups }

    /// The controller's own memory of the library: its active profile and the profile last used in each app.
    var profilesState: String { isEnvision ? "state/profiles-state.json" : folder + "state/profiles-state.json" }
    /// Left while Developer mode's test profile set is held (the Envision's rows 22-24).
    var profilesTestSet: String { isEnvision ? "state/profiles-testset.json" : folder + "state/profiles-testset.json" }
    var holdSetting: String { isEnvision ? "state/controller-hold.json" : folder + "state/controller-hold.json" }
    var holdSetUps: String { isEnvision ? "state/controller-hold-setups.json" : folder + "state/controller-hold-setups.json" }
    /// What the app has changed on the controller and has to give back (carries `deviceID`).
    var inflight: String { isEnvision ? "dev-runs/.controller-inflight" : folder + "state/controller-inflight" }

    /// Folders and files every controller shares (listed so a test can say nothing else is shared).
    static let sharedPaths: Set<String> = [sharedProfiles, sharedProfileBackups]

    /// Every path this controller owns, shared ones included, relative to the data folder.
    var allPaths: [String] {
        [layout, layoutBeforeEdit, layoutBackups, mapping, mappingBackups, profiles, profileBackups, profilesState, profilesTestSet,
         holdSetting, holdSetUps, inflight, learnedKeys, learnedKeysBackups, receiverFirmware]
    }

    /// The paths that belong to this controller alone.
    var ownPaths: [String] { allPaths.filter { !Self.sharedPaths.contains($0) } }

    // MARK: URLs

    func url(_ relative: String) -> URL {
        if let root { return root.appendingPathComponent(relative) }
        return MappingStore.defaultURL(fileName: relative)
    }

    var layoutURL: URL { url(layout) }
    var layoutBeforeEditURL: URL { url(layoutBeforeEdit) }
    var layoutBackupsURL: URL { url(layoutBackups) }
    var mappingURL: URL { url(mapping) }
    var learnedKeysURL: URL { url(learnedKeys) }
    var learnedKeysBackupsURL: URL { url(learnedKeysBackups) }
    var receiverFirmwareURL: URL { url(receiverFirmware) }
    var profilesURL: URL { url(profiles) }
    var profilesStateURL: URL { url(profilesState) }
    var profilesTestSetURL: URL { url(profilesTestSet) }
    var holdSettingURL: URL { url(holdSetting) }
    var holdSetUpsURL: URL { url(holdSetUps) }
    var inflightURL: URL { url(inflight) }
}
