import Foundation
import MsgrAPI
import MsgrCore
import Observation

/// Drives one registration: number → code → `POST /registration` → Keychain, with the registration-lock PIN detour.
///
/// Invariants:
/// - Each call acts only from the states its doc names; any other call is ignored (a double tap cannot fire twice).
/// - A verify answered after `startOver()` is dropped: the late result never moves the machine.
/// - The number, code and PIN are passed through to `MsgrClient` and never stored on the machine, never put in
///   `state` or `failure`, and never logged — this module has no logging call (a SwiftLint rule enforces it).
/// - Key material is generated once per attempt and reused on a PIN resubmit; it is dropped when the attempt ends.
/// - On a 200 the credential is stored through `CredentialStore` (all or none); a failed store discards the material
///   and returns to `.enteringNumber` with `.couldNotSaveCredential`, because the session is consumed.
/// - Resend honours the server: refused before `resendAvailableAt` (from `nextCodeAt` or a 429 `retryAfter`).
@MainActor @Observable
public final class RegistrationMachine {
    public private(set) var state: RegistrationState = .enteringNumber
    /// Why the last step did not advance; cleared when the next step starts.
    public private(set) var failure: RegistrationFailure?
    /// True while a resend is in flight (the state stays `.awaitingCode`).
    public private(set) var isResending = false

    private let client: MsgrClient
    private let credentialStore: CredentialStore
    private let deviceName: DeviceName
    private let now: @Sendable () -> Date
    private var sessionId: String?
    private var material: RegistrationMaterial?
    /// Bumped by every restart, so a response that outlived its attempt can tell.
    private var attempt = 0

    public init(
        client: MsgrClient,
        credentialStore: CredentialStore,
        deviceName: DeviceName,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.client = client
        self.credentialStore = credentialStore
        self.deviceName = deviceName
        self.now = now
    }

    /// From `.enteringNumber`: opens a session for `number` and requests an SMS code → `.awaitingCode`.
    public func enterNumber(_ number: E164) async {
        guard state == .enteringNumber else { return }
        failure = nil
        state = .requestingCode
        let session: RegistrationSession
        do {
            session = try await client.createRegistrationSession(number: number.value)
        } catch {
            failure = Self.failure(for: error)
            state = .enteringNumber
            return
        }
        sessionId = session.sessionId
        let nextCodeAt = Date(timeIntervalSince1970: TimeInterval(session.nextCodeAt) / 1000)
        await sendCode(serverEarliest: nextCodeAt)
    }

    /// From `.awaitingCode`, once `resendAvailableAt` has passed: requests another code. Returns false (and sends
    /// nothing) when refused.
    @discardableResult
    public func resendCode() async -> Bool {
        guard case let .awaitingCode(availableAt) = state, !isResending else { return false }
        if let availableAt, now() < availableAt {
            return false
        }
        failure = nil
        isResending = true
        defer { isResending = false }
        await sendCode(serverEarliest: nil)
        return true
    }

    /// From `.awaitingCode`: verifies `code` → `.verified`; a wrong code stays in `.awaitingCode` with
    /// `.incorrectCode`; an expired session returns to `.enteringNumber`.
    public func enterCode(_ code: VerificationCode) async {
        guard case let .awaitingCode(availableAt) = state, let sessionId else { return }
        failure = nil
        state = .verifying
        let started = attempt
        do {
            let response = try await client.verifyCode(sessionId: sessionId, code: code.value)
            guard attempt == started, state == .verifying else { return }
            if response.verified {
                state = .verified
            } else {
                failure = .incorrectCode
                state = .awaitingCode(resendAvailableAt: availableAt)
            }
        } catch {
            guard attempt == started, state == .verifying else { return }
            let mapped = Self.failure(for: error)
            if mapped == .sessionExpired {
                restart(with: mapped)
            } else {
                failure = mapped
                state = .awaitingCode(resendAvailableAt: availableAt)
            }
        }
    }

    /// From `.verified` (no PIN) or `.needsRegistrationLockPin` (with `pin`): `POST /registration`, then the Keychain.
    /// A 423 moves to `.needsRegistrationLockPin`; a 200 stores the credential and moves to `.registered`.
    public func register(pin: RegistrationLockPin? = nil) async {
        let resumeState = state
        switch state {
        case .verified: break
        case .needsRegistrationLockPin: guard pin != nil else { return }
        default: return
        }
        guard let sessionId else { return }
        failure = nil
        state = .registering
        let material: RegistrationMaterial
        do {
            material = try currentMaterial()
        } catch {
            failure = error
            state = resumeState
            return
        }
        guard let response = await submit(material, sessionId: sessionId, pin: pin, resumeState: resumeState) else {
            return
        }
        let credential = DeviceCredential(aci: response.aci, deviceId: response.deviceId, password: material.password)
        do {
            try credentialStore.save(
                credential: credential,
                identityKeyPair: material.identityKeyPair,
                registrationId: material.registrationId
            )
        } catch {
            restart(with: .couldNotSaveCredential)
            return
        }
        self.material = nil
        self.sessionId = nil
        state = .registered(credential)
    }

    /// Back to the number screen, dropping the session and any key material.
    public func startOver() {
        restart(with: nil)
    }

    // MARK: - Private

    /// This attempt's material: generated on the first `register`, reused on a PIN resubmit.
    private func currentMaterial() throws(RegistrationFailure) -> RegistrationMaterial {
        if let material {
            return material
        }
        let fresh = try RegistrationMaterial.generate(deviceName: deviceName.value)
        material = fresh
        return fresh
    }

    /// `POST /registration`; nil when the call did not return 200 (the state and failure are already set).
    private func submit(
        _ material: RegistrationMaterial,
        sessionId: String,
        pin: RegistrationLockPin?,
        resumeState: RegistrationState
    ) async -> RegistrationResponse? {
        let request = RegistrationRequest(
            sessionId: sessionId,
            identityKey: material.identityKey,
            registrationId: material.registrationId,
            device: RegistrationRequest.Device(name: material.encryptedDeviceName, password: material.password),
            registrationLock: pin.map { RegistrationRequest.RegistrationLock(pin: $0.value) }
        )
        do {
            return try await client.register(request)
        } catch let .locked(timeRemaining) {
            failure = pin == nil ? nil : .incorrectPin
            state = .needsRegistrationLockPin(timeRemaining: timeRemaining)
        } catch {
            let mapped = Self.failure(for: error)
            if mapped == .sessionExpired {
                restart(with: mapped)
            } else {
                failure = mapped
                state = resumeState
            }
        }
        return nil
    }

    private func sendCode(serverEarliest: Date?) async {
        guard let sessionId else { return }
        let current = now()
        let notBefore = serverEarliest.flatMap { $0 > current ? $0 : nil }
        do {
            try await client.requestVerificationCode(sessionId: sessionId, transport: "sms")
            state = .awaitingCode(resendAvailableAt: notBefore)
        } catch let .rateLimited(retryAfter) {
            failure = .rateLimited(retryAfter: retryAfter)
            let retryAt = retryAfter.map { current.addingTimeInterval(TimeInterval($0)) }
            state = .awaitingCode(resendAvailableAt: [notBefore, retryAt].compactMap(\.self).max())
        } catch {
            let mapped = Self.failure(for: error)
            if mapped == .sessionExpired || state == .requestingCode {
                restart(with: mapped)
            } else {
                failure = mapped
            }
        }
    }

    private func restart(with failure: RegistrationFailure?) {
        attempt += 1
        sessionId = nil
        material = nil
        self.failure = failure
        state = .enteringNumber
    }

    /// Maps a client error to what a screen may show — status codes and delays only, never a body.
    static func failure(for error: MsgrAPIError) -> RegistrationFailure {
        switch error {
        case .transport: .network
        case let .rateLimited(retryAfter): .rateLimited(retryAfter: retryAfter)
        case .http(status: 404, body: _), .http(status: 410, body: _), .staleDevices: .sessionExpired
        case let .http(status, _): .server(status: status)
        case .unauthorized: .server(status: 401)
        case .locked: .server(status: 423)
        case .mismatchedDevices: .server(status: 409)
        case .missingCredential, .invalidAttachmentID, .insecureObjectURL: .server(status: 0)
        case let .undecodableResponse(status): .server(status: status)
        }
    }
}
