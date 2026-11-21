import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-23.6-IOS: the `story-reply` (`text.storyContext`) and `story-reaction` (`reaction.story`) vectors checked into
/// docs/content-schema.md — the producer bytes, iOS being their single send-side owner — hold exactly the specified
/// fields, decode to the documents the story viewer sends and re-encode to the same bytes (the Android and desktop
/// adopters verify their copies against these). The tolerant decoder's rules hold for both new fields.
final class StoryReplyVectorTests: XCTestCase {
    static let mara = "00000000-0000-4000-8000-000000000011"
    static let storyTimestamp: Int64 = 1_767_303_000_000

    struct Vector {
        let name: String
        let padded: Int
        let bytes: Int
        let json: Data

        var text: String {
            String(bytes: json, encoding: .utf8) ?? ""
        }
    }

    static func vectors(in file: URL = TypingGroupVectors.docURL) throws -> [Vector] {
        let text = try String(contentsOf: file, encoding: .utf8)
        let pattern = try NSRegularExpression(
            pattern: #"### Story (?:reply|reaction) \((story-reply|story-reaction)\)\n\n"#
                + #"Padded length: (\d+) bytes\.\n\n```json\n(.+)\n```\n\n\((\d+) bytes before padding"#
        )
        let range = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: range).compactMap { match in
            guard let name = Range(match.range(at: 1), in: text),
                  let padded = Range(match.range(at: 2), in: text).flatMap({ Int(text[$0]) }),
                  let json = Range(match.range(at: 3), in: text),
                  let bytes = Range(match.range(at: 4), in: text).flatMap({ Int(text[$0]) })
            else { return nil }
            return Vector(name: String(text[name]), padded: padded, bytes: bytes, json: Data(text[json].utf8))
        }
    }

    static func vector(_ name: String) throws -> Vector {
        try XCTUnwrap(vectors().first { $0.name == name }, "docs/content-schema.md has no \(name) vector")
    }

    /// The reply the viewer sends for "Count me in" to Mara's tomatoes story (StoriesFixture's second story).
    static let reply = ContentDocument.text(
        timestamp: 1_767_312_000_000,
        body: "Count me in",
        quote: nil,
        storyContext: ContentDocument.StoryContext(authorAci: mara, timestamp: storyTimestamp)
    )

    /// React ❤️ to the same story.
    static let reaction = ContentDocument.reaction(
        timestamp: 1_767_312_001_000,
        target: ContentDocument.Target(timestamp: storyTimestamp, authorAci: mara),
        emoji: "❤️",
        remove: false,
        story: true
    )

    func testBothVectorsAreInTheDocWithTheirStatedLengths() throws {
        let vectors = try Self.vectors()
        XCTAssertEqual(vectors.map(\.name), ["story-reply", "story-reaction"])
        for vector in vectors {
            XCTAssertEqual(vector.json.count, vector.bytes, vector.name)
            XCTAssertEqual(ContentPadding.pad(vector.json).count, vector.padded, vector.name)
        }
    }

    /// The producer half: the documents the sender builds ARE the vectors' bytes (red while the encoder drops
    /// `storyContext` / `story`).
    func testTheSentDocumentsEncodeToTheVectorsByteForByte() throws {
        XCTAssertEqual(String(bytes: Self.reply.encoded(), encoding: .utf8), try Self.vector("story-reply").text)
        XCTAssertEqual(String(bytes: Self.reaction.encoded(), encoding: .utf8), try Self.vector("story-reaction").text)
    }

    func testTheVectorsDecodeToTheStoryDocuments() throws {
        try XCTAssertEqual(ContentDocument.decode(Self.vector("story-reply").json), Self.reply)
        try XCTAssertEqual(ContentDocument.decode(Self.vector("story-reaction").json), Self.reaction)
    }

    /// `story` is written only when true, so every message reaction keeps its pre-23.6 bytes; absent reads false.
    func testAMessageReactionKeepsItsBytesAndAnAbsentStoryReadsFalse() {
        let author = "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21"
        let plain = ContentDocument.reaction(
            timestamp: 1_800_000_420_000,
            target: ContentDocument.Target(timestamp: 1_800_000_000_000, authorAci: author),
            emoji: "❤️",
            remove: false
        )
        let bytes = String(bytes: plain.encoded(), encoding: .utf8) ?? ""
        XCTAssertFalse(bytes.contains("story"), bytes)
        guard case let .reaction(_, _, _, _, story) = ContentDocument.decode(plain.encoded()) else {
            return XCTFail("the reaction did not decode")
        }
        XCTAssertFalse(story)
    }

    func testAStoryContextAuthorIsLowercasedAndAnUnknownNestedFieldIgnored() {
        let raw = #"{"body":"hi","kind":"text","storyContext":{"authorAci":"00000000-0000-4000-8000-00000000001A","#
            + #""extra":1,"timestamp":5},"timestamp":9,"v":1}"#
        XCTAssertEqual(
            ContentDocument.decode(Data(raw.utf8)),
            .text(
                timestamp: 9, body: "hi", quote: nil,
                storyContext: ContentDocument.StoryContext(
                    authorAci: "00000000-0000-4000-8000-00000000001a", timestamp: 5
                )
            )
        )
    }

    func testAMistypedOrMalformedStoryFieldIsUnsupportedNeverAPlainText() {
        for raw in [
            #"{"body":"hi","kind":"text","storyContext":"mara","timestamp":9,"v":1}"#,
            #"{"body":"hi","kind":"text","storyContext":{"authorAci":"x","timestamp":5},"timestamp":9,"v":1}"#,
            #"{"body":"hi","kind":"text","storyContext":{"authorAci":"00000000-0000-4000-8000-000000000011"},"#
                + #""timestamp":9,"v":1}"#,
            #"{"emoji":"❤️","kind":"reaction","remove":false,"story":"yes","#
                + #""targetAuthorAci":"00000000-0000-4000-8000-000000000011","targetTimestamp":1,"timestamp":2,"v":1}"#,
        ] {
            let document = ContentDocument.decode(Data(raw.utf8))
            guard case .unsupported = document else {
                return XCTFail("\(raw) decoded to \(document)")
            }
        }
    }

    /// The doc holds both vectors exactly as the spec's content-document table states them: `storyContext` is
    /// exactly `{authorAci, timestamp}` naming Mara and her story, and the reaction carries `story: true` with the
    /// story as its `targetTimestamp` / `targetAuthorAci`. Cross-repo byte identity is verified by the adopting
    /// tickets (MSGR-23.5-ANDROID, MSGR-23.7-DESKTOP) against these producer bytes, not here.
    func testTheVectorsHoldExactlyTheSpecifiedFields() throws {
        let reply = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Self.vector("story-reply").json) as? [String: Any]
        )
        XCTAssertEqual(Set(reply.keys), ["v", "kind", "timestamp", "body", "storyContext"])
        XCTAssertEqual(reply["kind"] as? String, "text")
        XCTAssertEqual(reply["body"] as? String, "Count me in")
        let context = try XCTUnwrap(reply["storyContext"] as? [String: Any])
        XCTAssertEqual(Set(context.keys), ["authorAci", "timestamp"])
        XCTAssertEqual(context["authorAci"] as? String, Self.mara)
        XCTAssertEqual((context["timestamp"] as? NSNumber)?.int64Value, Self.storyTimestamp)

        let reaction = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Self.vector("story-reaction").json) as? [String: Any]
        )
        XCTAssertEqual(
            Set(reaction.keys),
            ["v", "kind", "timestamp", "targetTimestamp", "targetAuthorAci", "emoji", "remove", "story"]
        )
        XCTAssertEqual(reaction["kind"] as? String, "reaction")
        XCTAssertEqual(reaction["story"] as? Bool, true)
        XCTAssertEqual(reaction["remove"] as? Bool, false)
        XCTAssertEqual(reaction["emoji"] as? String, "❤️")
        XCTAssertEqual(reaction["targetAuthorAci"] as? String, Self.mara)
        XCTAssertEqual((reaction["targetTimestamp"] as? NSNumber)?.int64Value, Self.storyTimestamp)
        XCTAssertTrue(try Self.vector("story-reaction").text.contains(#""story":true"#))
    }

    /// The contract record declares both fields and names both vectors this doc carries.
    func testTheContractRecordDeclaresBothFieldsWithTheirVectors() throws {
        let record = try String(
            contentsOf: TypingGroupVectors.repoRoot.appendingPathComponent("contracts/msgr-23-6-ios.yaml"),
            encoding: .utf8
        )
        for line in [
            "- name: content-document-text-story-context", "    - storyContext", "    vectors: [story-reply]",
            "- name: content-document-reaction-story", "    - story", "    vectors: [story-reaction]",
        ] {
            XCTAssertTrue(record.contains(line + "\n"), "contracts/msgr-23-6-ios.yaml lacks \(line)")
        }
        XCTAssertEqual(try Self.vectors().map(\.name), ["story-reply", "story-reaction"])
    }

    /// The vector reader, pinned against this repo's own doc so it can never find nothing.
    func testTheReaderFindsOurOwnVectors() throws {
        let ours = try String(contentsOf: TypingGroupVectors.docURL, encoding: .utf8)
        for vector in try Self.vectors() {
            XCTAssertTrue(ours.contains(vector.text), vector.name)
        }
    }
}
