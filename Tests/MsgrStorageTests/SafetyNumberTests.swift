import Foundation
import LibSignalClient
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-2.7-IOS AC1 / AC2: the safety number is LibSignalClient's numeric fingerprint (5200 iterations, version 2,
/// aci UUID bytes as identifiers), the same 60 digits from either side; a scanned code that matches is `.match`, one
/// that differs in one byte is `.mismatch`, and comparing never writes the verified flag.
final class SafetyNumberTests: XCTestCase {
    // Upstream libsignal's fingerprint test keys (rust/protocol/src/fingerprint.rs, ALICE_IDENTITY / BOB_IDENTITY).
    static let aliceKeyHex = "0506863bc66d02b40d27b8d49ca7c09e9239236f9d7d25d6fcca5ce13c7064d868"
    static let bobKeyHex = "05f781b6fb32fed9ba1cf2de978d4d5da28dc34046ae814402b5c0dbd96fda907b"
    static let aliceAci = "3f2c6a3e-1b7d-4c39-9a51-2d8e7f6b4c10"
    static let bobAci = "9d0652a3-dcc3-4d11-975f-74d61598733f"
    /// THE pinned vector for the keys above with `aliceAci` / `bobAci` (docs/safety-numbers.md; MSGR-2.6-ANDROID
    /// must compute the same digits).
    static let pinnedDigits = "392684688912706985634899866593617386288076254896458206571583"
    /// Alice's QR payload for the same pair (`SafetyNumberQRPayload.encode` of her scannable fingerprint).
    static let pinnedAliceQRPayload =
        "CAISIgogDSfciQRBY/MLyb7pPxjij0i10aOL7wIjxo2Eja7hvH0aIgogoHDwRIrM56ZIwIB4STAejf9gS63EnEt5sa4vIIu/xxc="

    private var directory: URL?
    private let context = NullContext()

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func key(_ hex: String) throws -> IdentityKey {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            try bytes.append(XCTUnwrap(UInt8(hex[index ..< next], radix: 16)))
            index = next
        }
        return try IdentityKey(bytes: bytes)
    }

    // MARK: AC1 — the vector

    func testThePinnedVectorIsTheSameFromEitherSide() throws {
        let alice = try Self.key(Self.aliceKeyHex)
        let bob = try Self.key(Self.bobKeyHex)

        let fromAlice = try SafetyNumberGenerator.compute(
            localAci: Self.aliceAci,
            localKey: alice,
            remoteAci: Self.bobAci,
            remoteKey: bob
        )
        let fromBob = try SafetyNumberGenerator.compute(
            localAci: Self.bobAci.uppercased(),
            localKey: bob,
            remoteAci: Self.aliceAci,
            remoteKey: alice
        )

        XCTAssertEqual(fromAlice.digits.value, Self.pinnedDigits)
        XCTAssertEqual(fromBob.digits.value, Self.pinnedDigits)
        XCTAssertEqual(fromAlice.digits.groups.count, 12)
        XCTAssertTrue(fromAlice.digits.groups.allSatisfy { $0.count == 5 })
        XCTAssertEqual(SafetyNumberQRPayload.encode(fromAlice.scannable.encoding), Self.pinnedAliceQRPayload)
        XCTAssertNotEqual(fromAlice.scannable.encoding, fromBob.scannable.encoding)
        XCTAssertTrue(try fromAlice.scannable.compare(againstEncoding: fromBob.scannable.encoding))
    }

    /// Proves the wiring, not just our own output: upstream libsignal's published version-2 vector (phone-number
    /// identifiers) through the same generator.
    func testUpstreamLibsignalVersionTwoVector() throws {
        let alice = try Self.key(Self.aliceKeyHex)
        let bob = try Self.key(Self.bobKeyHex)

        let fingerprint = try SafetyNumberGenerator.compute(
            localIdentifier: Data("+14152222222".utf8),
            localKey: alice,
            remoteIdentifier: Data("+14153333333".utf8),
            remoteKey: bob
        )

        XCTAssertEqual(fingerprint.digits.value, "300354477692869396892869876765458257569162576843440918079131")
        XCTAssertEqual(
            fingerprint.scannable.encoding.map { String(format: "%02x", $0) }.joined(),
            "080212220a201e301a0353dce3dbe7684cb8336e85136cdc0ee96219494ada305d62a7bd61df"
                + "1a220a20d62cbf73a11592015b6b9f1682ac306fea3aaf3885b84d12bca631e9d4fb3a4d"
        )
        XCTAssertEqual(SafetyNumberGenerator.iterations, 5200)
        XCTAssertEqual(SafetyNumberGenerator.version, 2)
    }

    func testTheIdentifierIsTheSixteenUUIDBytes() throws {
        XCTAssertEqual(
            try SafetyNumberGenerator.identifier(Self.bobAci.uppercased()),
            Data([0x9D, 0x06, 0x52, 0xA3, 0xDC, 0xC3, 0x4D, 0x11, 0x97, 0x5F, 0x74, 0xD6, 0x15, 0x98, 0x73, 0x3F])
        )
        XCTAssertThrowsError(try SafetyNumberGenerator.identifier("bob")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .invalidAci)
        }
    }

    // MARK: The store

    /// Alice's device with Bob's key stored and a direct conversation with him; and Bob's, mirrored.
    private struct Pair {
        let alice: Party
        let bob: Party
        let aliceStore: SafetyNumberStore
        let bobStore: SafetyNumberStore
        let aliceConversation: String
        let bobConversation: String
    }

    private func makePair(storeKeys: Bool = true) throws -> Pair {
        let root = try XCTUnwrap(directory)
        let alice = try Fixture.party(name: Self.aliceAci, in: root)
        let bob = try Fixture.party(name: Self.bobAci, in: root)
        let aliceConversation = try ConversationStore(database: alice.database)
            .openOrCreateDirectConversation(aci: Self.bobAci)
        let bobConversation = try ConversationStore(database: bob.database)
            .openOrCreateDirectConversation(aci: Self.aliceAci)
        if storeKeys {
            _ = try alice.store.saveIdentity(bob.identity.identityKey, for: bob.address, context: context)
            _ = try bob.store.saveIdentity(alice.identity.identityKey, for: alice.address, context: context)
        }
        return Pair(
            alice: alice,
            bob: bob,
            aliceStore: SafetyNumberStore(database: alice.database, keychain: alice.keychain),
            bobStore: SafetyNumberStore(database: bob.database, keychain: bob.keychain),
            aliceConversation: aliceConversation,
            bobConversation: bobConversation
        )
    }

    func testBothDevicesShowTheSameDigits() throws {
        let pair = try makePair()

        let onAlice = try pair.aliceStore.safetyNumber(conversationID: pair.aliceConversation, localAci: Self.aliceAci)
        let onBob = try pair.bobStore.safetyNumber(conversationID: pair.bobConversation, localAci: Self.bobAci)

        XCTAssertEqual(onAlice.digits, onBob.digits)
        XCTAssertFalse(onAlice.isVerified)
    }

    /// AC2: Bob's real QR payload matches on Alice's side; one flipped byte is a mismatch; neither writes the flag,
    /// for a trust-on-first-use contact and for a verified one.
    func testAMatchingScanIsAMatchAndAOneByteDifferenceIsAMismatchThatWritesNothing() throws {
        let pair = try makePair()
        let theirs = try pair.bobStore.safetyNumber(conversationID: pair.bobConversation, localAci: Self.bobAci)
        var altered = theirs.scannable
        altered[altered.count - 1] ^= 0x01

        for verified in [false, true] {
            try pair.alice.store.setVerified(verified, forName: Self.bobAci)
            let before = try pair.alice.store.contactTrust(forName: Self.bobAci)

            XCTAssertEqual(
                try pair.aliceStore.compare(
                    scanned: theirs.scannable,
                    conversationID: pair.aliceConversation,
                    localAci: Self.aliceAci
                ),
                .match
            )
            XCTAssertEqual(
                try pair.aliceStore.compare(
                    scanned: altered,
                    conversationID: pair.aliceConversation,
                    localAci: Self.aliceAci
                ),
                .mismatch
            )

            XCTAssertEqual(try pair.alice.store.contactTrust(forName: Self.bobAci), before)
            XCTAssertEqual(
                try pair.alice.store.identityTrust(for: pair.bob.address),
                verified ? .verified : .trustedOnFirstUse
            )
        }
    }

    func testOurOwnCodeAndGarbageAreMismatches() throws {
        let pair = try makePair()
        let ours = try pair.aliceStore.safetyNumber(conversationID: pair.aliceConversation, localAci: Self.aliceAci)

        for scanned in [ours.scannable, Data([0x01, 0x02, 0x03]), Data()] {
            XCTAssertEqual(
                try pair.aliceStore.compare(
                    scanned: scanned,
                    conversationID: pair.aliceConversation,
                    localAci: Self.aliceAci
                ),
                .mismatch
            )
        }
    }

    func testAPeerWithoutAStoredKeyIsRemoteIdentityMissing() throws {
        let pair = try makePair(storeKeys: false)

        XCTAssertThrowsError(
            try pair.aliceStore.safetyNumber(conversationID: pair.aliceConversation, localAci: Self.aliceAci)
        ) { error in
            XCTAssertEqual(error as? MsgrStorageError, .remoteIdentityMissing)
        }
        XCTAssertThrowsError(
            try pair.aliceStore.safetyNumber(conversationID: "missing", localAci: Self.aliceAci)
        ) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
    }

    func testSetVerifiedAndAcceptGoThroughTheConversation() throws {
        let pair = try makePair()

        try pair.aliceStore.setVerified(true, conversationID: pair.aliceConversation)
        XCTAssertTrue(
            try pair.aliceStore.safetyNumber(conversationID: pair.aliceConversation, localAci: Self.aliceAci).isVerified
        )

        try pair.aliceStore.setVerified(false, conversationID: pair.aliceConversation)
        XCTAssertEqual(try pair.alice.store.contactTrust(forName: Self.bobAci), .trustedOnFirstUse)

        _ = try pair.alice.store.saveIdentity(
            IdentityKeyPair.generate().identityKey,
            for: pair.bob.address,
            context: context
        )
        try pair.aliceStore.acceptIdentityChange(conversationID: pair.aliceConversation)
        XCTAssertEqual(try pair.alice.store.contactTrust(forName: Self.bobAci), .trustedOnFirstUse)
    }
}
