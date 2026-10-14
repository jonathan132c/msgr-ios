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
        XCTAssertEqual(vectors.count, 16, "docs/content-schema.md lost a vector")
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

    // MARK: - MSGR-5.7-IOS

    func testTheReactionEditAndPinVectorsDecodeToTheirKinds() throws {
        let vectors = try Self.vectors()
        let byName = Dictionary(uniqueKeysWithValues: vectors.map { ($0.name, $0.json) })
        let target = ContentDocument.Target(
            timestamp: 1_800_000_000_000,
            authorAci: "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"
        )
        XCTAssertEqual(
            try ContentDocument.decode(XCTUnwrap(byName["Reaction"])),
            .reaction(timestamp: 1_800_000_420_000, target: target, emoji: "❤️", remove: false)
        )
        XCTAssertEqual(
            try ContentDocument.decode(XCTUnwrap(byName["Reaction removed"])),
            .reaction(timestamp: 1_800_000_480_000, target: target, emoji: "❤️", remove: true)
        )
        XCTAssertEqual(
            try ContentDocument.decode(XCTUnwrap(byName["Edit"])),
            .edit(
                timestamp: 1_800_000_540_000,
                targetTimestamp: 1_800_000_240_000,
                body: "Yes, reading it now. Sending notes at 9."
            )
        )
        XCTAssertEqual(
            try ContentDocument.decode(XCTUnwrap(byName["Pin"])),
            .pin(timestamp: 1_800_000_600_000, target: target, unpin: false)
        )
        XCTAssertEqual(
            try ContentDocument.decode(XCTUnwrap(byName["Unpin"])),
            .pin(timestamp: 1_800_000_660_000, target: target, unpin: true)
        )
    }

    func testAnAbsentRemoveOrUnpinReadsFalseAndAMissingTargetIsUnsupported() {
        XCTAssertEqual(
            ContentDocument.decode(Data(
                #"{"v":1,"kind":"reaction","timestamp":5,"targetTimestamp":4,"targetAuthorAci":"a","emoji":"👍"}"#.utf8
            )),
            .reaction(
                timestamp: 5,
                target: ContentDocument.Target(timestamp: 4, authorAci: "a"),
                emoji: "👍",
                remove: false
            )
        )
        XCTAssertEqual(
            ContentDocument
                .decode(Data(#"{"v":1,"kind":"pin","timestamp":5,"targetTimestamp":4,"targetAuthorAci":"a"}"#.utf8)),
            .pin(timestamp: 5, target: ContentDocument.Target(timestamp: 4, authorAci: "a"), unpin: false)
        )
        XCTAssertEqual(
            ContentDocument
                .decode(Data(#"{"v":1,"kind":"reaction","timestamp":5,"targetTimestamp":4,"emoji":"👍"}"#.utf8)),
            .unsupported(timestamp: 5),
            "a reaction without its target author"
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(
                #"{"v":1,"kind":"reaction","timestamp":5,"targetTimestamp":4,"targetAuthorAci":"a","emoji":""}"#.utf8
            )),
            .unsupported(timestamp: 5),
            "a reaction with an empty emoji"
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":1,"kind":"edit","timestamp":5,"body":"x"}"#.utf8)),
            .unsupported(timestamp: 5),
            "an edit without its target"
        )
    }
}
