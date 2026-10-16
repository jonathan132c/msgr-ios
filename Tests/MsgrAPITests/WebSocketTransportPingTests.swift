import Foundation
@testable import MsgrAPI
import XCTest

final class WebSocketTransportPingTests: XCTestCase {
    func testDuplicatePingFailureCompletesOnlyOnce() async {
        do {
            try await URLSessionWebSocketConnection.awaitPong { completion in
                completion(URLError(.networkConnectionLost))
                completion(URLError(.cancelled))
            }
            XCTFail("The failed ping must throw")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
    }

    func testPongThenCancellationKeepsSuccessfulResult() async throws {
        try await URLSessionWebSocketConnection.awaitPong { completion in
            completion(nil)
            completion(URLError(.cancelled))
            completion(nil)
        }
    }

    func testConcurrentDuplicateFailuresCompleteOnlyOnce() async {
        do {
            try await URLSessionWebSocketConnection.awaitPong { completion in
                DispatchQueue.concurrentPerform(iterations: 32) { _ in
                    completion(URLError(.networkConnectionLost))
                }
            }
            XCTFail("The failed ping must throw")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
    }
}
