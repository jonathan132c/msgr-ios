import Foundation

/// `PUT /accounts/registration-lock` request (MSGR-1.4-SERVER): sets or replaces the account's registration-lock PIN.
/// The PIN travels only in this body; `description` is redacted so it can never be printed or end up in an error.
public struct RegistrationLockRequest: Codable, Equatable, Sendable {
    public let pin: String

    public init(pin: String) {
        self.pin = pin
    }
}

extension RegistrationLockRequest: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "RegistrationLockRequest(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}
