import MsgrDesign
import MsgrRegistration
import SwiftUI

/// The app shell's root view and launch router: registration while the Keychain holds no complete registration, the
/// four-tab `MainTabView` otherwise.
///
/// Creating it runs the launch checks once (`AppEnvironment.launch`: a non-https `MSGR_BASE_URL` is a fatal error),
/// installs the tab bar style and reads `CredentialStore.launchState()` — which deletes a corrupt credential (one
/// without its identity key pair) so registration restarts. It switches to the tabs when registration completes.
public struct ShellView: View {
    @State private var route: LaunchState

    public init() {
        let environment = AppEnvironment.launch
        TabBarStyle.install()
        _route = State(initialValue: environment.credentialStore.launchState())
    }

    public var body: some View {
        Group {
            switch route {
            case .needsRegistration:
                RegistrationRootView { credential in
                    route = .registered(credential)
                }
            case .registered:
                MainTabView()
            }
        }
        .preferredColorScheme(.dark)
    }
}
