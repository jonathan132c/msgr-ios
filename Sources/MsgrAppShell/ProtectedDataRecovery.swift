import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// Unlock can make protected credentials available without a scene-phase transition.
struct ProtectedDataRecovery: ViewModifier {
    let onAvailable: @MainActor () -> Void

    func body(content: Content) -> some View {
        #if canImport(UIKit)
            content.onReceive(NotificationCenter.default.publisher(
                for: UIApplication.protectedDataDidBecomeAvailableNotification
            )) { _ in
                onAvailable()
            }
        #else
            content
        #endif
    }
}
