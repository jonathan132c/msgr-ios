import MsgrAPI

/// Registration can finish after its scene backgrounds. Keep the credential until an active scene can resume
/// storage and construct its services; completion alone must never change the process's scene or lease state.
@MainActor
final class RegistrationInstallation {
    private var pending: DeviceCredential?

    func complete(_ credential: DeviceCredential) {
        pending = credential
    }

    func installIfActive(
        _ isActive: Bool,
        lifecycle: BackgroundDatabaseLifecycle,
        install: (DeviceCredential) -> Void
    ) {
        guard isActive, let credential = pending else { return }
        pending = nil
        lifecycle.active()
        install(credential)
    }
}
