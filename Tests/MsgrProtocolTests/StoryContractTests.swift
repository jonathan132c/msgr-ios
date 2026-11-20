import Foundation
@testable import MsgrProtocol
import XCTest

final class StoryContractTests: XCTestCase {
    func testDeclaredReceiveContractBindsRealProducerBytesAndSchema() throws {
        let root = StoryFixture.root
        let contract = try String(
            contentsOf: root.appendingPathComponent("contracts/msgr-23-3-ios.yaml"), encoding: .utf8
        )
        XCTAssertTrue(contract.contains("name: msgr-story-receive-v1"))
        XCTAssertTrue(contract.contains("name: msgr-server-envelope-type-v1"))
        XCTAssertTrue(contract.contains("name: content-document-story"))
        XCTAssertTrue(contract.contains("schemas/story-receive-v1.json"))
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(
            "contracts/schemas/story-receive-v1.json"
        ))) as? [String: Any])
        XCTAssertEqual(schema["required"] as? [String], ["v", "kind", "timestamp"])
        let properties = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
        XCTAssertEqual(properties["kind"]?["const"] as? String, "story")
        XCTAssertEqual(Set(properties.keys), [
            "v", "kind", "timestamp", "text", "attachment", "caption", "link", "groupId",
        ])
        XCTAssertEqual((schema["oneOf"] as? [[String: Any]])?.count, 2)
        for vector in try StoryFixture.vectors() {
            XCTAssertTrue(contract.contains(vector.id), vector.id)
            let document = ContentDocument.decode(vector.data)
            if vector.valid {
                guard case .story = document else { return XCTFail(vector.id) }
                XCTAssertEqual(document.encoded(), vector.data)
            } else {
                guard case .unsupported = document else { return XCTFail(vector.id) }
            }
        }
    }
}
