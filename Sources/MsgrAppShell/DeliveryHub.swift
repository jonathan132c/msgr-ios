#if canImport(UIKit)
    import UIKit
#endif

/// The process's one `DeliveryModel`, reachable from the app delegate as well as `ShellView`: a content-available push
/// can launch the app in the background before any scene exists, so the delegate builds it from the stored credential.
/// (Moved out of DeliveryModel.swift unchanged, to keep that file within SwiftLint's file_length.)
@MainActor
enum DeliveryHub {
    static var current: DeliveryModel?
    static let lifecycle = BackgroundDatabaseLifecycle(beginTask: { name, onExpiry in
        #if canImport(UIKit)
            BackgroundTask.begin(name: name, onExpiry: onExpiry)
        #else
            { () }
        #endif
    })

    /// A background-only launch defers scene services until .active. The push path owns its own protected lease.
    static func prepareScene() {
        #if canImport(UIKit)
            guard UIApplication.shared.applicationState != .background else { return }
        #endif
        lifecycle.active()
    }

    /// The current model, or one built from `CredentialStore.launchState()` when the device is registered; nil when it
    /// is not (or in a UI-test launch).
    static func resolve() -> DeliveryModel? {
        if let current {
            return current
        }
        let environment = AppEnvironment.launch
        guard case let .registered(credential) = environment.launchState() else { return nil }
        return environment.makeDelivery(credential: credential, preKeySetup: nil)
    }
}
