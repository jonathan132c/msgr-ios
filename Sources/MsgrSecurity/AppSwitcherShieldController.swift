/// What the app-switcher shield is drawn on: the app shell's key window on iOS (`AppSwitcherShield`), a fake in tests.
@MainActor
public protocol ShieldHosting: AnyObject {
    /// Puts the opaque shield over everything.
    func showShield()
    /// Removes it.
    func hideShield()
}

/// The app-switcher shield (MSGR-4.8-IOS): the moment the scene resigns active an opaque `MsgrColor.background` +
/// wordmark overlay covers the key window, and it is removed when the scene becomes active again, so the multitasking
/// snapshot iOS takes in between never contains chat content.
///
/// Invariant: always on — independent of the App lock and Block screenshots preferences. Platform-free, so the add /
/// remove sequencing is pinned by `swift test`; the UIKit host is the app shell's.
@MainActor
public final class AppSwitcherShieldController {
    private let host: any ShieldHosting
    /// Whether the shield is currently up.
    public private(set) var isShielded = false

    public init(host: any ShieldHosting) {
        self.host = host
    }

    /// `sceneWillResignActive` (UIScene.willDeactivateNotification): shields.
    public func sceneWillResignActive() {
        guard !isShielded else { return }
        isShielded = true
        host.showShield()
    }

    /// `sceneDidBecomeActive` (UIScene.didActivateNotification): unshields.
    public func sceneDidBecomeActive() {
        guard isShielded else { return }
        isShielded = false
        host.hideShield()
    }
}
