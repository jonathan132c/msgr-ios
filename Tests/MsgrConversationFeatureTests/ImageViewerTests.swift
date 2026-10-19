import CoreGraphics
import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import XCTest

/// MSGR-5.9-IOS: the image viewer's pure parts — its copy and accessibility value, its style values, and the zoom /
/// pan geometry (clamped zoom, pan only while zoomed and never past the overhang, double tap in and back to fit).
final class ImageViewerTests: XCTestCase {
    private let size = CGSize(width: 400, height: 800)

    // MARK: - Copy

    func testTheViewerCopy() {
        XCTAssertEqual(ConversationPresenter.imageLoadingText, "Loading photo")
        XCTAssertEqual(ConversationPresenter.imageLoadFailedText, "Couldn't load photo")
        XCTAssertEqual(ConversationPresenter.retryTitle, "Try again")
        XCTAssertEqual(ConversationPresenter.closeTitle, "Close")
        XCTAssertEqual(ConversationPresenter.openPhotoHint, "Opens the photo full screen")
        XCTAssertEqual(ConversationPresenter.unavailableText, "Couldn't open attachment")
    }

    func testTheZoomValueIsAWholePercentageAndSaysWhenMoved() {
        XCTAssertEqual(ConversationPresenter.imageZoomValue(scale: 1, moved: false), "Zoom 100%")
        XCTAssertEqual(ConversationPresenter.imageZoomValue(scale: 2.5, moved: false), "Zoom 250%")
        XCTAssertEqual(ConversationPresenter.imageZoomValue(scale: 1.004, moved: false), "Zoom 100%")
        XCTAssertEqual(ConversationPresenter.imageZoomValue(scale: 2.5, moved: true), "Zoom 250%, moved")
    }

    // MARK: - Style

    func testTheViewerStyle() {
        XCTAssertEqual(ConversationStyle.viewerBackground, MsgrColor.background)
        XCTAssertEqual(ConversationStyle.minHitTarget, 44, "Close and Try again are at least 44 pt")
        XCTAssertEqual(ConversationStyle.imageMinZoom, 1)
        XCTAssertEqual(ConversationStyle.imageMaxZoom, 4)
        XCTAssertEqual(ConversationStyle.imageDoubleTapZoom, 2.5)
        XCTAssertGreaterThan(ConversationStyle.imageDoubleTapZoom, ConversationStyle.imageMinZoom)
        XCTAssertLessThanOrEqual(ConversationStyle.imageDoubleTapZoom, ConversationStyle.imageMaxZoom)
    }

    // MARK: - Zoom geometry

    func testItStartsFittedAndCentred() {
        let zoom = ImageZoom()
        XCTAssertEqual(zoom.scale, 1)
        XCTAssertEqual(zoom.offset, .zero)
        XCTAssertFalse(zoom.isZoomed)
        XCTAssertFalse(zoom.isMoved)
    }

    func testPinchingIsClampedToTheZoomRange() {
        XCTAssertEqual(ImageZoom().magnified(by: 10, in: size).scale, 4)
        XCTAssertEqual(ImageZoom().magnified(by: 0.2, in: size).scale, 1)
        XCTAssertEqual(ImageZoom().magnified(by: 2, in: size).scale, 2)
    }

    func testPanningAtFitDoesNothing() {
        let panned = ImageZoom().panned(by: CGSize(width: 120, height: -80), in: size)
        XCTAssertEqual(panned, ImageZoom())
    }

    func testPanningWhileZoomedStopsAtTheOverhang() {
        let zoomed = ImageZoom(scale: 2)
        let small = zoomed.panned(by: CGSize(width: 50, height: -30), in: size)
        XCTAssertEqual(small.offset, CGSize(width: 50, height: -30))
        XCTAssertTrue(small.isMoved)
        // At 2x a 400 x 800 photo overhangs 200 pt left / right and 400 pt up / down.
        let far = zoomed.panned(by: CGSize(width: 900, height: -900), in: size)
        XCTAssertEqual(far.offset, CGSize(width: 200, height: -400))
    }

    func testZoomingOutReClampsThePanAndResetsItAtFit() {
        let panned = ImageZoom(scale: 4, offset: CGSize(width: 600, height: 0))
        XCTAssertEqual(panned.magnified(by: 0.5, in: size).offset, CGSize(width: 200, height: 0))
        XCTAssertEqual(panned.magnified(by: 0.1, in: size), ImageZoom())
    }

    func testDoubleTapZoomsInThenBackToFitAndCentred() {
        let zoomed = ImageZoom().toggled()
        XCTAssertEqual(zoomed.scale, 2.5)
        XCTAssertEqual(zoomed.offset, .zero)
        let moved = zoomed.panned(by: CGSize(width: 40, height: 40), in: size)
        XCTAssertEqual(moved.toggled(), ImageZoom(), "double tap did not reset the zoom and pan")
    }
}
