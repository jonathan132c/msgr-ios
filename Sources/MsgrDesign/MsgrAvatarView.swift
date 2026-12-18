import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Decodes a peer's profile-picture JPEG for display (MSGR-2.15-IOS). Platform-neutral (ImageIO / CoreGraphics, never
/// UIKit), so `swift test` pins it on macOS. Anything ImageIO cannot read — empty, truncated or not an image — is nil,
/// never a crash, and the caller draws its placeholder instead.
///
/// The bytes come from the PEER (authenticated with its own profile key, not checked for content), so before any
/// pixel is decoded the source must be a JPEG (`public.jpeg`, the only format a profile picture is sent as — ImageIO's
/// own sniffing is never trusted to pick a parser) whose declared size is known and at most `maxDimension` on each
/// edge. Each decode is cached by its bytes and pixel size, so a view rebuilt on every `body` pass of its parent
/// decodes a given picture once, not once per pass.
public enum MsgrAvatarDecoder {
    /// The only type identifier a profile picture may have.
    public static let jpegType = "public.jpeg"
    /// The largest declared width or height accepted, in pixels; anything larger is refused undecoded.
    public static let maxDimension = 8192

    private static let cache = DecodeCache()

    /// The decoded picture downscaled to at most `maxPixelSize` on its long edge (orientation applied), or nil.
    public static func image(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty, maxPixelSize > 0 else { return nil }
        let key = DecodeKey(data: data, maxPixelSize: maxPixelSize)
        if let cached = cache.image(for: key) {
            return cached
        }
        guard let image = decode(data, maxPixelSize: maxPixelSize) else { return nil }
        cache.store(image, for: key)
        return image
    }

    /// Forgets every decoded picture (MSGR-32.8-IOS: an unlinked device keeps no peer's profile picture in memory).
    public static func clearCache() {
        cache.removeAll()
    }

    /// Decodes a large picture with the same JPEG and size checks, bypassing the avatar cache.
    public static func uncachedImage(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty, maxPixelSize > 0 else { return nil }
        return decode(data, maxPixelSize: maxPixelSize)
    }

    private static func decode(_ data: Data, maxPixelSize: Int) -> CGImage? {
        let hint: [CFString: Any] = [kCGImageSourceTypeIdentifierHint: jpegType]
        guard let source = CGImageSourceCreateWithData(data as CFData, hint as CFDictionary),
              CGImageSourceGetType(source) as String? == jpegType,
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxDimension, height <= maxDimension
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

/// A decode's cache key: the picture's bytes and the pixel size it was decoded at.
private final class DecodeKey: NSObject {
    let data: Data
    let maxPixelSize: Int

    init(data: Data, maxPixelSize: Int) {
        self.data = data
        self.maxPixelSize = maxPixelSize
    }

    /// The length, the size and the first bytes: cheap, and `isEqual` compares the rest.
    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(data.count)
        hasher.combine(maxPixelSize)
        hasher.combine(data.prefix(64))
        return hasher.finalize()
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? DecodeKey else { return false }
        return maxPixelSize == other.maxPixelSize && data == other.data
    }
}

/// The decoded avatars, bounded (`NSCache` evicts under memory pressure and past `countLimit`); thread-safe.
private final class DecodeCache: @unchecked Sendable {
    private let cache: NSCache<DecodeKey, CGImage> = {
        let cache = NSCache<DecodeKey, CGImage>()
        cache.countLimit = 256
        return cache
    }()

    func image(for key: DecodeKey) -> CGImage? {
        cache.object(forKey: key)
    }

    func store(_ image: CGImage, for key: DecodeKey) {
        cache.setObject(image, forKey: key)
    }

    func removeAll() {
        cache.removeAllObjects()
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
/// `picture` decodes; otherwise `placeholder` (the existing initials or Note-to-Self tile). The picture is decoded at
/// the screen's pixel size once per distinct picture: `init` runs on every `body` pass of the caller, but
/// `MsgrAvatarDecoder` hands back its cached decode for bytes it has already decoded. `accessibilityHidden` takes the
/// tile out of the accessibility tree where the caller's own element reads the picture state instead (`state`), so
/// VoiceOver stops once. Every size comes from the caller's style, which maps to `MsgrMetric`; this view spells no
/// color.
public struct MsgrAvatarView<Placeholder: View>: View {
    private let image: CGImage?
    private let size: CGFloat
    private let cornerRadius: CGFloat
    private let identifierPrefix: String
    private let pictureLabel: String
    private let placeholderLabel: String
    private let isAccessibilityHidden: Bool
    private let screenshotsAllowed: Bool
    private let hidesScreenshotDot: Bool
    private let placeholder: Placeholder

    /// The device's largest screen scale, so the decoded thumbnail stays sharp on a 3x display. (Computed: a generic
    /// type cannot hold a static stored property.)
    public static var decodeScale: CGFloat {
        3
    }

    /// `identifierPrefix` names the tile for UI tests (`MsgrAvatarState.identifier(prefix:)`); `pictureLabel` and
    /// `placeholderLabel` are what VoiceOver reads for each state; with `accessibilityHidden` the tile is no
    /// accessibility element at all and the caller reads `state` into its own label.
    ///
    /// `screenshotsAllowed` (MSGR-33.7-IOS) draws the warning dot at the tile's top-left corner (identifier
    /// `<identifierPrefix>-screenshot-dot`). It has NO default: every caller states it — a person avatar passes the
    /// peer's stored flag, a group avatar and Note to Self pass false — and the dot stays exposed even when the tile
    /// itself is hidden from accessibility — unless `screenshotDotAccessibilityHidden` (MSGR-11.277-IOS), for a caller
    /// whose own one label names the flag: the dot is then drawn but is no accessibility element.
    public init(
        picture: Data?,
        size: CGFloat,
        cornerRadius: CGFloat,
        identifierPrefix: String,
        pictureLabel: String,
        placeholderLabel: String,
        accessibilityHidden: Bool = false,
        screenshotsAllowed: Bool,
        screenshotDotAccessibilityHidden: Bool = false,
        @ViewBuilder placeholder: () -> Placeholder
    ) {
        self.screenshotsAllowed = screenshotsAllowed
        hidesScreenshotDot = screenshotDotAccessibilityHidden
        image = picture.flatMap { MsgrAvatarDecoder.image(from: $0, maxPixelSize: Int(size * Self.decodeScale)) }
        self.size = size
        self.cornerRadius = cornerRadius
        self.identifierPrefix = identifierPrefix
        self.pictureLabel = pictureLabel
        self.placeholderLabel = placeholderLabel
        isAccessibilityHidden = accessibilityHidden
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
        .accessibilityHidden(isAccessibilityHidden)
        // After the hidden modifier on purpose: the dot is its own element and stays readable when the tile is hidden.
        .msgrScreenshotWarningDot(
            screenshotsAllowed,
            avatarSize: size,
            identifier: "\(identifierPrefix)-screenshot-dot",
            accessibilityHidden: hidesScreenshotDot
        )
    }
}
