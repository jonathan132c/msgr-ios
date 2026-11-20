import SwiftUI

extension ShellView {
    /// DEBUG UI-test launches only: whether the seeded view-once photo's file still exists (`UITestAttachmentProbe`),
    /// the last URL a tapped message link handed to the browser (`UITestOpenURLProbe`, MSGR-5.11-IOS) and the Stories
    /// table/ingress probes (`UITestStoriesProbeView`, MSGR-23.3-IOS).
    @ViewBuilder var uiTestProbe: some View {
        #if DEBUG
            if UITestLaunchMode.storiesRequested {
                UITestStoriesProbeView(storiesEnabled: uiTestStoriesEnabled)
            }
            if UITestInAppBanner.isRequested {
                UITestInAppBannerProbe()
            }
            if let file = UITestAttachmentProbe.seededViewOncePhoto {
                UITestAttachmentProbeView(file: file)
            }
            if UITestLaunchMode.chatsFixture() == .conversationLinks {
                UITestOpenURLProbeView()
            }
        #endif
    }

    /// DEBUG UI-test launches with the call fixture only (MSGR-8.6-IOS): the peer-connection count and the scripted
    /// remote hangup (`UITestCallProbeView`), at the leading edge so they cover no tab or header control.
    @ViewBuilder var uiTestCallProbe: some View {
        #if DEBUG
            if UITestCallFixture.isRequested {
                UITestCallProbeView()
            }
        #endif
    }
}
