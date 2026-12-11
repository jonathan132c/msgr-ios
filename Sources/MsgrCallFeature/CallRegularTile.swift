import MsgrDesign
import SwiftUI

/// The regular-width call's tile area (MSGR-32.9-IOS, design/msgr/iPadCall.dc.html): two equal tiles `tileGap` apart,
/// the other person's and this device's own. The group grid's six tiles are not drawn (one-to-one calls only).
struct CallRegularTiles: View {
    @Bindable var model: CallModel

    var body: some View {
        HStack(spacing: CallStyle.Regular.tileGap) {
            peerTile
            selfTile
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The remote renderer over the initials box while a video call plays; the initials box alone otherwise.
    private var peerTile: some View {
        let tint = CallStyle.peerTint(index: model.tintIndex)
        return CallRegularTile(
            fill: tint.background,
            initials: model.initials,
            foreground: tint.foreground,
            caption: model.peerName,
            video: model.isVideo ? model.videoSurface?.view(for: .remote) : nil
        )
        .accessibilityIdentifier("call-peer-tile")
        .callScreenProbe(id: "call-peer-tile", label: model.peerName)
    }

    /// The local renderer only while the camera is on; with it off the artboard's own "Y" initials box.
    private var selfTile: some View {
        CallRegularTile(
            fill: CallStyle.Regular.selfTileFill,
            initials: CallPresenter.selfInitials,
            foreground: CallStyle.Regular.selfTileForeground,
            caption: CallPresenter.you,
            showsMutedGlyph: model.isMuted,
            video: model.showsLocalVideo ? model.videoSurface?.view(for: .local) : nil
        )
        .accessibilityIdentifier("call-self-tile")
        .callScreenProbe(id: "call-self-tile", label: CallPresenter.you)
        .overlay {
            // Which of the two the tile shows, as a probe-only marker (never an accessibility element).
            if model.showsLocalVideo {
                Color.clear.callScreenProbe(id: "call-self-video", label: CallPresenter.cameraActiveValue)
            } else {
                Color.clear.callScreenProbe(id: "call-self-initials", label: CallPresenter.selfInitials)
            }
        }
    }
}

/// One regular-width tile: a rounded fill, the 96 pt initials box (under the live video while there is one) and the
/// 30 pt caption chip bottom-leading, with the muted microphone glyph while the participant is muted.
struct CallRegularTile: View {
    let fill: Color
    let initials: String
    let foreground: Color
    let caption: String
    var showsMutedGlyph = false
    var video: AnyView?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CallStyle.Regular.tileCornerRadius, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            shape.fill(fill)
            initialsBox
            if let video {
                video
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(shape)
                    .accessibilityHidden(true)
            }
            captionChip
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var initialsBox: some View {
        Text(initials)
            .font(CallStyle.Regular.initialsFont)
            .foregroundStyle(foreground)
            .lineLimit(1)
            .minimumScaleFactor(CallStyle.initialsMinScale)
            .frame(width: CallStyle.Regular.initialsBoxSize, height: CallStyle.Regular.initialsBoxSize)
            .background(
                CallStyle.Regular.initialsBoxFill,
                in: RoundedRectangle(cornerRadius: CallStyle.Regular.initialsBoxCornerRadius, style: .continuous)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
    }

    private var captionChip: some View {
        HStack(spacing: CallStyle.Regular.captionGap) {
            if showsMutedGlyph {
                Image(systemName: "mic.slash")
                    .resizable()
                    .scaledToFit()
                    .frame(width: CallStyle.Regular.captionIconSize, height: CallStyle.Regular.captionIconSize)
                    .accessibilityLabel(CallPresenter.mutedLabel)
            }
            Text(caption)
                .font(CallStyle.Regular.captionFont)
                .lineLimit(1)
        }
        .foregroundStyle(CallStyle.Regular.captionForeground)
        .padding(.horizontal, CallStyle.Regular.captionPadding)
        .frame(height: CallStyle.Regular.captionHeight)
        .background(
            CallStyle.Regular.captionFill,
            in: RoundedRectangle(cornerRadius: CallStyle.Regular.captionCornerRadius, style: .continuous)
        )
        .padding(CallStyle.Regular.captionInset)
    }
}
