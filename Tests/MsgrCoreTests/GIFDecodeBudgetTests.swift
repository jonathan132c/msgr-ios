@testable import MsgrCore
import XCTest

/// MSGR-5.15-IOS: the decoded-GIF memory arithmetic both the sender and the conversation screen size frames by.
final class GIFDecodeBudgetTests: XCTestCase {
    func testTheLimitsAreExplicit() {
        XCTAssertEqual(GIFDecodeBudget.maxCanvasEdge, 8192)
        XCTAssertEqual(GIFDecodeBudget.maxFrames, 600)
        XCTAssertEqual(GIFDecodeBudget.maxDecodedBytes, 64 * 1_048_576)
        XCTAssertEqual(GIFDecodeBudget.maxSendDecodedBytes, 256 * 1_048_576)
    }

    func testASmallGIFKeepsItsOwnSize() {
        XCTAssertEqual(
            GIFDecodeBudget.longEdge(width: 1, height: 1, frames: 2, maxPixel: 1024, budget: 1_048_576),
            1
        )
        XCTAssertEqual(
            GIFDecodeBudget.longEdge(width: 480, height: 270, frames: 10, maxPixel: 1024, budget: 64 * 1_048_576),
            480
        )
    }

    /// The reviewer's case: a 1024 x 1024 canvas with 600 frames would be ~2.4 GB decoded at full size.
    func testManyLargeFramesAreDownscaledToFitTheBudget() throws {
        let budget = GIFDecodeBudget.maxDecodedBytes
        let edge = try XCTUnwrap(GIFDecodeBudget.longEdge(
            width: 1024,
            height: 1024,
            frames: 600,
            maxPixel: 1024,
            budget: budget
        ))
        XCTAssertLessThan(edge, 1024)
        XCTAssertGreaterThan(edge, 100, "the downscale overshot")
        XCTAssertLessThanOrEqual(600 * GIFDecodeBudget.frameBytes(width: 1024, height: 1024, longEdge: edge), budget)
        XCTAssertGreaterThan(
            600 * GIFDecodeBudget.frameBytes(width: 1024, height: 1024, longEdge: edge + 8),
            budget,
            "the edge is far below what the budget allows"
        )
    }

    func testTheEdgeNeverExceedsMaxPixel() {
        XCTAssertEqual(
            GIFDecodeBudget.longEdge(width: 4000, height: 2000, frames: 1, maxPixel: 2048, budget: 256 * 1_048_576),
            2048
        )
    }

    func testAnOversizedOrEmptyCanvasIsRefused() {
        XCTAssertNil(GIFDecodeBudget.longEdge(width: 8193, height: 1, frames: 1, maxPixel: 1024, budget: 1 << 30))
        XCTAssertNil(GIFDecodeBudget.longEdge(width: 1, height: 9000, frames: 1, maxPixel: 1024, budget: 1 << 30))
        XCTAssertNil(GIFDecodeBudget.longEdge(width: 0, height: 10, frames: 1, maxPixel: 1024, budget: 1 << 30))
        XCTAssertNil(GIFDecodeBudget.longEdge(width: 10, height: 10, frames: 0, maxPixel: 1024, budget: 1 << 30))
        XCTAssertNil(GIFDecodeBudget.longEdge(width: 10, height: 10, frames: 600, maxPixel: 1024, budget: 600))
    }
}
