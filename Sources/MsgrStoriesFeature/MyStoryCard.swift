import MsgrDesign
import MsgrStorage
import SwiftUI

/// The My story card: a tap opens the text-story composer (MSGR-23.14-IOS).
///
/// MSGR-23.17-IOS: while an own story is active (`story`, the most recent unexpired one) the image is a circular
/// preview of it inside a circular accent ring, the plus badge is gone, and the image is its own ≥ 44 pt button that
/// plays your stories (`play`); the rest of the card still opens the composer to add another. With no active story
/// the card is exactly as before — avatar, dashed own ring, plus badge, the whole card opening the composer.
struct MyStoryCard: View {
    let initials: String
    var story: OwnStory?
    var action: () -> Void = {}
    var play: () -> Void = {}
    @State private var photo: StoryPhotoDecoder.Decoded?

    var body: some View {
        Button(action: action) {
            HStack(spacing: StoriesStyle.rowGap) {
                if story == nil {
                    inactiveImage
                } else {
                    // The image button is laid over this slot so its taps never reach the card's.
                    Color.clear.frame(width: StoriesStyle.avatarSize, height: StoriesStyle.avatarSize)
                        .accessibilityHidden(true)
                }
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
            .msgrPressFill(StoriesStyle.cardFill, in: RoundedRectangle(cornerRadius: StoriesStyle.cardRadius))
            .contentShape(RoundedRectangle(cornerRadius: StoriesStyle.cardRadius))
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier("stories-my-card")
        .accessibilityElement(children: .contain)
        .overlay(alignment: .leading) {
            if let story {
                activeImage(story).padding(.leading, StoriesStyle.cardHorizontalPadding)
            }
        }
        .padding(.horizontal, StoriesStyle.cardInset)
        .padding(.top, StoriesStyle.cardTop)
        .padding(.bottom, StoriesStyle.cardBottom)
        .task(id: story?.id) { await decodePhoto() }
    }

    /// No active story: the own avatar with its dashed ring and the plus badge at its bottom-left corner.
    private var inactiveImage: some View {
        ZStack(alignment: .bottomLeading) {
            StoryAvatar(initials: initials, tintIndex: 0, own: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Your story")
                .accessibilityValue("no active story")
                .accessibilityIdentifier("stories-my-image")
            Image(systemName: "plus")
                .resizable().scaledToFit()
                .frame(width: StoriesStyle.plusSize, height: StoriesStyle.plusSize)
                .foregroundStyle(StoriesStyle.onAccent)
                .frame(width: StoriesStyle.badgeSize, height: StoriesStyle.badgeSize)
                .background(
                    StoriesStyle.badgeFill, in: RoundedRectangle(cornerRadius: StoriesStyle.badgeRadius)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: StoriesStyle.badgeRadius)
                        .strokeBorder(StoriesStyle.surface, lineWidth: StoriesStyle.badgeBorder)
                }
                .offset(x: -StoriesStyle.badgeOffset, y: StoriesStyle.badgeOffset)
                .accessibilityLabel("Add a story")
                .accessibilityIdentifier("stories-my-plus")
        }
    }

    /// An active story: its preview inside the accent ring, a button that plays your stories.
    private func activeImage(_ story: OwnStory) -> some View {
        Button(action: play) {
            ZStack {
                preview(story)
                    .clipShape(Circle())
                    .padding(StoriesStyle.previewInset)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Self.previewLabel(story))
                    .accessibilityIdentifier("stories-my-preview")
                Circle()
                    .strokeBorder(StoriesStyle.activeRing, lineWidth: StoriesStyle.activeRingWidth)
                    .accessibilityElement()
                    .accessibilityLabel("Active story")
                    .accessibilityIdentifier("stories-my-ring")
            }
            .frame(width: StoriesStyle.avatarSize, height: StoriesStyle.avatarSize)
            .msgrPressFill(in: Circle())
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Play your story")
        .accessibilityValue("active story")
        .accessibilityIdentifier("stories-my-image")
    }

    private func preview(_ story: OwnStory) -> some View {
        ZStack {
            StoriesStyle.previewBackground(story.kind == .text ? story.background : nil)
            if story.kind == .text {
                Text(story.body ?? "")
                    .font(StoriesStyle.previewFont)
                    .foregroundStyle(StoriesStyle.previewText)
                    .multilineTextAlignment(.center)
                    .lineLimit(StoriesStyle.previewTextLines)
                    .minimumScaleFactor(StoriesStyle.previewMinimumScale)
                    .padding(StoriesStyle.previewTextPadding)
            } else if story.kind == .photo, let photo {
                Image(decorative: photo.image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: story.kind == .video ? "video.fill" : "photo")
                    .resizable().scaledToFit()
                    .frame(width: StoriesStyle.previewGlyphSize, height: StoriesStyle.previewGlyphSize)
                    .foregroundStyle(StoriesStyle.previewText)
            }
        }
    }

    /// The photo thumbnail recorded at post time, decoded off the main actor with the viewer's bounded decoder.
    private func decodePhoto() async {
        guard let story, story.kind == .photo, let data = story.preview else {
            photo = nil
            return
        }
        let decoded = await Task.detached { StoryPhotoDecoder.decode(data) }.value
        guard !Task.isCancelled else { return }
        photo = decoded
    }

    /// What the preview reads as: a text story's text, or Photo / Video (plus the caption).
    static func previewLabel(_ story: OwnStory) -> String {
        switch story.kind {
        case .text: story.body ?? ""
        case .photo: ["Photo", story.caption].compactMap(\.self).joined(separator: ", ")
        case .video: ["Video", story.caption].compactMap(\.self).joined(separator: ", ")
        }
    }
}
