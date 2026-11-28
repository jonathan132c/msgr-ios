import MsgrDesign
import SwiftUI

/// The conversation's chat background photo (MSGR-29.2-IOS), drawn behind the message list only — the header,
/// composer and pinned banner keep the screen background, and bubbles keep their own opaque surfaces, so text stays
/// legible over any photo. The stored bytes (metadata-stripped JPEG) are decoded with ImageIO through MsgrDesign's
/// `MsgrAvatarDecoder` (never UIKit, so the package still builds and tests on macOS; JPEG only, size-capped, cached by
/// bytes); bytes that do not decode draw nothing, leaving the default background. The photo fills the list's frame
/// (cropped, never stretched), is never hit-testable (presses reach the list) and reads as one "Chat background" image
/// element (`conversation-background-image`).
struct ConversationBackgroundView: View {
    let photo: Data

    var body: some View {
        if let image = MsgrAvatarDecoder.image(
            from: photo,
            maxPixelSize: ConversationStyle.chatBackgroundDecodePixels
        ) {
            Color.clear
                .overlay {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .accessibilityHidden(true)
                }
                .clipped()
                // The element is a clear layer exactly the list's size: on the cropped image itself its frame would be
                // the overflowing fill, reaching past the screen's edges.
                .overlay {
                    Color.clear
                        .accessibilityElement()
                        .accessibilityLabel(ConversationPresenter.chatBackgroundLabel)
                        .accessibilityAddTraits(.isImage)
                        .accessibilityIdentifier(ConversationStyle.chatBackgroundIdentifier)
                }
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// MSGR-29.2-IOS: the stored photo behind this view (the message list), or nothing for the default background.
    func chatBackgroundPhoto(_ photo: Data?) -> some View {
        background {
            if let photo {
                ConversationBackgroundView(photo: photo)
            }
        }
    }

    /// MSGR-29.2-IOS: a press held on this view's background — anywhere in the list a bubble does not cover — runs
    /// `action` (opens the change-chat-background flow). The layer sits BEHIND the rows, so a press on a bubble still
    /// reaches that bubble's own context menu and never this one; it adds no layout. nil adds no layer.
    func chatBackgroundPress(_ action: (() -> Void)?) -> some View {
        background {
            if let action {
                Color.clear
                    .contentShape(Rectangle())
                    .onLongPressGesture(minimumDuration: ConversationStyle.chatBackgroundPressDuration, perform: action)
                    .accessibilityHidden(true)
            }
        }
    }
}
