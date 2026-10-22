import CoreGraphics
@testable import MsgrConversationFeature
import XCTest

@MainActor
final class ConversationSentinelGeometryTests: XCTestCase {
    private let owner = ConversationScrollCoordinator()

    func testAParentProjectionPreservesSignedPaddingAndCoordinateTranslation() throws {
        let viewport = CGRect(x: 0, y: 0, width: 402, height: 646)
        let footer = CGRect(x: 16, y: 633, width: 370, height: 1)
        let sample = try XCTUnwrap(project(viewport, footer).sample)
        XCTAssertEqual(sample.viewportHeight, 646)
        XCTAssertEqual(sample.distanceToBottom, -12, "the footer is before padding; never subtract padding again")
        let shifted = try XCTUnwrap(project(viewport.offsetBy(dx: 20, dy: 100), footer.offsetBy(dx: 20, dy: 100))
            .sample)
        XCTAssertEqual(shifted, sample)
        XCTAssertEqual(project(viewport, CGRect(x: 16, y: 50, width: 370, height: 1)).sample?.distanceToBottom, -595)
    }

    func testMissingForeignDuplicateAndInvalidGeometryNeverManufactureSamples() {
        let viewport = CGRect(x: 0, y: 0, width: 402, height: 646)
        for state: ConversationSentinelProjection.State in [.missing, .foreign, .duplicate] {
            XCTAssertNil(ConversationSentinelProjection(
                owner: ObjectIdentifier(owner),
                viewport: viewport,
                sentinel: state == .missing ? nil : CGRect(x: 16, y: 633, width: 370, height: 1),
                state: state
            ).sample)
        }
        XCTAssertNil(project(.zero, .zero).sample)
        let footer = CGRect(x: 16, y: 633, width: 370, height: 1)
        XCTAssertNil(project(CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 646), footer).sample)
        XCTAssertNil(project(viewport, CGRect(x: CGFloat.nan, y: 633, width: 370, height: 1)).sample)
        let delivery = ConversationSentinelDelivery()
        XCTAssertTrue(delivery.accepts(nil, for: owner))
        XCTAssertFalse(delivery.accepts(nil, for: owner))
        let sample = project(viewport, CGRect(x: 16, y: 689, width: 370, height: 1)).sample
        XCTAssertTrue(delivery.accepts(sample, for: owner))
        XCTAssertFalse(delivery.accepts(sample, for: owner))
        let replacement = ConversationScrollCoordinator()
        XCTAssertTrue(delivery.accepts(sample, for: replacement))
        delivery.reset()
        XCTAssertNil(owner.state.last)
        XCTAssertNil(replacement.state.last, "reset alone sends no observation")
        XCTAssertTrue(delivery.accepts(sample, for: replacement))
    }

    func testTheExistingFortyFourPointPolicyUsesTheProjectedDistanceAndViewport() throws {
        let viewport = CGRect(x: 0, y: 0, width: 402, height: 646)
        let within = try XCTUnwrap(project(viewport, CGRect(x: 16, y: 689, width: 370, height: 1)).sample)
        let beyond = try XCTUnwrap(project(viewport, CGRect(x: 16, y: 690, width: 370, height: 1)).sample)
        var near = ConversationScrollState(bottomTolerance: 44)
        var history = ConversationScrollState(bottomTolerance: 44)
        _ = near.observe(within); _ = history.observe(beyond)
        XCTAssertTrue(near.isAtBottom)
        XCTAssertFalse(history.isAtBottom)
        let resized = try XCTUnwrap(project(
            CGRect(x: 0, y: 0, width: 402, height: 345),
            CGRect(x: 16, y: 689, width: 370, height: 1)
        ).sample)
        XCTAssertEqual(near.observe(resized), .followToBottom)
        XCTAssertEqual(history.observe(resized), .none)
    }

    private func project(_ viewport: CGRect, _ sentinel: CGRect) -> ConversationSentinelProjection {
        ConversationSentinelProjection(
            owner: ObjectIdentifier(owner),
            viewport: viewport,
            sentinel: sentinel,
            state: .present
        )
    }
}
