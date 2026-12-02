import MsgrDesign
import SwiftUI

/// The launch-unavailable screen's Try again: `MsgrPressStyle` neither tints nor dims, so the label takes the accent
/// itself, as the system button drew it; the 44 pt frame is inside the label so the press fill covers the target.
struct LaunchRetryButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Try again").frame(minHeight: MsgrMetric.minHitTarget)
        }
        .buttonStyle(MsgrPressStyle())
        .foregroundStyle(MsgrColor.accent)
    }
}
