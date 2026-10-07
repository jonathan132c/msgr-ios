import MsgrDesign
import SwiftUI

/// The app shell's root view. M0: the wordmark on the background color; navigation lands with the first screens.
public struct ShellView: View {
    public init() {}

    public var body: some View {
        ZStack {
            MsgrColor.background.ignoresSafeArea()
            Text("msgr")
                .font(.custom(MsgrFont.display, size: 34))
                .foregroundStyle(MsgrColor.text)
        }
    }
}
