import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-33.16-IOS AC4: the "Screenshot lock" vector of docs/content-schema.md, read from the doc by
/// `ContentDocumentVectorTests.vectors()`, decodes to the document it names and is exactly what the canonical encoder
/// writes; a malformed document is Unsupported — never `locked: false`, so a bad report can never clear a banner.
final class ScreenshotLockVectorTests: XCTestCase {
    private static let lockJSON = #"{"kind":"screenshotLock","locked":true,"timestamp":1800000000000,"v":1}"#

    private func vector() throws -> ContentDocumentVectorTests.Vector {
        try XCTUnwrap(ContentDocumentVectorTests.vectors().first { $0.name.hasPrefix("Screenshot lock (MSGR") })
    }

    func testTheDocCarriesTheExactVector() throws {
        let lock = try vector()
        XCTAssertEqual(String(bytes: lock.json, encoding: .utf8), Self.lockJSON)
        XCTAssertEqual(lock.json.count, 71, "the doc's byte count")
        XCTAssertEqual(lock.paddedLength, 160)
        XCTAssertEqual(ContentPadding.pad(lock.json).count, 160)
    }

    func testTheVectorDecodesAndTheEncoderWritesItByteForByte() throws {
        let lock = try vector()
        let expected = ContentDocument.screenshotLock(locked: true, timestamp: 1_800_000_000_000)
        XCTAssertEqual(ContentDocument.decode(lock.json), expected)
        XCTAssertEqual(expected.encoded(), lock.json)
    }

    func testTheFalseCaseRoundTrips() {
        let off = ContentDocument.screenshotLock(locked: false, timestamp: 7)
        XCTAssertEqual(
            String(bytes: off.encoded(), encoding: .utf8),
            #"{"kind":"screenshotLock","locked":false,"timestamp":7,"v":1}"#
        )
        XCTAssertEqual(ContentDocument.decode(off.encoded()), off)
    }

    /// A missing timestamp, a missing field or a field that is not a JSON boolean is Unsupported — never `false`.
    func testAMalformedLockIsUnsupported() {
        let unsupported = ContentDocument.unsupported(timestamp: 5)
        let cases: [String: ContentDocument] = [
            #"{"kind":"screenshotLock","locked":"true","timestamp":5,"v":1}"#: unsupported,
            #"{"kind":"screenshotLock","locked":1,"timestamp":5,"v":1}"#: unsupported,
            #"{"kind":"screenshotLock","locked":null,"timestamp":5,"v":1}"#: unsupported,
            #"{"kind":"screenshotLock","timestamp":5,"v":1}"#: unsupported,
            #"{"kind":"screenshotLock","locked":true,"v":1}"#: .unsupported(timestamp: nil),
            #"{"kind":"screenshotLock","locked":true,"timestamp":5,"v":2}"#: unsupported,
        ]
        for (json, expected) in cases {
            XCTAssertEqual(ContentDocument.decode(Data(json.utf8)), expected, json)
        }
    }

    /// The policy and the lock are different kinds: neither decodes as the other.
    func testALockIsNotAPolicy() {
        let policy = Data(#"{"blockScreenshotters":true,"kind":"screenshotLock","timestamp":5,"v":1}"#.utf8)
        XCTAssertEqual(ContentDocument.decode(policy), .unsupported(timestamp: 5))
        let lock = Data(#"{"kind":"screenshotPolicy","locked":true,"timestamp":5,"v":1}"#.utf8)
        XCTAssertEqual(ContentDocument.decode(lock), .unsupported(timestamp: 5))
    }
}
