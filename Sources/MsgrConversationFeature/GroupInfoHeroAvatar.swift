import MsgrDesign
import SwiftUI

/// Group info's 72 pt header tile (MSGR-6.16-IOS): the group photo when it decodes, else the initials on the group's
/// tint — the shared `MsgrAvatarView`, identifiers `group-hero-avatar-image` / `group-hero-avatar-initials`. Hidden
/// from VoiceOver like the initials tile it replaces (the name below it is the header element). Every value comes from
/// `GroupInfoStyle`.
struct GroupInfoHeroAvatar: View {
    let picture: Data?
    let initials: String
    let tintIndex: Int
    let name: String
    /// MSGR-32.5-IOS: the inspector's 80 pt / radius 26 tile draws through the same view; the compact screen's
    /// defaults are unchanged.
    var size = GroupInfoStyle.avatarSize
    var cornerRadius = GroupInfoStyle.avatarCornerRadius
    var initialsFont = GroupInfoStyle.avatarFont

    var tile: MsgrAvatarView<some View> {
        let tint = GroupInfoStyle.tint(index: tintIndex)
        return MsgrAvatarView(
            picture: picture,
            size: size,
            cornerRadius: cornerRadius,
            identifierPrefix: "group-hero",
            pictureLabel: GroupInfoPresenter.photoLabel(for: name),
            placeholderLabel: name,
            // A group avatar never carries the screenshot warning dot (MSGR-33.7-IOS).
            allowsScreenshots: false,
            accessibilityHidden: true
        ) {
            Text(initials)
                .font(initialsFont)
                .foregroundStyle(tint.foreground)
                .frame(width: size, height: size)
                .background(
                    tint.background,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
        }
    }

    var body: some View {
        tile
    }
}
