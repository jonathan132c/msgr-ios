#if canImport(UIKit)
    import UIKit
#endif

/// The account behaviour this device type gets (MSGR-32.2-IOS): an iPad is ALWAYS a linked device of the account on the
/// phone, so a fresh install shows the link screen and never registration (MSGR-4.2-IOS) or backup restore; anything
/// else — every iPhone, the iPhone Duo included — registers as before.
///
/// This file is the ONE place in app code the device idiom may be read (`scripts/ci/layout_idiom.py` allow-lists this
/// exact path, MSGR-32.1-IOS). It decides account behaviour only, never layout: layout follows the horizontal size
/// class everywhere. There is deliberately no launch argument that could fake `.pad` on an iPhone.
enum AccountMode: Equatable, Sendable {
    /// Registers its own account (and owns registration, recovery and backup restore).
    case phone
    /// A linked device of the phone's account: links by QR, never registers.
    case pad

    /// The rule, pure: only an iPad is `.pad`.
    static func resolve(isPad: Bool) -> AccountMode {
        isPad ? .pad : .phone
    }

    /// This device's mode. Where UIKit does not exist (the macOS host the SwiftPM modules also build for) it is
    /// `.phone`.
    @MainActor
    static var current: AccountMode {
        #if canImport(UIKit)
            resolve(isPad: UIDevice.current.userInterfaceIdiom == .pad)
        #else
            .phone
        #endif
    }
}
