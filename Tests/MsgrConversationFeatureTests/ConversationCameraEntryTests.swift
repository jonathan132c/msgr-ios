@testable import MsgrConversationFeature
import XCTest

/// MSGR-31.10-IOS: the composer's Camera button reads "Camera" and is the shell's closure; a tap opening the camera
/// is pinned on the simulator by CameraEntryUITests (`conversation-camera`).
final class ConversationCameraEntryTests: XCTestCase {
    func testTheCameraButtonsLabel() {
        XCTAssertEqual(ConversationPresenter.cameraLabel, "Camera")
    }
}
