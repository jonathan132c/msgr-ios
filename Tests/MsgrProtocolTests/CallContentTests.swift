import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-8.3-IOS: the `call` content kind decodes to exactly the shapes docs/content-schema.md allows; anything else is
/// Unsupported. The byte-level vectors are pinned by `ContentDocumentVectorTests`.
final class CallContentTests: XCTestCase {
    private let callId = "3f2b8c1d-4e5a-4b6c-9d7e-8f9a0b1c2d3e"

    private func decode(_ json: String) -> ContentDocument {
        ContentDocument.decode(Data(json.utf8))
    }

    func testEveryStepRoundTrips() throws {
        let steps = try [
            XCTUnwrap(CallContent(callId: callId, type: .offer, sdp: "v=0", video: true)),
            XCTUnwrap(CallContent(callId: callId, type: .answer, sdp: "v=0")),
            XCTUnwrap(CallContent(callId: callId, type: .ice, candidates: [CallFixture.candidate(1)])),
            XCTUnwrap(CallContent(callId: callId, type: .hangup, reason: "timeout")),
            XCTUnwrap(CallContent(callId: callId, type: .busy)),
        ]
        for step in steps {
            XCTAssertEqual(ContentDocument.decode(ContentDocument.call(step).encoded()), .call(step), "\(step)")
        }
    }

    func testTheCallIdIsAnyCaseUUIDStoredLowercase() throws {
        let upper = try XCTUnwrap(CallContent(callId: callId.uppercased(), type: .busy))
        XCTAssertEqual(upper.callId, callId)
        XCTAssertNil(CallContent(callId: "not-a-uuid", type: .busy))
    }

    func testMalformedStepsAreUnsupported() {
        let malformed = [
            // offer without sdp, with an empty sdp, with candidates
            #"{"callId":"\#(callId)","kind":"call","type":"offer","v":1,"video":false}"#,
            #"{"callId":"\#(callId)","kind":"call","sdp":"","type":"offer","v":1,"video":false}"#,
            // ice without candidates or with an empty list
            #"{"callId":"\#(callId)","kind":"call","type":"ice","v":1,"video":false}"#,
            #"{"callId":"\#(callId)","candidates":[],"kind":"call","type":"ice","v":1,"video":false}"#,
            // hangup with an sdp; busy with a reason; an unknown type; no video flag; a bad call id
            #"{"callId":"\#(callId)","kind":"call","sdp":"v=0","type":"hangup","v":1,"video":false}"#,
            #"{"callId":"\#(callId)","kind":"call","reason":"timeout","type":"busy","v":1,"video":false}"#,
            #"{"callId":"\#(callId)","kind":"call","type":"ring","v":1,"video":false}"#,
            #"{"callId":"\#(callId)","kind":"call","type":"busy","v":1}"#,
            #"{"callId":"x","kind":"call","type":"busy","v":1,"video":false}"#,
        ]
        for json in malformed {
            XCTAssertEqual(decode(json), .unsupported(timestamp: nil), json)
        }
    }

    func testTheDescriptionNeverCarriesTheSdpOrACandidate() throws {
        let offer = try XCTUnwrap(CallContent(callId: callId, type: .offer, sdp: CallFixture.offerSDP))
        let ice = try XCTUnwrap(CallContent(callId: callId, type: .ice, candidates: [CallFixture.candidate(3)]))
        for text in ["\(offer)", "\(ice)", String(reflecting: offer)] {
            XCTAssertFalse(text.contains("fingerprint"))
            XCTAssertFalse(text.contains("candidate:"))
        }
    }
}
