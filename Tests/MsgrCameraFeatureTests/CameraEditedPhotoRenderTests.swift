import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-11.236-IOS: the review preview's render (`CameraEditedPhoto.render`) — a render whose request was superseded
/// (its `.task(id:)` cancelled by a key change) is never handed back, the cancellation reaches the detached render,
/// and the current, identity and failed-flatten paths are unchanged. Ordering is forced by a renderer that blocks on a
/// semaphore after signalling that it started; nothing here sleeps.
@MainActor
final class CameraEditedPhotoRenderTests: XCTestCase {
    private typealias Key = CameraEditedPhoto.RenderKey

    func testCancelledRenderIsNotApplied() async throws {
        let image = try CameraEditFixture.image(width: 40, height: 20)
        let gate = BlockingRenderer()
        let task = Task { await CameraEditedPhoto.render(image, key: Key(turns: 1, crop: nil), renderer: gate.render) }
        await fulfillment(of: [gate.started], timeout: 5)
        task.cancel()
        gate.release()
        let result = await task.value
        XCTAssertNil(result, "a render whose request was cancelled must not be handed back")
    }

    func testCancellationReachesTheDetachedRender() async throws {
        let image = try CameraEditFixture.image(width: 40, height: 20)
        let gate = BlockingRenderer()
        let task = Task { await CameraEditedPhoto.render(image, key: Key(turns: 1, crop: nil), renderer: gate.render) }
        await fulfillment(of: [gate.started], timeout: 5)
        task.cancel()
        gate.release()
        _ = await task.value
        XCTAssertFalse(gate.timedOut, "the blocked render was never released")
        XCTAssertEqual(gate.sawCancellation, true, "cancelling the caller must cancel the detached render")
    }

    func testCurrentRenderIsAppliedWithItsKey() async throws {
        let image = try CameraEditFixture.image(width: 40, height: 20)
        let key = Key(turns: 1, crop: nil)
        let rendered = await CameraEditedPhoto.render(image, key: key)
        let result = try XCTUnwrap(rendered)
        let expected = try CameraEditFlattener.render(image, edits: CameraEditList(quarterTurns: 1, crop: .original))
        XCTAssertEqual(result.key, key)
        XCTAssertEqual(result.image.width, expected.width)
        XCTAssertEqual(result.image.height, expected.height)
        XCTAssertEqual(try CameraEditFixture.corners(of: result.image), try CameraEditFixture.corners(of: expected))
    }

    func testIdentityKeyReturnsTheDecode() async throws {
        let image = try CameraEditFixture.image(width: 40, height: 20)
        let calls = CallCounter()
        let renderer: @Sendable (CGImage, CameraEditList) throws -> CGImage = { drawn, _ in
            calls.increment()
            return drawn
        }
        for key in [Key(turns: 0, crop: nil), Key(turns: 0, crop: .original)] {
            let rendered = await CameraEditedPhoto.render(image, key: key, renderer: renderer)
            let result = try XCTUnwrap(rendered)
            XCTAssertTrue(result.image === image, "an identity key must show the decode itself")
            XCTAssertEqual(result.key, key)
        }
        XCTAssertEqual(calls.count, 0)
    }

    func testFailedFlattenFallsBackToTheDecode() async throws {
        let image = try CameraEditFixture.image(width: 40, height: 20)
        let key = Key(turns: 1, crop: nil)
        let rendered = await CameraEditedPhoto.render(image, key: key) { _, _ in
            throw CameraEditFlattenError.encodeFailed
        }
        let result = try XCTUnwrap(rendered)
        XCTAssertTrue(result.image === image)
        XCTAssertEqual(result.key, key)
    }
}

/// A renderer that fulfils `started`, then blocks until `release()` (bounded), then records whether its own task was
/// cancelled and returns its input unchanged.
private final class BlockingRenderer: @unchecked Sendable {
    let started = XCTestExpectation(description: "render started")
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var cancelled: Bool?
    private var expired = false

    var sawCancellation: Bool? {
        lock.withLock { cancelled }
    }

    var timedOut: Bool {
        lock.withLock { expired }
    }

    func release() {
        semaphore.signal()
    }

    func render(_ image: CGImage, _: CameraEditList) throws -> CGImage {
        started.fulfill()
        let waited = semaphore.wait(timeout: .now() + 5)
        let isCancelled = Task.isCancelled
        lock.withLock {
            expired = waited == .timedOut
            cancelled = isCancelled
        }
        return image
    }
}

/// A lock-protected call count.
private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int {
        lock.withLock { value }
    }

    func increment() {
        lock.withLock { value += 1 }
    }
}
