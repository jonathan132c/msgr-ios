import MsgrAPI
import MsgrDesign
import MsgrRegistration
import SwiftUI

/// Registration, shown by `ShellView` instead of the tabs while no device credential exists: number → code →
/// (registration-lock PIN) → registered. It owns one `RegistrationMachine`, starts `register()` once when the code is
/// verified, and reports the stored credential through `onRegistered`.
struct RegistrationRootView: View {
    let onRegistered: (DeviceCredential) -> Void
    @State private var machine = AppEnvironment.launch.makeRegistrationMachine()

    var body: some View {
        content
            .onChange(of: machine.state) { previous, state in
                switch state {
                case .verified where previous == .verifying:
                    // Only on the verify edge: a failed attempt also returns to `.verified`, and retrying that is the
                    // user's call ("Try again"), never an automatic loop.
                    Task { await machine.register() }
                case let .registered(credential):
                    onRegistered(credential)
                default:
                    break
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch machine.state {
        case .enteringNumber, .requestingCode:
            NumberEntryScreen(machine: machine)
        case .awaitingCode, .verifying:
            CodeEntryScreen(machine: machine)
        case .needsRegistrationLockPin:
            PinEntryScreen(machine: machine)
        case .verified, .registering, .registered:
            RegisteringScreen(machine: machine)
        }
    }
}

/// Shown while `POST /registration` and the Keychain write run, and when a register attempt failed in a way a
/// retry can fix.
struct RegisteringScreen: View {
    let machine: RegistrationMachine

    var body: some View {
        RegistrationScreenLayout(
            title: "Setting up",
            identifier: "registration-registering",
            message: "Creating this device's keys and your account.",
            failure: machine.failure?.message
        ) {
            if machine.state == .registering {
                ProgressView()
                    .tint(MsgrColor.accent)
            }
        } actions: {
            PrimaryButton(
                title: "Try again",
                identifier: "registration-retry",
                isEnabled: machine.state == .verified && machine.failure != nil
            ) {
                Task { await machine.register() }
            }
        }
    }
}
