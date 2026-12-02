@testable import MsgrAppShell
import MsgrDesign
import UIKit
import XCTest

@MainActor
final class TabBarPressObserverTests: XCTestCase {
    func testSettledTabFillFollowsAppearanceWhileHeld() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.overrideUserInterfaceStyle = .light
        window.isHidden = false
        defer { window.isHidden = true }
        let item = UIView(frame: CGRect(x: 0, y: 0, width: 80, height: 50))
        window.rootViewController?.view.addSubview(item)
        let paint = MsgrNativePressPaint.attached(to: item, identifier: "tab-calls")
        let layer = try XCTUnwrap(paint.layer as? CAShapeLayer)
        paint.isPressed = true
        defer { paint.isPressed = false }
        let held = item.bounds.insetBy(dx: -1, dy: -1)
        let raised = MsgrColor.dynamicUIColor(MsgrColor.raised)
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            let expected = raised.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).cgColor
            let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                MainActor.assumeIsolated {
                    layer.path?.boundingBoxOfPath == held && layer.opacity == 1 && layer.fillColor == expected
                }
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 3), .completed, "held fill for \(style)")
        }
    }

    func testTapBeforeFirstDisplayCallbackPaintsAndThenRestoresTheItem() throws {
        let observer = TabBarPressObserver(target: nil, action: nil)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 80, height: 50))
        let item = UIView(frame: window.bounds)
        window.addSubview(item)
        defer { item.removeFromSuperview() }

        observer.beginPress(on: item, identifier: "tab-calls")
        let paint = try XCTUnwrap(item.subviews.first as? MsgrNativePressPaint)
        let layer = try XCTUnwrap(paint.layer as? CAShapeLayer)
        let held = try XCTUnwrap(layer.path).boundingBoxOfPath
        XCTAssertGreaterThan(layer.opacity, 0)
        XCTAssertLessThan(held.minX, item.bounds.minX)
        XCTAssertGreaterThan(held.maxX, item.bounds.maxX)
        // No run loop turn between touch-down and touch-up.
        observer.endPress()
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertGreaterThan(layer.opacity, 0)
            XCTAssertEqual(layer.path?.boundingBoxOfPath, held)
        }
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "opacity == 0"), object: layer)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 3), .completed, "tap release restored the layer")
        XCTAssertEqual(layer.path?.boundingBoxOfPath, item.bounds)
    }

    func testPressingNextTabDuringReleaseKeepsBothPaintViewsOnTheirOwnItems() throws {
        let observer = TabBarPressObserver(target: nil, action: nil)
        let calls = UIView(frame: CGRect(x: 0, y: 0, width: 80, height: 50))
        let chats = UIView(frame: CGRect(x: 80, y: 0, width: 72, height: 50))
        observer.beginPress(on: calls, identifier: "tab-calls")
        let outgoing = try XCTUnwrap(calls.subviews.first as? MsgrNativePressPaint)
        XCTAssertTrue(outgoing.isPressed)
        // Both inputs occur in one main-actor turn, before the release spring can finish.
        observer.endPress()
        observer.beginPress(on: chats, identifier: "tab-chats")
        let incoming = try XCTUnwrap(chats.subviews.first as? MsgrNativePressPaint)
        XCTAssertTrue(outgoing.superview === calls)
        XCTAssertFalse(outgoing.isPressed)
        XCTAssertEqual(outgoing.frame, calls.bounds)
        XCTAssertTrue(incoming.isPressed)
        XCTAssertEqual(incoming.frame, chats.bounds)
        observer.endPress()
        observer.beginPress(on: calls, identifier: "tab-calls")
        XCTAssertTrue(outgoing.isPressed)
        XCTAssertFalse(incoming.isPressed)
        XCTAssertEqual(calls.subviews.count, 1)
    }
}
