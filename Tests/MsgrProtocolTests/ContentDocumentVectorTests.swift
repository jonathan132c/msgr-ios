import Foundation
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// The cross-client contract: every JSON vector in docs/content-schema.md decodes, re-encodes to the identical bytes
/// (canonical form) and pads to the length the doc states; the unknown-kind vector decodes to `.unsupported`.
final class ContentDocumentVectorTests: XCTestCase {
    /// Internal (not private) so the group attachment suite (MSGR-6.12-IOS) reads the same doc vectors.
    struct Vector {
        let name: String
        let paddedLength: Int
        let json: Data
    }

    static func vectors() throws -> [Vector] {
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
        // MSGR-23.6-IOS added Story reply and Story reaction; MSGR-6.12-IOS the group photo attachment; MSGR-6.19-IOS
        // the group sent sync; MSGR-33.15-IOS the group disband; MSGR-33.10-IOS the three screenshot-policy vectors;
        // MSGR-33.16-IOS the screenshot lock.
        XCTAssertEqual(vectors.count, 40, "docs/content-schema.md lost a vector")
        for vector in vectors {
            let document = ContentDocument.decode(vector.json)
            XCTAssertEqual(ContentPadding.pad(vector.json).count, vector.paddedLength, vector.name)
            if case .unsupported = document {
                XCTAssertTrue(vector.name.hasPrefix("Unknown kind"), "\(vector.name) did not decode")
            } else if vector.name.hasPrefix("Malformed profile key") {
                XCTAssertEqual(
                    document,
                    .text(timestamp: 1_800_000_000_000, body: "hello", quote: nil, profileKey: nil),
                    "a malformed key must drop the key, never the text"
                )
            } else {
                XCTAssertEqual(
                    String(bytes: document.encoded(), encoding: .utf8),
                    String(bytes: vector.json, encoding: .utf8),
                    "\(vector.name) is not canonical"
                )
            }
        }
        XCTAssertTrue(vectors.contains { $0.name.hasPrefix("Unknown kind") })
        let withKey = try XCTUnwrap(vectors.first { $0.name == "Text with a profile key" })
        XCTAssertEqual(
            ContentDocument.decode(withKey.json),
            .text(timestamp: 1_800_000_000_000, body: "hello", quote: nil, profileKey: Data(repeating: 0x11, count: 32))
        )
    }

    func testTheExistingVectorsCarryNoProfileKeySoOldDocumentsAreUnchanged() throws {
        let plain = try XCTUnwrap(Self.vectors().first { $0.name == "Text" })
        XCTAssertEqual(
            ContentDocument.decode(plain.json),
            .text(timestamp: 1_800_000_000_000, body: "hello", quote: nil, profileKey: nil)
        )
        XCTAssertEqual(
            String(
                bytes: ContentDocument.text(timestamp: 1_800_000_000_000, body: "hello", quote: nil).encoded(),
                encoding: .utf8
            ),
            #"{"body":"hello","kind":"text","timestamp":1800000000000,"v":1}"#
        )
    }

    func testAnyMalformedProfileKeyIsIgnoredAndTheTextKept() {
        for raw in [#"12"#, #""not base64!""#, #""AAAA""#, #"null"#, #"{"k":1}"#] {
            let json = Data(#"{"v":1,"kind":"text","timestamp":9,"body":"x","profileKey":\#(raw)}"#.utf8)
            XCTAssertEqual(
                ContentDocument.decode(json),
                .text(timestamp: 9, body: "x", quote: nil, profileKey: nil),
                raw
            )
        }
        let wrongLength = ContentDocument.text(timestamp: 1, body: "x", quote: nil, profileKey: Data(count: 31))
        XCTAssertEqual(String(bytes: wrongLength.encoded(), encoding: .utf8)?.contains("profileKey"), false)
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

    func testTheAttachmentVectorsDecodeToTheirFiles() throws {
        let vectors = try Self.vectors()
        let photo = try XCTUnwrap(vectors.first { $0.name.hasPrefix("Photo attachment") })
        guard case let .attachment(timestamp, body, files, _, nil) = ContentDocument.decode(photo.json) else {
            return XCTFail("the photo vector did not decode as an attachment")
        }
        XCTAssertEqual(timestamp, 1_800_000_420_000)
        XCTAssertNil(body)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files.first?.key, Data(repeating: 0x11, count: 32))
        XCTAssertEqual(files.first?.nonce, Data(repeating: 0x33, count: 12))
        XCTAssertEqual(files.first?.digest, Data(repeating: 0x22, count: 32))
        XCTAssertEqual(files.first?.viewOnce, true)
        XCTAssertEqual(files.first?.width, 2048)

        let voice = try XCTUnwrap(vectors.first { $0.name.hasPrefix("Voice message") })
        guard case let .attachment(_, caption, voiceFiles, _, nil) = ContentDocument.decode(voice.json) else {
            return XCTFail("the voice vector did not decode as an attachment")
        }
        XCTAssertEqual(caption, "Listen to this")
        XCTAssertEqual(voiceFiles.first?.duration, 42000, "duration is integer milliseconds")
        XCTAssertEqual(voiceFiles.first?.contentType, "audio/mp4")
        XCTAssertNil(voiceFiles.first?.fileName)
    }

    func testAMalformedAttachmentIsUnsupported() {
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        let nonce = Data(repeating: 2, count: 12).base64EncodedString()
        let digest = Data(repeating: 3, count: 32).base64EncodedString()
        let id = "0f8e2a64-5b3c-4d1e-9a7f-2c6b8d4e1a35"
        func document(_ file: String) -> Data {
            Data(#"{"v":1,"kind":"attachment","timestamp":9,"attachments":[\#(file)]}"#.utf8)
        }
        let good = #"{"attachmentId":"\#(id)","contentType":"image/jpeg","digest":"\#(digest)","key":"\#(key)","#
            + #""nonce":"\#(nonce)","size":1,"viewOnce":false}"#
        guard case .attachment = ContentDocument.decode(document(good)) else {
            return XCTFail("the well-formed file did not decode")
        }
        let shortKey = Data(repeating: 1, count: 16).base64EncodedString()
        let malformed = [
            good.replacingOccurrences(of: key, with: shortKey), // a 16-byte key
            good.replacingOccurrences(of: nonce, with: key), // a 32-byte nonce
            good.replacingOccurrences(of: digest, with: nonce), // a 12-byte digest
            good.replacingOccurrences(of: id, with: "../../etc"), // not a UUID
            good.replacingOccurrences(of: #","viewOnce":false"#, with: ""), // viewOnce missing
            good.replacingOccurrences(of: #""size":1"#, with: #""size":-1"#), // negative size
            good.replacingOccurrences(of: key, with: "not base64!"), // undecodable key
        ]
        for file in malformed {
            XCTAssertEqual(ContentDocument.decode(document(file)), .unsupported(timestamp: 9), file)
        }
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":1,"kind":"attachment","timestamp":9,"attachments":[]}"#.utf8)),
            .unsupported(timestamp: 9),
            "no files"
        )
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

// MARK: - MSGR-5.7-IOS and MSGR-6.3-IOS

/// The interaction and group vectors, kept outside the class body (its length limit); the same doc vectors.
extension ContentDocumentVectorTests {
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

// MARK: - MSGR-7.3-IOS

/// The own-device `sentSync` document, kept outside the class body (its length limit).
extension ContentDocumentVectorTests {
    /// The own-device copy nests the original document, canonical at both levels; Android's field order decodes to
    /// the same document and re-encodes to the sorted bytes.
    func testSentSyncNestsTheOriginalDocumentCanonically() {
        let document = ContentDocument.sentSync(
            destinationAci: "b",
            timestamp: 7,
            content: .text(timestamp: 7, body: "6/7", quote: nil, expireTimerSeconds: 30)
        )
        let expected = #"{"content":{"body":"6/7","expireTimerSeconds":30,"kind":"text","timestamp":7,"v":1},"#
            + #""destinationAci":"b","kind":"sentSync","timestamp":7,"v":1}"#
        XCTAssertEqual(String(bytes: document.encoded(), encoding: .utf8), expected)
        XCTAssertEqual(ContentDocument.decode(document.encoded()), document)
        let androidOrder = #"{"v":1,"kind":"sentSync","destinationAci":"b","timestamp":7,"#
            + #""content":{"v":1,"kind":"text","timestamp":7,"body":"6/7","expireTimerSeconds":30}}"#
        XCTAssertEqual(ContentDocument.decode(Data(androidOrder.utf8)), document)
    }

    func testASentSyncWithoutReadableContentIsUnsupported() {
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"v":1,"kind":"sentSync","destinationAci":"b","timestamp":7}"#.utf8)),
            .unsupported(timestamp: 7),
            "no content"
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(
                #"{"v":1,"kind":"sentSync","destinationAci":"b","timestamp":7,"content":{"v":1,"kind":"sticker"}}"#
                    .utf8
            )),
            .unsupported(timestamp: 7),
            "an unknown nested kind"
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(
                (#"{"v":1,"kind":"sentSync","destinationAci":"b","timestamp":7,"content":"#
                    + #"{"v":1,"kind":"sentSync","destinationAci":"c","timestamp":7,"#
                    + #""content":{"v":1,"kind":"text","timestamp":7,"body":"x"}}}"#).utf8
            )),
            .unsupported(timestamp: 7),
            "a sentSync inside a sentSync"
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(
                #"{"v":1,"kind":"sentSync","timestamp":7,"content":{"v":1,"kind":"text","timestamp":7,"body":"x"}}"#
                    .utf8
            )),
            .unsupported(timestamp: 7),
            "no destination"
        )
    }
}
