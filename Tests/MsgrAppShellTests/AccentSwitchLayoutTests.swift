import AppKit
@testable import MsgrChatsFeature
@testable import MsgrConversationFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-27.7-IOS AC6 for the four switches that were system `Toggle`s before this change — Mark as verified (Safety
/// number), View once (attachment preview), the invite-link / Admin approval switches (Group info) and New group's
/// Admin approval — and now draw `MsgrAccentSwitchStyle`. Recorded before the change: each was the system switch, a
/// fixed 51 × 31 pt `UISwitch` trailing its row and vertically centred in the caller's 44 pt `minHitTarget` frame, and
/// ONLY that 51 × 31 frame took taps (a tap on the label, beside the switch or in the row's band above / below it did
/// nothing). Each surface's switch is drawn with its own style constant and its call site's modifiers, and its drawn
/// frame, its row frame and its hit region (real clicks into a window) are asserted equal to those recorded values.
@MainActor
final class AccentSwitchLayoutTests: XCTestCase {
    /// The pre-change system switch: `UISwitch`'s fixed size.
    private static let recordedSwitch = CGSize(width: 51, height: 31)
    private static let rowSize = CGSize(width: 350, height: 44)
    /// Where the recorded switch sat in that row: trailing, vertically centred.
    private static let recordedFrame = CGRect(
        x: rowSize.width - recordedSwitch.width, y: (rowSize.height - recordedSwitch.height) / 2,
        width: recordedSwitch.width, height: recordedSwitch.height
    )
    private static let slack: CGFloat = 1

    /// The four surfaces' switches, each as its call site builds it.
    private static let surfaces: [(String, (Binding<Bool>) -> AnyView)] = [
        ("Mark as verified", { isOn in
            AnyView(Toggle("Mark as verified", isOn: isOn)
                .toggleStyle(SafetyNumberStyle.toggleStyle)
                .frame(minHeight: SafetyNumberStyle.minHitTarget))
        }),
        ("View once", { isOn in
            AnyView(Toggle("View once", isOn: isOn)
                .font(ConversationStyle.bodyFont)
                .foregroundStyle(ConversationStyle.headerForeground)
                .toggleStyle(ConversationStyle.switchStyle)
                .frame(minHeight: ConversationStyle.minHitTarget))
        }),
        ("Invite link", { isOn in
            AnyView(Toggle(GroupInfoPresenter.inviteLinkTitle, isOn: isOn)
                .toggleStyle(GroupInfoStyle.switchStyle)
                .frame(minHeight: GroupInfoStyle.minHitTarget))
        }),
        ("Admin approval", { isOn in
            AnyView(Toggle("Admin approval", isOn: isOn)
                .font(ChatListStyle.captionFont)
                .toggleStyle(ChatListStyle.switchStyle)
                .frame(minHeight: ChatListStyle.minHitTarget))
        }),
    ]

    func testTheSharedSwitchKeepsTheSystemSwitchGeometry() {
        XCTAssertEqual(MsgrAccentSwitchStyle.switchSize, Self.recordedSwitch)
        let knobSpan = MsgrMetric.systemSwitchKnobSize + 2 * MsgrMetric.systemSwitchKnobInset
        XCTAssertEqual(knobSpan, Self.recordedSwitch.height)
    }

    func testEachSurfaceKeepsItsRowFrameAndTheRecordedSwitchFrame() throws {
        for (name, make) in Self.surfaces {
            let row = make(.constant(true))
            let fitting = AccentRender.fittingSize(row, width: Self.rowSize.width)
            XCTAssertEqual(fitting.height, 44, accuracy: Self.slack, "\(name) row height")
            for scheme in [ColorScheme.light, .dark] {
                let render = try AccentRender.draw(row, size: Self.rowSize, scheme: scheme)
                let region = CGRect(x: Self.rowSize.width / 2, y: 0, width: Self.rowSize.width / 2, height: 44)
                let track = try XCTUnwrap(render.fillBounds(in: region), "\(name): no track (\(scheme))")
                assertRect(track, Self.recordedFrame, "\(name) switch (\(scheme))")
            }
        }
    }

    func testEachSurfaceTakesTapsOnlyInsideTheRecordedSwitchFrame() {
        let frame = Self.recordedFrame
        let hit = CGPoint(x: frame.midX, y: frame.midY)
        let misses = [
            ("the label", CGPoint(x: 20, y: frame.midY)),
            ("left of the switch", CGPoint(x: frame.minX - 4, y: frame.midY)),
            ("above the switch", CGPoint(x: frame.midX, y: frame.minY - 3)),
            ("below the switch", CGPoint(x: frame.midX, y: frame.maxY + 3)),
        ]
        for (name, make) in Self.surfaces {
            for (place, miss) in misses {
                let probe = ClickProbe(test: self, name: "\(name) / \(place)")
                let window = probe.host(make(probe.binding), size: Self.rowSize)
                defer { window.close() }
                // The miss first, then the hit: events are delivered in order, so when the hit's toggle lands the
                // miss has been handled, and exactly one toggle means the miss took no tap.
                probe.click(miss, in: window, height: Self.rowSize.height)
                probe.click(hit, in: window, height: Self.rowSize.height)
                wait(for: [probe.toggled], timeout: 5)
                XCTAssertEqual(probe.writes, [true], "\(name): a tap on \(place) toggled the switch")
            }
        }
    }

    private func assertRect(_ actual: CGRect, _ expected: CGRect, _ what: String, line: UInt = #line) {
        XCTAssertEqual(actual.minX, expected.minX, accuracy: Self.slack, "\(what) x: \(actual)", line: line)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: Self.slack, "\(what) y: \(actual)", line: line)
        XCTAssertEqual(actual.width, expected.width, accuracy: Self.slack, "\(what) width: \(actual)", line: line)
        XCTAssertEqual(actual.height, expected.height, accuracy: Self.slack, "\(what) height: \(actual)", line: line)
    }
}

/// A switch binding that records every write and fulfils `toggled` on the first, plus real mouse clicks into a window.
@MainActor
private final class ClickProbe {
    let toggled: XCTestExpectation
    private(set) var writes: [Bool] = []
    private var isOn = false

    init(test: XCTestCase, name: String) {
        toggled = test.expectation(description: "\(name): the switch toggled")
        toggled.assertForOverFulfill = false
    }

    var binding: Binding<Bool> {
        Binding(get: { self.isOn }, set: { value in
            self.isOn = value
            self.writes.append(value)
            self.toggled.fulfill()
        })
    }

    func host(_ view: some View, size: CGSize) -> NSWindow {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading))
        // A titled window can become key, and only a key window hands a click to SwiftUI's controls.
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        return window
    }

    /// A left click at `point` (top-left origin, points) of the window's content.
    func click(_ point: CGPoint, in window: NSWindow, height: CGFloat) {
        guard let content = window.contentView else { return }
        let location = content.convert(
            CGPoint(x: point.x, y: content.isFlipped ? point.y : height - point.y), to: nil
        )
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { continue }
            window.sendEvent(event)
        }
    }
}
