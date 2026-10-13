import MsgrCore
import MsgrDesign
import MsgrRegistration
import SwiftUI

/// The registration-lock screen, shown when the server answered 423: a `SecureField` for the PIN (6+ digits) and how
/// long the lock still holds. The PIN lives only in this view's `@State` and the one `register(pin:)` call — it is
/// cleared on submit and when the screen goes away, never stored, never logged.
struct PinEntryScreen: View {
    let machine: RegistrationMachine
    @State private var pin = ""

    var body: some View {
        RegistrationScreenLayout(
            title: "Enter PIN",
            identifier: "registration-pin",
            message: message,
            failure: machine.failure?.message
        ) {
            SecureField("PIN", text: $pin)
                .modifier(PinFieldTraits())
                .modifier(RegistrationFieldStyle())
                .accessibilityIdentifier("registration-pin-field")
        } actions: {
            VStack(spacing: 0) {
                PrimaryButton(title: "Continue", identifier: "registration-pin-continue", isEnabled: canSubmit) {
                    let submitted = RegistrationLockPin(pin)
                    pin = ""
                    guard let submitted else { return }
                    Task { await machine.register(pin: submitted) }
                }
                TextActionButton(title: "Use another number", identifier: "registration-start-over", isEnabled: true) {
                    machine.startOver()
                }
            }
        }
        .onDisappear { pin = "" }
    }

    private var canSubmit: Bool {
        if case .needsRegistrationLockPin = machine.state {
            return RegistrationLockPin(pin) != nil
        }
        return false
    }

    private var message: String {
        let base = "This number has a registration lock. Enter its PIN to continue."
        guard case let .needsRegistrationLockPin(timeRemaining) = machine.state else { return base }
        return base + " " + Self.lockExpiry(timeRemaining)
    }

    /// The lock-expiry sentence: whole minutes rounded up, singular for one minute, and "less than a minute" once
    /// the server's `timeRemaining` is zero or negative (never "about 0 minutes").
    static func lockExpiry(_ milliseconds: Int64) -> String {
        let count = minutes(milliseconds)
        if count <= 0 {
            return "The lock expires in less than a minute."
        }
        return "The lock expires in about \(count) \(count == 1 ? "minute" : "minutes")."
    }

    /// Whole minutes, rounded up, from the server's millisecond `timeRemaining`.
    static func minutes(_ milliseconds: Int64) -> Int64 {
        max(0, (milliseconds + 59999) / 60000)
    }
}

private struct PinFieldTraits: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
            content
                .textContentType(.password)
                .keyboardType(.numberPad)
        #else
            content
        #endif
    }
}
