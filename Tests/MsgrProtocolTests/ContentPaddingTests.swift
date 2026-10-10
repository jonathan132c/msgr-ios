import Foundation
@testable import MsgrProtocol
import XCTest

/// AC4: content is zero-padded to the NEXT multiple of 160 bytes — both edges — and unpadding restores it.
final class ContentPaddingTests: XCTestCase {
    private func document(_ count: Int) -> Data {
        Data(repeating: UInt8(ascii: "x"), count: count)
    }

    func testA160ByteDocumentPadsTo320() {
        XCTAssertEqual(ContentPadding.pad(document(160)).count, 320)
    }

    func testA159ByteDocumentPadsTo160() {
        XCTAssertEqual(ContentPadding.pad(document(159)).count, 160)
    }

    func testEveryBucketEdgeAndTheEmptyDocument() {
        XCTAssertEqual(ContentPadding.pad(Data()).count, 160)
        XCTAssertEqual(ContentPadding.pad(document(1)).count, 160)
        XCTAssertEqual(ContentPadding.pad(document(319)).count, 320)
        XCTAssertEqual(ContentPadding.pad(document(320)).count, 480)
    }

    func testThePaddingIsZeroBytesAndUnpadRestoresTheDocument() {
        for count in [0, 1, 159, 160, 161, 319, 320] {
            let original = document(count)
            let padded = ContentPadding.pad(original)
            XCTAssertTrue(padded.dropFirst(count).allSatisfy { $0 == 0 }, "padding of \(count) is not all zero")
            XCTAssertEqual(ContentPadding.unpad(padded), original, "unpad(pad(\(count) bytes))")
        }
    }
}
