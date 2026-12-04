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

    /// MSGR-11.216-IOS: the status line's text, the lock only beside the idle line, and what VoiceOver is told as the
    /// text changes — idle → failed and back are announced, an unchanged line is not.
    func testTheStatusLineAndItsAnnouncements() {
        XCTAssertEqual(CameraPresenter.status(captureFailed: false), CameraPresenter.idleStatus)
        XCTAssertEqual(CameraPresenter.status(captureFailed: true), "Couldn't take the photo. Try again.")
        XCTAssertTrue(CameraPresenter.showsPrivacyLock(captureFailed: false))
        XCTAssertFalse(CameraPresenter.showsPrivacyLock(captureFailed: true), "the privacy lock sat beside an error")
        let idle = CameraPresenter.status(captureFailed: false)
        let failed = CameraPresenter.status(captureFailed: true)
        XCTAssertEqual(CameraPresenter.statusAnnouncement(from: idle, to: failed), failed)
        XCTAssertEqual(CameraPresenter.statusAnnouncement(from: failed, to: idle), idle)
        XCTAssertNil(CameraPresenter.statusAnnouncement(from: idle, to: idle))
    }

    /// MSGR-31.4-IOS: the shutter's label and the hint by mode and recording state (Photo's are unchanged).
    func testTheShutterLabelAndHintByModeAndRecording() {
        XCTAssertEqual(CameraPresenter.shutterLabel(mode: .photo, recording: false), "Take photo")
        XCTAssertEqual(CameraPresenter.shutterLabel(mode: .video, recording: false), "Start recording")
        XCTAssertEqual(CameraPresenter.shutterLabel(mode: .video, recording: true), "Stop recording")
        XCTAssertEqual(CameraPresenter.shutterLabel(mode: .photo, recording: true), "Stop recording")
        XCTAssertEqual(CameraPresenter.hint(mode: .photo, recording: false), "Tap for a photo, hold for video")
        XCTAssertEqual(CameraPresenter.hint(mode: .video, recording: false), "Tap to record")
        XCTAssertEqual(CameraPresenter.hint(mode: .video, recording: true), "Tap to stop. Up to 1 minute.")
        XCTAssertEqual(CameraPresenter.hint(mode: .photo, recording: true), "Tap to stop. Up to 1 minute.")
        XCTAssertEqual(
            CameraPresenter.hint(mode: .photo, recording: true, held: true), "Release to stop. Up to 1 minute."
        )
    }

    /// MSGR-31.4-IOS: the timer is zero-padded minutes and seconds over the one-minute limit, and a clip's failure has
    /// its own line.
    func testTheRecordingTimerAndFailureCopy() {
        XCTAssertEqual(CameraPresenter.timerText(elapsed: 0), "00:00 / 01:00")
        XCTAssertEqual(CameraPresenter.timerText(elapsed: 7), "00:07 / 01:00")
        XCTAssertEqual(CameraPresenter.timerText(elapsed: 59), "00:59 / 01:00")
        XCTAssertEqual(CameraPresenter.timerText(elapsed: 60), "01:00 / 01:00")
        XCTAssertEqual(CameraPresenter.timerText(elapsed: -1), "00:00 / 01:00")
        XCTAssertEqual(CameraPresenter.withoutSound, "Recording without sound")
        XCTAssertEqual(
            CameraPresenter.status(captureFailed: true, video: true), "Couldn't record the video. Try again."
        )
        XCTAssertEqual(CameraPresenter.status(captureFailed: false, video: true), CameraPresenter.idleStatus)
        XCTAssertEqual(CameraPresenter.reviewVideoValue(seconds: 3), "00:03")
        XCTAssertEqual(CameraPresenter.recordingStarted, "Recording started")
        XCTAssertEqual(CameraPresenter.recordingStopped, "Recording stopped")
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

    /// MSGR-31.12-IOS: the chip's words and its announcement, as the ticket spells them.
    func testTheQRChipStrings() {
        XCTAssertEqual(CameraPresenter.qrLinkDesktop, "Link this desktop")
        XCTAssertEqual(CameraPresenter.qrAdd("Mara Okafor"), "Add Mara Okafor")
        XCTAssertEqual(CameraPresenter.qrJoin("Tenants Union"), "Join Tenants Union")
        XCTAssertEqual(CameraPresenter.qrVerifySafetyNumber, "Verify safety number")
        XCTAssertEqual(CameraPresenter.qrCopy, "Copy")
        let chip = CameraQRChip(kind: .deviceLink, label: CameraPresenter.qrLinkDesktop, code: "msgr://link")
        XCTAssertEqual(CameraPresenter.qrAnnouncement(chip), "QR code found: Link this desktop")
        XCTAssertTrue(chip.opens)
        XCTAssertFalse(CameraQRChip.text("https://example.com").opens, "a text chip is a button that opens")
        XCTAssertEqual(CameraQRChip.text("https://example.com").label, "https://example.com")
    }
}
