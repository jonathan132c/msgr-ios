import SwiftUI

/// A DEBUG UI-test launch runs without SwiftUI animations (`MsgrAppDelegate` turns the UIKit half off): XCTest waits
/// for every animation to settle before it acts, and no test asserts on motion. Inert in Release and in every launch
/// without the UI-test argument.
struct UITestAnimationsOff: ViewModifier {
    static let active: Bool = {
        #if DEBUG
            UITestLaunchMode.isActive()
        #else
            false
        #endif
    }()

    func body(content: Content) -> some View {
        content.transaction { transaction in
            if Self.active {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }
}
