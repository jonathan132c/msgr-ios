import MsgrCore
import XCTest

final class DeviceNameTests: XCTestCase {
    func testTrimsSurroundingWhitespace() {
        XCTAssertEqual(DeviceName("  Jon's iPhone \n")?.value, "Jon's iPhone")
    }

    func testBlankIsRejected() {
        XCTAssertNil(DeviceName("   "))
        XCTAssertNil(DeviceName(""))
    }

    func testCapsAtFiftyCharacters() {
        let long = String(repeating: "a", count: 80)
        XCTAssertEqual(DeviceName(long)?.value.count, DeviceName.maxLength)
        XCTAssertEqual(DeviceName.maxLength, 50)
    }
}
