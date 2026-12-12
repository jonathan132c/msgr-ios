import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-33.10-IOS AC1/AC2: the "Screenshot policy", "Text with a screenshot requirement" and "Screenshot policy sent
/// sync" vectors of docs/content-schema.md, read from the doc by `ContentDocumentVectorTests.vectors()`, decode to the
/// documents they name and are exactly what the canonical encoder writes; a malformed policy is Unsupported; a text
/// without the field keeps its existing bytes.
final class ScreenshotPolicyVectorTests: XCTestCase {
    private static let policyJSON =
        #"{"blockScreenshotters":true,"kind":"screenshotPolicy","timestamp":1800000000000,"v":1}"#
    private static let textJSON =
        #"{"blockScreenshotters":true,"body":"hello","kind":"text","timestamp":1800000000000,"v":1}"#
    private static let syncJSON = [
        #"{"content":{"blockScreenshotters":true,"kind":"screenshotPolicy","timestamp":1800000900000,"v":1},"#,
        #""destinationAci":"7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d","kind":"sentSync","timestamp":1800000900000,"v":1}"#,
    ].joined()

    private static func vector(_ prefix: String) throws -> ContentDocumentVectorTests.Vector {
        try XCTUnwrap(ContentDocumentVectorTests.vectors().first { $0.name.hasPrefix(prefix) })
    }

    func testTheDocCarriesTheExactVectors() throws {
        let policy = try Self.vector("Screenshot policy (MSGR")
        XCTAssertEqual(String(bytes: policy.json, encoding: .utf8), Self.policyJSON)
        XCTAssertEqual(policy.json.count, 86, "the doc's byte count")
        XCTAssertEqual(policy.paddedLength, 160)

        let text = try Self.vector("Text with a screenshot requirement")
        XCTAssertEqual(String(bytes: text.json, encoding: .utf8), Self.textJSON)
        XCTAssertEqual(text.json.count, 89)
        XCTAssertEqual(text.paddedLength, 160)

        let sync = try Self.vector("Screenshot policy sent sync")
        XCTAssertEqual(String(bytes: sync.json, encoding: .utf8), Self.syncJSON)
        XCTAssertEqual(sync.json.count, 204)
        XCTAssertEqual(sync.paddedLength, 320)
    }

    func testThePolicyVectorDecodesAndTheEncoderWritesItByteForByte() throws {
        let vector = try Self.vector("Screenshot policy (MSGR")
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: vector.json) as? [String: Any])
        XCTAssertEqual(raw["v"] as? Int, ContentDocument.version)
        let expected = ContentDocument.screenshotPolicy(blockScreenshotters: true, timestamp: 1_800_000_000_000)
        XCTAssertEqual(ContentDocument.decode(vector.json), expected)
        XCTAssertEqual(String(bytes: expected.encoded(), encoding: .utf8), Self.policyJSON)
    }

    func testTheFalseCaseRoundTrips() {
        let off = ContentDocument.screenshotPolicy(blockScreenshotters: false, timestamp: 7)
        XCTAssertEqual(
            String(bytes: off.encoded(), encoding: .utf8),
            #"{"blockScreenshotters":false,"kind":"screenshotPolicy","timestamp":7,"v":1}"#
        )
        XCTAssertEqual(ContentDocument.decode(off.encoded()), off)
    }

    /// A missing timestamp, a missing field or a field that is not a JSON boolean is Unsupported — never `false`.
    func testAMalformedPolicyIsUnsupported() {
        let unsupported = ContentDocument.unsupported(timestamp: 5)
        let cases: [String: ContentDocument] = [
            #"{"blockScreenshotters":"true","kind":"screenshotPolicy","timestamp":5,"v":1}"#: unsupported,
            #"{"blockScreenshotters":1,"kind":"screenshotPolicy","timestamp":5,"v":1}"#: unsupported,
            #"{"blockScreenshotters":null,"kind":"screenshotPolicy","timestamp":5,"v":1}"#: unsupported,
            #"{"kind":"screenshotPolicy","timestamp":5,"v":1}"#: unsupported,
            #"{"blockScreenshotters":true,"kind":"screenshotPolicy","v":1}"#: .unsupported(timestamp: nil),
            #"{"blockScreenshotters":true,"kind":"screenshotPolicy","timestamp":5,"v":2}"#: unsupported,
        ]
        for (json, expected) in cases {
            XCTAssertEqual(ContentDocument.decode(Data(json.utf8)), expected, json)
        }
    }

    func testTheTextVectorCarriesTheRequirementAndANonBoolIsIgnoredNeverCostingTheText() throws {
        let vector = try Self.vector("Text with a screenshot requirement")
        let expected = ContentDocument.text(
            timestamp: 1_800_000_000_000, body: "hello", quote: nil, blockScreenshotters: true
        )
        XCTAssertEqual(ContentDocument.decode(vector.json), expected)
        XCTAssertEqual(String(bytes: expected.encoded(), encoding: .utf8), Self.textJSON)

        let plain = ContentDocument.text(timestamp: 1_800_000_000_000, body: "hello", quote: nil)
        for value in [#""true""#, "1", "null", "[true]", #"{"a":true}"#, "false"] {
            let json = #"{"blockScreenshotters":\#(value),"body":"hello","kind":"text","#
                + #""timestamp":1800000000000,"v":1}"#
            XCTAssertEqual(ContentDocument.decode(Data(json.utf8)), plain, "\(value) cost the text or set the flag")
        }
    }

    /// Regression: a text without a requirement is byte-identical to the "Text" vector (the field is written only when
    /// true), so no existing document changes.
    func testATextWithoutTheFieldKeepsItsExistingBytes() throws {
        let plain = try Self.vector("Text")
        let document = ContentDocument.text(timestamp: 1_800_000_000_000, body: "hello", quote: nil)
        XCTAssertEqual(document.encoded(), plain.json)
        XCTAssertEqual(String(bytes: document.encoded(), encoding: .utf8)?.contains("blockScreenshotters"), false)
        let explicitFalse = ContentDocument.text(
            timestamp: 1_800_000_000_000, body: "hello", quote: nil, blockScreenshotters: false
        )
        XCTAssertEqual(explicitFalse.encoded(), plain.json)
    }

    func testTheSentSyncVectorNestsThePolicyAndRoundTrips() throws {
        let vector = try Self.vector("Screenshot policy sent sync")
        let expected = ContentDocument.sentSync(
            destinationAci: "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d",
            timestamp: 1_800_000_900_000,
            content: .screenshotPolicy(blockScreenshotters: true, timestamp: 1_800_000_900_000)
        )
        XCTAssertEqual(ContentDocument.decode(vector.json), expected)
        XCTAssertEqual(String(bytes: expected.encoded(), encoding: .utf8), Self.syncJSON)
    }
}
