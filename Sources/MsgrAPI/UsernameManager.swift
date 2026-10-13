import CryptoKit
import Foundation
import MsgrCore

/// Reserving, confirming, deleting and looking up a username (MSGR-4.9-IOS over MSGR-2.1-SERVER's routes). The live one
/// is `UsernameManager`; feature modules depend on this protocol so tests (and the DEBUG UI-test launch) script it.
public protocol UsernameManaging: Sendable {
    /// `PUT /accounts/username/reserve {nickname}`: holds `nickname.NN` for this account for five minutes.
    func reserve(_ nickname: Nickname) async throws(UsernameFailure) -> UsernameReservation
    /// `PUT /accounts/username/confirm {reservationToken}`: makes the reservation the account's username. An expired
    /// reservation (410) is re-reserved and confirmed once; the username that finally stuck is returned.
    func confirm(_ reservation: UsernameReservation) async throws(UsernameFailure) -> Username
    /// `DELETE /accounts/username`.
    func delete() async throws(UsernameFailure)
    /// `GET /accounts/username/{sha256 hex}`: the aci the username points at, or nil when nobody has it (404).
    func lookup(_ username: Username) async throws(UsernameFailure) -> String?
}

/// A held, not yet confirmed username: the `nickname.NN` the server assigned and the token that confirms it. The token
/// is a short-lived capability, so `description` is redacted.
public struct UsernameReservation: Equatable, Hashable, Sendable {
    public let username: Username
    public let reservationToken: String

    public init(username: Username, reservationToken: String) {
        self.username = username
        self.reservationToken = reservationToken
    }
}

extension UsernameReservation: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "UsernameReservation(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}

/// Why a username action failed, by meaning rather than status code. Payload-free except `request`, which carries
/// the client's typed error (never the name: `MsgrAPIError` holds only statuses and server bodies).
public enum UsernameFailure: Error, Equatable, Sendable {
    /// 422 `INVALID_NICKNAME` / `NICKNAME_RESERVED`: that name can't be used.
    case nameNotAllowed
    /// 409 `DISCRIMINATORS_EXHAUSTED`: every two-digit number for that nickname is taken.
    case noFreeDiscriminator
    /// 410 `RESERVATION_EXPIRED` again after the one automatic re-reserve.
    case reservationExpired
    /// The reserve answer's username does not parse, or its nickname is not the one that was sent.
    case malformedResponse
    /// Anything else (offline, 401, 429, 5xx, a missing credential).
    case request(MsgrAPIError)
}

/// The live `UsernameManaging` over one authenticated `MsgrClient`.
///
/// Invariants:
/// - The nickname is validated (`Nickname`) before it gets here, so a refused name never reaches the network.
/// - A 410 on confirm re-reserves the SAME nickname exactly once and confirms the new token; a second 410 is
///   `.reservationExpired`. The discriminator may change on the retry, so the returned username is the one to show.
/// - A lookup sends only `lookupHash(username)`, the lowercase hex SHA-256 of the canonical name's UTF-8 bytes (the
///   server's `usernameHash`), so the typed name never appears in a URL. CryptoKit's SHA-256 here is a lookup digest,
///   not message cryptography (which stays LibSignalClient's alone).
/// - Nothing here logs (SwiftLint no_logging_in_api).
public struct UsernameManager: UsernameManaging {
    private let client: MsgrClient

    public init(client: MsgrClient) {
        self.client = client
    }

    public func reserve(_ nickname: Nickname) async throws(UsernameFailure) -> UsernameReservation {
        let response: UsernameReserveResponse
        do {
            response = try await client.reserveUsername(nickname: nickname.value)
        } catch {
            throw Self.failure(error)
        }
        guard let username = Username(response.username), username.nickname == nickname else {
            throw .malformedResponse
        }
        return UsernameReservation(username: username, reservationToken: response.reservationToken)
    }

    public func confirm(_ reservation: UsernameReservation) async throws(UsernameFailure) -> Username {
        do {
            try await client.confirmUsername(reservationToken: reservation.reservationToken)
            return reservation.username
        } catch where Self.isExpired(error) {
            // The five-minute reservation lapsed: reserve the same nickname again, once.
        } catch {
            throw Self.failure(error)
        }
        let fresh = try await reserve(reservation.username.nickname)
        do {
            try await client.confirmUsername(reservationToken: fresh.reservationToken)
            return fresh.username
        } catch where Self.isExpired(error) {
            throw .reservationExpired
        } catch {
            throw Self.failure(error)
        }
    }

    public func delete() async throws(UsernameFailure) {
        do {
            try await client.deleteUsername()
        } catch {
            throw Self.failure(error)
        }
    }

    public func lookup(_ username: Username) async throws(UsernameFailure) -> String? {
        do {
            return try await client.lookupUsername(hash: Self.lookupHash(username))
        } catch {
            throw Self.failure(error)
        }
    }

    /// The lowercase hex SHA-256 of `username.value`'s UTF-8 bytes: the `{usernameHash}` path segment.
    public static func lookupHash(_ username: Username) -> String {
        SHA256.hash(data: Data(username.value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 410 on confirm is an expired reservation. Its body is the server's error envelope, which never decodes as
    /// `StaleDevices`, but a 410 that somehow did means the same thing on this route.
    private static func isExpired(_ error: MsgrAPIError) -> Bool {
        switch error {
        case .http(status: 410, body: _), .staleDevices: true
        default: false
        }
    }

    private static func failure(_ error: MsgrAPIError) -> UsernameFailure {
        switch error {
        case .http(status: 422, body: _): .nameNotAllowed
        case .http(status: 409, body: _), .mismatchedDevices: .noFreeDiscriminator
        default: .request(error)
        }
    }
}
