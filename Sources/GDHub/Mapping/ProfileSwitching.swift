import Foundation

/// The rules of switching profiles (docs/plans/app-profiles-plan.md, "P5: switching in the engine"), as plain functions of the profiles file
/// and what the engine remembers, so they are tested without a controller. The engine's `ProfileSwitcher` calls them; nothing here writes a file.
enum ProfileSwitching {
    /// The list of profiles the app in front uses: its own, or `otherApps`' for any other app.
    struct Bucket: Equatable, Sendable {
        /// `ProfileApp.key` of the app with a list of its own; nil for every other app.
        var appKey: String?
        /// Profile ids in order: position 1 is the first.
        var profiles: [String]
    }

    /// The list for `app` (nil: nothing known about the front app, which is "any other app").
    static func bucket(for app: FrontApp?, in file: ProfilesFile) -> Bucket {
        if let app, let entry = file.apps.first(where: { $0.match.matches(app) }) {
            return Bucket(appKey: entry.key, profiles: entry.profiles)
        }
        return Bucket(appKey: nil, profiles: file.otherApps)
    }

    /// The profile to start on when the front app moves into `bucket`: the one last used there (owner's answer 4), else its first. The apps with no
    /// list of their own share one memory, `lastOther` (the owner, 2026-12-02, in place of answer 3's "Default"). A remembered profile that left
    /// the list is not used.
    static func entering(_ bucket: Bucket, lastUsed: [String: String], lastOther: String?) -> String? {
        let remembered = bucket.appKey.map { lastUsed[$0] } ?? lastOther
        if let id = remembered, bucket.profiles.contains(id) { return id }
        return bucket.profiles.first
    }

    /// Profile's short press: the profile after `active` in `list`, wrapping; the first when `active` is not in it; nil for an empty list.
    static func next(after active: String?, in list: [String]) -> String? {
        guard !list.isEmpty else { return nil }
        guard let active, let i = list.firstIndex(of: active) else { return list.first }
        return list[(i + 1) % list.count]
    }

    /// Profile + G`position` (1...5): that place in `list`; nil when there is none (an empty position does nothing).
    static func profile(atPosition position: Int, in list: [String]) -> String? {
        position >= 1 && position <= list.count ? list[position - 1] : nil
    }
}
