import Foundation
import MsgrAPI
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-6.12-IOS AC4: the "Group photo attachment" vector of docs/content-schema.md ("Group messages"), read from the
/// doc by `ContentDocumentVectorTests.vectors()` — the cross-client bytes MSGR-6.13-DESKTOP and Android pin.
final class GroupAttachmentVectorTests: XCTestCase {
    private static let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"

    private static func vector() throws -> ContentDocumentVectorTests.Vector {
        try XCTUnwrap(ContentDocumentVectorTests.vectors().first { $0.name.hasPrefix("Group photo attachment") })
    }

    /// The pinned vector decodes to an attachment naming its group, its bytes are what the encoder writes (sorted,
    /// `groupId` between `body` and `kind`), and `groupId` is the only difference from a 1:1 document.
    func testTheGroupAttachmentVectorNamesItsGroupAndIsCanonical() throws {
        let vector = try Self.vector()
        XCTAssertEqual(vector.json.count, 418, "the doc's byte count")
        XCTAssertEqual(vector.paddedLength, 480)
        guard case let .attachment(timestamp, body, files, timer, groupId) = ContentDocument.decode(vector.json) else {
            return XCTFail("the group attachment vector did not decode as an attachment")
        }
        XCTAssertEqual(groupId, Self.groupID)
        XCTAssertEqual(timestamp, 1_800_000_720_000)
        XCTAssertEqual(body, "Meeting notes")
        XCTAssertNil(timer)
        XCTAssertEqual(files.first?.viewOnce, false)
        XCTAssertEqual(files.first?.key, Data(repeating: 0x11, count: 32))
        let produced = ContentDocument.attachment(
            timestamp: timestamp, body: body, attachments: files, groupId: Self.groupID
        ).encoded()
        XCTAssertEqual(String(bytes: produced, encoding: .utf8), String(bytes: vector.json, encoding: .utf8))
        let oneToOne = ContentDocument.attachment(timestamp: timestamp, body: body, attachments: files).encoded()
        XCTAssertEqual(String(bytes: oneToOne, encoding: .utf8)?.contains("groupId"), false, "a 1:1 attachment changed")
    }

    /// A present `groupId` must be one UUID (the typing rule): anything else is Unsupported, never re-read as 1:1;
    /// `null` reads as absent, and an upper-case id is kept lowercased.
    func testAGroupAttachmentWithAMalformedGroupIdIsUnsupported() throws {
        let json = try XCTUnwrap(String(bytes: Self.vector().json, encoding: .utf8))
        let id = Self.groupID
        let stripped = json.replacingOccurrences(of: #","groupId":"\#(id)""#, with: "")
        let withoutGroup = ContentDocument.decode(Data(stripped.utf8))
        let cases: [String: ContentDocument] = [
            #""not-a-uuid""#: .unsupported(timestamp: 1_800_000_720_000),
            #""""#: .unsupported(timestamp: 1_800_000_720_000),
            "7": .unsupported(timestamp: nil),
            "null": withoutGroup,
        ]
        for (bad, expected) in cases {
            let malformed = json.replacingOccurrences(of: #""\#(id)""#, with: bad)
            XCTAssertEqual(ContentDocument.decode(Data(malformed.utf8)), expected, bad)
        }
        guard case .attachment(_, _, _, _, nil) = withoutGroup else {
            return XCTFail("the document without groupId is not a 1:1 attachment")
        }
        let upper = json.replacingOccurrences(of: id, with: id.uppercased())
        guard case let .attachment(_, _, _, _, groupId) = ContentDocument.decode(Data(upper.utf8)) else {
            return XCTFail("an upper-case groupId did not decode")
        }
        XCTAssertEqual(groupId, id)
    }

    /// An attachment naming a group, arriving 1:1, is never filed in the sender's 1:1 conversation: Unsupported.
    func testAGroupAttachmentArriving1To1IsUnsupported() throws {
        let document = try ContentDocument.decode(Self.vector().json)
        let envelope = IncomingEnvelope(
            guid: "g", type: "ciphertext", sourceAci: "a", sourceDeviceId: 1, timestamp: 7, content: Data()
        )
        XCTAssertEqual(EnvelopeProcessor.content(document, envelope: envelope), .unsupported(timestamp: 7))
    }
}
