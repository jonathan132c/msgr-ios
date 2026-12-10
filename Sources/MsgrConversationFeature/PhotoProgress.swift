import MsgrDesign
import SwiftUI

/// An in-place activity indicator for a photo whose bytes or preview are still being prepared.
struct PhotoProgress: View {
    static let badgeSize: CGFloat = 32
    let label: String
    let tint: Color

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .tint(tint)
            .accessibilityLabel(label)
    }
}

struct PhotoLoadingTile: View {
    let label: String
    let tint: Color

    var body: some View {
        PhotoProgress(label: label, tint: tint)
            .frame(
                width: ConversationStyle.attachmentImageMaxHeight / 2,
                height: ConversationStyle.attachmentImageMaxHeight / 2
            )
            .background(MsgrColor.surface2, in: RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius))
    }
}
