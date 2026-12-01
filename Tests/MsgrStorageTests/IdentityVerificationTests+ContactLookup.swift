import LibSignalClient
@testable import MsgrStorage
import XCTest

// MARK: - MSGR-30.4-IOS — contact verification independent of conversations

extension IdentityVerificationTests {
    func testVerifiedContactLookupIncludesPeerWithoutCreatingAConversation() async throws {
        let store = try requireStore()
        let database = try database()
        try seedVerifiedContact(Self.peer, in: store)
        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM conversations", []), 0)

        let initial = expectation(description: "initial verified set with no conversations")
        let consumer = observeVerifiedContacts(store, expecting: [(initial, [Self.peer])])
        defer { consumer.cancel() }
        await fulfillment(of: [initial], timeout: 2)

        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM conversations", []), 0)
    }

    func testVerifiedContactLookupOmitsKeylessAndMixedTrustContacts() async throws {
        let store = try requireStore()
        let keyless = "00000000-0000-4000-8000-000000000001"
        let mixed = "00000000-0000-4000-8000-000000000002"
        try DiscoveredContactStore(database: database()).replaceMatches([
            DiscoveredMatch(numberHash: "keyless=", aci: keyless),
            DiscoveredMatch(numberHash: "mixed=", aci: mixed),
            DiscoveredMatch(numberHash: "verified=", aci: Self.peer),
        ], now: 1)
        let displayedDevice = try ProtocolAddress(name: mixed, deviceId: 1)
        let otherDevice = try ProtocolAddress(name: mixed, deviceId: 2)
        _ = try store.saveIdentity(newKey(), for: displayedDevice, context: context)
        _ = try store.saveIdentity(newKey(), for: otherDevice, context: context)
        try store.setVerified(true, forName: mixed)
        try seedVerifiedContact(Self.peer, in: store)
        XCTAssertNil(try store.contactTrust(forName: keyless))
        XCTAssertEqual(try store.identityTrust(for: displayedDevice), .verified)
        XCTAssertEqual(try store.identityTrust(for: otherDevice), .trustedOnFirstUse)

        let initial = expectation(description: "initial verified set with only the fully verified contact")
        let consumer = observeVerifiedContacts(store, expecting: [(initial, [Self.peer])])
        defer { consumer.cancel() }
        await fulfillment(of: [initial], timeout: 2)
    }

    func testVerifiedContactLookupUpdatesOneObserverOnClearAndKeyReplacement() async throws {
        let store = try requireStore()
        let control = "00000000-0000-4000-8000-000000000003"
        try seedVerifiedContact(Self.peer, in: store)
        try seedVerifiedContact(control, in: store)

        let initial = expectation(description: "initial verified set with both contacts")
        let cleared = expectation(description: "verified set after clearing verification")
        let reverified = expectation(description: "verified set after re-verification")
        let replaced = expectation(description: "verified set after replacing one verified device key")
        let consumer = observeVerifiedContacts(store, expecting: [
            (initial, [Self.peer, control]),
            (cleared, [control]),
            (reverified, [Self.peer, control]),
            (replaced, [control]),
        ])
        defer { consumer.cancel() }
        await fulfillment(of: [initial], timeout: 2)

        try store.setVerified(false, forName: Self.peer)
        await fulfillment(of: [cleared], timeout: 2)

        try store.setVerified(true, forName: Self.peer)
        await fulfillment(of: [reverified], timeout: 2)

        let device = try address(2)
        XCTAssertEqual(try store.saveIdentity(newKey(), for: device, context: context), .replacedExisting)
        XCTAssertEqual(try store.identityTrust(for: device), .changedUnverified)
        await fulfillment(of: [replaced], timeout: 2)
    }

    private func seedVerifiedContact(_ aci: String, in store: MsgrSignalProtocolStore) throws {
        let key = newKey()
        for deviceID: UInt32 in [1, 2] {
            let device = try ProtocolAddress(name: aci, deviceId: deviceID)
            _ = try store.saveIdentity(key, for: device, context: context)
        }
        try store.setVerified(true, forName: aci)
    }

    func testScopedLookupOnlyEmitsVerifiedCandidates() async throws {
        let store = try requireStore()
        let other = "00000000-0000-4000-8000-000000000003"
        try seedVerifiedContact(Self.peer, in: store)
        try seedVerifiedContact(other, in: store)

        let initial = expectation(description: "only the requested peer is included")
        let changed = expectation(description: "one unverified device removes the candidate")
        let observation = observeVerifiedContacts(store, candidates: [Self.peer.uppercased()], expecting: [
            (initial, [Self.peer]),
            (changed, []),
        ])
        defer { observation.cancel() }
        await fulfillment(of: [initial], timeout: 2)
        _ = try store.saveIdentity(newKey(), for: address(2), context: context)
        await fulfillment(of: [changed], timeout: 2)
    }

    private func observeVerifiedContacts(
        _ store: MsgrSignalProtocolStore,
        candidates: Set<String>? = nil,
        expecting emissions: [(signal: XCTestExpectation, addresses: Set<String>)]
    ) -> Task<Void, Never> {
        let stream = candidates.map { store.verifiedContactACIs(in: $0) } ?? store.verifiedContactACIs()
        return Task {
            var iterator = stream.makeAsyncIterator()
            do {
                for (signal, addresses) in emissions {
                    let actual = try await iterator.next()
                    XCTAssertEqual(actual, addresses, signal.description)
                    signal.fulfill()
                }
            } catch {
                XCTFail("Verified contact observation failed: \(error)")
            }
        }
    }
}
