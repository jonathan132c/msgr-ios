import MsgrDesign
import SwiftUI
#if os(iOS)
    import UIKit
#endif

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
                if image != nil, ChatBackgroundUITestPick.photo != nil {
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
            background {
                ChatBackgroundBubbleBounds(shape: shape)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .contentShape(shape)
        #else
            contentShape(shape)
        #endif
    }
}

#if os(iOS)
    /// Marks a realized bubble's hit shape for the background hold, before the row adds any spacers.
    struct ChatBackgroundBubbleBounds: UIViewRepresentable {
        private static let realizedMarkers = NSHashTable<Marker>.weakObjects()
        let shape: any Shape

        func makeUIView(context _: Context) -> Marker {
            let view = Marker()
            view.isUserInteractionEnabled = false
            return view
        }

        func updateUIView(_ view: Marker, context: Context) {
            let layoutDirection = context.environment.layoutDirection
            view.shape = shape
            view.mirrorsHorizontally = shape.layoutDirectionBehavior == .mirrors(in: layoutDirection)
        }

        static func containsPoint(_ point: CGPoint, in scrollView: UIScrollView) -> Bool {
            guard let window = scrollView.window else { return false }
            return realizedMarkers.allObjects.contains { marker in
                guard marker.window === window, marker.contains(marker.convert(point, from: scrollView)) else {
                    return false
                }
                // Only walk ancestors for a shape hit. Other lists and hidden branches cannot claim this touch.
                var view: UIView? = marker
                while let candidate = view, !candidate.isHidden {
                    if candidate === scrollView {
                        return true
                    }
                    view = candidate.superview
                }
                return false
            }
        }

        final class Marker: UIView {
            var shape: any Shape = Rectangle()
            var mirrorsHorizontally = false

            override func didMoveToWindow() {
                super.didMoveToWindow()
                if window == nil {
                    ChatBackgroundBubbleBounds.realizedMarkers.remove(self)
                } else {
                    ChatBackgroundBubbleBounds.realizedMarkers.add(self)
                }
            }

            func contains(_ point: CGPoint) -> Bool {
                guard bounds.contains(point) else { return false }
                let x = mirrorsHorizontally ? bounds.minX + bounds.maxX - point.x : point.x
                return shape.path(in: bounds).contains(CGPoint(x: x, y: point.y))
            }
        }
    }
#endif
