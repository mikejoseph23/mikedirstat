import XCTest
@testable import DirStatUI

final class DirStatUITests: XCTestCase {
    @MainActor
    func testMainWindowViewConstructs() {
        _ = MainWindowView()
    }
}
