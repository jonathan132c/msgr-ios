import AppKit
import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-11.260-IOS: a placed text item has VoiceOver equivalents of its drag and pinch — four Move actions and an
/// adjustable size (increment / decrement) — and a touch target of at least 44 pt however small its text. XCUITest has
/// no public API to run a SwiftUI custom accessibility action, so, like FolderChipActionTests, this hosts the
/// production overlay in an AppKit window, finds the item in the hosted accessibility tree by its identifier and
/// performs its actions as an assistive technology does.
@MainActor
final class CameraEditTextAccessibilityTests: XCTestCase {
    private static let stage = CGSize(width: 390, height: 300)
    private static let fitted = CGRect(origin: .zero, size: stage)

    private var base: URL?
    private var window: NSWindow?

    override func setUp() async throws {
        base = try makeTemporaryBase()
        guard CameraTextFixture.registerDisplayFont() else {
            XCTFail("\(MsgrFont.displayBold) is not registered from App/Fonts")
            return
        }
    }

    override func tearDown() async throws {
        window?.close()
        window = nil
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    // MARK: Move and resize

    func testTheItemExposesExactlyTheFourMoveActions() async throws {
        let (_, item) = try await hostItem()

        let names = actions(of: item).map(\.name)

        XCTAssertEqual(
            Set(names),
            [
                CameraSendPresenter.textItemMoveLeft, CameraSendPresenter.textItemMoveRight,
                CameraSendPresenter.textItemMoveUp, CameraSendPresenter.textItemMoveDown,
            ]
        )
        XCTAssertEqual(names.count, 4, "an action is offered twice: \(names)")
    }

    func testEachMoveActionShiftsTheCentreByTheTokenShare() async throws {
        let (model, item) = try await hostItem()
        let nudge = MsgrMetric.cameraSendEditTextNudge

        try await perform(CameraSendPresenter.textItemMoveRight, on: item, in: model) { $0.center.x > 0.5 }
        try await perform(CameraSendPresenter.textItemMoveDown, on: item, in: model) { $0.center.y > 0.5 }
        try await perform(CameraSendPresenter.textItemMoveLeft, on: item, in: model) { $0.center.x <= 0.5 + 1e-9 }
        try await perform(CameraSendPresenter.textItemMoveUp, on: item, in: model) { $0.center.y <= 0.5 + 1e-9 }

        let center = try XCTUnwrap(model.editList.texts.first?.center)
        XCTAssertEqual(center.x, 0.5, accuracy: 0.0001, "Move right then left did not cancel")
        XCTAssertEqual(center.y, 0.5, accuracy: 0.0001, "Move down then up did not cancel")
        try await perform(CameraSendPresenter.textItemMoveRight, on: item, in: model) { $0.center.x > 0.5 }
        XCTAssertEqual(try XCTUnwrap(model.editList.texts.first?.center.x), 0.5 + nudge, accuracy: 0.0001)
    }

    func testAMoveAtTheEdgeStaysInsideThePicture() async throws {
        let (model, item) = try await hostItem()
        let id = try XCTUnwrap(model.editList.texts.first?.id)
        model.moveText(id: id, to: CGPoint(x: 1, y: 0.5))

        let moved = performAction(CameraSendPresenter.textItemMoveRight, on: item)

        XCTAssertTrue(moved, "the Move right action reported that it did nothing")
        XCTAssertEqual(model.editList.texts.first?.center, CGPoint(x: 1, y: 0.5))
    }

    func testIncrementAndDecrementStepTheScaleAndClampIt() async throws {
        let (model, item) = try await hostItem()
        let step = MsgrMetric.cameraSendEditTextScaleStep

        XCTAssertTrue(adjust(item, increment: true), "the item exposes no increment")
        try await waitFor("the scale grows") { model.editList.texts.first?.scale == step }
        XCTAssertTrue(adjust(item, increment: false), "the item exposes no decrement")
        try await waitFor("the scale returns") { abs((model.editList.texts.first?.scale ?? 0) - 1) < 1e-9 }

        let id = try XCTUnwrap(model.editList.texts.first?.id)
        model.scaleText(id: id, to: CameraTextItem.maximumScale)
        _ = adjust(item, increment: true)
        XCTAssertEqual(model.editList.texts.first?.scale, CameraTextItem.maximumScale, "a step passed the maximum")
    }

    // MARK: Touch target

    func testASmallItemKeepsA44PointTarget() async throws {
        let (model, item) = try await hostItem()
        let id = try XCTUnwrap(model.editList.texts.first?.id)
        model.scaleText(id: id, to: CameraTextItem.minimumScale)
        try await waitFor("the item is laid out at its smallest") {
            host?.layoutSubtreeIfNeeded()
            return item.accessibilityFrame?() != nil
        }

        let frame = try XCTUnwrap(item.accessibilityFrame?())

        XCTAssertGreaterThanOrEqual(frame.width, MsgrMetric.minHitTarget - 0.5, "target is \(frame)")
        XCTAssertGreaterThanOrEqual(frame.height, MsgrMetric.minHitTarget - 0.5, "target is \(frame)")
    }

    // MARK: Accessibility tree

    private var host: NSView? {
        window?.contentView
    }

    private func actions(of node: AnyObject) -> [NSAccessibilityCustomAction] {
        let all = node.accessibilityCustomActions?() ?? []
        let moves: Set = [
            CameraSendPresenter.textItemMoveLeft, CameraSendPresenter.textItemMoveRight,
            CameraSendPresenter.textItemMoveUp, CameraSendPresenter.textItemMoveDown,
        ]
        return all.filter { moves.contains($0.name) }
    }

    /// Performs `name` as an assistive technology does: its handler, else its target-selector pair.
    private func performAction(_ name: String, on node: AnyObject) -> Bool {
        guard let action = (node.accessibilityCustomActions?() ?? []).first(where: { $0.name == name }) else {
            return false
        }
        if let handler = action.handler {
            return handler()
        }
        guard let target = action.target as? NSObject, let selector = action.selector else { return false }
        _ = target.perform(selector, with: action)
        return true
    }

    /// Performs `name`, then waits (bounded) for the model to show `landed`: the effect's own signal.
    private func perform(
        _ name: String, on node: AnyObject, in model: CameraSendModel, until landed: (CameraTextItem) -> Bool
    ) async throws {
        XCTAssertTrue(performAction(name, on: node), "the \"\(name)\" action is missing or did nothing")
        try await waitFor("\"\(name)\" lands in the edit list") {
            model.editList.texts.first.map(landed) ?? false
        }
    }

    private func adjust(_ node: AnyObject, increment: Bool) -> Bool {
        increment ? (node.accessibilityPerformIncrement?() ?? false) : (node.accessibilityPerformDecrement?() ?? false)
    }

    private func element(_ identifier: String, in host: NSView) -> AnyObject? {
        var queue: [AnyObject] = [host]
        var seen = Set<ObjectIdentifier>()
        while !queue.isEmpty {
            let node = queue.removeFirst()
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            if node.accessibilityIdentifier?() == identifier {
                return node
            }
            queue += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
        }
        return nil
    }

    /// Waits (at most 3 s) for `condition`, which is itself the signal: returns as soon as it holds.
    private func waitFor(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting: \(what)")
    }

    // MARK: Hosting

    /// The production overlay holding one "Hi" item at the picture's centre, scale 1, on the camera's dark stage.
    private func hostItem() async throws -> (CameraSendModel, AnyObject) {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let model = try CameraSendModel(
            destination: .chatList,
            capture: store.write(CameraEditFixture.encoded(width: 30, height: 40), kind: .photo),
            seams: CameraSendSeams(recipients: { [] }, send: { _ in CameraSendResult() }, hdDefault: { false }),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
        model.toggleTool(.addText)
        model.textDraft = "Hi"
        model.commitText()

        // SwiftUI builds its accessibility tree only once an assistive client has asked for it (see
        // FolderChipActionTests, which this host setup repeats).
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: true as NSNumber,
            with: "AXEnhancedUserInterface"
        )
        let host = NSHostingView(
            rootView: CameraEditTextOverlay(model: model, fitted: Self.fitted)
                .frame(width: Self.stage.width, height: Self.stage.height)
                .background(CameraStyle.background)
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.stage), styleMask: [.borderless], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        self.window = window
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        host.display()

        var found: AnyObject?
        try await waitFor("the item reaches the accessibility tree") {
            host.layoutSubtreeIfNeeded()
            found = element("camera-edit-text-item-0", in: host)
            return found != nil
        }
        return try (model, XCTUnwrap(found, "no camera-edit-text-item-0 in the accessibility tree"))
    }
}
