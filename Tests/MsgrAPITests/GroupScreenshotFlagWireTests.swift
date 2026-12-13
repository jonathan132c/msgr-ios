import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-33.10-IOS: the group's plaintext `blockScreenshotters` flag on the wire (the relay's contract,
/// MSGR-33.2-SERVER): a PATCH carries it only when set, `GET /groups/{id}` returns it (or, from a relay without it
/// yet, nothing), and the bodies without it keep their bytes.
final class GroupScreenshotFlagWireTests: XCTestCase {
    private let credential = DeviceCredential(aci: "00000000-0000-4000-8000-000000000001", deviceId: 2, password: "pw")
    private let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"

    func testAPatchCarriesExactlyTheFlagAndTheRevision() async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(#"{"revision":8}"#.utf8)),
            credential: credential
        )

        _ = try await client.patchGroup(id: groupID, GroupPatchRequest(revision: 7, blockScreenshotters: true))

        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(
            request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) },
            #"{"blockScreenshotters":true,"revision":7}"#
        )
    }

    func testAFalseFlagIsWrittenAndAnAbsentOneIsOmitted() throws {
        let off = try MsgrWire.makeEncoder().encode(GroupPatchRequest(revision: 1, blockScreenshotters: false))
        XCTAssertEqual(String(bytes: off, encoding: .utf8), #"{"blockScreenshotters":false,"revision":1}"#)
        let none = try MsgrWire.makeEncoder().encode(GroupPatchRequest(revision: 1, inviteLinkApproval: true))
        XCTAssertEqual(String(bytes: none, encoding: .utf8), #"{"inviteLinkApproval":true,"revision":1}"#)
        let create = try MsgrWire.makeEncoder().encode(
            CreateGroupRequest(
                members: [],
                stateCiphertext: Data([1]),
                permissions: GroupPermissionsWire(
                    addMembers: "members", sendMessages: "members", editInfo: "admins", pinMessages: "admins"
                )
            )
        )
        XCTAssertEqual(String(bytes: create, encoding: .utf8)?.contains("blockScreenshotters"), false)
    }

    func testAGetDecodesTrueFalseAndAbsent() throws {
        func response(_ flag: String) throws -> GroupResponse {
            let json = #"{"id":"\#(groupID)","revision":2,"members":[],"#
                + #""permissions":{"addMembers":"members","sendMessages":"members","editInfo":"admins","#
                + #""pinMessages":"admins"},"stateCiphertext":"AQID","inviteLinkApproval":false\#(flag)}"#
            return try MsgrWire.makeDecoder().decode(GroupResponse.self, from: Data(json.utf8))
        }

        XCTAssertEqual(try response(#","blockScreenshotters":true"#).blockScreenshotters, true)
        XCTAssertEqual(try response(#","blockScreenshotters":false"#).blockScreenshotters, false)
        // A relay without MSGR-33.2-SERVER returns no field: nil, which the group layer reads as "unchanged".
        XCTAssertNil(try response("").blockScreenshotters)
    }
}
