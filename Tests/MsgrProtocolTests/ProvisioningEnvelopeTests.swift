import CryptoKit
import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrStorage
import XCTest

/// MSGR-7.3-IOS: the device-linking provisioning envelope (docs/provisioning.md). The contract's vector is reproduced
/// byte for byte with the ephemeral key and nonce injected, and the live flow — `POST /devices/link-code`, then
/// `PUT /provisioning/{address}` — carries a body that only the scanned key's private half opens, holding the link
/// code, this account's aci and the Keychain's serialized identity key pair.
final class ProvisioningEnvelopeTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - The contract vector

    private enum Vector {
        static let newDevicePrivate = Data(repeating: 0x11, count: 32)
        static let newDevicePublic = "057b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13"
        static let ephemeralPrivate = Data(repeating: 0x22, count: 32)
        static let ephemeralPublic = "050faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20"
        static let agreement = "9e004098efc091d4ec2663b4e9f5cfd4d7064571690b4bea97ab146ab9f35056"
        static let derivedKey = "08489c751487ad0ec94ad835023fc2b829745f33b873744b608a2f386b52074d"
        static let nonce = Data(repeating: 0x33, count: 12)
        static let plaintext = #"{"v":1,"aci":"00000000-0000-4000-8000-000000000001","#
            + #""identityKeyPair":"AA==","linkCode":"L"}"#
        static let sealed = "TFiOLI2U4YlKXN4bv5rD44oJNdIdDlk0KtplAE8iwJRkWVOBPjbNojHw2P5B0mQz"
            + "pj9rno9k6oFDps+R61t7qMOpP4mdcqgzbFmviXkIkzO+FS9+isNvb2WpL7BE5ytwQsUBCkULV7Xl3r87"
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func bytes(_ hex: String) -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index ..< next], radix: 16) ?? 0)
            index = next
        }
        return data
    }

    func testThePlaintextIsTheContractsExactBytes() {
        let plaintext = ProvisioningEnvelope.Plaintext(
            aci: "00000000-0000-4000-8000-000000000001",
            identityKeyPair: Data([0]),
            linkCode: "L"
        )
        XCTAssertEqual(String(bytes: plaintext.encoded(), encoding: .utf8), Vector.plaintext)
    }

    func testAProfileKeyIsAppendedLastOnlyWhenPresent() {
        let plaintext = ProvisioningEnvelope.Plaintext(
            aci: "a",
            identityKeyPair: Data([0xFF, 0xEF]),
            linkCode: "c",
            profileKey: Data(repeating: 1, count: 32)
        )
        XCTAssertEqual(
            String(bytes: plaintext.encoded(), encoding: .utf8),
            #"{"v":1,"aci":"a","identityKeyPair":"/+8=","linkCode":"c","profileKey":"#
                + #""AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="}"#
        )
    }

    func testTheContractVectorSealsToThePinnedCiphertext() throws {
        let newDevice = try PrivateKey(Vector.newDevicePrivate)
        let ephemeral = try PrivateKey(Vector.ephemeralPrivate)
        XCTAssertEqual(Self.hex(newDevice.publicKey.serialize()), Vector.newDevicePublic)
        XCTAssertEqual(Self.hex(ephemeral.publicKey.serialize()), Vector.ephemeralPublic)
        let agreement = ephemeral.keyAgreement(with: newDevice.publicKey)
        XCTAssertEqual(Self.hex(agreement), Vector.agreement)
        XCTAssertEqual(try Self.hex(ProvisioningEnvelope.derivedKey(agreement: agreement)), Vector.derivedKey)

        let body = try ProvisioningEnvelope.seal(
            Data(Vector.plaintext.utf8),
            to: Self.bytes(Vector.newDevicePublic),
            ephemeral: ephemeral,
            nonce: Vector.nonce
        )

        XCTAssertEqual(body.ciphertext.base64EncodedString(), Vector.sealed)
        XCTAssertEqual(body.ciphertext.count, Vector.plaintext.utf8.count + 16, "ciphertext then the 16-byte tag")
        XCTAssertEqual(Self.hex(body.ephemeralPublicKey), Vector.ephemeralPublic)
        XCTAssertEqual(body.nonce, Vector.nonce)
        XCTAssertEqual(ProvisioningEnvelope.open(body, with: newDevice), Data(Vector.plaintext.utf8))
    }

    func testSealingRefusesABadKeyOrNonce() throws {
        let ephemeral = PrivateKey.generate()
        let key = Self.bytes(Vector.newDevicePublic)
        XCTAssertThrowsError(
            try ProvisioningEnvelope.seal(Data(), to: key.dropFirst(), ephemeral: ephemeral, nonce: Vector.nonce)
        )
        XCTAssertThrowsError(
            try ProvisioningEnvelope.seal(Data(), to: key, ephemeral: ephemeral, nonce: Data(count: 16))
        )
    }

    func testARandomSealOpensOnlyUnderTheNewDevicesKey() throws {
        let newDevice = PrivateKey.generate()
        let first = try ProvisioningEnvelope.seal(Data("x".utf8), to: newDevice.publicKey.serialize())
        let second = try ProvisioningEnvelope.seal(Data("x".utf8), to: newDevice.publicKey.serialize())
        XCTAssertNotEqual(first.nonce, second.nonce, "the nonce is random per seal")
        XCTAssertNotEqual(first.ephemeralPublicKey, second.ephemeralPublicKey, "the ephemeral key is fresh per seal")
        XCTAssertEqual(ProvisioningEnvelope.open(first, with: newDevice), Data("x".utf8))
        XCTAssertNil(ProvisioningEnvelope.open(first, with: PrivateKey.generate()))
    }

    // MARK: - The link flow

    private static let linkCodeRoute = "POST /v1/devices/link-code"
    private static let provisioningRoute = "PUT /v1/provisioning/abc"

    /// The phone's linker over its Keychain-backed store, its stub server and its protocol party.
    private struct Phone {
        let linker: DeviceLinker
        let server: RouteStubURLProtocol.Server
        let party: ProtocolParty
    }

    private func makePhone() throws -> Phone {
        let party = try ProtocolFixture.party(name: "phone", in: XCTUnwrap(directory))
        let server = RouteStubURLProtocol.makeServer(credential: ProtocolFixture.credential)
        return Phone(linker: DeviceLinker(client: server.client, store: party.store), server: server, party: party)
    }

    func testLinkingSendsAnEnvelopeOnlyTheNewDeviceOpens() async throws {
        let phone = try makePhone()
        let linker = phone.linker
        let server = phone.server
        let party = phone.party
        server.on(Self.linkCodeRoute, .json(200, #"{"linkCode":"L"}"#))
        server.on(Self.provisioningRoute, ProtocolFixture.accepted)
        let newDevice = PrivateKey.generate()
        let payload = try LinkingQRPayload(
            LinkingQRPayload.text(address: "abc", publicKey: newDevice.publicKey.serialize())
        )

        try await linker.link(payload)

        XCTAssertEqual(
            server.requests.map(RouteStubURLProtocol.route(of:)),
            [Self.linkCodeRoute, Self.provisioningRoute],
            "link-code first, then exactly one provisioning PUT"
        )
        let request = try XCTUnwrap(server.requests(Self.provisioningRoute).first)
        let encoded = try XCTUnwrap(request.httpBody)
        XCTAssertLessThan(encoded.count, 16 * 1024, "the body is under 16 KiB")
        let body = try MsgrWire.makeDecoder().decode(ProvisioningEnvelopeBody.self, from: encoded)
        XCTAssertEqual(body.ephemeralPublicKey.count, 33)
        XCTAssertEqual(body.nonce.count, 12)

        let opened = try XCTUnwrap(ProvisioningEnvelope.open(body, with: newDevice), "the new device's key opens it")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: opened) as? [String: Any])
        XCTAssertEqual(
            Set(json.keys),
            ["v", "aci", "identityKeyPair", "linkCode"],
            "no profile key stored, so none sent; never a number"
        )
        XCTAssertEqual(json["v"] as? Int, 1)
        XCTAssertEqual(json["linkCode"] as? String, "L")
        XCTAssertEqual(json["aci"] as? String, ProtocolFixture.credential.aci.lowercased())
        let identity = try XCTUnwrap((json["identityKeyPair"] as? String).flatMap { Data(base64Encoded: $0) })
        XCTAssertEqual(identity, party.identity.serialize(), "the Keychain's identity key pair")
        XCTAssertEqual(
            identity,
            try party.store.identityKeyPair(context: NullContext()).serialize(),
            "read through the Keychain-backed store"
        )
        XCTAssertNil(ProvisioningEnvelope.open(body, with: PrivateKey.generate()), "another key cannot open it")
    }

    /// MSGR-2.9-IOS stores the account's one profile key: the contract says the new device gets it whenever the phone
    /// has one, appended last as standard base64 of its 32 bytes.
    func testTheStoredProfileKeyTravelsToTheNewDevice() async throws {
        let party = try ProtocolFixture.party(name: "phone", in: XCTUnwrap(directory))
        let profiles = ProfileStore(database: party.database)
        let key = try profiles.ensureLocalProfileKey()
        let server = RouteStubURLProtocol.makeServer(credential: ProtocolFixture.credential)
        server.on(Self.linkCodeRoute, .json(200, #"{"linkCode":"L"}"#))
        server.on(Self.provisioningRoute, ProtocolFixture.accepted)
        let linker = DeviceLinker(client: server.client, store: party.store, profiles: profiles)
        let newDevice = PrivateKey.generate()
        let payload = try LinkingQRPayload(
            LinkingQRPayload.text(address: "abc", publicKey: newDevice.publicKey.serialize())
        )

        try await linker.link(payload)

        let encoded = try XCTUnwrap(server.requests(Self.provisioningRoute).first?.httpBody)
        let body = try MsgrWire.makeDecoder().decode(ProvisioningEnvelopeBody.self, from: encoded)
        let opened = try XCTUnwrap(ProvisioningEnvelope.open(body, with: newDevice))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: opened) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["v", "aci", "identityKeyPair", "linkCode", "profileKey"], "never a number")
        XCTAssertEqual((json["profileKey"] as? String).flatMap { Data(base64Encoded: $0) }, key)
        let text = try XCTUnwrap(String(bytes: opened, encoding: .utf8))
        XCTAssertTrue(text.hasSuffix(#""profileKey":"\#(key.base64EncodedString())"}"#), "appended last")
    }

    func testAProfileKeyOfAnyOtherLengthIsOmitted() {
        let plaintext = ProvisioningEnvelope.Plaintext(
            aci: "a",
            identityKeyPair: Data([0]),
            linkCode: "c",
            profileKey: Data(repeating: 1, count: 31)
        )
        XCTAssertEqual(
            String(bytes: plaintext.encoded(), encoding: .utf8),
            #"{"v":1,"aci":"a","identityKeyPair":"AA==","linkCode":"c"}"#
        )
    }

    func testAFiveDeviceAccountGetsTheLimitAndNothingIsRelayed() async throws {
        let phone = try makePhone()
        let (linker, server) = (phone.linker, phone.server)
        server.on(Self.linkCodeRoute, .json(409, #"{"error":{"code":"DEVICE_LIMIT","message":"m"}}"#))
        let payload = try LinkingQRPayload(
            LinkingQRPayload.text(address: "abc", publicKey: PrivateKey.generate().publicKey.serialize())
        )

        do {
            try await linker.link(payload)
            XCTFail("a 409 linked anyway")
        } catch {
            XCTAssertEqual(error, .deviceLimitReached)
        }
        XCTAssertTrue(server.requests(Self.provisioningRoute).isEmpty, "no provisioning call after a 409")
    }

    func testAGoneNewDeviceIsReported() async throws {
        let phone = try makePhone()
        let (linker, server) = (phone.linker, phone.server)
        server.on(Self.linkCodeRoute, .json(200, #"{"linkCode":"L"}"#))
        server.on(Self.provisioningRoute, .json(404, #"{"error":{"code":"PROVISIONING_ADDRESS_NOT_FOUND"}}"#))
        let payload = try LinkingQRPayload(
            LinkingQRPayload.text(address: "abc", publicKey: PrivateKey.generate().publicKey.serialize())
        )

        do {
            try await linker.link(payload)
            XCTFail("a 404 linked anyway")
        } catch {
            XCTAssertEqual(error, .newDeviceGone)
        }
    }

    func testAnUnreadableIdentityStopsBeforeAnythingIsSealed() async throws {
        let server = RouteStubURLProtocol.makeServer(credential: ProtocolFixture.credential)
        server.on(Self.linkCodeRoute, .json(200, #"{"linkCode":"L"}"#))
        struct Locked: Error {}
        let linker = DeviceLinker(client: server.client, identityKeyPair: { throw Locked() })
        let payload = try LinkingQRPayload(
            LinkingQRPayload.text(address: "abc", publicKey: PrivateKey.generate().publicKey.serialize())
        )

        do {
            try await linker.link(payload)
            XCTFail("linked without an identity")
        } catch {
            XCTAssertEqual(error, .identityUnavailable)
        }
        XCTAssertTrue(server.requests(Self.provisioningRoute).isEmpty)
    }
}
