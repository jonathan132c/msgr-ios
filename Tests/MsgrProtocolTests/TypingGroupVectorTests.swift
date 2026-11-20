import Foundation
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-22.4-IOS: the two group typing vectors checked into docs/content-schema.md are byte-identical to the producer's
/// (msgr-android's docs/content-schema.md, MSGR-22.1-ANDROID) and to MSGR-22.3-DESKTOP's (msgr-desktop's
/// docs/content-schema.md, once checked in), state their own lengths, and decode to a typing
/// document naming the group; the pre-22.4 typing bytes are unchanged and a malformed `groupId` is never a 1:1 signal.
final class TypingGroupVectorTests: XCTestCase {
    func testBothGroupVectorsAreInTheDocWithTheirStatedLengths() throws {
        let vectors = try TypingGroupVectors.all()
        XCTAssertEqual(vectors.map(\.name), ["typing-started-group", "typing-stopped-group"])
        for vector in vectors {
            XCTAssertEqual(vector.json.count, vector.bytes, vector.name)
            XCTAssertEqual(ContentPadding.pad(vector.json).count, vector.padded, vector.name)
        }
    }

    func testTheGroupVectorsDecodeToATypingDocumentNamingTheGroup() throws {
        XCTAssertEqual(
            try ContentDocument.decode(TypingGroupVectors.started()),
            .typing(.started, timestamp: 1_700_000_000_000, groupId: TypingGroupVectors.groupID)
        )
        XCTAssertEqual(
            try ContentDocument.decode(TypingGroupVectors.stopped()),
            .typing(.stopped, timestamp: 1_700_000_002_000, groupId: TypingGroupVectors.groupID)
        )
    }

    /// Cross-repo byte identity with the producer's checked-in vectors, read from the msgr-android checkout beside
    /// this repo or beside any of its ancestors (the fleet layout: a ticket worktree lives in `repos/.worktrees/`, the
    /// Android checkout in `repos/`); skipped by name only where none exists (a lone clone, CI).
    func testTheGroupVectorsAreByteIdenticalToAndroids() throws {
        guard let android = TypingGroupVectors.siblingDoc(repo: "msgr-android") else {
            throw XCTSkip("msgr-android's docs/content-schema.md is not checked out beside this repo or its ancestors")
        }
        let theirs = try TypingGroupVectors.all(in: android)
        let ours = try TypingGroupVectors.all()
        XCTAssertEqual(theirs.count, 2, "msgr-android's group vectors moved")
        XCTAssertEqual(ours.map(\.json), theirs.map(\.json), "the iOS copy of the group vectors drifted from Android's")
    }

    /// Cross-repo byte identity with MSGR-22.3-DESKTOP's vector, which its ticket checks into msgr-desktop's
    /// docs/content-schema.md, read from the sibling checkout found the same way as Android's. Desktop's doc may lay
    /// its vectors out in its own fence, so every single-line group typing document in it is compared on the bytes:
    /// each one naming this vector's group must be one of ours and both of ours must be there. Skipped by name only
    /// where the checkout or its doc is missing, or where the doc carries no group typing document yet (22.3 not
    /// landed); a group typing document with any other bytes is a failure, never a skip. A skip proves NOTHING about
    /// Desktop: byte identity with Desktop stays an open dependency on MSGR-22.3-DESKTOP until this test runs.
    func testTheGroupVectorsAreByteIdenticalToDesktops() throws {
        guard let desktop = TypingGroupVectors.siblingDoc(repo: "msgr-desktop") else {
            throw XCTSkip(Self.desktopPending("msgr-desktop's docs/content-schema.md is not checked out"))
        }
        let documents = try TypingGroupVectors.groupTypingDocuments(in: desktop)
        guard !documents.isEmpty else {
            throw XCTSkip(Self.desktopPending("msgr-desktop's docs/content-schema.md has no group typing vector"))
        }
        let theirs = documents.filter { $0.contains(TypingGroupVectors.groupID) }
        let ours = try TypingGroupVectors.vectorTexts()
        XCTAssertEqual(ours.count, 2)
        XCTAssertEqual(Set(theirs), Set(ours), "the iOS copy of the group vectors drifted from msgr-desktop's")
    }

    private static func desktopPending(_ reason: String) -> String {
        "\(reason): MSGR-22.3-DESKTOP has not landed its vector, so Desktop byte identity is UNPROVEN, not passed"
    }

    /// The desktop comparison's reader, pinned against this repo's own doc so it can never quietly find nothing: it
    /// finds exactly the two vectors' bytes (and the reader's skip-when-empty is therefore not a blind spot).
    func testTheGroupDocumentReaderFindsOurOwnVectors() throws {
        let found = try TypingGroupVectors.groupTypingDocuments(in: TypingGroupVectors.docURL)
            .filter { $0.contains(TypingGroupVectors.groupID) }
        let ours = try TypingGroupVectors.vectorTexts()
        XCTAssertEqual(Set(found), Set(ours))
    }

    func testAOneToOneTypingKeepsItsPre224Bytes() {
        XCTAssertEqual(
            String(bytes: ContentDocument.typing(.started, timestamp: 1_800_000_300_000).encoded(), encoding: .utf8),
            #"{"action":"started","kind":"typing","timestamp":1800000300000,"v":1}"#
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"action":"stopped","kind":"typing","timestamp":5,"v":1}"#.utf8)),
            .typing(.stopped, timestamp: 5, groupId: nil)
        )
    }

    /// MSGR-22.2-IOS: a group typing is written in the contract's key order (`v, kind, action, timestamp, groupId`,
    /// the vectors' — not sorted), its `groupId` lowercased; decoding still lowercases and accepts any key order.
    func testAGroupIdIsLowercasedAndEncodedOnlyWhenPresent() {
        let upper = Data(
            (#"{"action":"started","groupId":"5E1B8A3C-0D2F-4B6A-9C7E-1F2A3B4C5D6E","#
                + #""kind":"typing","timestamp":1,"v":1}"#).utf8
        )
        XCTAssertEqual(
            ContentDocument.decode(upper),
            .typing(.started, timestamp: 1, groupId: TypingGroupVectors.groupID)
        )
        XCTAssertEqual(
            String(
                bytes: ContentDocument.typing(.started, timestamp: 1, groupId: TypingGroupVectors.groupID.uppercased())
                    .encoded(),
                encoding: .utf8
            ),
            #"{"v":1,"kind":"typing","action":"started","timestamp":1,"#
                + #""groupId":"5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"}"#
        )
    }

    /// MSGR-22.2-IOS AC1 (encoder half): the group SENDER's documents are byte for byte the doc's two vectors.
    func testTheProducedGroupDocumentsMatchTheDocVectorsByteForByte() throws {
        XCTAssertEqual(
            ContentDocument.typing(.started, timestamp: 1_700_000_000_000, groupId: TypingGroupVectors.groupID)
                .encoded(),
            try TypingGroupVectors.started()
        )
        XCTAssertEqual(
            ContentDocument.typing(.stopped, timestamp: 1_700_000_002_000, groupId: TypingGroupVectors.groupID)
                .encoded(),
            try TypingGroupVectors.stopped()
        )
    }

    func testAMalformedGroupIdMakesTheDocumentUnsupportedNeverAOneToOneSignal() {
        for raw in [
            #"{"v":1,"kind":"typing","action":"started","timestamp":7,"groupId":"not-a-uuid"}"#,
            #"{"v":1,"kind":"typing","action":"started","timestamp":7,"groupId":""}"#,
            #"{"v":1,"kind":"typing","action":"started","timestamp":7,"groupId":42}"#,
        ] {
            let document = ContentDocument.decode(Data(raw.utf8))
            guard case .unsupported = document else {
                return XCTFail("\(raw) decoded to \(document)")
            }
        }
    }
}
