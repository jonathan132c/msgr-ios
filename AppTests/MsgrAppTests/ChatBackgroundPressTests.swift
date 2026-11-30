@testable import MsgrConversationFeature
import SwiftUI
import UIKit
import XCTest

@MainActor
final class ChatBackgroundPressTests: XCTestCase {
    func testTouchDownDefersShapeTestingUntilRecognition() throws {
        try withPressProbe { probe, press in
            probe.bubbles = [.init(frame: probe.bounds, shape: UnqueriedShape())]
            XCTAssertTrue(probe.gestureRecognizer(press, shouldReceive: StationaryTouch()))
        }
    }

    private struct UnqueriedShape: Shape {
        func path(in _: CGRect) -> Path {
            XCTFail("Touch-down evaluated a bubble shape before a long press was recognized")
            return Path()
        }
    }

    func testAStationaryHoldThatStartsOnARemovedBubbleCannotOpenBackgroundOptions() throws {
        try withPressProbe { probe, press in
            let accepted = probe.gestureRecognizer(press, shouldReceive: StationaryTouch())
            probe.bubbles = []

            XCTAssertFalse(
                accepted && probe.gestureRecognizerShouldBegin(StationaryPress()),
                "A hold that began on a bubble opened wallpaper controls after the bubble disappeared."
            )
        }
    }

    func testAStationaryHoldInTheGutterCannotBeginWhenABubbleMovesUnderIt() throws {
        try withPressProbe { probe, press in
            let bubble = probe.bubbles
            probe.bubbles = []
            let recognition = StationaryPress()
            XCTAssertTrue(probe.gestureRecognizer(press, shouldReceive: StationaryTouch()))
            XCTAssertTrue(probe.gestureRecognizerShouldBegin(recognition))

            probe.bubbles = bubble

            XCTAssertFalse(probe.gestureRecognizerShouldBegin(recognition), "The bubble now covers the held point.")
        }
    }

    func testSecondFingerOnABubbleDoesNotReplaceAPendingGutterHold() throws {
        try withPressProbe { probe, press in
            probe.bubbles = [.init(frame: CGRect(x: 100, y: 20, width: 80, height: 40), shape: Rectangle())]
            XCTAssertTrue(probe.gestureRecognizer(press, shouldReceive: StationaryTouch()))

            let secondFinger = StationaryTouch()
            secondFinger.point = CGPoint(x: 120, y: 40)
            XCTAssertFalse(probe.gestureRecognizer(press, shouldReceive: secondFinger))
            XCTAssertTrue(probe.gestureRecognizerShouldBegin(StationaryPress()), "The original gutter hold was lost")
        }
    }

    private func withPressProbe(
        _ check: (ScrollDragProbe.ProbeView, UIGestureRecognizer) -> Void
    ) throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let scroll = UIScrollView(frame: window.bounds)
        window.addSubview(scroll)

        let probe = ScrollDragProbe.ProbeView(frame: scroll.bounds)
        probe.onBackgroundPress = {}
        scroll.addSubview(probe)
        let press = try XCTUnwrap(scroll.gestureRecognizers?.first { $0.delegate === probe })
        probe.bubbles = [.init(frame: CGRect(x: 20, y: 20, width: 80, height: 40), shape: Rectangle())]

        withExtendedLifetime(window) { check(probe, press) }
    }

    private final class StationaryTouch: UITouch {
        var point = CGPoint(x: 40, y: 40)

        override func location(in _: UIView?) -> CGPoint {
            point
        }
    }

    private final class StationaryPress: UILongPressGestureRecognizer {
        override func location(in _: UIView?) -> CGPoint {
            CGPoint(x: 40, y: 40)
        }
    }
}
