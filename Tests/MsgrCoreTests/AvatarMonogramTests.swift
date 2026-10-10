import MsgrCore
import XCTest

/// The shared avatar rules: two initials, and a tint index that is stable across launches (FNV-1a, not `hashValue`).
final class AvatarMonogramTests: XCTestCase {
    func testInitialsTakeTwoWordsOrTwoLetters() {
        XCTAssertEqual(AvatarMonogram.initials(for: "Mara Okafor"), "MO")
        XCTAssertEqual(AvatarMonogram.initials(for: "Tenants Union Board"), "TU")
        XCTAssertEqual(AvatarMonogram.initials(for: "dad"), "DA")
        XCTAssertEqual(AvatarMonogram.initials(for: ""), "")
    }

    func testTheTintIndexIsAFixedFunctionOfTheId() {
        // Pinned values: a change here re-tints every conversation for every user.
        XCTAssertEqual(AvatarMonogram.tintIndex(for: "mara-okafor", count: 5), 4)
        XCTAssertEqual(AvatarMonogram.tintIndex(for: "", count: 5), Int(UInt64(0xCBF2_9CE4_8422_2325) % 5))
        XCTAssertEqual(AvatarMonogram.tintIndex(for: "x", count: 0), 0, "a zero count is treated as one")
        for id in ["a", "dad", "family"] {
            XCTAssertLessThan(AvatarMonogram.tintIndex(for: id, count: 5), 5)
        }
    }
}
