import CoreGraphics
import Foundation
@testable import MsgrAppShell
import XCTest

/// MSGR-31.8-IOS: the committed two-face photo (Tests/Fixtures/two-faces.jpg), read through `#filePath`.
enum AppShellTwoFaceFixture {
    static func data(file: StaticString = #filePath) throws -> Data {
        let url = URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/two-faces.jpg")
        return try Data(contentsOf: url)
    }
}

/// MSGR-31.8-IOS: the DEBUG `-msgr-ui-test-camera-faces two` launch argument. The simulator's fixture photo has no
/// face, so a UI-test launch scripts the detector — but ONLY a UI-test launch asking for exactly `two`; anything else
/// keeps the production on-device detector, so the scripted one can never reach a real run.
final class UITestCameraFacesTests: XCTestCase {
    private let uiTest = ["-msgr-ui-test-keychain", "registered"]

    func testTheArgumentScriptsTwoFacesInAUITestLaunch() async throws {
        let detector = try XCTUnwrap(
            UITestCameraFaces.requested(arguments: uiTest + [UITestCameraFaces.argument, "two"])
        )

        let faces = try await detector(Data([1]))

        XCTAssertEqual(faces, UITestCameraFaces.two)
        XCTAssertEqual(faces.count, 2)
        XCTAssertFalse(faces[0].intersects(faces[1]), "the scripted faces overlap")
        for face in faces {
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).contains(face))
        }
    }

    func testWithoutTheArgumentOrOutsideAUITestLaunchNothingIsScripted() {
        XCTAssertNil(UITestCameraFaces.requested(arguments: uiTest))
        XCTAssertNil(UITestCameraFaces.requested(arguments: [UITestCameraFaces.argument, "two"]))
        XCTAssertNil(UITestCameraFaces.requested(arguments: uiTest + [UITestCameraFaces.argument]))
        XCTAssertNil(UITestCameraFaces.requested(arguments: uiTest + [UITestCameraFaces.argument, "none"]))
    }

    func testTheShellsDetectorIsTheScriptedOneOnlyForTheArgument() async throws {
        let scripted = try await AppEnvironment.cameraFaceDetector(
            arguments: uiTest + [UITestCameraFaces.argument, "two"]
        )(Data([1]))

        XCTAssertEqual(scripted, UITestCameraFaces.two)
        // Not an image: the production detector throws instead of answering the scripted faces.
        do {
            _ = try await AppEnvironment.cameraFaceDetector(arguments: uiTest)(Data([1]))
            XCTFail("the production detector answered for bytes that are not an image")
        } catch {
            XCTAssertNotNil(error)
        }
    }

    /// Without the UI-test keychain argument the faces argument is ignored: the real detector finds the real faces.
    func testTheScriptedFacesAreNeverUsedOutsideAUITestLaunch() async throws {
        let photo = try AppShellTwoFaceFixture.data()
        let faces = try await AppEnvironment.cameraFaceDetector(arguments: [UITestCameraFaces.argument, "two"])(photo)

        XCTAssertEqual(faces.count, 2)
        XCTAssertNotEqual(faces, UITestCameraFaces.two)
    }
}
