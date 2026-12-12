import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import SwiftUI
import UniformTypeIdentifiers
import XCTest

/// A real 64 x 64 JPEG, generated (no binary fixture): `MsgrAvatarDecoder` decodes it, so a tile draws the picture.
enum ChatRowFixtureJPEG {
    static func make() throws -> Data {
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
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}

/// MSGR-6.16-IOS: Group info's header draws the group photo the seam hands over (`GroupInfo.picture`), and the
/// initials without one. Red before the ticket: the header was always the initials tile.
@MainActor
final class GroupPhotoTests: XCTestCase {
    private func model(picture: Data?) async -> GroupInfoModel {
        var info = GroupInfoFixture.info
        info.picture = picture
        let model = GroupInfoModel(
            conversationID: "group",
            groups: FixtureGroupManaging(info: info),
            mute: .unused
        )
        await model.load()
        return model
    }

    private func hero(_ model: GroupInfoModel) -> GroupInfoHeroAvatar {
        GroupInfoHeroAvatar(
            picture: model.picture,
            initials: model.initials,
            tintIndex: model.tintIndex,
            name: model.name
        )
    }

    func testTheHeaderDrawsTheGroupPhoto() async throws {
        let picture = try ChatRowFixtureJPEG.make()
        let model = await model(picture: picture)
        XCTAssertEqual(model.picture, picture)
        XCTAssertEqual(hero(model).tile.state.identifier(prefix: "group-hero"), "group-hero-avatar-image")
    }

    func testWithoutAPhotoTheHeaderDrawsTheInitials() async {
        let model = await model(picture: nil)
        XCTAssertNil(model.picture)
        XCTAssertEqual(hero(model).tile.state.identifier(prefix: "group-hero"), "group-hero-avatar-initials")
        XCTAssertEqual(model.initials, "TU")
    }

    /// Bytes that do not decode are the initials, never a crash.
    func testUndecodableBytesDrawTheInitials() async {
        let model = await model(picture: Data("not a jpeg".utf8))
        XCTAssertEqual(hero(model).tile.state, .initials)
    }

    func testThePhotoLabelNamesTheGroup() {
        XCTAssertEqual(GroupInfoPresenter.photoLabel(for: "Tenants Union"), "Tenants Union, group photo")
    }
}
