import Foundation
import Observation
import XCTest

/// Fulfils an expectation the first time `condition` (which reads `@Observable` state) holds, re-checking on each
/// observed change rather than on a timer: tests wait on the model's own change signal, bounded, never on a sleep.
@MainActor
final class ObservationWaiter {
    private let condition: @MainActor () -> Bool
    private let expectation: XCTestExpectation
    private var done = false

    init(condition: @escaping @MainActor () -> Bool, expectation: XCTestExpectation) {
        self.condition = condition
        self.expectation = expectation
    }

    func arm() {
        guard !done else { return }
        let holds = withObservationTracking {
            condition()
        } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
        if holds {
            done = true
            expectation.fulfill()
        }
    }
}

extension XCTestCase {
    /// Waits (at most `timeout`) until `condition` holds, re-evaluated on every observed change it reads.
    @MainActor
    func waitUntil(
        _ description: String,
        timeout: TimeInterval = 1,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        let expectation = expectation(description: description)
        let waiter = ObservationWaiter(condition: condition, expectation: expectation)
        waiter.arm()
        await fulfillment(of: [expectation], timeout: timeout)
    }
}
