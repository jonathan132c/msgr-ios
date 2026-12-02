import Foundation
@testable import MsgrDesign
import SwiftUI
import XCTest

final class MsgrPressStyleTests: XCTestCase {
    func testSpringUsesDurationAndPositiveBounce() {
        XCTAssertEqual(MsgrPressMotion.duration, 0.20)
        XCTAssertEqual(MsgrPressMotion.bounce, 0.15)
        XCTAssertEqual(MsgrPressMotion.animation(reduceMotion: false), .spring(duration: 0.20, bounce: 0.15))
        XCTAssertNil(MsgrPressMotion.animation(reduceMotion: true))
    }

    func testCapsulePaintExtendsPastTheOriginalInteractionPath() {
        let label = CGRect(x: 16, y: 36, width: 172, height: 44)
        let capsule = Capsule(style: .circular)
        let rest = MsgrPressOutline(outline: capsule, outset: 0).path(in: label)
        let held = MsgrPressOutline(outline: capsule, outset: MsgrPressMotion.outset).path(in: label)
        let fillBounds = CGRect(x: 15, y: 35, width: 174, height: 46)
        XCTAssertEqual(rest, capsule.path(in: label))
        XCTAssertEqual(held, capsule.path(in: fillBounds))
        XCTAssertEqual(held.boundingRect, fillBounds)
        let overflow = [
            CGPoint(x: label.minX - 0.5, y: label.midY),
            CGPoint(x: label.maxX + 0.5, y: label.midY),
            CGPoint(x: label.midX, y: label.minY - 0.5),
            CGPoint(x: label.midX, y: label.maxY + 0.5),
        ]
        for point in overflow {
            XCTAssertFalse(rest.contains(point))
            XCTAssertTrue(held.contains(point))
        }
    }

    func testRoundedRectangleGrowsThePaintAndCornerTogether() {
        let label = CGRect(x: 16, y: 36, width: 80, height: 44)
        let outline = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let rest = MsgrPressOutline(outline: outline, outset: 0).path(in: label)
        let held = MsgrPressOutline(outline: outline, outset: MsgrPressMotion.outset).path(in: label)
        XCTAssertEqual(rest, outline.path(in: label))
        XCTAssertEqual(
            held,
            RoundedRectangle(cornerRadius: 15, style: .continuous).path(in: label.insetBy(dx: -1, dy: -1))
        )
    }

    func testRectangularScrimGrowsOnePointOnEveryEdgeAndCorner() {
        let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let rest = MsgrPressOutline(outline: Rectangle(), outset: 0).path(in: bounds)
        let held = MsgrPressOutline(outline: Rectangle(), outset: MsgrPressMotion.outset).path(in: bounds)
        XCTAssertEqual(rest.boundingRect, bounds)
        XCTAssertEqual(
            held,
            RoundedRectangle(cornerRadius: 1, style: .circular).path(in: bounds.insetBy(dx: -1, dy: -1))
        )
    }

    @MainActor
    func testDisabledControlRetainsItsRestPaint() throws {
        let rest = try renderedFill(isPressed: false, isEnabled: true)
        XCTAssertNotEqual(try renderedFill(isPressed: true, isEnabled: true), rest)
        XCTAssertEqual(try renderedFill(isPressed: true, isEnabled: false), rest)
    }

    @MainActor
    private func renderedFill(isPressed: Bool, isEnabled: Bool) throws -> Data {
        let renderer = ImageRenderer(content:
            MsgrColor.transparent
                .frame(width: 80, height: 44)
                .msgrPressFill(MsgrColor.accentFade, in: Capsule(), isPressed: isPressed)
                .disabled(!isEnabled)
                .padding(3)
        )
        let image = try XCTUnwrap(renderer.cgImage)
        let pixels = try XCTUnwrap(image.dataProvider?.data)
        return pixels as Data
    }
}
