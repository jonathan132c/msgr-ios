import MsgrCore
import MsgrDesign
import SwiftUI

/// The Calls tab's call history (MSGR-8.8-IOS): the `Calls` title (`title-calls`) over the recorded calls, newest
/// first, each row named only by the conversation title. Every visual value goes through `CallHistoryStyle`. The list
/// names peers, so it is registered as a sensitive screen (`.chatList`, the same posture as the chat list it mirrors).
struct CallHistoryView: View {
    let model: CallHistoryModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MsgrScreenTitle(text: "Calls", identifier: "title-calls")
                .frame(minHeight: CallHistoryStyle.headerHeight, alignment: .leading)
                .padding(.horizontal, CallHistoryStyle.screenPadding)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CallHistoryStyle.screenBackground.ignoresSafeArea())
        .task { model?.start() }
        .msgrSensitiveScreen(.chatList)
    }

    @ViewBuilder private var content: some View {
        if let model, !model.rows.isEmpty {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.rows) { row in
                        CallHistoryRowView(row: row)
                    }
                }
            }
            .accessibilityIdentifier("calls-list")
        } else if model?.state == .loading {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: CallHistoryStyle.rowHeight)
                .accessibilityIdentifier("calls-loading")
            Spacer(minLength: 0)
        } else if let model, model.state == .failed {
            VStack(spacing: 0) {
                Text(CallHistoryPresenter.failedText)
                    .font(CallHistoryStyle.detailFont)
                    .foregroundStyle(CallHistoryStyle.errorText)
                    .accessibilityIdentifier("calls-load-failed")
                // The frame sits inside the label so the press fill covers the 44 pt target, not just the text.
                Button {
                    model.start()
                } label: {
                    Text(CallHistoryPresenter.retryText)
                        .frame(minWidth: CallHistoryStyle.minHitTarget, minHeight: CallHistoryStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .font(CallHistoryStyle.detailFont)
                .foregroundStyle(CallHistoryStyle.retry)
                .buttonStyle(MsgrPressStyle())
                .accessibilityIdentifier("calls-retry")
            }
            .frame(maxWidth: .infinity, minHeight: CallHistoryStyle.rowHeight)
            Spacer(minLength: 0)
        } else {
            Text(CallHistoryPresenter.emptyText)
                .font(CallHistoryStyle.detailFont)
                .foregroundStyle(CallHistoryStyle.emptyText)
                .frame(maxWidth: .infinity, minHeight: CallHistoryStyle.rowHeight)
                .accessibilityIdentifier("calls-empty")
            Spacer(minLength: 0)
        }
    }
}

/// One 68 pt call row: the peer's initials avatar, the name (warning color for a missed call) over the call's kind and
/// outcome with its direction glyph, and the trailing time. VoiceOver reads it as one element.
struct CallHistoryRowView: View {
    let row: CallHistoryRow

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: CallHistoryStyle.rowSpacing) {
            avatar
            VStack(alignment: .leading, spacing: CallHistoryStyle.rowTextSpacing) {
                Text(row.name)
                    .font(CallHistoryStyle.nameFont)
                    .foregroundStyle(row.isMissed ? CallHistoryStyle.missed : CallHistoryStyle.name)
                    .lineLimit(1)
                HStack(spacing: CallHistoryStyle.iconSpacing) {
                    Image(systemName: glyph)
                        .resizable()
                        .scaledToFit()
                        .frame(width: CallHistoryStyle.iconSize, height: CallHistoryStyle.iconSize)
                    Text(row.detail)
                        .font(CallHistoryStyle.detailFont)
                        .lineLimit(1)
                }
                .foregroundStyle(row.isMissed ? CallHistoryStyle.missed : CallHistoryStyle.detail)
            }
            Spacer(minLength: 0)
            Text(row.timeLabel)
                .font(CallHistoryStyle.captionFont)
                .foregroundStyle(CallHistoryStyle.time)
                .lineLimit(1)
        }
        .padding(.horizontal, CallHistoryStyle.screenPadding)
        .frame(minHeight: CallHistoryStyle.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityIdentifier("call-row-\(row.id)")
    }

    /// Video or handset, with the arrow of the call's direction.
    private var glyph: String {
        if row.isVideo {
            return "video"
        }
        return row.direction == .incoming ? "phone.arrow.down.left" : "phone.arrow.up.right"
    }

    private var avatar: some View {
        let tint = CallHistoryStyle.tint(row.tintIndex)
        return ZStack {
            RoundedRectangle(cornerRadius: CallHistoryStyle.avatarCornerRadius, style: .continuous)
                .fill(tint.background)
            Text(row.initials)
                .font(CallHistoryStyle.initialsFont)
                .lineLimit(1)
        }
        .foregroundStyle(tint.foreground)
        .frame(width: CallHistoryStyle.avatarSize, height: CallHistoryStyle.avatarSize)
        .accessibilityHidden(true)
        // MSGR-33.7-IOS: drawn for a peer who allows screenshots; the row's label reads it (the row ignores children).
        .msgrScreenshotWarning(
            row.allowsScreenshots,
            avatarSize: CallHistoryStyle.avatarSize,
            identifierPrefix: "call-row-\(row.id)"
        )
    }
}
