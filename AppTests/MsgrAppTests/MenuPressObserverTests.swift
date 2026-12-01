@testable import MsgrAppShell
import UIKit
import XCTest

@MainActor
final class MenuPressObserverTests: XCTestCase {
    func testContinuousSelectionOverReplyLabelPaintsTheWholeAction() throws {
        let cell = UICollectionViewCell(frame: CGRect(x: 0, y: 0, width: 220, height: 44))
        let label = UILabel(frame: CGRect(x: 12, y: 0, width: 60, height: 44))
        label.accessibilityIdentifier = "message-menu-reply"
        cell.contentView.addSubview(label)

        let (paintTarget, id) = try XCTUnwrap(MenuPressObserver.menuTarget(at: CGPoint(x: 42, y: 22), in: cell))
        XCTAssertEqual(id, "message-menu-reply")
        XCTAssertTrue(paintTarget === cell.contentView)
        XCTAssertEqual(paintTarget.bounds, cell.bounds)
    }

    func testRowPaddingResolvesTheIdentifierOnItsSiblingLabel() throws {
        let cell = UICollectionViewCell(frame: CGRect(x: 0, y: 0, width: 220, height: 44))
        let label = UILabel(frame: CGRect(x: 12, y: 0, width: 120, height: 44))
        label.accessibilityIdentifier = "msgr-menu-country-GB"
        let padding = UIView(frame: CGRect(x: 132, y: 0, width: 88, height: 44))
        cell.contentView.addSubview(label)
        cell.contentView.addSubview(padding)

        let hit = try XCTUnwrap(cell.hitTest(CGPoint(x: 216, y: 22), with: nil))
        XCTAssertTrue(hit === padding)
        let (paintTarget, id) = try XCTUnwrap(MenuPressObserver.action(at: hit))
        XCTAssertEqual(id, label.accessibilityIdentifier)
        XCTAssertTrue(paintTarget === cell.contentView)
        XCTAssertEqual(paintTarget.bounds, cell.bounds)
    }
}
