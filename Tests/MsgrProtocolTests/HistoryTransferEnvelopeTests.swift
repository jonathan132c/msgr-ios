import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-7.6-IOS: the history decision envelope reaches only the authorized linked device. It is sealed to the link
/// session's public key under its OWN HKDF info (a provisioning-derived key never opens it, and the provisioning
/// envelope's bytes are untouched), and the new device refuses any binding but its own account / device / link code.
final class HistoryTransferEnvelopeTests: XCTestCase {
    private let binding = HistoryTransferEnvelope.Binding(aci: "aci-1", deviceId: 2, linkCode: "code-1")

    private func archive() -> HistoryTransferEnvelope.Archive {
        HistoryTransferEnvelope.Archive(
            archiveId: "archive-1",
            archiveKey: Data(repeating: 7, count: 32),
            indexAttachmentId: "index-1",
            indexDigest: Data(repeating: 9, count: 32),
            expiresAt: 42
        )
    }

    func testTheHKDFInfoIsDistinctFromProvisioning() throws {
        XCTAssertEqual(HistoryTransferEnvelope.info, Data("msgr-history-transfer".utf8))
        XCTAssertNotEqual(HistoryTransferEnvelope.info, ProvisioningEnvelope.info)
        let agreement = Data(repeating: 3, count: 32)
        XCTAssertNotEqual(
            try HistoryTransferEnvelope.derivedKey(agreement: agreement),
            try ProvisioningEnvelope.derivedKey(agreement: agreement),
            "the same agreement derives a different key: one envelope can never open as the other"
        )
    }

    func testAHistoryEnvelopeNeverOpensAsAProvisioningEnvelope() throws {
        let newDevice = PrivateKey.generate()
        let body = try HistoryTransferEnvelope.seal(
            HistoryTransferEnvelope.Plaintext(binding: binding, archive: archive()).encoded(),
            to: newDevice.publicKey.serialize()
        )
        XCTAssertNil(ProvisioningEnvelope.open(body, with: newDevice))
        XCTAssertNotNil(HistoryTransferEnvelope.open(body, with: newDevice, expecting: binding))
    }

    func testOnlyTheLinkSessionKeyOpensIt() throws {
        let newDevice = PrivateKey.generate()
        let body = try HistoryTransferEnvelope.seal(
            HistoryTransferEnvelope.Plaintext(binding: binding, archive: archive()).encoded(),
            to: newDevice.publicKey.serialize()
        )
        XCTAssertNil(HistoryTransferEnvelope.open(body, with: PrivateKey.generate(), expecting: binding))
        var tampered = body.ciphertext
        tampered[tampered.startIndex] ^= 1
        let flipped = ProvisioningEnvelopeBody(
            ephemeralPublicKey: body.ephemeralPublicKey,
            nonce: body.nonce,
            ciphertext: tampered
        )
        XCTAssertNil(HistoryTransferEnvelope.open(flipped, with: newDevice, expecting: binding))
    }

    func testAWrongAccountDeviceOrSessionIsRefused() throws {
        let newDevice = PrivateKey.generate()
        let body = try HistoryTransferEnvelope.seal(
            HistoryTransferEnvelope.Plaintext(binding: binding, archive: archive()).encoded(),
            to: newDevice.publicKey.serialize()
        )
        let others = [
            HistoryTransferEnvelope.Binding(aci: "aci-2", deviceId: 2, linkCode: "code-1"),
            HistoryTransferEnvelope.Binding(aci: "aci-1", deviceId: 3, linkCode: "code-1"),
            HistoryTransferEnvelope.Binding(aci: "aci-1", deviceId: 2, linkCode: "code-2"),
        ]
        for other in others {
            XCTAssertNil(HistoryTransferEnvelope.open(body, with: newDevice, expecting: other), "\(other.deviceId)")
        }
        XCTAssertEqual(HistoryTransferEnvelope.open(body, with: newDevice, expecting: binding)?.archive, archive())
    }

    func testStartFreshCarriesNoArchiveOrKey() throws {
        let plaintext = HistoryTransferEnvelope.Plaintext(startFreshFor: binding)
        XCTAssertEqual(plaintext.decision, .startFresh)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext.encoded()) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["v", "decision", "aci", "deviceId", "linkCode"])
        XCTAssertEqual(HistoryTransferEnvelope.Plaintext.decode(plaintext.encoded()), plaintext)
    }

    func testMalformedDecisionsAreRefused() {
        let base = #"{"v":1,"decision":"startFresh","aci":"a","deviceId":2,"linkCode":"c""#
        let refused = [
            #"{"v":2,"decision":"startFresh","aci":"a","deviceId":2,"linkCode":"c"}"#,
            #"{"v":1,"decision":"maybe","aci":"a","deviceId":2,"linkCode":"c"}"#,
            base + #","archiveKey":"AAAA"}"#,
            #"{"v":1,"decision":"transfer","aci":"a","deviceId":2,"linkCode":"c"}"#,
            #"{"v":1,"decision":"transfer","aci":"a","deviceId":2,"linkCode":"c","archiveId":"x","#
                + #""archiveKey":"AAAA","indexAttachmentId":"i","#
                + #""indexDigest":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","expiresAt":1}"#,
        ]
        for text in refused {
            XCTAssertNil(HistoryTransferEnvelope.Plaintext.decode(Data(text.utf8)), text)
        }
        XCTAssertNotNil(HistoryTransferEnvelope.Plaintext.decode(Data((base + "}").utf8)))
    }

    /// The link returns its session — what the decision is bound to and sealed for — and the provisioning envelope it
    /// relays is unchanged (no archive key in it).
    func testLinkingReturnsTheSessionTheDecisionIsBoundTo() async throws {
        let directory = try ProtocolFixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let party = try ProtocolFixture.party(name: "phone", in: directory)
        let server = RouteStubURLProtocol.makeServer(credential: ProtocolFixture.credential)
        server.on("POST /v1/devices/link-code", .json(200, #"{"linkCode":"L"}"#))
        server.on("PUT /v1/provisioning/abc", ProtocolFixture.accepted)
        let newDevice = PrivateKey.generate()
        let payload = try LinkingQRPayload(
            LinkingQRPayload.text(address: "abc", publicKey: newDevice.publicKey.serialize())
        )

        let session = try await DeviceLinker(client: server.client, store: party.store).link(payload)

        XCTAssertEqual(session.linkCode, "L")
        XCTAssertEqual(session.address, "abc")
        XCTAssertEqual(session.publicKey, newDevice.publicKey.serialize())
        XCTAssertEqual(session.aci, ProtocolFixture.credential.aci.lowercased())
        let request = try XCTUnwrap(server.requests("PUT /v1/provisioning/abc").first?.httpBody)
        let body = try MsgrWire.makeDecoder().decode(ProvisioningEnvelopeBody.self, from: request)
        let opened = try XCTUnwrap(ProvisioningEnvelope.open(body, with: newDevice))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: opened) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["v", "aci", "identityKeyPair", "linkCode"], "no archive key in provisioning")
    }
}
