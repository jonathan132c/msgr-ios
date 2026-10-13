import CoreImage
import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import XCTest

/// MSGR-2.7-IOS: the QR code CoreImage draws decodes back to the same payload (CIDetector stands in for the camera,
/// which only the iOS device path has — docs/manual-tests.md covers the real scan).
final class SafetyNumberQRCodeTests: XCTestCase {
    func testTheGeneratedCodeDecodesBackToThePayloadAndItsBytes() throws {
        let scannable = Data([0x08, 0x02, 0x12, 0x22, 0x0A, 0x20] + Array(repeating: 0x12, count: 32)
            + [0x1A, 0x22, 0x0A, 0x20] + Array(repeating: 0xBA, count: 32))
        let payload = SafetyNumberQRPayload.encode(scannable)

        let image = try XCTUnwrap(SafetyNumberQRCode.image(for: payload))
        let detector = try XCTUnwrap(
            CIDetector(
                ofType: CIDetectorTypeQRCode,
                context: nil,
                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
            )
        )
        let features = detector.features(in: CIImage(cgImage: image)).compactMap { $0 as? CIQRCodeFeature }

        XCTAssertEqual(features.count, 1)
        XCTAssertEqual(features.first?.messageString, payload)
        XCTAssertEqual(features.first?.messageString.flatMap(SafetyNumberQRPayload.decode), scannable)
    }

    func testAnEmptyPayloadDrawsNothing() {
        XCTAssertNil(SafetyNumberQRCode.image(for: ""))
    }
}
