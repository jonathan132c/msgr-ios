import MsgrAPI
import SwiftUI

extension ShellView {
    /// DEBUG UI-test launches only: whether the seeded view-once photo's file still exists (`UITestAttachmentProbe`),
    /// the last URL a tapped message link handed to the browser (`UITestOpenURLProbe`, MSGR-5.11-IOS) and the Stories
    /// table/ingress probes (`UITestStoriesProbeView`, MSGR-23.3-IOS) and the resolved appearance
    /// (`UITestAppearanceProbeView`, MSGR-25.4-IOS).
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
            if UITestAppearanceProbeView.isRequested() {
                UITestAppearanceProbeView()
            }
            if UITestPressProbe.isRequested {
                UITestPressTraceView()
            }
            if UITestInitialSync.isHold { // MSGR-32.13-IOS: drawn above the overlay, delivers the withheld chunk.
                UITestInitialSyncReleaseButton()
            }
            if UITestHistoryImport.isRequested { // MSGR-32.14-IOS: the history import's state, for the UI tests.
                UITestHistoryImportProbeView()
            }
            if UITestAccountState.isRequested() { // MSGR-32.4-IOS: the account-state channel's state and edit button.
                UITestAccountStateProbeView()
            }
        #endif
    }

    @ViewBuilder
    func registrationOrPressFixture(onRegistered: @escaping (DeviceCredential) -> Void) -> some View {
        #if DEBUG
            if UITestPressProbe.showsPrimaryFixture {
                UITestPrimaryPressFixture()
            } else {
                RegistrationRootView(onRegistered: onRegistered)
            }
        #else
            RegistrationRootView(onRegistered: onRegistered)
        #endif
    }

    /// DEBUG UI-test launches with `-msgr-ui-test-audio-probe` only (MSGR-4.28-IOS): the live audio-session category
    /// (`UITestAudioSessionProbeView`), at the leading edge like the call probe, so the tab bar never covers it.
    @ViewBuilder var uiTestAudioProbe: some View {
        #if DEBUG && os(iOS)
            if UITestAudioSessionProbeView.isRequested {
                UITestAudioSessionProbeView()
            }
        #endif
    }

    /// DEBUG UI-test launches with the call fixture only (MSGR-8.6-IOS): the peer-connection count and the scripted
    /// remote hangup (`UITestCallProbeView`), at the leading edge so they cover no tab or header control. The
    /// leading overlay also carries `uiTestAudioProbe` (MSGR-4.28-IOS).
    @ViewBuilder var uiTestCallProbe: some View {
        #if DEBUG
            if UITestCallFixture.isRequested {
                UITestCallProbeView()
            }
        #endif
        uiTestAudioProbe
    }
}
