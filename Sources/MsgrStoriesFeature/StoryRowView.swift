import MsgrDesign
import SwiftUI

/// One Stories row: a tap opens the full-screen story viewer at the row's first unviewed story (MSGR-23.12-IOS).
struct StoryRowView: View {
    let row: PresentedStoryRow
    var open: () -> Void = {}

    var body: some View {
        Button(action: open) {
            HStack(spacing: StoriesStyle.rowGap) {
                StoryAvatar(initials: row.initials, tintIndex: row.tintIndex, viewed: row.isViewed)
                    .accessibilityHidden(true)
                    // MSGR-33.7-IOS: drawn for an author who allows screenshots; the row's label reads it.
                    .msgrScreenshotWarning(
                        row.allowsScreenshots,
                        avatarSize: StoriesStyle.avatarSize,
                        identifierPrefix: "stories-row-\(row.id)"
                    )
                VStack(alignment: .leading, spacing: StoriesStyle.textGap) {
                    Text(row.name).font(StoriesStyle.nameFont).foregroundStyle(StoriesStyle.foreground)
                    Text(row.meta).font(StoriesStyle.captionFont).foregroundStyle(StoriesStyle.muted)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: StoriesStyle.rowHeight)
            .padding(.horizontal, StoriesStyle.screenPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(traceID: "stories-row-\(row.id)"))
        .opacity(row.isViewed ? StoriesStyle.viewedOpacity : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("stories-row-\(row.id)")
    }
}

struct StoryAvatar: View {
    let initials: String
    let tintIndex: Int
    var viewed = false
    var own = false

    var body: some View {
        let tint = StoriesStyle.tint(tintIndex)
        ZStack {
            RoundedRectangle(cornerRadius: StoriesStyle.ringRadius)
                .strokeBorder(
                    own || viewed ? StoriesStyle.lineStrong : StoriesStyle.accent,
                    style: StrokeStyle(lineWidth: ringWidth, dash: own ? [StoriesStyle.ownDash] : [])
                )
            RoundedRectangle(cornerRadius: StoriesStyle.avatarRadius)
                .fill(tint.background)
                .padding(StoriesStyle.avatarInset)
            Text(initials).font(StoriesStyle.initialsFont).foregroundStyle(tint.foreground)
        }
        .frame(width: StoriesStyle.avatarSize, height: StoriesStyle.avatarSize)
    }

    private var ringWidth: CGFloat {
        own ? StoriesStyle.ownRingWidth : (viewed ? StoriesStyle.viewedRingWidth : StoriesStyle.newRingWidth)
    }
}
