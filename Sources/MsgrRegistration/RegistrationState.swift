import Foundation
import MsgrAPI

/// Where a registration is. Screens render from it; only `RegistrationMachine` moves it.
///
/// Invariant: no case carries the phone number, the verification code or the PIN, so a state can be printed,
/// compared or shown in a debugger without leaking either.
public enum RegistrationState: Equatable, Sendable {
    /// The number screen; nothing has been sent.
    case enteringNumber
    /// `POST /registration/session` and the first `.../code` are in flight.
    case requestingCode
    /// A code was requested. `resendAvailableAt` is the earliest time the server allows another code (from its
    /// `nextCodeAt` or a 429 `retryAfter`); nil when the server named no wait.
    case awaitingCode(resendAvailableAt: Date?)
    /// `PUT /registration/session/{id}/verify` is in flight.
    case verifying
    /// The session is verified; `register()` may run.
    case verified
    /// `POST /registration` is in flight (and, on 200, the Keychain write).
    case registering
    /// The number carries a registration lock (423): `register(pin:)` must re-submit with the PIN.
    /// `timeRemaining` is as the server sent it (milliseconds).
    case needsRegistrationLockPin(timeRemaining: Int64)
    /// The account exists and its credential is in the Keychain. MSGR-4.4 hooks `generateInitialBatch()` here.
    case registered(DeviceCredential)
}

/// Why the last registration step did not advance, as a screen shows it.
///
/// Invariant: it never wraps `MsgrAPIError` — whose `.http` case carries a raw response body that could echo the
/// number — only a status code or a server-named delay, so no case can leak the number, code or PIN.
public enum RegistrationFailure: Error, Equatable, Sendable {
    /// The server said the code does not match.
    case incorrectCode
    /// The registration lock PIN was wrong (423 again after a PIN was sent).
    case incorrectPin
    /// The session expired or is unknown (404/410); registration restarts from the number.
    case sessionExpired
    /// 429: wait `retryAfter` seconds (nil when the server named no delay).
    case rateLimited(retryAfter: Int64?)
    /// No HTTP response (offline, TLS, timeout).
    case network
    /// Any other server answer.
    case server(status: Int)
    /// The secure random source or LibSignalClient failed to produce key material.
    case couldNotGenerateKeys
    /// The Keychain write after a 200 failed; nothing was kept, registration restarts from the number.
    case couldNotSaveCredential
}
