import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrRegistration
import Observation

/// One open provisioning socket as the link screen drives it (MSGR-32.2-IOS): `ProvisioningSocket` in production, a
/// scripted channel in tests and in the DEBUG UI-test stub.
protocol ProvisioningChannel: Sendable {
    /// The server-given address the QR names.
    var address: String { get }
    /// Waits for the phone's envelope.
    func envelope() async throws(ProvisioningSocketFailure) -> ProvisioningEnvelopeBody
    /// The explicit stop (close code 1000).
    func cancel()
}

/// Opens a provisioning socket and reads its address.
protocol ProvisioningConnecting: Sendable {
    func connect() async throws(ProvisioningSocketFailure) -> any ProvisioningChannel
}

/// Spends the validated envelope's link code and stores the linked registration (`DeviceLinkExchange` in production).
protocol DeviceLinkExchanging: Sendable {
    func link(_ provisioning: ValidatedProvisioning) async throws(DeviceLinkExchangeFailure) -> DeviceCredential
}

extension ProvisioningSocket: ProvisioningChannel {}

/// Why linking stopped. Kept apart on purpose: a transport failure is not a refused envelope, and the 10-minute timer
/// is not the user's Show a new code (which is no failure at all).
enum DeviceLinkFailureReason: Equatable, Sendable {
    /// 409 `DEVICE_LIMIT`: "This account already has 5 linked devices".
    case deviceLimit
    /// The address's 10 minutes passed: the server's 4408 close or the local timer on the injected clock.
    case expired
    /// The socket could not open or dropped, or `PUT /devices/link` was not answered.
    case network
    /// The envelope arrived but was refused (bad key, undecryptable, off-contract, another account's answer, a spent
    /// code) — nothing was stored.
    case refused
    /// The Keychain refused the credential and restoring the profile key it replaced failed too (`.couldNotRollBack`):
    /// the phone's profile key may remain on this iPad and no credential was stored. Never shown as a clean refusal.
    case incomplete
}

/// The link screen's states (MSGR-32.2-IOS).
enum DeviceLinkState: Equatable {
    /// Opening the provisioning socket.
    case connecting
    /// The QR is up, waiting for the phone.
    case showing(qrText: String)
    /// The envelope arrived: opening it and spending the link code.
    case linking
    /// Linked and stored; the shell installs the registration and the initial sync follows: MSGR-32.13-IOS's
    /// `InitialSyncModel` requests the phone's state and shows "Syncing with your phone" until it is imported.
    case readyForInitialSync(DeviceCredential)
    case failed(DeviceLinkFailureReason)
}

/// The iPad's link-to-your-phone flow (MSGR-32.2-IOS): socket → QR → envelope → open + validate → `PUT /devices/link`
/// → stored → ready for initial sync.
///
/// Invariants:
/// - At most one socket and one provisioning session exist; Show a new code cancels the old socket (1000), discards
///   the old key pair and address and starts afresh — no failure state, and an envelope for the old address is refused.
/// - The 10-minute lifetime runs on the injected `sleep`; its expiry (or the server's 4408) is `.failed(.expired)`.
/// - Any failure cancels the socket and discards the session; nothing is stored on any failure (the exchange writes
///   only after the server's validated answer).
/// - Nothing here logs: no address, key, code or envelope byte leaves this type except to its seams.
@Observable
@MainActor
final class DeviceLinkModel {
    private(set) var state: DeviceLinkState = .connecting

    @ObservationIgnored private let connector: any ProvisioningConnecting
    @ObservationIgnored private let provisioner: NewDeviceProvisioner
    @ObservationIgnored private let exchange: any DeviceLinkExchanging
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let onLinked: @MainActor (DeviceCredential) -> Void
    @ObservationIgnored private let historyHandoff: (@MainActor (HistoryHandoff) -> Void)?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var channel: (any ProvisioningChannel)?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// MSGR-32.14-IOS: the link session's one-shot key and when its QR first showed, kept only while a
    /// `historyHandoff` sink exists and only until the exchange succeeded (then they travel in the hand-off).
    @ObservationIgnored private var historyKey: HistoryDecisionKey?
    @ObservationIgnored private var sessionStartedAt: Date?

    /// `sleep` paces the 10-minute session timer (tests inject a controllable one); `onLinked` hands the stored
    /// credential to the shell's ONE registration install. `historyHandoff` (MSGR-32.14-IOS): when set, the link
    /// session's key and socket are NOT dropped after the envelope — once the exchange succeeded they go to it, so the
    /// phone's later Transfer history / Start fresh decision can still be opened; nil keeps the pre-history behaviour
    /// (the socket closes as soon as the envelope is received).
    init(
        connector: any ProvisioningConnecting,
        provisioner: NewDeviceProvisioner,
        exchange: any DeviceLinkExchanging,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        historyHandoff: (@MainActor (HistoryHandoff) -> Void)? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        onLinked: @escaping @MainActor (DeviceCredential) -> Void
    ) {
        self.connector = connector
        self.provisioner = provisioner
        self.exchange = exchange
        self.sleep = sleep
        self.historyHandoff = historyHandoff
        self.now = now
        self.onLinked = onLinked
    }

    /// Whether Show a new code does anything (never while the envelope is being spent or once linked).
    var canShowNewCode: Bool {
        switch state {
        case .linking, .readyForInitialSync: false
        default: true
        }
    }

    /// Opens the first code (a no-op once started).
    func start() {
        guard running == nil, case .connecting = state else { return }
        begin()
    }

    /// Show a new code: the explicit stop of the current socket and session, then a fresh one.
    func showNewCode() {
        guard canShowNewCode else { return }
        stopCurrent()
        begin()
    }

    /// The screen went away: close the socket and discard the session.
    func stop() {
        guard canShowNewCode else { return }
        stopCurrent()
    }

    private func begin() {
        generation += 1
        let current = generation
        state = .connecting
        running = Task { [weak self] in await self?.run(current) }
    }

    private func stopCurrent() {
        generation += 1
        running?.cancel()
        running = nil
        timer?.cancel()
        timer = nil
        channel?.cancel()
        channel = nil
        historyKey?.discard()
        historyKey = nil
        sessionStartedAt = nil
        provisioner.discard()
    }

    private func run(_ current: Int) async {
        let opened: any ProvisioningChannel
        do throws(ProvisioningSocketFailure) {
            opened = try await connector.connect()
        } catch {
            fail(current, Self.reason(error))
            return
        }
        guard current == generation else {
            opened.cancel()
            return
        }
        channel = opened
        let code = provisioner.begin(address: opened.address)
        sessionStartedAt = now()
        state = .showing(qrText: code.qrText)
        armTimer(current)
        let body: ProvisioningEnvelopeBody
        do throws(ProvisioningSocketFailure) {
            body = try await opened.envelope()
        } catch {
            fail(current, Self.reason(error))
            return
        }
        guard current == generation else { return }
        timer?.cancel()
        timer = nil
        state = .linking
        await link(body, at: opened.address, current)
    }

    private func link(_ body: ProvisioningEnvelopeBody, at address: String, _ current: Int) async {
        let validated: ValidatedProvisioning
        do throws(NewDeviceRefusal) {
            if historyHandoff == nil {
                validated = try provisioner.receive(body, at: address)
            } else {
                let received = try provisioner.receiveRetainingHistoryKey(body, at: address)
                validated = received.0
                historyKey = received.1
            }
        } catch {
            fail(current, error == .expired ? .expired : .refused)
            return
        }
        if historyHandoff == nil {
            channel?.cancel()
            channel = nil
        }
        do throws(DeviceLinkExchangeFailure) {
            let credential = try await exchange.link(validated)
            let handoff = takeHandoff(validated, credential: credential, current: current)
            state = .readyForInitialSync(credential)
            if let handoff {
                historyHandoff?(handoff)
            }
            onLinked(credential)
        } catch {
            fail(current, Self.reason(error))
        }
    }

    /// The hand-off for a link that just succeeded: the still-open socket, the retained key and the binding the
    /// phone's decision must carry. Anything missing, or a session that moved on meanwhile, cancels the socket and
    /// discards the key instead — a half hand-off would leave a key nobody can use.
    private func takeHandoff(
        _ validated: ValidatedProvisioning,
        credential: DeviceCredential,
        current: Int
    ) -> HistoryHandoff? {
        defer {
            channel = nil
            historyKey = nil
            sessionStartedAt = nil
        }
        guard historyHandoff != nil, current == generation, let channel, let historyKey,
              let startedAt = sessionStartedAt
        else {
            channel?.cancel()
            historyKey?.discard()
            return nil
        }
        return HistoryHandoff(
            channel: channel,
            key: historyKey,
            binding: HistoryTransferEnvelope.Binding(
                aci: validated.aci, deviceId: credential.deviceId, linkCode: validated.linkCode
            ),
            linkStartedAt: Int64(startedAt.timeIntervalSince1970 * 1000)
        )
    }

    private func armTimer(_ current: Int) {
        let sleep = sleep
        timer = Task { [weak self] in
            do {
                try await sleep(.seconds(NewDeviceProvisioner.sessionLifetime))
            } catch {
                return
            }
            self?.fail(current, .expired)
        }
    }

    /// Ends the session `current` with `reason`; a later failure of the same session (the socket closing because of
    /// this very cleanup) is ignored, because the generation moves on.
    private func fail(_ current: Int, _ reason: DeviceLinkFailureReason) {
        guard current == generation else { return }
        stopCurrent()
        running = nil
        state = .failed(reason)
    }

    private static func reason(_ failure: ProvisioningSocketFailure) -> DeviceLinkFailureReason {
        switch failure {
        case .expired: .expired
        case .closed, .network: .network
        case .malformed: .refused
        }
    }

    private static func reason(_ failure: DeviceLinkExchangeFailure) -> DeviceLinkFailureReason {
        switch failure {
        case .deviceLimit: .deviceLimit
        case .network: .network
        case .codeRefused, .aciMismatch, .invalidResponse, .invalidIdentity, .couldNotSave: .refused
        case .couldNotRollBack: .incomplete
        }
    }
}
