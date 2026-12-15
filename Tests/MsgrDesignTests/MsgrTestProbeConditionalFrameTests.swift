import AppKit
import Foundation
@testable import MsgrDesign
import Observation
import SwiftUI
import XCTest

/// The flag the hosted view reads, observable so the view re-renders when a test writes it.
@MainActor @Observable
private final class ProbeFlag {
    var on = false
}

/// Counts how often the id autoclosure ran.
@MainActor
private final class IDCounter {
    var count = 0

    func nextID() -> String {
        count += 1
        return "probe"
    }
}

/// MSGR-11.270-IOS: `msgrTestFrame(_:when:)` measures a view only while its condition holds. With the condition false
/// the id is never built and nothing is recorded (no `GeometryReader` exists to run `onChange(of: frame)`); turning
/// it on records the content's own frame; turning it off forgets the entry.
@MainActor
final class MsgrTestProbeConditionalFrameTests: XCTestCase {
    private var window: NSWindow?

    override func setUp() async throws {
        MsgrTestProbe.reset()
        MsgrTestProbe.isRecording = true
    }

    override func tearDown() async throws {
        MsgrTestProbe.isRecording = false
        MsgrTestProbe.onChange = nil
        MsgrTestProbe.reset()
        window?.close()
        window = nil
    }

    private struct Host: View {
        let flag: ProbeFlag
        let counter: IDCounter

        var body: some View {
            Color.red
                .frame(width: 80, height: 40)
                .msgrTestFrame(counter.nextID(), when: flag.on)
                .msgrTestValue("host-drawn", "yes")
        }
    }

    @MainActor
    private final class Waiter {
        private let condition: @MainActor () -> Bool
        private let expectation: XCTestExpectation
        private var done = false

        init(condition: @escaping @MainActor () -> Bool, expectation: XCTestExpectation) {
            self.condition = condition
            self.expectation = expectation
        }

        func check() {
            guard !done, condition() else { return }
            done = true
            expectation.fulfill()
        }
    }

    /// Waits on the probe's own change signal, bounded.
    private func waitForProbe(_ description: String, _ condition: @escaping @MainActor () -> Bool) async {
        let expectation = expectation(description: description)
        let waiter = Waiter(condition: condition, expectation: expectation)
        MsgrTestProbe.onChange = { waiter.check() }
        waiter.check()
        await fulfillment(of: [expectation], timeout: 10)
        MsgrTestProbe.onChange = nil
    }

    func testTheFrameIsMeasuredOnlyWhileTheConditionHolds() async throws {
        let flag = ProbeFlag()
        let counter = IDCounter()
        let hosting = NSHostingView(rootView: Host(flag: flag, counter: counter).frame(width: 200, height: 100))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        self.window = window

        await waitForProbe("the host is drawn") { MsgrTestProbe.values["host-drawn"] != nil }
        XCTAssertNil(MsgrTestProbe.frames["probe"], "a frame was recorded while the condition was false")
        XCTAssertEqual(counter.count, 0, "the id was built while the condition was false")

        flag.on = true
        await waitForProbe("the frame is recorded") { MsgrTestProbe.frames["probe"] != nil }
        let frame = try XCTUnwrap(MsgrTestProbe.frames["probe"])
        XCTAssertEqual(frame.width, 80, accuracy: 0.5, "the probe does not measure the content's own width")
        XCTAssertEqual(frame.height, 40, accuracy: 0.5, "the probe does not measure the content's own height")

        flag.on = false
        await waitForProbe("the frame is forgotten") { MsgrTestProbe.frames["probe"] == nil }
        XCTAssertNil(MsgrTestProbe.frames["probe"])
    }
}
