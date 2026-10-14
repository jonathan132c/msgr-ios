import CoreGraphics
import Foundation
import ImageIO
import MsgrCore
@testable import MsgrSettingsFeature
import UniformTypeIdentifiers
import XCTest

/// MSGR-2.9-IOS: the Profile screen caps what is typed, stores a picked photo only as a resized, metadata-free JPEG,
/// and says "Saved" only when the server confirmed it.
@MainActor
final class ProfileModelTests: XCTestCase {
    /// A `width` × `height` PNG with a GPS dictionary, so the test can prove the stored JPEG drops metadata.
    private static func png(width: Int, height: Int) throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        )
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLongitude: 0.12]
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testLoadShowsTheStoredProfileAndNothingChangedCannotSave() async {
        let model = ProfileModel(editor: RecordingProfileEditor(EditableProfile(
            name: "Mara",
            about: "hi",
            avatar: nil
        )))
        await model.load()
        XCTAssertEqual(model.name, "Mara")
        XCTAssertEqual(model.about, "hi")
        XCTAssertEqual(model.initials, "MA")
        XCTAssertFalse(model.canSave)
    }

    func testTypedTextIsCappedToWhatWillBeStored() async {
        let model = ProfileModel(editor: RecordingProfileEditor())
        await model.load()
        model.name = String(repeating: "n", count: 100)
        model.about = String(repeating: "a", count: 300)
        XCTAssertEqual(model.name.count, ProfileName.maxLength)
        XCTAssertEqual(model.about.count, ProfileAbout.maxLength)
    }

    func testSavedOnlyWhenTheServerConfirmedOtherwiseSavedLocally() async {
        let editor = RecordingProfileEditor(outcomes: [.success(.savedLocally), .success(.uploaded)])
        let model = ProfileModel(editor: editor)
        await model.load()
        model.name = "  Mara Lindqvist "

        let first = await model.save()
        XCTAssertFalse(first)
        XCTAssertEqual(editor.saved.last?.name, "Mara Lindqvist", "trimmed before it is saved")
        XCTAssertEqual(model.message, "Saved on this phone. msgr will upload it when you are back online.")
        XCTAssertFalse(model.messageIsFailure)

        model.about = "On a train"
        let second = await model.save()
        XCTAssertTrue(second)
        XCTAssertEqual(model.message, "Saved. People you message can see it.")
        XCTAssertFalse(model.canSave)
    }

    func testAFailedSaveSaysSo() async {
        let model = ProfileModel(editor: RecordingProfileEditor(outcomes: [.failure(.couldNotSave)]))
        await model.load()
        model.name = "Mara"
        let saved = await model.save()
        XCTAssertFalse(saved)
        XCTAssertTrue(model.messageIsFailure)
        XCTAssertTrue(model.canSave, "the edit is still there to retry")
    }

    func testAPickedPhotoIsStoredResizedAsAMetadataFreeJPEG() async throws {
        let model = ProfileModel(editor: RecordingProfileEditor())
        await model.load()
        try model.setAvatar(imageData: Self.png(width: 2000, height: 1000))

        let jpeg = try XCTUnwrap(model.avatar)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, AvatarImage.maxPixelSize)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary], "location metadata survived")
        XCTAssertTrue(model.canSave)
    }

    func testANonImageIsRefused() async {
        let model = ProfileModel(editor: RecordingProfileEditor())
        await model.load()
        model.setAvatar(imageData: Data("not an image".utf8))
        XCTAssertNil(model.avatar)
        XCTAssertTrue(model.messageIsFailure)
    }
}
