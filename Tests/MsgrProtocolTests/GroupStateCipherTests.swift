import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-6.3-IOS: the group state's canonical JSON (docs/content-schema.md "Group state") and its AES-256-GCM sealing:
/// a fresh nonce per seal, nothing opens under another key or after a flipped byte, and no 32-byte rule is bypassed.
final class GroupStateCipherTests: XCTestCase {
    private let key = Data(0 ..< 32)
    private let state = GroupState(
        name: "Tenants Union",
        description: "Building updates and meeting notes",
        timerSeconds: 2_419_200
    )

    func testTheStateEncodesCanonicallyAsDocumented() {
        XCTAssertEqual(
            String(bytes: state.encoded(), encoding: .utf8),
            #"{"description":"Building updates and meeting notes","name":"Tenants Union","timerSeconds":2419200}"#
        )
        var withAvatar = state
        withAvatar.avatarAttachmentId = "a/1"
        XCTAssertEqual(
            String(bytes: withAvatar.encoded(), encoding: .utf8),
            #"{"avatarAttachmentId":"a/1","description":"Building updates and meeting notes","name":"Tenants Union","#
                + #""timerSeconds":2419200}"#
        )
        XCTAssertEqual(GroupState.decode(withAvatar.encoded()), withAvatar)
        XCTAssertNil(GroupState.decode(Data(#"{"name":"x","description":"","timerSeconds":-1}"#.utf8)))
    }

    func testSealOpensOnlyUnderItsKeyAndUsesAFreshNonce() throws {
        let first = try GroupStateCipher.seal(state, key: key)
        let second = try GroupStateCipher.seal(state, key: key)
        XCTAssertNotEqual(first, second, "two seals reused a nonce")
        XCTAssertEqual(first.count, 12 + state.encoded().count + 16, "not nonce || ciphertext || tag")
        XCTAssertEqual(try GroupStateCipher.open(first, key: key), state)

        XCTAssertThrowsError(try GroupStateCipher.open(first, key: Data(repeating: 0, count: 32)))
        var tampered = first
        tampered[20] ^= 0x01
        XCTAssertThrowsError(try GroupStateCipher.open(tampered, key: key)) { error in
            XCTAssertEqual(error as? GroupFailure, .invalidState)
        }
        XCTAssertThrowsError(try GroupStateCipher.seal(state, key: Data(repeating: 1, count: 31)))
        XCTAssertThrowsError(try GroupStateCipher.open(Data([1, 2, 3]), key: key))
    }

    func testRandomKeysAre32BytesAndDistinct() {
        let first = GroupStateCipher.randomKey()
        let second = GroupStateCipher.randomKey()
        XCTAssertEqual(first.count, 32)
        XCTAssertNotEqual(first, second)
    }
}
