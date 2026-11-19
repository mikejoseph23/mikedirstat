@testable import DirStatUI
import XCTest

final class OtherUsersMountTests: XCTestCase {
    private let mounts: [OtherUsersMount.Record] = [
        .init(mountPoint: "/", ownerUID: 0, isLocal: true),
        .init(mountPoint: "/Volumes/vault", ownerUID: 502, isLocal: false),
        .init(mountPoint: "/Volumes/mine", ownerUID: 503, isLocal: false),
        .init(mountPoint: "/Volumes/USB", ownerUID: 502, isLocal: true),
    ]

    private func match(_ path: String) -> String? {
        OtherUsersMount.record(containing: path, in: mounts, me: 503)?.mountPoint
    }

    func testShareMountedByAnotherUserMatchesItsRootAndFolders() {
        XCTAssertEqual(match("/Volumes/vault"), "/Volumes/vault")
        XCTAssertEqual(match("/Volumes/vault/photos/2024"), "/Volumes/vault")
    }

    func testOwnSharesLocalVolumesAndLookalikePathsDoNotMatch() {
        XCTAssertNil(match("/Volumes/mine"), "this user's own mount")
        XCTAssertNil(match("/Volumes/USB/x"), "a local volume is not a share")
        XCTAssertNil(match("/Volumes/vault2"), "a sibling with a common prefix")
        XCTAssertNil(match("/Users/me"), "the startup disk")
    }

    func testMessageNamesTheVolumeAndOwner() {
        let f = ScanFailure.otherUsersMount("/Volumes/vault", OtherUsersMount(mountPoint: "/Volumes/vault", ownerName: "pat"))
        XCTAssertTrue(f.detail.hasPrefix("vault was mounted by the macOS user pat"), f.detail)
        XCTAssertEqual(f.path, "/Volumes/vault")
    }

    func testTheLiveMountTableIsReadable() {
        XCTAssertTrue(OtherUsersMount.mountTable().contains { $0.mountPoint == "/" })
    }
}
