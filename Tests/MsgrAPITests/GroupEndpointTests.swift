import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-6.3-IOS: the group routes' methods, paths, auth and bodies over the stub, the group 409 / 410 bodies read back
/// from `.http`, and the envelope's optional `groupId` tag.
final class GroupEndpointTests: XCTestCase {
    private let credential = DeviceCredential(aci: "00000000-0000-4000-8000-000000000001", deviceId: 2, password: "pw")
    private let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"

    func testCreateSendsTheSealedStateAndPermissionsWithDeviceAuth() async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(#"{"id":"\#(groupID)","revision":1}"#.utf8)),
            credential: credential
        )
        let created = try await client.createGroup(
            CreateGroupRequest(
                members: [GroupMemberWire(aci: "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21", role: "member")],
                stateCiphertext: Data([1, 2, 3]),
                permissions: GroupPermissionsWire(
                    addMembers: "members",
                    sendMessages: "members",
                    editInfo: "admins",
                    pinMessages: "admins"
                ),
                inviteLinkApproval: true
            )
        )
        XCTAssertEqual(created, CreateGroupResponse(id: groupID, revision: 1))
        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path(), "/v1/groups")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) })
        XCTAssertEqual(
            body,
            #"{"inviteLinkApproval":true,"members":[{"aci":"5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21","role":"member"}],"#
                + #""permissions":{"addMembers":"members","editInfo":"admins","pinMessages":"admins","#
                + #""sendMessages":"members"},"stateCiphertext":"AQID"}"#
        )
    }

    func testPatchUsesPatchAndOmitsAbsentChanges() async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(#"{"revision":8}"#.utf8)),
            credential: credential
        )
        let response = try await client.patchGroup(
            id: groupID,
            GroupPatchRequest(revision: 7, inviteLinkApproval: false)
        )
        XCTAssertEqual(response.revision, 8)
        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path(), "/v1/groups/\(groupID)")
        XCTAssertEqual(
            request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) },
            #"{"inviteLinkApproval":false,"revision":7}"#
        )
    }

    /// MSGR-33.4-IOS: `DELETE /groups/{id}` with device auth; 204 returns, a 403 / 404 surfaces as `.http` with its
    /// status (the disband tells "Only admins" from "already gone" by it).
    func testDeleteGroupUsesDeleteWithDeviceAuthAndSurfacesItsStatus() async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 204, body: Data()),
            credential: credential
        )
        try await client.deleteGroup(id: groupID)
        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path(), "/v1/groups/\(groupID)")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))

        for status in [403, 404] {
            let (refusing, _) = StubURLProtocol.makeClient(
                responding: StubResponse(status: status, body: Data("{}".utf8)),
                credential: credential
            )
            do throws(MsgrAPIError) {
                try await refusing.deleteGroup(id: groupID)
                XCTFail("a \(status) succeeded")
            } catch {
                guard case let .http(got, _) = error else { return XCTFail("\(status): \(error)") }
                XCTAssertEqual(got, status)
            }
        }
    }

    func testTheRemainingRoutesHitTheirPaths() async throws {
        try await assertRoute("GET", "/v1/groups/\(groupID)") { _ = try? await $0.fetchGroup(id: self.groupID) }
        try await assertRoute("PUT", "/v1/groups/\(groupID)/messages") {
            try await $0.submitGroupMessages(
                groupID: self.groupID,
                batch: GroupMessageBatch(timestamp: 1, messages: [])
            )
        }
        try await assertRoute("POST", "/v1/groups/\(groupID)/invite-link") {
            _ = try? await $0.mintInviteLink(groupID: self.groupID)
        }
        try await assertRoute("POST", "/v1/groups/join/abcdef") { _ = try? await $0.joinGroup(linkId: "abcdef") }
    }

    private func assertRoute(
        _ method: String,
        _ path: String,
        _ call: (MsgrClient) async throws -> Void
    ) async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data("{}".utf8)),
            credential: credential
        )
        try await call(client)
        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first, path)
        XCTAssertEqual(request.httpMethod, method, path)
        XCTAssertEqual(request.url?.path(), path)
    }

    func testGroupConflictBodiesAreReadBackFromHttpErrors() async throws {
        let mismatch = #"{"error":{"code":"MISMATCHED_DEVICES","message":"m","requestId":"r"},"#
            + #""missingDevices":[{"aci":"a","deviceId":2}],"extraDevices":[]}"#
        let (client, _) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 409, body: Data(mismatch.utf8)),
            credential: credential
        )
        do {
            try await client.submitGroupMessages(groupID: groupID, batch: GroupMessageBatch(timestamp: 1, messages: []))
            XCTFail("a 409 succeeded")
        } catch {
            XCTAssertEqual(
                GroupMismatchedDevices(error),
                GroupMismatchedDevices(missingDevices: [GroupDeviceAddress(aci: "a", deviceId: 2)], extraDevices: [])
            )
            XCTAssertNil(GroupRevisionConflict(error))
        }

        let stale = MsgrAPIError.http(status: 410, body: Data(#"{"staleDevices":[{"aci":"b","deviceId":1}]}"#.utf8))
        XCTAssertEqual(GroupStaleDevices(stale)?.staleDevices, [GroupDeviceAddress(aci: "b", deviceId: 1)])
        let revision = MsgrAPIError.http(
            status: 409,
            body: Data(#"{"error":{"code":"REVISION_MISMATCH","message":"m","requestId":"r"},"revision":7}"#.utf8)
        )
        XCTAssertEqual(GroupRevisionConflict(revision)?.revision, 7)
        XCTAssertNil(GroupMismatchedDevices(revision))
        XCTAssertNil(GroupRevisionConflict(.http(status: 412, body: Data())))
    }

    func testAnEnvelopeCarriesTheGroupTagOnlyWhenTheServerSentOne() throws {
        let decoder = MsgrWire.makeDecoder()
        let base = #""guid":"g","type":"ciphertext","sourceAci":"a","sourceDeviceId":1,"timestamp":5,"content":"AQ==""#
        let tagged = try decoder.decode(IncomingEnvelope.self, from: Data(#"{\#(base),"groupId":"\#(groupID)"}"#.utf8))
        XCTAssertEqual(tagged.groupId, groupID)
        let plain = try decoder.decode(IncomingEnvelope.self, from: Data("{\(base)}".utf8))
        XCTAssertNil(plain.groupId)
        let encoded = try XCTUnwrap(String(bytes: MsgrWire.makeEncoder().encode(plain), encoding: .utf8))
        XCTAssertFalse(encoded.contains("groupId"), "an untagged envelope gained a groupId key")
    }
}
