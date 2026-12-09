import MsgrAPI
import SwiftUI

extension ShellView {
    /// The first screen of a device with no registration (MSGR-32.2-IOS): on an iPad (`AccountMode.pad`) the link
    /// screen — registration and backup restore are unreachable by construction, `RegistrationRootView` is never built
    /// — and on every other device (the iPhone Duo included) registration exactly as before. Both hand their stored
    /// credential to the same `onRegistered`, the shell's ONE registration install (prekeys, delivery).
    @ViewBuilder
    func unregisteredEntry(
        mode: AccountMode = .current,
        onRegistered: @escaping (DeviceCredential) -> Void
    ) -> some View {
        switch UnregisteredEntry.destination(for: mode) {
        case .deviceLink:
            DeviceLinkRootView(onRegistered: onRegistered)
        case .registration:
            registrationOrPressFixture(onRegistered: onRegistered)
        }
    }
}

/// Which first screen an unregistered device gets, pure so the routing is tested without a view.
enum UnregisteredEntry: Equatable {
    case deviceLink
    case registration

    static func destination(for mode: AccountMode) -> UnregisteredEntry {
        switch mode {
        case .pad: .deviceLink
        case .phone: .registration
        }
    }
}
