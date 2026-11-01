import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-7.4-IOS: the two transport kinds of docs/content-schema.md decode to exactly their documents (the doc's own
/// vectors are round-tripped by ContentDocumentVectorTests), refuse anything out of bounds as Unsupported, and every
/// other kind keeps its bytes.
final class LinkedStateContentDocumentTests: XCTestCase {
    private let id = "5b1e2c3d-4f5a-4b6c-8d7e-9f0a1b2c3d4e"

    func testTheDocVectorsDecodeToTheirDocuments() throws {
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"kind":"snapshotRequest","timestamp":1800000900000,"v":1}"#.utf8)),
            .snapshotRequest(timestamp: 1_800_000_900_000)
        )
        let json = #"{"data":"eyJ2IjoxfQ==","index":0,"kind":"snapshotChunk","snapshotId":"\#(id)","#
            + #""timestamp":1800000900000,"total":1,"v":1}"#
        let chunk = try XCTUnwrap(ContentDocument.SnapshotChunk(
            timestamp: 1_800_000_900_000, snapshotId: id, index: 0, total: 1, data: Data(#"{"v":1}"#.utf8)
        ))
        XCTAssertEqual(ContentDocument.decode(Data(json.utf8)), .snapshotChunk(chunk))
        XCTAssertEqual(String(bytes: ContentDocument.snapshotChunk(chunk).encoded(), encoding: .utf8), json)
    }

    func testAnOutOfBoundsChunkIsUnsupported() {
        func chunk(_ fields: String) -> ContentDocument {
            ContentDocument.decode(Data(#"{"v":1,"kind":"snapshotChunk","timestamp":7,\#(fields)}"#.utf8))
        }
        let good = #""snapshotId":"\#(id)","index":0,"total":1,"data":"AQ==""#
        guard case .snapshotChunk = chunk(good) else { return XCTFail("the well-formed chunk did not decode") }
        let malformed = [
            good.replacingOccurrences(of: id, with: id.uppercased()), // not a lowercase UUID
            good.replacingOccurrences(of: id, with: "not-a-uuid"),
            good.replacingOccurrences(of: #""index":0"#, with: #""index":1"#), // index == total
            good.replacingOccurrences(of: #""index":0"#, with: #""index":-1"#),
            good.replacingOccurrences(of: #""total":1"#, with: #""total":0"#),
            good.replacingOccurrences(of: #""total":1"#, with: #""total":1025"#), // over maxChunks
            good.replacingOccurrences(of: #""data":"AQ==""#, with: #""data":"""#), // empty
            good.replacingOccurrences(of: #""data":"AQ==""#, with: #""data":"not base64!""#),
            good.replacingOccurrences(of: #","data":"AQ==""#, with: ""), // missing
        ]
        for fields in malformed {
            XCTAssertEqual(chunk(fields), .unsupported(timestamp: 7), fields)
        }
        let oversized = Data(count: ContentDocument.SnapshotChunk.maxDataBytes + 1).base64EncodedString()
        XCTAssertEqual(
            chunk(good.replacingOccurrences(of: "AQ==", with: oversized)),
            .unsupported(timestamp: 7),
            "more than 32 KiB of data"
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":1,"kind":"snapshotRequest"}"#.utf8)),
            .unsupported(timestamp: nil),
            "a request without its timestamp"
        )
    }

    /// A new field that another kind carries under the same key never costs that kind its decode.
    func testOtherKindsIgnoreTheNewFields() {
        let text = #"{"v":1,"kind":"text","timestamp":9,"body":"x","data":12,"snapshotId":"s","total":3}"#
        XCTAssertEqual(ContentDocument.decode(Data(text.utf8)), .text(timestamp: 9, body: "x", quote: nil))
    }
}
