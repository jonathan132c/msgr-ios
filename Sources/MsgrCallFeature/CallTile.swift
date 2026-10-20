import MsgrDesign
import SwiftUI

/// One call tile (design/msgr/Call.dc.html): a rounded fill with the participant's initials, an optional live video
/// layer above them (MSGR-8.4-IOS — the injected renderer; the initials stay underneath until frames arrive), and the
/// caption chip in the bottom-leading corner. Every value comes from `CallStyle`.
struct CallTile: View {
    let fill: Color
    let initials: String
    let foreground: Color
    let caption: String
    var video: AnyView?
    var outlined = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CallStyle.tileCornerRadius, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            shape.fill(fill)
            Text(initials)
                .font(CallStyle.initialsFont)
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
            if let video {
                video
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(shape)
                    .accessibilityHidden(true)
            }
            Text(caption)
                .font(CallStyle.captionFont)
                .foregroundStyle(CallStyle.captionForeground)
                .lineLimit(1)
                .padding(.horizontal, CallStyle.captionPadding)
                .frame(height: CallStyle.captionHeight)
                .background(
                    CallStyle.captionFill,
                    in: RoundedRectangle(cornerRadius: CallStyle.captionCornerRadius, style: .continuous)
                )
                .padding(CallStyle.captionInset)
        }
        .overlay {
            if outlined {
                shape.strokeBorder(CallStyle.selfViewBorder, lineWidth: CallStyle.selfViewBorderWidth)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
