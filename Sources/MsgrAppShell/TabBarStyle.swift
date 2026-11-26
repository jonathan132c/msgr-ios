import MsgrDesign
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// Styles the system tab bar to the artboard's bottom bar: background fill, a hairline top border in
/// `surface2`, `muted` icons and Hanken labels, `accent` + semibold for the selected tab. Every value comes
/// from MsgrDesign; no color or size is spelled here. A no-op where UIKit is absent (macOS `swift build`).
///
/// MSGR-25.4-IOS: installed once, so every color is `MsgrColor.dynamicUIColor` — UIKit re-resolves it for the tab
/// bar's trait collection, and a live light / dark switch restyles the bar without re-installing it.
enum TabBarStyle {
    @MainActor
    static func install() {
        #if canImport(UIKit)
            let item = UITabBarItemAppearance()
            let muted = MsgrColor.dynamicUIColor(MsgrColor.muted)
            let accent = MsgrColor.dynamicUIColor(MsgrColor.accent)
            item.normal.iconColor = muted
            item.normal.titleTextAttributes = [
                .foregroundColor: muted,
                .font: MsgrFont.scaledUIFont(MsgrFont.bodyRegular, size: MsgrMetric.tabLabelSize),
            ]
            item.selected.iconColor = accent
            item.selected.titleTextAttributes = [
                .foregroundColor: accent,
                .font: MsgrFont.scaledUIFont(MsgrFont.bodySemiBold, size: MsgrMetric.tabLabelSize),
            ]

            let appearance = UITabBarAppearance()
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = MsgrColor.dynamicUIColor(MsgrColor.background)
            appearance.shadowColor = MsgrColor.dynamicUIColor(MsgrColor.surface2)
            appearance.stackedLayoutAppearance = item
            appearance.inlineLayoutAppearance = item
            appearance.compactInlineLayoutAppearance = item

            let tabBar = UITabBar.appearance()
            tabBar.standardAppearance = appearance
            tabBar.scrollEdgeAppearance = appearance
            tabBar.unselectedItemTintColor = muted
        #endif
    }
}
