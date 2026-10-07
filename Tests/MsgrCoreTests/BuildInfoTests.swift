import MsgrCore
import XCTest

final class BuildInfoTests: XCTestCase {
    func testVersionIsDottedTriple() {
        let parts = BuildInfo.version.split(separator: ".")
        XCTAssertEqual(parts.count, 3)
        XCTAssertTrue(parts.allSatisfy { Int($0) != nil }, BuildInfo.version)
    }
}
