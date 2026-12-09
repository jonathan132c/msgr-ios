import Foundation
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrProtocol
import XCTest

/// A provisioning channel a test drives (MSGR-32.2-IOS): `complete` hands the waiting `envelope()` its result (or
/// queues it); `cancel` records the explicit stop and ends the wait like a closed socket.
final class FakeProvisioningChannel: ProvisioningChannel, @unchecked Sendable {
    typealias Outcome = Result<ProvisioningEnvelopeBody, ProvisioningSocketFailure>

    let address: String
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Outcome, Never>?
    private var queued: Outcome?
    private var cancels = 0

    init(address: String) {
        self.address = address
    }

    var cancelCount: Int {
        lock.withLock { cancels }
    }

    func envelope() async throws(ProvisioningSocketFailure) -> ProvisioningEnvelopeBody {
        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
            let ready: Outcome? = lock.withLock {
                guard let queued else {
                    waiting = continuation
                    return nil
                }
                self.queued = nil
                return queued
            }
            if let ready {
                continuation.resume(returning: ready)
            }
        }
        return try outcome.get()
    }

    func complete(_ outcome: Outcome) {
        let continuation: CheckedContinuation<Outcome, Never>? = lock.withLock {
            guard let waiting else {
                queued = outcome
                return nil
            }
            self.waiting = nil
            return waiting
        }
        continuation?.resume(returning: outcome)
    }

    func cancel() {
        lock.withLock { cancels += 1 }
        complete(.failure(.closed))
    }
}

/// Hands out one fresh channel per connect, at the next scripted address; `failure` makes connecting fail instead.
final class FakeProvisioningConnector: ProvisioningConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private let addresses: [String]
    private var opened: [FakeProvisioningChannel] = []
    var failure: ProvisioningSocketFailure?

    init(addresses: [String] = ["AAAAAAAAAAAAAAAAAAAAAA", "BBBBBBBBBBBBBBBBBBBBBB"]) {
        self.addresses = addresses
    }

    var channels: [FakeProvisioningChannel] {
        lock.withLock { opened }
    }

    func connect() async throws(ProvisioningSocketFailure) -> any ProvisioningChannel {
        if let failure {
            throw failure
        }
        return lock.withLock {
            let channel = FakeProvisioningChannel(address: addresses[opened.count % addresses.count])
            opened.append(channel)
            return channel
        }
    }
}

/// What the shell's install (`onLinked`) was handed, in order.
@MainActor
final class LinkedLog {
    var credentials: [DeviceCredential] = []
}

enum DeviceLinkTestSupport {
    static let aci = "5f2a9c3e-0b1d-4e6f-8a7b-9c0d1e2f3a4b"
    static let linkCode = String(repeating: "Lk_-", count: 10) + "abc"
    static let profileKey = Data(repeating: 0x5A, count: 32)

    /// The QR payload the model shows, or nil while it shows none.
    @MainActor
    static func code(_ model: DeviceLinkModel) -> LinkingQRPayload? {
        guard case let .showing(text) = model.state else { return nil }
        return try? LinkingQRPayload(text)
    }

    /// The phone's side: the production plaintext sealed by the production `ProvisioningEnvelope` for `publicKey`.
    static func sealed(
        for publicKey: Data,
        identity: IdentityKeyPair,
        aci: String = aci,
        profileKey: Data? = profileKey
    ) throws -> ProvisioningEnvelopeBody {
        let plaintext = ProvisioningEnvelope.Plaintext(
            aci: aci, identityKeyPair: identity.serialize(), linkCode: linkCode, profileKey: profileKey
        )
        return try ProvisioningEnvelope.seal(plaintext.encoded(), to: publicKey)
    }
}

@MainActor
extension XCTestCase {
    /// Waits (bounded, named) until `predicate` holds on observed state — never a fixed sleep.
    func awaitLinkState(
        _ description: String,
        timeout: TimeInterval = 30,
        _ predicate: @escaping @MainActor () -> Bool
    ) async {
        let signal = expectation(description: description)
        let observer = DeviceLinkObservation(predicate: predicate, signal: signal)
        observer.arm()
        await fulfillment(of: [signal], timeout: timeout)
        withExtendedLifetime(observer) {}
    }
}

@MainActor
private final class DeviceLinkObservation {
    let predicate: @MainActor () -> Bool
    let signal: XCTestExpectation
    private var done = false

    init(predicate: @escaping @MainActor () -> Bool, signal: XCTestExpectation) {
        self.predicate = predicate
        self.signal = signal
    }

    func arm() {
        guard !done else { return }
        let satisfied = withObservationTracking { predicate() } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
        if satisfied {
            done = true
            signal.fulfill()
        }
    }
}
