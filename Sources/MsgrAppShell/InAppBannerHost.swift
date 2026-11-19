import Foundation
import SwiftUI

/// Hosts the one foreground message banner (MSGR-19.2-IOS) over the unlocked tabs — applied inside ShellView's
/// app-lock gate, so it never draws over AppLockView — and keeps its suppression context current: tabs shown or
/// gone, scene phase, authentication, a call (minimized included) and a Show message text change.
struct InAppBannerHost: ViewModifier {
    let delivery: DeliveryModel?
    let calls: CallPresentation?
    let requiresAuthentication: Bool?
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear { update(tabsVisible: true) }
            .onDisappear { update(tabsVisible: false) }
            .overlay(alignment: .top) {
                if let delivery {
                    GeometryReader { geometry in
                        InAppBannerView(model: delivery.inAppBanner)
                            .padding(.horizontal, InAppBannerStyle.Metric.sideInset)
                            .offset(y: InAppBannerStyle.Metric.top - geometry.frame(in: .global).minY)
                    }
                }
            }
            .onChange(of: requiresAuthentication) { _, _ in update() }
            .onChange(of: calls?.screen?.id) { _, _ in update() }
            .onChange(of: calls?.minimized) { _, _ in update() }
            .onReceive(NotificationCenter.default.publisher(for: PrivacyPreferencesCache.messagePreviewsChanged)) { _ in
                delivery?.inAppBanner.invalidateContent()
            }
    }

    private func update(tabsVisible: Bool? = nil) {
        guard let delivery else { return }
        delivery.calls = calls
        var context = delivery.bannerContext
        context.active = scenePhase == .active
        if let tabsVisible {
            context.tabsVisible = tabsVisible
        }
        delivery.inAppBanner.updateContext(context)
        #if DEBUG
            if UITestInAppBanner.isRequested {
                UITestInAppBanner.shared.contextChanged(
                    callShowing: context.callShowing, minimized: calls?.minimized ?? false
                )
            }
        #endif
    }
}
