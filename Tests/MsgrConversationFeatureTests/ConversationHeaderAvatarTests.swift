import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

/// MSGR-2.15-IOS: the header draws the peer's profile picture from the snapshot, the initials placeholder without one,
/// and (MSGR-6.16-IOS) the group photo in a group; each state reads differently to VoiceOver.
final class ConversationHeaderAvatarTests: XCTestCase {
    private let presenter = ConversationPresenter(
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_GB")
    )

    private func snapshot(peerAvatar: Data?, isGroup: Bool = false) -> ConversationSnapshot {
        ConversationSnapshot(
            id: "mara-okafor",
            title: "Mara Okafor",
            isVerified: false,
            timerSeconds: nil,
            typingSince: nil,
            messages: [],
            isGroup: isGroup,
            peerAvatar: peerAvatar
        )
    }

    func testAPeerWithAPictureGetsItInTheHeader() {
        let picture = Data([0xFF, 0xD8, 0xFF])
        let header = presenter.header(for: snapshot(peerAvatar: picture))
        XCTAssertEqual(header.peerAvatar, picture)
        XCTAssertEqual(header.initials, "MO", "the placeholder's initials stay available")
        XCTAssertEqual(header.avatarLabel, "Mara Okafor, profile picture")
    }

    func testAPeerWithoutAPictureGetsThePlaceholder() {
        let header = presenter.header(for: snapshot(peerAvatar: nil))
        XCTAssertNil(header.peerAvatar)
        XCTAssertEqual(header.initials, "MO")
        XCTAssertEqual(header.avatarLabel, "Mara Okafor, no profile picture")
    }

    /// Stored bytes that do not decode draw the placeholder, and the placeholder must not read as a picture: the
    /// header hands the tile a label per state, never `avatarLabel` (which sees only that bytes are stored) for both.
    func testUndecodableBytesReadAsThePlaceholderNotAPicture() {
        let header = presenter.header(for: snapshot(peerAvatar: Data("not a jpeg".utf8)))
        XCTAssertEqual(header.avatarLabel, "Mara Okafor, profile picture", "bytes are stored")
        XCTAssertEqual(header.pictureLabel, "Mara Okafor, profile picture")
        XCTAssertEqual(header.placeholderLabel, "Mara Okafor, no profile picture")
    }

    /// MSGR-6.16-IOS (replacing MSGR-2.15-IOS's "a group never draws a picture"): a group's header draws the group
    /// photo the snapshot carries, the initials without one. Red before the ticket: the presenter dropped the bytes.
    @MainActor
    func testAGroupHeaderDrawsTheGroupPhotoAndInitialsWithoutOne() throws {
        let picture = try ChatRowFixtureJPEG.make()
        let header = presenter.header(for: snapshot(peerAvatar: picture, isGroup: true))
        XCTAssertEqual(header.peerAvatar, picture)
        XCTAssertEqual(Self.tile(header).state.identifier(prefix: "conversation"), "conversation-avatar-image")

        let bare = presenter.header(for: snapshot(peerAvatar: nil, isGroup: true))
        XCTAssertNil(bare.peerAvatar)
        XCTAssertEqual(Self.tile(bare).state.identifier(prefix: "conversation"), "conversation-avatar-initials")
    }

    /// A group header reads its picture as the group photo, as Group info's hero does — never a profile picture.
    func testAGroupHeaderReadsItsPictureAsTheGroupPhoto() {
        let header = presenter.header(for: snapshot(peerAvatar: Data([0xFF, 0xD8, 0xFF]), isGroup: true))
        XCTAssertEqual(header.pictureLabel, "Mara Okafor, group photo")
        XCTAssertEqual(header.placeholderLabel, "Mara Okafor, no group photo")
        XCTAssertEqual(header.avatarLabel, "Mara Okafor, group photo")
    }

    /// The tile `ConversationHeader` draws for `content` (the same inputs).
    @MainActor
    private static func tile(_ content: ConversationHeaderContent) -> MsgrAvatarView<EmptyView> {
        MsgrAvatarView(
            picture: content.peerAvatar,
            size: ConversationStyle.avatarSize,
            cornerRadius: ConversationStyle.avatarCornerRadius,
            identifierPrefix: "conversation",
            pictureLabel: content.pictureLabel,
            placeholderLabel: content.placeholderLabel,
            screenshotsAllowed: content.peerScreenshotsAllowed
        ) { EmptyView() }
    }

    /// The tile's state is what the UI tests assert; nil and undecodable bytes are the placeholder, never a crash.
    @MainActor
    func testTheTileShowsThePlaceholderForNoOrUndecodableBytes() {
        func tile(_ picture: Data?) -> MsgrAvatarView<EmptyView> {
            MsgrAvatarView(
                picture: picture,
                size: 36,
                cornerRadius: 10,
                identifierPrefix: "conversation",
                pictureLabel: "p",
                placeholderLabel: "i",
                screenshotsAllowed: false
            ) { EmptyView() }
        }
        XCTAssertEqual(tile(nil).state, .initials)
        XCTAssertEqual(tile(Data("not a jpeg".utf8)).state, .initials)
        XCTAssertEqual(tile(nil).state.identifier(prefix: "conversation"), "conversation-avatar-initials")
        XCTAssertEqual(MsgrAvatarState.image.identifier(prefix: "conversation"), "conversation-avatar-image")
    }
}
