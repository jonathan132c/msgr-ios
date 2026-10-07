import MsgrAppShell
import SwiftUI

/// The app entry point. Thin by design: it shows `ShellView` and nothing else.
@main
struct MsgrApp: App {
    var body: some Scene {
        WindowGroup {
            ShellView()
        }
    }
}
