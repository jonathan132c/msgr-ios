import Foundation
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// The cross-client contract: every JSON vector in docs/content-schema.md decodes, re-encodes to the identical bytes
/// (canonical form) and pads to the length the doc states; the unknown-kind vector decodes to `.unsupported`.
final class ContentDocumentVectorTests: XCTestCase {
    private struct Vector {
        let name: String
        let paddedLength: Int
        let json: Data
    }

    private static func vectors() throws -> [Vector] {
        let doc = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/content-schema.md")
        let text = try String(contentsOf: doc, encoding: .utf8)
        let pattern = try NSRegularExpression(
            pattern: #"### (.+)\n\nPadded length: (\d+) bytes\.\n\n```json\n(.+)\n```"#
        )
        let range = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: range).compactMap { match in
            guard let name = Range(match.range(at: 1), in: text),
                  let length = Range(match.range(at: 2), in: text),
                  let json = Range(match.range(at: 3), in: text),
                  let paddedLength = Int(text[length])
            else { return nil }
            return Vector(name: String(text[name]), paddedLength: paddedLength, json: Data(text[json].utf8))
        }
    }

    func testEveryVectorRoundTripsCanonicallyAndPadsAsDocumented() throws {
        let vectors = try Self.vectors()
        XCTAssertEqual(vectors.count, 8, "docs/content-schema.md lost a vector")
        for vector in vectors {
            let document = ContentDocument.decode(vector.json)
            XCTAssertEqual(ContentPadding.pad(vector.json).count, vector.paddedLength, vector.name)
            if case .unsupported = document {
                XCTAssertTrue(vector.name.hasPrefix("Unknown kind"), "\(vector.name) did not decode")
            } else {
                XCTAssertEqual(
                    String(bytes: document.encoded(), encoding: .utf8),
                    String(bytes: vector.json, encoding: .utf8),
                    "\(vector.name) is not canonical"
                )
            }
        }
        XCTAssertTrue(vectors.contains { $0.name.hasPrefix("Unknown kind") })
    }

    func testEncodingIsSortedCompactAndKeepsSlashesAndNonASCII() {
        let document = ContentDocument.text(
            timestamp: 5,
            body: "6/7 café",
            quote: ContentDocument.Quote(timestamp: 4, authorAci: "a", text: "q")
        )
        let expected = #"{"body":"6/7 café","kind":"text","quote":{"authorAci":"a","text":"q","timestamp":4},"#
            + #""timestamp":5,"v":1}"#
        XCTAssertEqual(String(bytes: document.encoded(), encoding: .utf8), expected)
    }

    func testDecodingIsTolerantOfOrderAndUnknownFields() {
        let json = Data(
            #"{ "v": 1, "timestamps": [3, 1], "extra": {"x": true}, "type": "read", "kind": "receipt" }"#.utf8
        )
        XCTAssertEqual(ContentDocument.decode(json), .receipt(.read, timestamps: [3, 1]))
    }

    func testAnythingUnreadableIsUnsupportedNeverAnError() {
        XCTAssertEqual(ContentDocument.decode(Data("not json".utf8)), .unsupported(timestamp: nil))
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":2,"kind":"text","timestamp":9,"body":"x"}"#.utf8)),
            .unsupported(timestamp: 9)
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":1,"kind":"text","timestamp":9}"#.utf8)),
            .unsupported(timestamp: 9),
            "a text without a body"
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":1,"kind":"typing","action":"paused","timestamp":9}"#.utf8)),
            .unsupported(timestamp: 9)
        )
    }
}
