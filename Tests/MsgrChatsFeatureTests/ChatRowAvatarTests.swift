import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrChatsFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import UniformTypeIdentifiers
import XCTest

/// MSGR-2.15-IOS: a chat row carries its peer's profile picture only for a direct chat; the shared tile decodes a real
/// JPEG (ImageIO, so this runs on macOS) and falls back to the initials placeholder for nil or undecodable bytes —
/// never a crash.
final class ChatRowAvatarTests: XCTestCase {
    private let presenter = ChatRowPresenter(
        now: Date(timeIntervalSince1970: 1_800_000_000),
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_US_POSIX")
    )

    private func entry(kind: ConversationKind = .direct, avatar: Data?) -> ChatListEntry {
        ChatListEntry(
            id: "c",
            kind: kind,
            title: "Mara Okafor",
            unreadCount: 0,
            pinned: false,
            folderID: nil,
            lastMessageAt: nil,
            latestBody: nil,
            draft: nil,
            avatar: avatar
        )
    }

    /// A real 64 x 64 JPEG, generated (no binary fixture).
    static func jpeg() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 64,
            height: 64,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    func testADirectRowCarriesThePeersPicture() throws {
        let picture = try Self.jpeg()
        let row = presenter.row(for: entry(avatar: picture))
        XCTAssertEqual(row.avatar, picture)
        XCTAssertTrue(row.hasAvatarPicture)
        XCTAssertEqual(row.initials, "MO", "the placeholder's initials stay available")
        XCTAssertEqual(row.accessibilityLabel, "Mara Okafor", "the row's own label is unchanged")
        XCTAssertEqual(ChatRowPresenter.avatarLabel(for: row.name), "Mara Okafor, profile picture")
    }

    func testARowWithoutAPictureGetsThePlaceholder() {
        let row = presenter.row(for: entry(avatar: nil))
        XCTAssertNil(row.avatar)
        XCTAssertFalse(row.hasAvatarPicture)
        XCTAssertEqual(ChatRowPresenter.placeholderLabel(for: row), "Mara Okafor, no profile picture")
    }

    func testNoteToSelfNeverDrawsAPicture() {
        XCTAssertNil(presenter.row(for: entry(kind: .noteToSelf, avatar: Data([1]))).avatar)
    }

    /// MSGR-6.16-IOS (replacing MSGR-2.15-IOS's "a group never draws a picture"): a group row draws its group photo,
    /// and falls back to the initials without one. Red before the ticket: the presenter dropped a group's bytes.
    @MainActor
    func testAGroupRowDrawsItsGroupPhotoAndInitialsWithoutOne() throws {
        let picture = try Self.jpeg()
        let row = presenter.row(for: entry(kind: .group, avatar: picture))
        XCTAssertEqual(row.avatar, picture)
        XCTAssertTrue(row.hasAvatarPicture)
        XCTAssertEqual(Self.tile(for: row).state.identifier(prefix: "chat-row-c"), "chat-row-c-avatar-image")

        let bare = presenter.row(for: entry(kind: .group, avatar: nil))
        XCTAssertFalse(bare.hasAvatarPicture)
        XCTAssertEqual(Self.tile(for: bare).state.identifier(prefix: "chat-row-c"), "chat-row-c-avatar-initials")
    }

    /// The tile `ConversationRowView` draws for `row` (the same inputs).
    @MainActor
    private static func tile(for row: ChatRow) -> MsgrAvatarView<EmptyView> {
        MsgrAvatarView(
            picture: row.hasAvatarPicture ? row.avatar : nil,
            size: ChatListStyle.avatarSize,
            cornerRadius: ChatListStyle.avatarCornerRadius,
            identifierPrefix: "chat-row-\(row.id)",
            pictureLabel: ChatRowPresenter.avatarLabel(for: row),
            placeholderLabel: ChatRowPresenter.placeholderLabel(for: row),
            screenshotsAllowed: row.peerScreenshotsAllowed
        ) { EmptyView() }
    }

    /// A group row reads its picture as the group photo (Group info's wording), never a profile picture.
    func testAGroupRowReadsItsPictureAsTheGroupPhoto() throws {
        let row = try presenter.row(for: entry(kind: .group, avatar: Self.jpeg()))
        XCTAssertEqual(ChatRowPresenter.avatarLabel(for: row), "Mara Okafor, group photo")
        XCTAssertEqual(ChatRowPresenter.placeholderLabel(for: row), "Mara Okafor, no group photo")
        XCTAssertEqual(ChatRowPresenter.rowAccessibilityLabel(for: row, avatar: .image), "Mara Okafor, group photo")
        let direct = try presenter.row(for: entry(avatar: Self.jpeg()))
        XCTAssertEqual(ChatRowPresenter.avatarLabel(for: direct), "Mara Okafor, profile picture")
    }

    func testTheDecoderReadsARealJPEGAndRefusesAnythingElse() throws {
        let image = try XCTUnwrap(MsgrAvatarDecoder.image(from: Self.jpeg(), maxPixelSize: 144))
        XCTAssertEqual(max(image.width, image.height), 64, "a smaller picture is not upscaled")
        let downscaled = try XCTUnwrap(MsgrAvatarDecoder.image(from: Self.jpeg(), maxPixelSize: 16))
        XCTAssertEqual(max(downscaled.width, downscaled.height), 16)
        XCTAssertNil(MsgrAvatarDecoder.image(from: Data(), maxPixelSize: 144))
        XCTAssertNil(MsgrAvatarDecoder.image(from: Data("not a jpeg".utf8), maxPixelSize: 144))
        let truncated = try Self.jpeg().prefix(12)
        XCTAssertNil(MsgrAvatarDecoder.image(from: Data(truncated), maxPixelSize: 144))
    }

    /// Peer bytes reach no ImageIO parser but the JPEG one: a perfectly valid PNG is refused undecoded.
    func testTheDecoderRefusesAnyFormatButJPEG() throws {
        let png = try Self.encoded(width: 64, height: 64, type: UTType.png.identifier)
        XCTAssertNotNil(CGImageSourceCreateWithData(png as CFData, nil), "the fixture is a real PNG")
        XCTAssertNil(MsgrAvatarDecoder.image(from: png, maxPixelSize: 144))
    }

    /// A JPEG declaring an edge over `maxDimension` is refused before its thumbnail is made; one at the limit decodes.
    func testTheDecoderRefusesAPictureDeclaringHugeDimensions() throws {
        let limit = MsgrAvatarDecoder.maxDimension
        let atLimit = try Self.encoded(width: limit, height: 1, type: UTType.jpeg.identifier)
        XCTAssertNotNil(MsgrAvatarDecoder.image(from: atLimit, maxPixelSize: 144))
        let tooWide = try Self.encoded(width: limit + 1, height: 1, type: UTType.jpeg.identifier)
        XCTAssertNil(MsgrAvatarDecoder.image(from: tooWide, maxPixelSize: 144))
    }

    /// The tile is rebuilt on every `body` pass of its parent; the same bytes at the same size are decoded once and
    /// the cached image handed back (the same object), while another size is its own decode.
    func testTheDecoderDecodesTheSamePictureOnce() throws {
        let picture = try Self.jpeg()
        let first = try XCTUnwrap(MsgrAvatarDecoder.image(from: picture, maxPixelSize: 144))
        let again = try XCTUnwrap(MsgrAvatarDecoder.image(from: Data(picture), maxPixelSize: 144))
        XCTAssertTrue(first === again, "the same picture was decoded twice")
        let smaller = try XCTUnwrap(MsgrAvatarDecoder.image(from: picture, maxPixelSize: 16))
        XCTAssertFalse(first === smaller)
        XCTAssertEqual(max(smaller.width, smaller.height), 16)
    }

    /// The row is ONE VoiceOver stop (its tile is hidden), so its own label carries the picture state — and only when
    /// the tile really draws the picture.
    func testTheRowLabelCarriesThePictureStateTheTileDraws() throws {
        let row = try presenter.row(for: entry(avatar: Self.jpeg()))
        XCTAssertEqual(
            ChatRowPresenter.rowAccessibilityLabel(for: row, avatar: .image),
            "Mara Okafor, profile picture"
        )
        XCTAssertEqual(ChatRowPresenter.rowAccessibilityLabel(for: row, avatar: .initials), "Mara Okafor")
    }

    /// An image of `width` x `height` encoded as `type`.
    static func encoded(width: Int, height: Int, type: String) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, type as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @MainActor
    func testTheTileDrawsThePictureOnlyWhenItDecodes() throws {
        func tile(_ picture: Data?) -> MsgrAvatarView<EmptyView> {
            MsgrAvatarView(
                picture: picture,
                size: 48,
                cornerRadius: 24,
                identifierPrefix: "chat-row-c",
                pictureLabel: "p",
                placeholderLabel: "i",
                screenshotsAllowed: false
            ) { EmptyView() }
        }
        XCTAssertEqual(try tile(Self.jpeg()).state, .image)
        XCTAssertEqual(tile(nil).state, .initials)
        XCTAssertEqual(tile(Data([0xFF, 0xD8])).state, .initials, "a corrupt picture crashed or drew")
        XCTAssertEqual(try tile(Self.jpeg()).state.identifier(prefix: "chat-row-c"), "chat-row-c-avatar-image")
    }
}
