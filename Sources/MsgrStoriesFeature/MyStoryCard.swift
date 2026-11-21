import SwiftUI

/// The My story card: a tap opens the text-story composer (MSGR-23.14-IOS).
struct MyStoryCard: View {
    let initials: String
    var action: () -> Void = {}

    var body: some View {
        Button(action: action) {
            HStack(spacing: StoriesStyle.rowGap) {
                StoryAvatar(initials: initials, tintIndex: 0, own: true)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "plus")
                            .resizable().scaledToFit()
                            .frame(width: StoriesStyle.plusSize, height: StoriesStyle.plusSize)
                            .foregroundStyle(StoriesStyle.onAccent)
                            .frame(width: StoriesStyle.badgeSize, height: StoriesStyle.badgeSize)
                            .background(
                                StoriesStyle.accent, in: RoundedRectangle(cornerRadius: StoriesStyle.badgeRadius)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: StoriesStyle.badgeRadius)
                                    .strokeBorder(StoriesStyle.surface, lineWidth: StoriesStyle.badgeBorder)
                            }
                            .offset(x: StoriesStyle.badgeOffset, y: StoriesStyle.badgeOffset)
                    }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: StoriesStyle.textGap) {
                    Text("My story").font(StoriesStyle.nameFont).foregroundStyle(StoriesStyle.foreground)
                        .accessibilityIdentifier("stories-my-title")
                    Text("Tap to add · seen by people in your chats")
                        .font(StoriesStyle.captionFont).foregroundStyle(StoriesStyle.muted)
                        .accessibilityIdentifier("stories-my-subtitle")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, StoriesStyle.cardHorizontalPadding)
            .padding(.vertical, StoriesStyle.cardVerticalPadding)
            .background(StoriesStyle.surface, in: RoundedRectangle(cornerRadius: StoriesStyle.cardRadius))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stories-my-card")
        .accessibilityElement(children: .contain)
        .padding(.horizontal, StoriesStyle.cardInset)
        .padding(.top, StoriesStyle.cardTop)
        .padding(.bottom, StoriesStyle.cardBottom)
    }
}
