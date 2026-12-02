import MsgrDesign
import SwiftUI

/// The conversation's background photo (MSGR-29.2-IOS), cropped to fill the message list without taking touches.
/// ImageIO decodes the stored JPEG off the main actor. The view holds one decoded image and leaves malformed photos
/// at the default background. The photo is decorative.
struct ConversationBackgroundView: View {
    let photo: Data
    @State private var image: CGImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .accessibilityHidden(true)
                }
            }
            .clipped()
        #if DEBUG
            // Test marker follows the viewport's frame, which the photo may overflow.
            .overlay {
                if image != nil, ChatBackgroundUITestPick.exposesMarker || ChatBackgroundUITestPick.photo != nil {
                    Color.clear
                        .accessibilityElement()
                        .accessibilityLabel(ConversationPresenter.chatBackgroundLabel)
                        .accessibilityAddTraits(.isImage)
                        .accessibilityIdentifier(ConversationStyle.chatBackgroundIdentifier)
                }
            }
        #endif
            .allowsHitTesting(false)
            .task(id: photo) {
                await decodePhoto()
            }
    }

    private func decodePhoto() async {
        guard !Task.isCancelled else { return }
        let photo = photo
        let decode = Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard !Task.isCancelled else { return nil }
            return MsgrAvatarDecoder.uncachedImage(
                from: photo,
                maxPixelSize: ConversationStyle.chatBackgroundDecodePixels
            )
        }
        let result = await withTaskCancellationHandler {
            await decode.value
        } onCancel: {
            decode.cancel()
        }
        guard !Task.isCancelled else { return }
        image = result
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

    /// Keeps bare captions legible over a photo without changing their layout or adding a hit target.
    func chatBackgroundCaptionSurface(when showsPhoto: Bool) -> some View {
        background {
            if showsPhoto {
                RoundedRectangle(cornerRadius: ConversationStyle.chatBackgroundCaptionRadius)
                    .fill(ConversationStyle.screenBackground)
                    .padding(.horizontal, -ConversationStyle.chatBackgroundCaptionHorizontalInset)
                    .padding(.vertical, -ConversationStyle.chatBackgroundCaptionVerticalInset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    func chatBackgroundBubbleShape(_ shape: some Shape) -> some View {
        #if os(iOS)
            anchorPreference(key: ChatBackgroundBubbleAnchors.self, value: .bounds) {
                [ChatBackgroundBubbleAnchor(bounds: $0, shape: shape)]
            }
            .contentShape(shape)
        #else
            contentShape(shape)
        #endif
    }
}

#if os(iOS)
    struct ChatBackgroundBubbleAnchor {
        let bounds: Anchor<CGRect>
        let shape: any Shape
    }

    struct ChatBackgroundBubbleAnchors: PreferenceKey {
        static var defaultValue: [ChatBackgroundBubbleAnchor] {
            []
        }

        static func reduce(value: inout [ChatBackgroundBubbleAnchor], nextValue: () -> [ChatBackgroundBubbleAnchor]) {
            value.append(contentsOf: nextValue())
        }
    }
#endif
