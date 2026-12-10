import Foundation
@testable import MsgrProtocol
import XCTest

final class ChatVideoExpiryVectorTests: XCTestCase {
    func testAPickedVideoRetainsItsSendTimeExpiryOnTheWire() throws {
        let file = AttachmentWire(ContentDocument.Attachment(
            attachmentId: UUID().uuidString.lowercased(), contentType: "video/mp4",
            digest: Data(repeating: 1, count: 32), key: Data(repeating: 2, count: 32),
            nonce: Data(repeating: 3, count: 12), size: 1024, viewOnce: false
        ))
        let encodedFile = try JSONEncoder().encode(file)
        var video = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedFile) as? [String: Any])
        video["expireAfterSendSeconds"] = 86400
        let json: [String: Any] = [
            "v": 1, "kind": "attachment", "timestamp": 1_800_000_000_000,
            "attachments": [video], "expireTimerSeconds": 86400,
        ]

        let document = try ContentDocument.decode(JSONSerialization.data(withJSONObject: json))

        XCTAssertTrue(try XCTUnwrap(String(bytes: document.encoded(), encoding: .utf8)).contains(
            #""expireAfterSendSeconds":86400"#
        ))
    }
}
