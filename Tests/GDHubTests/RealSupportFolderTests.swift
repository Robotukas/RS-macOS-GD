import XCTest
@testable import GDHub

/// The unit tests must never read or write the owner's real ~/Library/Application Support/GDHub: on 2026-11-10 a test
/// that began a layout edit left a pre-edit snapshot there and the next app start replaced the owner's layout with it.
final class RealSupportFolderTests: XCTestCase {
    func testEveryUserFileResolvesOutsideTheRealFolderUnderTests() {
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("GDHub", isDirectory: true).standardizedFileURL.path
        let urls = [ControlLayout.userLayoutURL, ControlLayout.preEditSnapshotURL, ControlLayout.backupsDirectory,
                    ControlLayout.beforeZonesURL, ControlLayout.backupsDirectory.appendingPathComponent("unreadable 2026-01-01 00-00-00.json"),
                    MappingStore.envisionPro.url, MappingStore.defaultURL(fileName: "dev-runs"), DevTemplates.folderURL]
        for u in urls {
            XCTAssertFalse(u.standardizedFileURL.path.hasPrefix(real), "\(u.path) is in the owner's real folder")
        }
    }

    /// O5a (docs/plans/omega-plan.md §5): every path of every controller joins this test. Each `DeviceFiles` path, and each store made from them,
    /// resolves under the unit tests' throw-away folder, never the real one.
    func testEveryPathOfEveryControllerResolvesOutsideTheRealFolderUnderTests() {
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("GDHub", isDirectory: true).standardizedFileURL.path
        let throwAway = MappingStore.testSupportDirectory!.standardizedFileURL.path
        var urls: [URL] = []
        for id in [DeviceRegistry.envisionID, "omega", "another"] {
            let files = DeviceFiles.device(id)
            urls += files.allPaths.map { files.url($0) }
            urls += [MappingStore(files: files).url, MappingStore(files: files).backupsDirectory, LayoutStore(files: files).userLayoutURL,
                     LayoutStore(files: files).preEditSnapshotURL, LayoutStore(files: files).backupsDirectory, LayoutStore(files: files).beforeZonesURL,
                     ControllerInflightStore.forDevice(files).url, files.holdSettingURL, files.holdSetUpsURL,
                     files.profilesURL, files.profilesStateURL, files.profilesTestSetURL,
                     files.learnedKeysURL, files.learnedKeysBackupsURL, LearnedKeysStore(files: files, groups: [["x"]]).url,
                     LearnedKeysStore(files: files, groups: [["x"]]).backupsDirectory]
        }
        urls += [ProfilesStore.envisionPro.url, ProfilesStore.envisionPro.backupsDirectory, ControllerInflightStore.defaultURL,
                 MappingStore.envisionPro.backupsDirectory]
        XCTAssertFalse(urls.isEmpty)
        for u in urls {
            XCTAssertFalse(u.standardizedFileURL.path.hasPrefix(real), "\(u.path) is in the owner's real folder")
            XCTAssertTrue(u.standardizedFileURL.path.hasPrefix(throwAway), "\(u.path) is not under the throw-away folder")
        }
    }
}
