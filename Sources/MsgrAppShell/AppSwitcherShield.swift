#if canImport(UIKit)
    import MsgrDesign
    import MsgrSecurity
    import SwiftUI
    import UIKit

    /// The app-switcher shield's UIKit host (MSGR-4.8-IOS): when the scene resigns active (`UIScene
    /// .willDeactivateNotification`, the SwiftUI-lifecycle form of `sceneWillResignActive`) an opaque
    /// `MsgrShieldView` (identifier `app-switcher-shield`) is added over the key window, and it is removed when the
    /// scene becomes active again (`didActivateNotification`), so the multitasking snapshot never contains chat
    /// content. Always on, independent of App lock. `install()` runs from `MsgrAppDelegate`'s
    /// `didFinishLaunchingWithOptions`, so App/MsgrApp.swift stays thin. The app-hosted `AppSwitcherShieldTests` pin
    /// that wiring (`isInstalled`) and the overlay entering and leaving a window; the sequencing itself is
    /// `AppSwitcherShieldController`, pinned by `swift test`.
    @MainActor
    public final class AppSwitcherShield: ShieldHosting {
        /// The installed shield (one per process).
        private static var installed: AppSwitcherShield?

        public static let accessibilityIdentifier = "app-switcher-shield"

        private let window: @MainActor (UIScene?) -> UIWindow?
        private var controller: AppSwitcherShieldController?
        private var overlay: UIHostingController<MsgrShieldView>?
        private var lastScene: UIScene?
        private var observers: [NSObjectProtocol] = []

        /// Whether the process's shield has been installed (the app delegate's launch wiring).
        public static var isInstalled: Bool {
            installed != nil
        }

        /// Installs the process's shield on `center`. Idempotent.
        public static func install(center: NotificationCenter = .default) {
            guard installed == nil else { return }
            installed = AppSwitcherShield(center: center, window: keyWindow(of:))
        }

        /// A shield observing `center`, drawing on the window `window` returns for the notifying scene.
        public init(center: NotificationCenter, window: @escaping @MainActor (UIScene?) -> UIWindow?) {
            self.window = window
            controller = AppSwitcherShieldController(host: self)
            observers = [
                center.addObserver(
                    forName: UIScene.willDeactivateNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] note in
                    let scene = note.object as? UIScene
                    MainActor.assumeIsolated {
                        self?.lastScene = scene
                        self?.controller?.sceneWillResignActive()
                    }
                },
                center.addObserver(
                    forName: UIScene.didActivateNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] note in
                    let scene = note.object as? UIScene
                    MainActor.assumeIsolated {
                        self?.lastScene = scene
                        self?.controller?.sceneDidBecomeActive()
                    }
                },
            ]
        }

        /// Whether the shield is over the window.
        public var isShowing: Bool {
            overlay != nil
        }

        public func showShield() {
            guard overlay == nil, let window = window(lastScene) else { return }
            let shield = UIHostingController(rootView: MsgrShieldView())
            shield.view.accessibilityIdentifier = Self.accessibilityIdentifier
            shield.view.frame = window.bounds
            shield.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.addSubview(shield.view)
            overlay = shield
        }

        public func hideShield() {
            overlay?.view.removeFromSuperview()
            overlay = nil
        }

        /// The key window of `scene` (a window scene), else of any connected window scene.
        private static func keyWindow(of scene: UIScene?) -> UIWindow? {
            if let windowScene = scene as? UIWindowScene {
                return windowScene.keyWindow ?? windowScene.windows.first
            }
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.lazy.compactMap(\.keyWindow).first ?? scenes.first?.windows.first
        }
    }
#endif
