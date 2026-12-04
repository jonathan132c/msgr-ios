@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.2-IOS: the camera's copy and the ticket's accessibility labels, plus the flash rules.
final class CameraPresenterTests: XCTestCase {
    func testTheTicketsAccessibilityLabels() {
        XCTAssertEqual(CameraPresenter.closeLabel, "Close camera")
        XCTAssertEqual(CameraPresenter.flashLabel(.auto), "Flash Auto")
        XCTAssertEqual(CameraPresenter.flashHint, "Tap to change")
        XCTAssertEqual(CameraPresenter.gridLabel(showsGrid: false), "Show grid")
        XCTAssertEqual(CameraPresenter.gridLabel(showsGrid: true), "Hide grid")
        XCTAssertEqual(CameraPresenter.modeTitle(.photo), "Photo")
        XCTAssertEqual(CameraPresenter.modeTitle(.video), "Video")
        XCTAssertEqual(CameraPresenter.pickerLabel, "Choose from your photos")
        XCTAssertEqual(CameraPresenter.shutterLabel, "Take photo")
        XCTAssertEqual(CameraPresenter.flipLabel(position: .back), "Switch to front camera")
    }

    func testTheArtboardsCopy() {
        XCTAssertEqual(CameraFlash.allCases.map(CameraPresenter.flashWord), ["Auto", "On", "Off"])
        XCTAssertEqual(CameraPresenter.idleStatus, "Nothing is saved until you send")
        XCTAssertEqual(CameraPresenter.photoHint, "Tap for a photo, hold for video")
    }

    func testFlashCyclesAutoOnOff() {
        XCTAssertEqual(CameraFlash.auto.next, .on)
        XCTAssertEqual(CameraFlash.on.next, .off)
        XCTAssertEqual(CameraFlash.off.next, .auto)
    }

    /// Auto fires only in low light, On always, Off never; the front camera uses the screen flash and asks the device
    /// for no flash.
    func testTheFlashRules() {
        XCTAssertTrue(CameraFlashPolicy.fires(.auto, lowLight: true))
        XCTAssertFalse(CameraFlashPolicy.fires(.auto, lowLight: false))
        XCTAssertTrue(CameraFlashPolicy.fires(.on, lowLight: false))
        XCTAssertFalse(CameraFlashPolicy.fires(.off, lowLight: true))
        XCTAssertTrue(CameraFlashPolicy.usesScreenFlash(flash: .on, position: .front, lowLight: false))
        XCTAssertFalse(CameraFlashPolicy.usesScreenFlash(flash: .on, position: .back, lowLight: true))
        XCTAssertFalse(CameraFlashPolicy.usesScreenFlash(flash: .off, position: .front, lowLight: true))
        XCTAssertEqual(CameraFlashPolicy.deviceFlash(.on, position: .front), .off)
        XCTAssertEqual(CameraFlashPolicy.deviceFlash(.auto, position: .back), .auto)
    }
}
