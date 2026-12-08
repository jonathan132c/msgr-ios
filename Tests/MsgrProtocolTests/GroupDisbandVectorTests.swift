import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-33.15-IOS AC1: the "Group disband" vector of docs/content-schema.md, read from the doc by
/// `ContentDocumentVectorTests.vectors()`, decodes as a `groupDisband` for its group, timestamp and version, and is
/// exactly what the canonical encoder writes.
final class GroupDisbandVectorTests: XCTestCase {
    private static let groupID = "00000000-0000-4000-8000-0000000000aa"
    private static let json =
        #"{"groupId":"00000000-0000-4000-8000-0000000000aa","kind":"groupDisband","timestamp":1800000000000,"v":1}"#

    private static func vector() throws -> ContentDocumentVectorTests.Vector {
        try XCTUnwrap(ContentDocumentVectorTests.vectors().first { $0.name.hasPrefix("Group disband") })
    }

    func testTheDocCarriesTheExactGroupDisbandVector() throws {
        let vector = try Self.vector()
        XCTAssertEqual(String(bytes: vector.json, encoding: .utf8), Self.json)
        XCTAssertEqual(vector.json.count, 104, "the doc's byte count")
        XCTAssertEqual(vector.paddedLength, 160)
    }

    func testTheVectorDecodesAsAGroupDisbandForItsGroupTimestampAndVersion() throws {
        let vector = try Self.vector()
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: vector.json) as? [String: Any])
        XCTAssertEqual(raw["v"] as? Int, ContentDocument.version)
        XCTAssertEqual(
            ContentDocument.decode(vector.json),
            .groupDisband(groupId: Self.groupID, timestamp: 1_800_000_000_000)
        )
    }

    func testTheEncoderWritesTheVectorByteForByte() {
        let produced = ContentDocument.groupDisband(groupId: Self.groupID, timestamp: 1_800_000_000_000).encoded()
        XCTAssertEqual(String(bytes: produced, encoding: .utf8), Self.json)
    }

    /// A missing, empty or non-UUID `groupId` (or a missing timestamp) is Unsupported; an upper-case id is lowercased.
    func testAMalformedGroupDisbandIsUnsupported() {
        let id = Self.groupID
        let cases: [String: ContentDocument] = [
            #"{"kind":"groupDisband","timestamp":5,"v":1}"#: .unsupported(timestamp: 5),
            #"{"groupId":"","kind":"groupDisband","timestamp":5,"v":1}"#: .unsupported(timestamp: 5),
            #"{"groupId":"not-a-uuid","kind":"groupDisband","timestamp":5,"v":1}"#: .unsupported(timestamp: 5),
            #"{"groupId":"\#(id)","kind":"groupDisband","v":1}"#: .unsupported(timestamp: nil),
            #"{"groupId":"\#(id.uppercased())","kind":"groupDisband","timestamp":5,"v":1}"#:
                .groupDisband(groupId: id, timestamp: 5),
        ]
        for (json, expected) in cases {
            XCTAssertEqual(ContentDocument.decode(Data(json.utf8)), expected, json)
        }
    }
}
