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

    var tile: MsgrAvatarView<some View> {
        let tint = GroupInfoStyle.tint(index: tintIndex)
        return MsgrAvatarView(
            picture: picture,
            size: GroupInfoStyle.avatarSize,
            cornerRadius: GroupInfoStyle.avatarCornerRadius,
            identifierPrefix: "group-hero",
            pictureLabel: GroupInfoPresenter.photoLabel(for: name),
            placeholderLabel: name,
            accessibilityHidden: true
        ) {
            Text(initials)
                .font(GroupInfoStyle.avatarFont)
                .foregroundStyle(tint.foreground)
                .frame(width: GroupInfoStyle.avatarSize, height: GroupInfoStyle.avatarSize)
                .background(
                    tint.background,
                    in: RoundedRectangle(cornerRadius: GroupInfoStyle.avatarCornerRadius, style: .continuous)
                )
        }
    }

    var body: some View {
        tile
    }
}
