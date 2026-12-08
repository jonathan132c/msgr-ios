import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-6.19-IOS AC3: the "Group sent sync" vector of docs/content-schema.md (read through
/// `ContentDocumentVectorTests.vectors()`, which also round-trips and pads it with every other vector) is pinned to
/// `ContentDocument.groupSentSync`, and the 1:1 "Sent sync" vector keeps its bytes.
final class GroupSentSyncVectorTests: XCTestCase {
    /// The documented group copy decodes to `groupSentSync` (no destination) and re-encodes byte for byte; the 1:1
    /// vector keeps its bytes and stays a 1:1 `sentSync`.
    func testTheGroupSentSyncVectorIsPinnedAndTheOneToOneVectorIsUnchanged() throws {
        let vectors = try ContentDocumentVectorTests.vectors()
        let group = try XCTUnwrap(vectors.first { $0.name == "Group sent sync (MSGR-6.19-IOS)" })
        let expected = ContentDocument.groupSentSync(
            groupId: "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00",
            timestamp: 1_800_000_780_000,
            content: .text(timestamp: 1_800_000_780_000, body: "see you at 7", quote: nil)
        )
        XCTAssertEqual(ContentDocument.decode(group.json), expected)
        XCTAssertEqual(expected.encoded(), group.json, "the group copy's bytes drifted from the doc")
        XCTAssertEqual(group.paddedLength, 320)
        let direct = try XCTUnwrap(vectors.first { $0.name == "Sent sync" })
        let oneToOne = ContentDocument.sentSync(
            destinationAci: "7c9e2b4d-1a3f-4e5b-8c6d-0f1e2a3b4c5d",
            timestamp: 1_800_000_600_000,
            content: .text(timestamp: 1_800_000_600_000, body: "there", quote: nil)
        )
        XCTAssertEqual(ContentDocument.decode(direct.json), oneToOne)
        XCTAssertEqual(oneToOne.encoded(), direct.json, "the 1:1 copy's bytes changed")
    }

    /// A present `groupId` decides: not one UUID is Unsupported (never a 1:1 copy, even with a destination); a valid
    /// one wins over a `destinationAci` and is lowercased.
    func testAGroupSentSyncsGroupIdMustBeOneUUIDAndRoutesOverAnyDestination() {
        let inner = #""content":{"v":1,"kind":"text","timestamp":7,"body":"x"}"#
        XCTAssertEqual(
            ContentDocument.decode(Data(
                (#"{"v":1,"kind":"sentSync","destinationAci":"b","groupId":"g","timestamp":7,"# + inner + "}").utf8
            )),
            .unsupported(timestamp: 7)
        )
        XCTAssertEqual(
            ContentDocument.decode(Data((#"{"v":1,"kind":"sentSync","destinationAci":"b","#
                    + #""groupId":"0F7A2B8E-6C1D-4F3A-9B2E-5D4C3B2A1F00","timestamp":7,"# + inner + "}").utf8)),
            .groupSentSync(
                groupId: "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00",
                timestamp: 7,
                content: .text(timestamp: 7, body: "x", quote: nil)
            )
        )
    }
}
