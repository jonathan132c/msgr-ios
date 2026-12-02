import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// Stamps each `MsgrTab.accessibilityIdentifier` onto the system tab bar's items, in `MsgrTab.allCases` order.
///
/// SwiftUI does not reliably carry an `.accessibilityIdentifier` set inside `.tabItem { }` over to the
/// `UITabBar` button, so UI tests could not find `tab-chats` and the rest. The identifiers are therefore set on
/// the backing `UITabBarItem`s directly, which UIKit forwards to the bar's buttons. Every tab screen carries
/// this (as a zero-size background) so the bar is labelled whichever tab is loaded first.
/// A no-op where UIKit is absent (macOS `swift build`).
struct TabBarIdentifiers: View {
    var tabs: [MsgrTab] = MsgrTab.allCases
    var body: some View {
        #if canImport(UIKit)
            Bridge(identifiers: Self.identifiers(for: tabs))
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        #else
            EmptyView()
        #endif
    }

    /// The identifiers the bar's items get, by index.
    static var identifiers: [String] {
        MsgrTab.allCases.map(\.accessibilityIdentifier)
    }

    static func identifiers(for tabs: [MsgrTab]) -> [String] {
        tabs.map(\.accessibilityIdentifier)
    }
}

#if canImport(UIKit)
    extension TabBarIdentifiers {
        private struct Bridge: UIViewControllerRepresentable {
            let identifiers: [String]
            func makeUIViewController(context _: Context) -> StampingController {
                let controller = StampingController()
                controller.identifiers = identifiers
                return controller
            }

            func updateUIViewController(_ controller: StampingController, context _: Context) {
                controller.identifiers = identifiers
                controller.stamp()
            }
        }

        final class StampingController: UIViewController {
            var identifiers = TabBarIdentifiers.identifiers
            override func viewWillAppear(_ animated: Bool) {
                super.viewWillAppear(animated)
                stamp()
            }

            override func viewDidAppear(_ animated: Bool) {
                super.viewDidAppear(animated)
                stamp()
            }

            /// The bar being watched and the observations that re-stamp it (see `watch(_:)`).
            private weak var watchedBar: UITabBar?
            private var watchedItems: [UITabBarItem] = []
            private var observations: [NSKeyValueObservation] = []

            func stamp() {
                // Bound first: a member chain wrapped inside the condition formats differently per SwiftFormat version
                // (MSGR-17.1-IOS, scripts/ci/format-portability.py).
                let controller = tabBarController ?? Self.tabBarController(in: view.window?.rootViewController)
                guard let tabBar = controller?.tabBar, let items = tabBar.items,
                      items.count == identifiers.count else { return }
                // Only a differing identifier is written, so the observation below cannot loop on its own stamp.
                let pairs = zip(items, identifiers).filter { $0.accessibilityIdentifier != $1 }
                for (item, identifier) in pairs {
                    item.accessibilityIdentifier = identifier
                }
                TabBarPressObserver.install(on: tabBar)
                watch(tabBar)
            }

            /// SwiftUI re-applies the `.tabItem`s whenever the tab view re-renders (a notification route, a pushed
            /// chat), replacing the bar's items or resetting an item's identifier to its image name — without updating
            /// this representable. Watching the bar's items and each item's identifier re-stamps on exactly that
            /// signal.
            private func watch(_ tabBar: UITabBar) {
                let items = tabBar.items ?? []
                guard watchedBar !== tabBar || !watchedItems.elementsEqual(items, by: ===) else { return }
                watchedBar = tabBar
                watchedItems = items
                observations = [tabBar.observe(\.items) { [weak self] _, _ in self?.restampOnMain() }]
                observations += items.map { item in
                    item.observe(\.accessibilityIdentifier) { [weak self] _, _ in self?.restampOnMain() }
                }
            }

            /// KVO calls back synchronously inside UIKit's own update; stamping on the next main-actor turn lets that
            /// update finish first.
            private nonisolated func restampOnMain() {
                Task { @MainActor [weak self] in self?.stamp() }
            }

            private static func tabBarController(in root: UIViewController?) -> UITabBarController? {
                guard let root else { return nil }
                if let tabs = root as? UITabBarController {
                    return tabs
                }
                for child in root.children {
                    if let tabs = tabBarController(in: child) {
                        return tabs
                    }
                }
                return tabBarController(in: root.presentedViewController)
            }
        }
    }
#endif
