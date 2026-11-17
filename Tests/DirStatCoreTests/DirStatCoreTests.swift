import XCTest
@testable import DirStatCore

final class DirStatCoreTests: XCTestCase {
    func testPlaceholder() {
        XCTAssertEqual(DirStatCore.version, "0.1.0")
    }
}
