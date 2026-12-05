import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.2-IOS: the Camera artboard's values (design/msgr/Camera.dc.html) as CameraStyle maps them to MsgrDesign
/// tokens, the tablet layout switch, the Reduce Motion / Dynamic Type rules and the ≥ 44 pt targets.
final class CameraStyleTests: XCTestCase {
    func testTheArtboardsLayoutValues() {
        XCTAssertEqual(CameraStyle.controlAreaHeight, 188)
        XCTAssertEqual(CameraStyle.viewfinderCornerRadius, 28)
        XCTAssertEqual(CameraStyle.topOffset, 54)
        XCTAssertEqual(CameraStyle.edgeInset, 12)
        XCTAssertEqual(CameraStyle.topGap, 8)
        XCTAssertEqual(CameraStyle.chipCornerRadius, 15)
        XCTAssertEqual(CameraStyle.chipBlur, 12)
        XCTAssertEqual(CameraStyle.statusTop, 110)
        XCTAssertEqual(CameraStyle.statusHeight, 30)
        XCTAssertEqual(CameraStyle.zoomBottom, 206)
        XCTAssertEqual(CameraStyle.pillHeight, 32)
        XCTAssertEqual(CameraStyle.pickerSize, 52)
        XCTAssertEqual(CameraStyle.shutterSize, 84)
        XCTAssertEqual(CameraStyle.shutterRingWidth, 4)
        XCTAssertEqual(CameraStyle.shutterInnerSize, 66)
        XCTAssertEqual(CameraStyle.flipSize, 52)
        XCTAssertEqual(CameraStyle.focusSize, 78)
    }

    /// The always-dark chrome: #000 stage, white ink, the 42 % black chip, the selected pill white with dark ink.
    func testTheDarkChromeColours() {
        XCTAssertEqual(CameraStyle.background, MsgrColor.cameraBackground)
        XCTAssertEqual(CameraStyle.ink, MsgrColor.cameraInk)
        XCTAssertEqual(CameraStyle.chipFill, MsgrColor.cameraChip)
        XCTAssertEqual(CameraStyle.pillFill(selected: true), MsgrColor.cameraPillSelected)
        XCTAssertEqual(CameraStyle.pillInk(selected: true), MsgrColor.cameraPillSelectedInk)
        XCTAssertEqual(CameraStyle.pillFill(selected: false), MsgrColor.transparent)
        XCTAssertEqual(CameraStyle.pillInk(selected: false), MsgrColor.cameraInk)
        let light = MsgrAppearance.environment(.light)
        let dark = MsgrAppearance.environment(.dark)
        for color in [MsgrColor.cameraBackground, MsgrColor.cameraInk, MsgrColor.cameraChip] {
            XCTAssertEqual(color.resolve(in: light), color.resolve(in: dark), "the camera chrome follows the theme")
        }
        let chip = MsgrColor.cameraChip.resolve(in: dark)
        XCTAssertEqual(chip.opacity, 0.42, accuracy: 0.001)
        XCTAssertEqual(MsgrColor.cameraBackground.resolve(in: dark).red, 0, accuracy: 0.001)
        XCTAssertEqual(MsgrColor.cameraInk.resolve(in: dark).red, 1, accuracy: 0.001)
    }

    /// MSGR-31.12-IOS: the QR chip is the ticket's translucent dark chip — radius 15, 44 pt tall, white 13 pt text —
    /// and its bottom edge sits above the zoom chip's drawn top (206 + 40), never over the pills.
    func testTheQRChipIsTheTicketsChipAboveTheZoomPills() {
        XCTAssertEqual(CameraStyle.qrChipFill, MsgrColor.cameraChip)
        XCTAssertEqual(CameraStyle.qrChipInk, MsgrColor.cameraInk)
        XCTAssertEqual(CameraStyle.qrChipCornerRadius, 15)
        XCTAssertEqual(CameraStyle.qrChipHeight, 44)
        XCTAssertEqual(CameraStyle.qrChipTextSize, 13)
        XCTAssertEqual(CameraStyle.qrChipProgressTint, MsgrColor.cameraInk, "the chip's spinner is not its ink")
        XCTAssertGreaterThanOrEqual(CameraStyle.qrChipHeight, CameraStyle.minHitTarget)
        XCTAssertEqual(CameraStyle.zoomChipHeight, 40)
        XCTAssertGreaterThan(CameraStyle.qrChipBottom, CameraStyle.zoomBottom + CameraStyle.zoomChipHeight)
        XCTAssertEqual(CameraStyle.qrChipBottom, 206 + 40 + CameraStyle.qrChipGap)
        XCTAssertGreaterThan(
            CameraStyle.qrChipTabletBottom,
            CameraStyle.edgeInset + CameraStyle.zoomChipVerticalInset + CameraStyle.zoomChipHeight
        )
    }

    /// Every drawn control is a hit target of at least 44 pt; the 32 pt pills keep their drawn size inside it, and the
    /// zoom chip keeps the artboard's 40 pt (32 + 2 × 4) inside the taller hit row.
    func testEveryTargetIsAtLeastFortyFourPoints() {
        for size in [CameraStyle.buttonSize, CameraStyle.pickerSize, CameraStyle.shutterSize, CameraStyle.flipSize] {
            XCTAssertGreaterThanOrEqual(size, CameraStyle.minHitTarget)
        }
        XCTAssertEqual(CameraStyle.minHitTarget, 44)
        XCTAssertEqual(CameraStyle.minHitTarget - 2 * CameraStyle.zoomChipVerticalInset, 40)
        XCTAssertEqual(CameraStyle.pillHeight + 2 * CameraStyle.pillHitOutset, CameraStyle.minHitTarget)
    }

    /// Reduce Motion turns the 1 pt press growth off on the camera (never pressed); otherwise the button's own press.
    func testReduceMotionTurnsThePressGrowthOff() {
        XCTAssertEqual(CameraStyle.pressOverride(reduceMotion: true), false)
        XCTAssertNil(CameraStyle.pressOverride(reduceMotion: false))
    }

    /// Under Reduce Motion a control with no rest fill (the picker tile) still shows its held fill, without growth.
    func testReduceMotionKeepsTheHeldFillOfAControlWithoutARestFill() {
        XCTAssertTrue(CameraStyle.showsStillHeldFill(reduceMotion: true, hasRestFill: false, pressed: true))
        XCTAssertFalse(CameraStyle.showsStillHeldFill(reduceMotion: true, hasRestFill: false, pressed: false))
        XCTAssertFalse(CameraStyle.showsStillHeldFill(reduceMotion: true, hasRestFill: true, pressed: true))
        XCTAssertFalse(CameraStyle.showsStillHeldFill(reduceMotion: false, hasRestFill: false, pressed: true))
        XCTAssertEqual(CameraStyle.heldFill, MsgrColor.raised)
    }

    /// Dynamic Type scales the hint and the status line; the flash word, pills and icons keep their size.
    func testOnlyTheHintAndStatusScaleWithDynamicType() {
        XCTAssertEqual(CameraStyle.TextRole.allCases.filter(\.scalesWithDynamicType), [.status, .hint])
    }

    /// Reduce Motion turns the shutter's shape animation off.
    func testReduceMotionTurnsTheShutterAnimationOff() {
        XCTAssertNil(CameraStyle.shutterAnimation(reduceMotion: true))
        XCTAssertNotNil(CameraStyle.shutterAnimation(reduceMotion: false))
    }

    /// MSGR-31.4-IOS: the shutter fills white in Photo mode and with the shared warn fade (#DE2D35 → #B01820) in Video
    /// mode; while recording the fill is the artboard's 30 pt square with 8 pt corners, else the 66 pt circle.
    func testTheShutterFillAndRecordingShape() {
        XCTAssertEqual(CameraStyle.shutterFill(mode: .photo), .flat(MsgrColor.cameraInk))
        XCTAssertEqual(CameraStyle.shutterFill(mode: .video), .fade(MsgrColor.warnFade))
        XCTAssertEqual(MsgrColor.cameraVideoShutterFill, MsgrAccentFade(start: MsgrColor.warn1, end: MsgrColor.warn2))
        XCTAssertEqual(CameraStyle.shutterInner(recording: true).size, 30)
        XCTAssertEqual(CameraStyle.shutterInner(recording: true).cornerRadius, 8)
        XCTAssertEqual(CameraStyle.shutterInner(recording: false).size, 66)
        XCTAssertEqual(CameraStyle.shutterInner(recording: false).cornerRadius, 33)
        XCTAssertEqual(CameraStyle.recordingDot, MsgrColor.warn1)
        XCTAssertEqual(CameraStyle.recordingDotSize, 8)
    }

    /// MSGR-31.4-IOS: the dot pulses 1 → .35 → 1 every 1.2 s; Reduce Motion holds it at 1 (the dot still shows).
    func testTheRecordingDotPulsesExceptUnderReduceMotion() {
        XCTAssertEqual(CameraStyle.recordingDotOpacity(at: 0, reduceMotion: false), 1, accuracy: 0.0001)
        XCTAssertEqual(CameraStyle.recordingDotOpacity(at: 0.6, reduceMotion: false), 0.35, accuracy: 0.0001)
        XCTAssertEqual(CameraStyle.recordingDotOpacity(at: 1.2, reduceMotion: false), 1, accuracy: 0.0001)
        for time in stride(from: 0.0, through: 2.4, by: 0.1) {
            XCTAssertEqual(
                CameraStyle.recordingDotOpacity(at: time, reduceMotion: true), 1, "pulsed under Reduce Motion"
            )
        }
    }

    /// MSGR-31.4-IOS: a hold zooms in as it drags up (doubling every 160 pt), never out.
    func testTheHoldZoomScale() {
        XCTAssertEqual(CameraStyle.holdZoomScale(dragUp: 0), 1)
        XCTAssertEqual(CameraStyle.holdZoomScale(dragUp: 160), 2, accuracy: 0.0001)
        XCTAssertEqual(CameraStyle.holdZoomScale(dragUp: -80), 1)
        XCTAssertEqual(CameraStyle.holdToRecordDelay, .milliseconds(300))
    }

    /// The phone layout keeps the control area at the bottom; a regular-width landscape container (the tablet) is a
    /// large centred sheet with the control area on its right edge.
    func testTheTabletLandscapeLayoutMovesTheControlAreaRight() {
        XCTAssertEqual(CameraStyle.layout(regularWidth: false, size: CGSize(width: 390, height: 844)), .bottomControls)
        XCTAssertEqual(
            CameraStyle.layout(regularWidth: false, size: CGSize(width: 844, height: 390)),
            .bottomControls,
            "a compact phone in landscape is not the tablet"
        )
        XCTAssertEqual(CameraStyle.layout(regularWidth: true, size: CGSize(width: 820, height: 1180)), .bottomControls)
        XCTAssertEqual(
            CameraStyle.layout(regularWidth: true, size: CGSize(width: 1180, height: 820)),
            .trailingControls(sheetSize: CGSize(width: 1062, height: 738))
        )
    }

    /// MSGR-11.216-IOS: the scene's middle stop sits at the artboard's 45 % (`#2c363c 45%`), not evenly at 50 %.
    func testTheSceneGradientKeepsTheArtboardsStopLocations() {
        XCTAssertEqual(CameraStyle.sceneStops.map(\.location), [0, 0.45, 1])
        XCTAssertEqual(CameraStyle.sceneStops, MsgrColor.cameraSceneStops)
    }

    /// MSGR-11.216-IOS: the zoom chip's padding and gap are the artboard's 4 pt, and each 36 pt pill's hit shape
    /// reaches 4 pt past each side to make 44 pt.
    func testTheZoomPillsKeepTheArtboardsGapAndFortyFourPointTargets() {
        XCTAssertEqual(CameraStyle.zoomPadding, 4)
        XCTAssertEqual(CameraStyle.zoomGap, 4)
        XCTAssertEqual(CameraStyle.zoomPillHitOutset, 4)
        XCTAssertEqual(CameraStyle.zoomPillMinWidth + 2 * CameraStyle.zoomPillHitOutset, CameraStyle.minHitTarget)
        XCTAssertLessThan(CameraStyle.disabledOpacity, 0.5)
    }

    func testOnlyALongDownwardSwipeCloses() {
        XCTAssertTrue(CameraStyle.isDismissSwipe(CGSize(width: 10, height: 160)))
        XCTAssertFalse(CameraStyle.isDismissSwipe(CGSize(width: 0, height: 60)), "too short")
        XCTAssertFalse(CameraStyle.isDismissSwipe(CGSize(width: 200, height: 150)), "more sideways than down")
        XCTAssertFalse(CameraStyle.isDismissSwipe(CGSize(width: 0, height: -200)), "upwards")
    }
}

/// MSGR-31.2-IOS (AC5): nothing in the camera module can write to the photo library — no source names the library's
/// write APIs — so the counting-library tests are not just a stub that nothing could have moved.
final class CameraPhotoLibraryTests: XCTestCase {
    func testNoCameraSourceReachesThePhotoLibrary() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MsgrCameraFeature", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: sources.path).filter { $0.hasSuffix(".swift") }
        XCTAssertGreaterThan(files.count, 5, "the sweep found no sources")
        let banned = [
            "PHPhotoLibrary", "PHAssetCreationRequest", "PHAssetChangeRequest", "UIImageWriteToSavedPhotosAlbum",
        ]
        for file in files {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            for name in banned {
                XCTAssertFalse(text.contains(name), "\(file) names \(name)")
            }
        }
    }
}
