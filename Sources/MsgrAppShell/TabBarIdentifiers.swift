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
    var body: some View {
        #if canImport(UIKit)
            Bridge()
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
}

#if canImport(UIKit)
    extension TabBarIdentifiers {
        private struct Bridge: UIViewControllerRepresentable {
            func makeUIViewController(context _: Context) -> StampingController {
                StampingController()
            }

            func updateUIViewController(_ controller: StampingController, context _: Context) {
                controller.stamp()
            }
        }

        final class StampingController: UIViewController {
            override func viewWillAppear(_ animated: Bool) {
                super.viewWillAppear(animated)
                stamp()
            }

            override func viewDidAppear(_ animated: Bool) {
                super.viewDidAppear(animated)
                stamp()
            }

            func stamp() {
                guard let items = (tabBarController ?? Self.tabBarController(in: view.window?.rootViewController))?
                    .tabBar.items else { return }
                for (item, identifier) in zip(items, TabBarIdentifiers.identifiers) {
                    item.accessibilityIdentifier = identifier
                }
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
