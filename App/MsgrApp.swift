import MsgrAppShell
import MsgrCallFeature
import MsgrCalls
import SwiftUI

/// The app entry point. Thin by design: it shows `ShellView` — handing it the iOS-only WebRTC media stack
/// (MsgrCalls, MSGR-8.3-IOS) and that stack's video renderers (MSGR-8.4-IOS), which SwiftPM cannot link — and adapts
/// the shell's `MsgrAppDelegate` (the APNs callbacks, MSGR-4.7-IOS). Every behaviour lives in MsgrAppShell.
@main
struct MsgrApp: App {
    @UIApplicationDelegateAdaptor(MsgrAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ShellView(
                callMedia: WebRTCPeerConnections.shared,
                callVideo: CallVideoSurface { feed in AnyView(WebRTCVideoView(local: feed == .local)) }
            )
        }
    }
}
