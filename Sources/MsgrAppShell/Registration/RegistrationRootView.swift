import MsgrAPI
import MsgrDesign
import MsgrRegistration
import SwiftUI

/// Registration, shown by `ShellView` instead of the tabs while no device credential exists: number → code →
/// (registration-lock PIN) → registered → Restore from backup (MSGR-9.6-IOS). It owns one `RegistrationMachine`,
/// starts `register()` once when the code is verified, then offers the restore step; only when that step finishes
/// (restored, or skipped) does it report the stored credential through `onRegistered`, so the shell installs its
/// services — and the prekey setup makes the protocol material new — after any restored history is in the store.
struct RegistrationRootView: View {
    let onRegistered: (DeviceCredential) -> Void
    @State private var machine = AppEnvironment.launch.makeRegistrationMachine()
    @State private var restore: RegistrationRestoreModel?

    init(onRegistered: @escaping (DeviceCredential) -> Void) {
        self.onRegistered = onRegistered
        #if DEBUG
            // A restore UI-test launch opens on the restore step for its fixture account (no server, no store).
            if AppEnvironment.uiTestRestoreMode() != nil {
                _restore = State(initialValue: AppEnvironment.launch.makeRegistrationRestore(
                    credential: AppEnvironment.uiTestRestoreCredential, onFinished: { onRegistered($0) }
                ))
            }
        #endif
    }

    var body: some View {
        content
            .onChange(of: machine.state) { previous, state in
                switch state {
                case .verified where previous == .verifying:
                    // Only on the verify edge: a failed attempt also returns to `.verified`, and retrying that is the
                    // user's call ("Try again"), never an automatic loop.
                    Task { await machine.register() }
                case let .registered(credential) where restore == nil:
                    let onRegistered = onRegistered
                    restore = AppEnvironment.launch.makeRegistrationRestore(credential: credential) {
                        onRegistered($0)
                    }
                default:
                    break
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let restore {
            RegistrationRestoreScreen(model: restore)
        } else {
            machineContent
        }
    }

    @ViewBuilder
    private var machineContent: some View {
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
