import MsgrAppShell
import SwiftUI

/// The app entry point. Thin by design: it shows `ShellView` and adapts the shell's `MsgrAppDelegate` (the APNs
/// callbacks, MSGR-4.7-IOS) — every behaviour lives in MsgrAppShell.
@main
struct MsgrApp: App {
    @UIApplicationDelegateAdaptor(MsgrAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ShellView()
        }
    }
}
