import Foundation
import MsgrCore

/// The Privacy screen's failure copy (moved out of PrivacySettingsModel.swift to keep it within SwiftLint's file and
/// type-body lengths).
public extension PrivacySettingsModel {
    /// What a failed action says. Static per case: never interpolates a PIN.
    enum Failure: Equatable, Sendable {
        case couldNotLoad
        case couldNotSave
        case pinMismatch
        case pinTooShort
        case couldNotSetPin
        case couldNotClearPin
        case discoverabilityPending

        public var message: String {
            switch self {
            case .couldNotLoad: "Could not read your privacy settings."
            case .couldNotSave: "Could not save that setting. Try again."
            case .pinMismatch: "The PINs do not match."
            case .pinTooShort: "Use at least \(RegistrationLockPin.minLength) digits."
            case .couldNotSetPin: "Could not set the PIN. Check your connection and try again."
            case .couldNotClearPin: "Could not turn off the registration lock. Try again."
            case .discoverabilityPending:
                "Saved on this phone. msgr will tell the server when you are back online."
            }
        }
    }
}

extension PrivacySettingsModel.Failure {
    /// Failures the PIN sheet shows rather than the screen.
    var isPinFailure: Bool {
        switch self {
        case .pinMismatch, .pinTooShort, .couldNotSetPin: true
        case .couldNotLoad, .couldNotSave, .couldNotClearPin, .discoverabilityPending: false
        }
    }
}
