import Foundation
@testable import MsgrProtocol
import XCTest

final class StoryCodecTests: XCTestCase {
    func testSharedVectorsPreserveExactBytesAndPadding() throws {
        let vectors = try StoryFixture.vectors()
        XCTAssertEqual(vectors.map(\.id), [
            "story-text", "story-photo-group", "story-text-and-attachment", "story-http-link",
        ])
        let doc = try String(
            contentsOf: StoryFixture.root.appendingPathComponent("docs/content-schema.md"), encoding: .utf8
        )
        for vector in vectors {
            XCTAssertTrue(doc.contains(vector.json), vector.id)
            let decoded = ContentDocument.decode(vector.data)
            if vector.valid {
                guard case .story = decoded else { return XCTFail(vector.id) }
                XCTAssertEqual(decoded.encoded(), vector.data, vector.id)
                XCTAssertEqual(vector.data.count, vector.bytes)
                XCTAssertEqual(ContentPadding.pad(vector.data).count, vector.padded)
                XCTAssertEqual(ContentPadding.unpad(ContentPadding.pad(vector.data)), vector.data)
                XCTAssertFalse(vector.json.contains("\\/"))
            } else {
                guard case .unsupported = decoded else { return XCTFail("accepted \(vector.id)") }
            }
        }
    }

    func testStrictPresentFieldsAndVocabularyRejectTheWholeDocument() throws {
        let valid = try XCTUnwrap(String(data: StoryFixture.vector("story-text"), encoding: .utf8))
        let malformed = [
            valid.replacingOccurrences(of: "#3E6B14", with: "#000000"),
            valid.replacingOccurrences(of: "display", with: "comic"),
            valid.replacingOccurrences(of: #""caption":"See you there""#, with: #""caption":7"#),
            valid.replacingOccurrences(of: #""caption":"See you there""#, with: #""caption":null"#),
            valid.replacingOccurrences(of: #""font":"display""#, with: #""font":false"#),
            valid.replacingOccurrences(of: "https://example.org/rally", with: "file:///tmp/x"),
            valid.replacingOccurrences(of: "https://example.org/rally", with: "https:"),
            String(valid.dropLast()) + #","groupId":"../../g"}"#,
            #"{"v":1,"kind":"story","timestamp":1}"#,
            #"{"v":1,"kind":"story","timestamp":1,"text":null}"#,
        ]
        for raw in malformed {
            guard case .unsupported = ContentDocument.decode(Data(raw.utf8)) else {
                return XCTFail("malformed story was accepted")
            }
        }
        let photo = try XCTUnwrap(String(data: StoryFixture.vector("story-photo-group"), encoding: .utf8))
        for raw in [
            photo.replacingOccurrences(of: "IiIiIiIiIiIiIiIi", with: "AA=="),
            photo.replacingOccurrences(of: "image/jpeg", with: ""),
            photo.replacingOccurrences(of: "48213", with: "-1"),
            photo.replacingOccurrences(of: "5b0e4c1a-2f3d-4e6a-9b8c-7d1e0f2a3b4c", with: "../../file"),
        ] {
            guard case .unsupported = ContentDocument.decode(Data(raw.utf8)) else { return XCTFail("bad pointer") }
        }
    }

    func testAbsentFieldsAreOmittedAndUnknownFieldsDoNotChangeStory() throws {
        let document = try StoryFixture.text(timestamp: 1)
        let json = try XCTUnwrap(String(data: document.encoded(), encoding: .utf8))
        XCTAssertFalse(json.contains("caption"))
        XCTAssertFalse(json.contains("attachment"))
        XCTAssertFalse(json.contains("groupId"))
        XCTAssertFalse(json.contains("null"))
        let extended = String(json.dropLast()) + #","future":{"x":1}}"#
        XCTAssertEqual(ContentDocument.decode(Data(extended.utf8)), document)
    }
}
