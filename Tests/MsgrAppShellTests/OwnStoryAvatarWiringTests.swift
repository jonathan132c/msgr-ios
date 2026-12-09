import Foundation
@testable import MsgrAppShell
import MsgrCore
import MsgrDesign
@testable import MsgrStorage
import XCTest

/// MSGR-23.24-IOS: the shell's read of the account's profile picture for the own story viewer — the bytes Settings
/// saved into `local_profile.avatar`, and nothing when there is no row, no picture or a picture since removed — and the
/// DEBUG UI-test signal that gives the Stories launch's account one. A handler is only as good as its input, so this
/// pins the input: `OwnStoryViewerAvatarTests` proves the picture then reaches the pixels through `makeStories`.
final class OwnStoryAvatarWiringTests: XCTestCase {
    private let picture = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])

    func testNoLocalProfileRowGivesNoPicture() throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        XCTAssertNil(AppEnvironment.ownStoryAvatar(in: fixture.launch))
    }

    func testAProfileWithANameButNoPictureGivesNone() throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let profiles = ProfileStore(database: fixture.database)
        try profiles.ensureLocalProfileKey()
        try profiles.saveLocalProfile(name: ProfileName("Rosa Ortiz"), about: .empty, avatar: nil, now: 1)
        XCTAssertNil(AppEnvironment.ownStoryAvatar(in: fixture.launch))
    }

    func testASavedPictureIsReadBackByteForByteAndGoneOnceRemoved() throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let profiles = ProfileStore(database: fixture.database)
        try profiles.ensureLocalProfileKey()
        try profiles.saveLocalProfile(name: ProfileName("Rosa Ortiz"), about: .empty, avatar: picture, now: 1)
        XCTAssertEqual(AppEnvironment.ownStoryAvatar(in: fixture.launch), picture)

        try profiles.saveLocalProfile(name: ProfileName("Rosa Ortiz"), about: .empty, avatar: nil, now: 2)
        XCTAssertNil(AppEnvironment.ownStoryAvatar(in: fixture.launch), "a removed picture was still read")
    }

    #if DEBUG
        /// The UI test's only way to give the account a picture: present with the argument, absent without it.
        func testTheUITestSignalGivesADecodablePictureOnlyWhenAsked() throws {
            let bytes = try XCTUnwrap(UITestStoryOwnAvatar.picture(arguments: [UITestStoryOwnAvatar.argument]))
            let image = try XCTUnwrap(MsgrAvatarDecoder.image(from: bytes, maxPixelSize: 108), "not a decodable JPEG")
            XCTAssertEqual(image.width, 96)
            XCTAssertNil(UITestStoryOwnAvatar.picture(arguments: []))
            XCTAssertNil(UITestStoryOwnAvatar.picture(arguments: ["-msgr-ui-test-stories"]))
        }
    #endif
}
