import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Decodes a peer's profile-picture JPEG for display (MSGR-2.15-IOS). Platform-neutral (ImageIO / CoreGraphics, never
/// UIKit), so `swift test` pins it on macOS. Anything ImageIO cannot read — empty, truncated or not an image — is nil,
/// never a crash, and the caller draws its placeholder instead.
public enum MsgrAvatarDecoder {
    /// The decoded picture downscaled to at most `maxPixelSize` on its long edge (orientation applied), or nil.
    public static func image(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty, maxPixelSize > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Which of its two states an avatar tile is drawing: the decoded picture, or the caller's placeholder (initials on
/// the conversation's tint). Each state has its own accessibility identifier suffix, so a UI test asserts which one
/// is ON SCREEN rather than that an avatar merely exists.
public enum MsgrAvatarState: String, Equatable, Sendable {
    case image
    case initials

    /// `<prefix>-avatar-image` or `<prefix>-avatar-initials`.
    public func identifier(prefix: String) -> String {
        "\(prefix)-avatar-\(rawValue)"
    }
}

/// The one profile-picture tile (MSGR-2.15-IOS), shared by the chat-list row and the conversation header so both
/// render a peer's picture the same way: the picture, cropped to fill a `size` square clipped to `cornerRadius`, when
/// `picture` decodes; otherwise `placeholder` (the existing initials or Note-to-Self tile). The picture is decoded
/// once per `init`, at the screen's pixel size, never on every `body` pass. Every size comes from the caller's style,
/// which maps to `MsgrMetric`; this view spells no color.
public struct MsgrAvatarView<Placeholder: View>: View {
    private let image: CGImage?
    private let size: CGFloat
    private let cornerRadius: CGFloat
    private let identifierPrefix: String
    private let pictureLabel: String
    private let placeholderLabel: String
    private let placeholder: Placeholder

    /// The device's largest screen scale, so the decoded thumbnail stays sharp on a 3x display. (Computed: a generic
    /// type cannot hold a static stored property.)
    public static var decodeScale: CGFloat {
        3
    }

    /// `identifierPrefix` names the tile for UI tests (`MsgrAvatarState.identifier(prefix:)`); `pictureLabel` and
    /// `placeholderLabel` are what VoiceOver reads for each state.
    public init(
        picture: Data?,
        size: CGFloat,
        cornerRadius: CGFloat,
        identifierPrefix: String,
        pictureLabel: String,
        placeholderLabel: String,
        @ViewBuilder placeholder: () -> Placeholder
    ) {
        image = picture.flatMap { MsgrAvatarDecoder.image(from: $0, maxPixelSize: Int(size * Self.decodeScale)) }
        self.size = size
        self.cornerRadius = cornerRadius
        self.identifierPrefix = identifierPrefix
        self.pictureLabel = pictureLabel
        self.placeholderLabel = placeholderLabel
        self.placeholder = placeholder()
    }

    /// What the tile draws for `picture` (nil, or bytes that do not decode, is `.initials`).
    public var state: MsgrAvatarState {
        image == nil ? .initials : .image
    }

    public var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: Self.decodeScale)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .accessibilityElement()
                    .accessibilityLabel(pictureLabel)
                    .accessibilityAddTraits(.isImage)
            } else {
                placeholder
                    .frame(width: size, height: size)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(placeholderLabel)
            }
        }
        .accessibilityIdentifier(state.identifier(prefix: identifierPrefix))
    }
}
