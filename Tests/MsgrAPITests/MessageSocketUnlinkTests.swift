import Foundation
@testable import MsgrAPI
import XCTest

/// MSGR-32.8-IOS: close code 4403 (msgr-server's `CLOSE_UNLINKED`, sent when this device's row was deleted) is the
/// unlink notice. It is terminal like 4409 — no reconnect, nothing to start again — while every other end keeps the
/// backoff. Over the real `URLSessionWebSocketTask` against the in-process `FakeWebSocketServer`.
final class MessageSocketUnlinkTests: XCTestCase {
    private let credential = DeviceCredential(aci: "A", deviceId: 2, password: "p")
    private var server: FakeWebSocketServer?

    override func tearDown() {
        server?.stop()
        server = nil
        super.tearDown()
    }

    private actor DelayRecorder {
        private(set) var delays: [Duration] = []

        func record(_ delay: Duration) {
            delays.append(delay)
        }
    }

    private actor EventRecorder {
        private(set) var events: [MessageSocketEvent] = []

        func record(_ event: MessageSocketEvent) {
            events.append(event)
        }
    }

    private func startServer(
        onConnect: @escaping @Sendable (FakeWebSocketServer.Connection) -> Void
    ) async throws -> URLRequest {
        let server = try FakeWebSocketServer(onConnect: onConnect, onText: { _, _ in })
        self.server = server
        let base = try await server.start()
        return try MsgrClient(baseURL: base, credential: credential).webSocketRequest()
    }

    func testCloseCode4403IsTheUnlinkNoticeAndNothingReconnects() async throws {
        let extraAttempt = expectation(description: "a second connection attempt")
        extraAttempt.isInverted = true
        let request = try await startServer(onConnect: { connection in
            if connection.index == 0 {
                connection.close(code: UInt16(MessageSocket.unlinkedCloseCode))
            } else {
                extraAttempt.fulfill()
            }
        })
        let delays = DelayRecorder()
        let events = EventRecorder()
        let unlinked = expectation(description: "the unlink notice")
        let socket = MessageSocket(
            request: request,
            sleep: { await delays.record($0) },
            jitter: ReconnectBackoff.noJitter,
            pingInterval: nil,
            onEvent: { event in
                await events.record(event)
                if event == .unlinked {
                    unlinked.fulfill()
                }
            }
        )

        await socket.start { _ in .ack }
        await fulfillment(of: [unlinked], timeout: 20)
        // Bounded proof of absence: no second attempt arrives once the loop has returned.
        await fulfillment(of: [extraAttempt], timeout: 1)

        XCTAssertEqual(MessageSocket.unlinkedCloseCode, 4403)
        let state = await socket.state
        XCTAssertEqual(state, .unlinked)
        let recorded = await events.events
        XCTAssertEqual(recorded, [.connected, .unlinked], "one notice, never a reconnect event")
        let slept = await delays.delays
        XCTAssertEqual(slept, [], "an unlinked device is never put on a backoff")
        XCTAssertEqual(server?.attempts.count, 1)

        await socket.start { _ in .ack }
        let afterRestart = await socket.state
        XCTAssertEqual(afterRestart, .unlinked, "an unlinked socket never starts again")
        await socket.stop()
        let afterStop = await socket.state
        XCTAssertEqual(afterStop, .unlinked, "stop does not turn the terminal state back into stopped")
        XCTAssertEqual(server?.attempts.count, 1)
    }

    /// The boundary: the notice is 4403 only. Another application close code and a dropped connection reconnect with
    /// the 1 s, 2 s backoff, and the 4403 that follows them is still the notice.
    func testOnly4403IsTheNoticeOther4xxxAndAbnormalEndsKeepTheirBehaviour() async throws {
        let request = try await startServer(onConnect: { connection in
            switch connection.index {
            case 0: connection.close(code: 4500)
            case 1: connection.drop()
            default: connection.close(code: UInt16(MessageSocket.unlinkedCloseCode))
            }
        })
        let delays = DelayRecorder()
        let events = EventRecorder()
        let unlinked = expectation(description: "the unlink notice")
        let socket = MessageSocket(
            request: request,
            sleep: { await delays.record($0) },
            jitter: ReconnectBackoff.noJitter,
            pingInterval: nil,
            onEvent: { event in
                await events.record(event)
                if event == .unlinked {
                    unlinked.fulfill()
                }
            }
        )

        await socket.start { _ in .ack }
        await fulfillment(of: [unlinked], timeout: 20)

        let slept = await delays.delays
        XCTAssertEqual(slept, [.seconds(1), .seconds(2)])
        let recorded = await events.events
        XCTAssertEqual(recorded.filter { $0 == .unlinked }.count, 1)
        XCTAssertFalse(recorded.contains(.replaced))
        XCTAssertEqual(recorded.filter { $0 == .disconnected }.count, 2)
    }

    func testReplaced4409IsNotTheUnlinkNotice() async throws {
        let request = try await startServer(onConnect: { $0.close(code: UInt16(MessageSocket.replacedCloseCode)) })
        let events = EventRecorder()
        let replaced = expectation(description: "replaced")
        let socket = MessageSocket(
            request: request,
            jitter: ReconnectBackoff.noJitter,
            pingInterval: nil,
            onEvent: { event in
                await events.record(event)
                if event == .replaced {
                    replaced.fulfill()
                }
            }
        )

        await socket.start { _ in .ack }
        await fulfillment(of: [replaced], timeout: 20)

        let state = await socket.state
        XCTAssertEqual(state, .replaced)
        let recorded = await events.events
        XCTAssertFalse(recorded.contains(.unlinked))
    }
}
