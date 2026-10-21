import MsgrDesign
import SwiftUI

/// One call tile (design/msgr/Call.dc.html): a rounded fill with the participant's initials, an optional live video
/// layer above them (MSGR-8.4-IOS — the injected renderer; the initials stay underneath until frames arrive), and the
/// caption chip in the bottom-leading corner. Every value comes from `CallStyle`. The initials stay on one line and
/// shrink (down to `CallStyle.initialsMinScale`) rather than spill out of a fixed tile at large Dynamic Type sizes;
/// `captionLayout` lets the narrow self-view fit its caption whole (MSGR-11.42-IOS).
struct CallTile: View {
    let fill: Color
    let initials: String
    let foreground: Color
    let caption: String
    var video: AnyView?
    var outlined = false
    var captionLayout = CallStyle.tileCaption

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CallStyle.tileCornerRadius, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            shape.fill(fill)
            Text(initials)
                .font(CallStyle.initialsFont)
                .foregroundStyle(foreground)
                .lineLimit(1)
                .minimumScaleFactor(CallStyle.initialsMinScale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
            if let video {
                video
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(shape)
                    .accessibilityHidden(true)
            }
            Text(caption)
                .font(CallStyle.captionFont(captionLayout))
                .foregroundStyle(CallStyle.captionForeground)
                .lineLimit(1)
                .minimumScaleFactor(captionLayout.minScale)
                .allowsTightening(captionLayout.shrinks)
                .padding(.horizontal, captionLayout.padding)
                .frame(height: CallStyle.captionHeight)
                .background(
                    CallStyle.captionFill,
                    in: RoundedRectangle(cornerRadius: CallStyle.captionCornerRadius, style: .continuous)
                )
                .padding(captionLayout.inset)
        }
        .overlay {
            if outlined {
                shape.strokeBorder(CallStyle.selfViewBorder, lineWidth: CallStyle.selfViewBorderWidth)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
