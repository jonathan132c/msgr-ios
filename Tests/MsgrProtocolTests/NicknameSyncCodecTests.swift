import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-18.5-IOS AC1: the `nicknameSync` codec. The ticket's two vectors are the PRODUCTION encoder's bytes, exactly
/// (keys in the contract's order `v, kind, timestamp, peerAci, nickname` — NOT the sorted-keys order every other kind
/// uses), decode back to the same peer, timestamp and nickname ("" = removed), and a document missing, mistyping or
/// nulling any field — or carrying an invalid aci or nickname — is rejected (`.unsupported`).
final class NicknameSyncCodecTests: XCTestCase {
    private static let peer = "0f8c2a4e-6b1d-4f3a-9c7e-2d5b8a1e4f60"
    private static let setVector =
        #"{"v":1,"kind":"nicknameSync","timestamp":1767225600000,"peerAci":"0f8c2a4e-6b1d-4f3a-9c7e-2d5b8a1e4f60","#
            + #""nickname":"Mars"}"#
    private static let removeVector =
        #"{"v":1,"kind":"nicknameSync","timestamp":1767225660000,"peerAci":"0f8c2a4e-6b1d-4f3a-9c7e-2d5b8a1e4f60","#
            + #""nickname":""}"#

    private static let set = ContentDocument.accountState(
        .nicknameSync(timestamp: 1_767_225_600_000, peerAci: peer, nickname: "Mars")
    )
    private static let remove = ContentDocument.accountState(
        .nicknameSync(timestamp: 1_767_225_660_000, peerAci: peer, nickname: "")
    )

    func testTheTicketVectorsAreTheProductionEncodersBytes() {
        XCTAssertEqual(Self.set.encoded(), Data(Self.setVector.utf8))
        XCTAssertEqual(Self.remove.encoded(), Data(Self.removeVector.utf8))
    }

    func testTheVectorsDecodeToTheSamePeerTimestampAndNickname() {
        for (vector, expected) in [
            (Self.setVector, ("Mars", Int64(1_767_225_600_000))),
            (Self.removeVector, ("", Int64(1_767_225_660_000))),
        ] {
            let decoded = ContentDocument.decode(Data(vector.utf8))
            guard case let .accountState(.nicknameSync(timestamp, peerAci, nickname)) = decoded else {
                return XCTFail("\(vector) decoded to \(decoded)")
            }
            XCTAssertEqual(peerAci, Self.peer)
            XCTAssertEqual(timestamp, expected.1)
            XCTAssertEqual(nickname, expected.0)
        }
    }

    /// The red-capable boundary: the sorted-keys encoder every other kind uses would write other bytes, so the vector
    /// test above can only pass through the dedicated writer.
    func testTheSortedKeysEncoderWouldNotWriteTheContractOrder() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let sorted = try String(bytes: encoder.encode(ContentDocument.Wire(Self.set)), encoding: .utf8)
        XCTAssertEqual(
            sorted,
            #"{"kind":"nicknameSync","nickname":"Mars","peerAci":"\#(Self.peer)","timestamp":1767225600000,"v":1}"#
        )
        XCTAssertNotEqual(sorted, Self.setVector)
    }

    func testAnyKeyOrderDecodes() {
        let shuffled = #"{"nickname":"Mars","peerAci":"\#(Self.peer)","timestamp":1767225600000,"#
            + #""kind":"nicknameSync","v":1}"#
        XCTAssertEqual(ContentDocument.decode(Data(shuffled.utf8)), Self.set)
    }

    func testANicknameIsEscapedLikeEveryOtherJSONString() {
        let document = ContentDocument.accountState(
            .nicknameSync(timestamp: 1, peerAci: Self.peer, nickname: #"M "a" / \ é"#)
        )
        let bytes = document.encoded()
        XCTAssertEqual(
            String(bytes: bytes, encoding: .utf8),
            #"{"v":1,"kind":"nicknameSync","timestamp":1,"peerAci":"\#(Self.peer)","nickname":"M \"a\" / \\ é"}"#
        )
        XCTAssertEqual(ContentDocument.decode(bytes), document)
    }

    func testADocumentMissingAnyFieldIsRejected() {
        let fields = [
            #""v":1"#, #""kind":"nicknameSync""#, #""timestamp":1767225600000"#, #""peerAci":"\#(Self.peer)""#,
            #""nickname":"Mars""#,
        ]
        for index in fields.indices {
            var kept = fields
            let dropped = kept.remove(at: index)
            let json = "{\(kept.joined(separator: ","))}"
            guard case .unsupported = ContentDocument.decode(Data(json.utf8)) else {
                return XCTFail("a document without \(dropped) was accepted")
            }
        }
    }

    func testAMistypedOrNullFieldIsRejected() {
        let forged = [
            #"{"v":"1","kind":"nicknameSync","timestamp":5,"peerAci":"\#(Self.peer)","nickname":"Mars"}"#,
            #"{"v":null,"kind":"nicknameSync","timestamp":5,"peerAci":"\#(Self.peer)","nickname":"Mars"}"#,
            #"{"v":1,"kind":7,"timestamp":5,"peerAci":"\#(Self.peer)","nickname":"Mars"}"#,
            #"{"v":1,"kind":null,"timestamp":5,"peerAci":"\#(Self.peer)","nickname":"Mars"}"#,
            #"{"v":1,"kind":"nicknameSync","timestamp":"5","peerAci":"\#(Self.peer)","nickname":"Mars"}"#,
            #"{"v":1,"kind":"nicknameSync","timestamp":5,"peerAci":7,"nickname":"Mars"}"#,
            #"{"v":1,"kind":"nicknameSync","timestamp":5,"peerAci":"\#(Self.peer)","nickname":7}"#,
            #"{"v":1,"kind":"nicknameSync","timestamp":5,"peerAci":"\#(Self.peer)","nickname":null}"#,
            #"{"v":1,"kind":"nicknameSync","timestamp":null,"peerAci":"\#(Self.peer)","nickname":"Mars"}"#,
            #"{"v":1,"kind":"nicknameSync","timestamp":5,"peerAci":null,"nickname":"Mars"}"#,
            #"{"v":2,"kind":"nicknameSync","timestamp":5,"peerAci":"\#(Self.peer)","nickname":"Mars"}"#,
        ]
        for json in forged {
            guard case .unsupported = ContentDocument.decode(Data(json.utf8)) else {
                return XCTFail("accepted: \(json)")
            }
        }
    }

    func testAnInvalidAciOrNicknameIsRejected() {
        let tooLong = String(repeating: "m", count: 33)
        let forged = [
            #"{"v":1,"kind":"nicknameSync","timestamp":5,"peerAci":"\#(Self.peer.uppercased())","nickname":"Mars"}"#,
            #"{"v":1,"kind":"nicknameSync","timestamp":5,"peerAci":"not-an-aci","nickname":"Mars"}"#,
            #"{"v":1,"kind":"nicknameSync","timestamp":5,"peerAci":"\#(Self.peer)","nickname":"   "}"#,
            #"{"v":1,"kind":"nicknameSync","timestamp":5,"peerAci":"\#(Self.peer)","nickname":"\#(tooLong)"}"#,
        ]
        for json in forged {
            XCTAssertEqual(ContentDocument.decode(Data(json.utf8)), .unsupported(timestamp: 5), json)
        }
        // 32 grapheme clusters (128 UTF-16 units) is still one valid nickname.
        let flags = String(repeating: "🇳🇬", count: 32)
        let valid = #"{"v":1,"kind":"nicknameSync","timestamp":5,"peerAci":"\#(Self.peer)","nickname":"\#(flags)"}"#
        XCTAssertEqual(
            ContentDocument.decode(Data(valid.utf8)),
            .accountState(.nicknameSync(timestamp: 5, peerAci: Self.peer, nickname: flags))
        )
    }
}
