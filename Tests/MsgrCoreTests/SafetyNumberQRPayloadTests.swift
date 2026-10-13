import Foundation
import MsgrCore
import XCTest

final class SafetyNumberQRPayloadTests: XCTestCase {
    func testRoundTripsArbitraryBytes() {
        let bytes = Data((0 ..< 74).map { UInt8($0 * 7 & 0xFF) })

        let text = SafetyNumberQRPayload.encode(bytes)

        XCTAssertEqual(SafetyNumberQRPayload.decode(text), bytes)
    }

    func testEncodingIsStandardPaddedBase64() {
        XCTAssertEqual(SafetyNumberQRPayload.encode(Data([0x08, 0x02, 0x12])), "CAIS")
        XCTAssertEqual(SafetyNumberQRPayload.encode(Data([0xFF, 0xFE])), "//4=")
    }

    func testDecodeIgnoresSurroundingWhitespace() {
        XCTAssertEqual(SafetyNumberQRPayload.decode("  CAIS\n"), Data([0x08, 0x02, 0x12]))
    }

    func testGarbageAndEmptyTextDecodeToNil() {
        XCTAssertNil(SafetyNumberQRPayload.decode("not a fingerprint!"))
        XCTAssertNil(SafetyNumberQRPayload.decode(""))
        XCTAssertNil(SafetyNumberQRPayload.decode("   "))
        XCTAssertNil(SafetyNumberQRPayload.decode("https://example.com/"))
    }
}
