import CoreGraphics
import Foundation
import ImageIO
@testable import MsgrCameraFeature
import UniformTypeIdentifiers
import XCTest

/// MSGR-31.8-IOS: the on-device detector over a REAL photo — Vision on macOS finds exactly the two faces of the
/// committed fixture (Tests/Fixtures/two-faces.jpg), reports them as unit boxes of the upright picture with a top-left
/// origin, left to right, and honours the capture's EXIF orientation. These run Vision for real (the CPU compute device
/// where it lists one), so a detector that returns nothing, throws, or reads the picture sideways is red here.
final class CameraFaceDetectorTests: XCTestCase {
    func testDetectsExactlyTheTwoFacesOfTheFixtureLeftToRight() throws {
        let faces = try CameraFaceDetector.detect(in: TwoFaceFixture.data())

        XCTAssertEqual(faces.count, 2, "Vision did not find exactly the two faces: \(faces)")
        XCTAssertLessThan(faces[0].minX, faces[1].minX, "the boxes are not left to right")
        for face in faces {
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).contains(face), "a box leaves the picture: \(face)")
            XCTAssertGreaterThan(face.width, 0.05, "a box is a speck: \(face)")
        }
    }

    func testTheLiveSeamReturnsTheSameBoxesOffTheMainActor() async throws {
        let data = try TwoFaceFixture.data()

        let live = try await CameraFaceDetector.live(data)

        XCTAssertEqual(live, try CameraFaceDetector.detect(in: data))
    }

    /// The boxes are in the UPRIGHT picture: the fixture's pixels turned a quarter and tagged with the EXIF orientation
    /// that turns them back must give the same faces, not faces from a sideways picture.
    func testAnExifOrientedCaptureIsDetectedInItsUprightPicture() throws {
        let upright = try CameraFaceDetector.detect(in: TwoFaceFixture.data())
        let tagged = try sidewaysCopy(of: TwoFaceFixture.data())

        let faces = try CameraFaceDetector.detect(in: tagged)

        XCTAssertEqual(faces.count, 2, "the oriented capture's faces were not found: \(faces)")
        for (found, expected) in zip(faces, upright) {
            XCTAssertEqual(found.midX, expected.midX, accuracy: 0.08, "a box is in the sideways picture's place")
            XCTAssertEqual(found.midY, expected.midY, accuracy: 0.08)
        }
    }

    func testBytesThatAreNotAnImageThrowUndecodable() {
        XCTAssertThrowsError(try CameraFaceDetector.detect(in: Data("not an image".utf8))) { error in
            XCTAssertEqual(error as? CameraFaceDetectionError, .undecodable)
        }
    }

    func testAPictureWithNoFaceFindsNone() throws {
        let faces = try CameraFaceDetector.detect(in: CameraEditFixture.encoded(width: 320, height: 240))

        XCTAssertEqual(faces, [], "a picture of four flat colours has a face")
    }

    // MARK: Fixture

    /// `data`'s pixels turned 90° counter-clockwise and written as a JPEG tagged orientation 6 (rotate 90° clockwise to
    /// display), so the upright picture is the original again.
    private func sidewaysCopy(of data: Data) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: image.height, height: image.width, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        // Counter-clockwise by 90°: the picture's top edge becomes the left edge.
        context.translateBy(x: CGFloat(image.height), y: 0)
        context.rotate(by: .pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let sideways = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, sideways, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}
