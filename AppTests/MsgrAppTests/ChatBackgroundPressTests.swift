@testable import MsgrConversationFeature
import SwiftUI
import UIKit
import XCTest

@MainActor
final class ChatBackgroundPressTests: XCTestCase {
    func testGutterHitTestingOnlyChecksMarkersInTheTouchedList() throws {
        try withPressProbe { probe, press, bubble in
            let otherList = UIScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
            probe.window?.addSubview(otherList)
            let otherBubble = ChatBackgroundBubbleBounds.Marker(frame: bubble.frame)
            otherBubble.shape = UnqueriedShape()
            otherList.addSubview(otherBubble)
            bubble.removeFromSuperview()

            XCTAssertTrue(probe.gestureRecognizer(press, shouldReceive: StationaryTouch()))
        }
    }

    private struct UnqueriedShape: Shape {
        func path(in _: CGRect) -> Path {
            XCTFail("A gutter touch queried a bubble in another list")
            return Path()
        }
    }

    func testAStationaryHoldThatStartsOnARemovedBubbleCannotOpenBackgroundOptions() throws {
        try withPressProbe { probe, press, bubble in
            let accepted = probe.gestureRecognizer(press, shouldReceive: StationaryTouch())
            bubble.removeFromSuperview()

            XCTAssertFalse(
                accepted && probe.gestureRecognizerShouldBegin(StationaryPress()),
                "A hold that began on a bubble opened wallpaper controls after the bubble disappeared."
            )
        }
    }

    func testAStationaryHoldInTheGutterCannotBeginWhenABubbleMovesUnderIt() throws {
        try withPressProbe { probe, press, bubble in
            bubble.frame.origin.x = 120
            let recognition = StationaryPress()
            XCTAssertTrue(probe.gestureRecognizer(press, shouldReceive: StationaryTouch()))
            XCTAssertTrue(probe.gestureRecognizerShouldBegin(recognition))

            bubble.frame.origin.x = 20

            XCTAssertFalse(probe.gestureRecognizerShouldBegin(recognition), "The bubble now covers the held point.")
        }
    }

    private func withPressProbe(
        _ check: (ScrollDragProbe.ProbeView, UIGestureRecognizer, ChatBackgroundBubbleBounds.Marker) -> Void
    ) throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let scroll = UIScrollView(frame: window.bounds)
        window.addSubview(scroll)

        let probe = ScrollDragProbe.ProbeView()
        probe.onBackgroundPress = {}
        scroll.addSubview(probe)
        let press = try XCTUnwrap(scroll.gestureRecognizers?.first { $0.delegate === probe })
        let bubble = ChatBackgroundBubbleBounds.Marker(frame: CGRect(x: 20, y: 20, width: 80, height: 40))
        scroll.addSubview(bubble)

        withExtendedLifetime(window) { check(probe, press, bubble) }
    }

    private final class StationaryTouch: UITouch {
        override func location(in _: UIView?) -> CGPoint {
            CGPoint(x: 40, y: 40)
        }
    }

    private final class StationaryPress: UILongPressGestureRecognizer {
        override func location(in _: UIView?) -> CGPoint {
            CGPoint(x: 40, y: 40)
        }
    }
}
