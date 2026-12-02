import SwiftUI

extension View {
    /// Installs the passive window observer that paints native menu and dialog actions with the shared press style.
    /// It takes no space and no touches; outside UIKit it changes nothing.
    func menuPressInstallation() -> some View {
        background {
            #if canImport(UIKit)
                MenuPressInstallation().frame(width: 0, height: 0).allowsHitTesting(false)
            #endif
        }
    }
}
