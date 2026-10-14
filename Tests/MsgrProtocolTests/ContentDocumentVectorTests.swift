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
        XCTAssertEqual(vectors.count, 13, "docs/content-schema.md lost a vector")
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

    /// MSGR-5.3-IOS: the timer-update document and a text's sender timer, byte for byte; a text without a timer
    /// keeps its pre-5.3 bytes (no `expireTimerSeconds` key), so the existing vectors and older builds still agree.
    func testTimerDocumentsEncodeCanonically() {
        XCTAssertEqual(
            String(
                bytes: ContentDocument.timerUpdate(timestamp: 7, expireTimerSeconds: 604_800).encoded(),
                encoding: .utf8
            ),
            #"{"expireTimerSeconds":604800,"kind":"timerUpdate","timestamp":7,"v":1}"#
        )
        XCTAssertEqual(
            String(
                bytes: ContentDocument.text(timestamp: 5, body: "hi", quote: nil, expireTimerSeconds: 30).encoded(),
                encoding: .utf8
            ),
            #"{"body":"hi","expireTimerSeconds":30,"kind":"text","timestamp":5,"v":1}"#
        )
        XCTAssertEqual(
            String(bytes: ContentDocument.text(timestamp: 5, body: "hi", quote: nil).encoded(), encoding: .utf8),
            #"{"body":"hi","kind":"text","timestamp":5,"v":1}"#
        )
    }

    func testTimerDocumentsDecodeAndRefuseBadTimers() {
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":1,"kind":"timerUpdate","timestamp":9,"expireTimerSeconds":0}"#.utf8)),
            .timerUpdate(timestamp: 9, expireTimerSeconds: 0)
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":1,"kind":"timerUpdate","timestamp":9}"#.utf8)),
            .unsupported(timestamp: 9),
            "a timer update without a timer"
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":1,"kind":"timerUpdate","timestamp":9,"expireTimerSeconds":-1}"#.utf8)),
            .unsupported(timestamp: 9)
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":1,"kind":"timerUpdate","timestamp":9,"expireTimerSeconds":"1"}"#.utf8)),
            .unsupported(timestamp: nil),
            "a mistyped field fails the whole decode"
        )
        XCTAssertEqual(
            ContentDocument.decode(
                Data(#"{"v":1,"kind":"text","timestamp":9,"body":"x","expireTimerSeconds":30}"#.utf8)
            ),
            .text(timestamp: 9, body: "x", quote: nil, expireTimerSeconds: 30)
        )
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

    /// MSGR-6.3-IOS: the two group hand-off documents decode from the doc's vectors and refuse malformed fields.
    func testGroupDocumentsDecodeAndRefuseMalformedFields() throws {
        let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"
        let vectors = try Self.vectors()
        let key = try XCTUnwrap(vectors.first { $0.name == "Group key" })
        XCTAssertEqual(
            ContentDocument.decode(key.json),
            .groupKey(groupId: groupID, key: Data(0 ..< 32), revision: 3)
        )
        let distribution = try XCTUnwrap(vectors.first { $0.name == "Sender-key distribution" })
        XCTAssertEqual(
            ContentDocument.decode(distribution.json),
            .senderKeyDistribution(groupId: groupID, distributionMessage: Data([0x33] + Array(1 ..< 48)))
        )
        let shortKey = Data(#"{"v":1,"kind":"groupKey","groupId":"g","key":"AAEC","revision":1}"#.utf8)
        XCTAssertEqual(ContentDocument.decode(shortKey), .unsupported(timestamp: nil), "a key that is not 32 bytes")
        let noRevision = Data(
            #"{"v":1,"kind":"groupKey","groupId":"g","key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="}"#.utf8
        )
        XCTAssertEqual(ContentDocument.decode(noRevision), .unsupported(timestamp: nil))
        let empty = Data(#"{"v":1,"kind":"senderKeyDistribution","groupId":"g","distributionMessage":""}"#.utf8)
        XCTAssertEqual(ContentDocument.decode(empty), .unsupported(timestamp: nil))
    }
}
