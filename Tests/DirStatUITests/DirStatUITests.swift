import XCTest
@testable import DirStatUI

final class DirStatUITests: XCTestCase {
    @MainActor
    func testRootViewConstructs() {
        _ = RootView()
    }
}
