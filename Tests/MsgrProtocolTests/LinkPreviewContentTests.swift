import Foundation
import MsgrCore
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-5.13-IOS, AC2 / AC4: the `linkPreview` extension of a text against the checked-in shared fixture
/// (Tests/Fixtures/link-preview.json, the bytes MSGR-5.12-ANDROID consumes): every vector decodes to the same optional
/// fields, canonical ones re-encode byte for byte, a malformed or unknown-field preview never costs the text, and a
/// text WITHOUT a preview keeps its pre-change bytes.
final class LinkPreviewContentTests: XCTestCase {
    private struct Vector {
        let name: String
        let canonical: Bool
        let expect: [String: Any]?
        let json: Data
    }

    static func fixtureURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/link-preview.json")
    }

    private static func vectors() throws -> [Vector] {
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL())) as? [String: Any]
        )
        let list = try XCTUnwrap(root["vectors"] as? [[String: Any]])
        return try list.map { entry in
            let document = try XCTUnwrap(entry["document"])
            return try Vector(
                name: XCTUnwrap(entry["name"] as? String),
                canonical: XCTUnwrap(entry["canonical"] as? Bool),
                expect: entry["expect"] as? [String: Any],
                json: JSONSerialization.data(withJSONObject: document, options: [.sortedKeys, .withoutEscapingSlashes])
            )
        }
    }

    func testTheSharedFixtureDecodesToTheSameOptionalFields() throws {
        let vectors = try Self.vectors()
        XCTAssertEqual(vectors.count, 7, "Tests/Fixtures/link-preview.json lost a vector")
        for vector in vectors {
            let document = ContentDocument.decode(vector.json)
            guard case let .text(timestamp, body, _, _, _, preview, _, _) = document else {
                XCTFail("\(vector.name) did not decode to a text: \(document)")
                continue
            }
            XCTAssertEqual(timestamp, 1_800_000_000_000, vector.name)
            XCTAssertTrue(body.hasPrefix("Read this: "), "\(vector.name) lost its text")
            guard let expect = vector.expect else {
                XCTAssertNil(preview, "\(vector.name) must drop the preview, never the text")
                continue
            }
            let card = try XCTUnwrap(preview, vector.name)
            XCTAssertEqual(card.url, expect["url"] as? String, vector.name)
            XCTAssertEqual(card.title, expect["title"] as? String, vector.name)
            XCTAssertEqual(card.description, expect["description"] as? String, vector.name)
            XCTAssertEqual(card.image != nil, expect["image"] as? Bool, vector.name)
            let matches = expect["matchesBody"] as? Bool ?? true
            XCTAssertEqual(LinkPreviewRules.previewURLMatchesBody(url: card.url, body: body), matches, vector.name)
            if vector.canonical {
                XCTAssertEqual(
                    String(bytes: document.encoded(), encoding: .utf8),
                    String(bytes: vector.json, encoding: .utf8),
                    "\(vector.name) is not canonical"
                )
            }
        }
    }

    func testTheFullVectorCarriesTheExistingAttachmentPointer() throws {
        let full = try XCTUnwrap(Self.vectors().first { $0.name == "full" })
        guard case let .text(_, _, _, _, _, preview, _, _) = ContentDocument.decode(full.json) else {
            return XCTFail("the full vector is not a text")
        }
        let image = try XCTUnwrap(preview?.image)
        XCTAssertEqual(image.attachmentId, "0f1e2d3c-4b5a-4968-8778-695a4b3c2d1e")
        XCTAssertEqual(image.digest, Data(repeating: 0x11, count: 32))
        XCTAssertEqual(image.key, Data(repeating: 0x22, count: 32))
        XCTAssertEqual(image.nonce, Data(repeating: 0x33, count: 12))
        XCTAssertEqual(image.size, 20480)
        XCTAssertFalse(image.viewOnce)
        XCTAssertEqual(image.width, 640)
        XCTAssertEqual(image.height, 360)
    }

    /// The named regression for old-client parity: a text without a preview encodes exactly as before MSGR-5.13-IOS.
    func testATextWithoutAPreviewKeepsItsPreChangeBytes() {
        let plain = ContentDocument.text(timestamp: 1_800_000_000_000, body: "hello", quote: nil).encoded()
        XCTAssertEqual(
            String(bytes: plain, encoding: .utf8),
            #"{"body":"hello","kind":"text","timestamp":1800000000000,"v":1}"#
        )
        XCTAssertEqual(
            ContentDocument.decode(Data(#"{"body":"hello","kind":"text","timestamp":1800000000000,"v":1}"#.utf8)),
            .text(timestamp: 1_800_000_000_000, body: "hello", quote: nil, linkPreview: nil)
        )
    }

    func testAPreviewWithLiteralMarkupStaysPlainTextAndDropsHiddenCharacters() {
        let json = #"{"body":"https://a.example/x","kind":"text","linkPreview":{"title":"<b>Hi</b>\#u{200B} there","#
            + #""url":"https://a.example/x"},"timestamp":1,"v":1}"#
        guard case let .text(_, _, _, _, _, preview, _, _) = ContentDocument.decode(Data(json.utf8)) else {
            return XCTFail("not a text")
        }
        XCTAssertEqual(preview?.title, "<b>Hi</b> there")
    }

    /// AC3 receive half: a card whose url is not one of the body's links is dropped by the receive mapping; the
    /// thumbnail of a matching one becomes a `pending` file (downloaded after the ack, never from the linked site).
    func testTheReceiverDropsACardAbsentFromTheBodyAndKeepsAMatchingOnePending() throws {
        let vectors = try Self.vectors()
        let bait = try XCTUnwrap(vectors.first { $0.name == "urlAbsentFromBody" })
        guard case let .text(_, body, _, _, _, preview, _, _) = ContentDocument.decode(bait.json) else {
            return XCTFail("not a text")
        }
        XCTAssertNil(EnvelopeProcessor.incomingLinkPreview(preview, body: body))

        let full = try XCTUnwrap(vectors.first { $0.name == "full" })
        guard case let .text(_, fullBody, _, _, _, fullPreview, _, _) = ContentDocument.decode(full.json) else {
            return XCTFail("not a text")
        }
        let stored = try XCTUnwrap(EnvelopeProcessor.incomingLinkPreview(fullPreview, body: fullBody))
        XCTAssertEqual(stored.url, "https://news.example/a?b=1")
        XCTAssertEqual(stored.thumbnail?.state, .pending)
        XCTAssertEqual(stored.thumbnail?.transportKey, Data(repeating: 0x22, count: 32))
    }
}
