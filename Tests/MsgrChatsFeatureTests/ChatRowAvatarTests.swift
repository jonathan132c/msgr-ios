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

    func testGroupsAndNoteToSelfNeverDrawAPicture() {
        XCTAssertNil(presenter.row(for: entry(kind: .group, avatar: Data([1]))).avatar)
        XCTAssertNil(presenter.row(for: entry(kind: .noteToSelf, avatar: Data([1]))).avatar)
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

    @MainActor
    func testTheTileDrawsThePictureOnlyWhenItDecodes() throws {
        func tile(_ picture: Data?) -> MsgrAvatarView<EmptyView> {
            MsgrAvatarView(
                picture: picture,
                size: 48,
                cornerRadius: 24,
                identifierPrefix: "chat-row-c",
                pictureLabel: "p",
                placeholderLabel: "i"
            ) { EmptyView() }
        }
        XCTAssertEqual(try tile(Self.jpeg()).state, .image)
        XCTAssertEqual(tile(nil).state, .initials)
        XCTAssertEqual(tile(Data([0xFF, 0xD8])).state, .initials, "a corrupt picture crashed or drew")
        XCTAssertEqual(try tile(Self.jpeg()).state.identifier(prefix: "chat-row-c"), "chat-row-c-avatar-image")
    }
}
