import Foundation
import MsgrProtocol
import XCTest

final class CallAudioSessionOwnershipTests: XCTestCase {
    func testClosingAnOlderPeerCannotDeactivateANewerPeersSession() {
        let effects = AudioSessionEffects()
        let owners = CallAudioSessionOwnership(
            activate: { effects.record(true) },
            deactivate: { effects.record(false) }
        )
        let old = owners.acquire()
        let current = owners.acquire()
        owners.release(old)
        owners.release(old)
        XCTAssertEqual(effects.values, [true], "obsolete and duplicate cleanup must preserve current audio")
        owners.release(current)
        owners.release(current)
        XCTAssertEqual(effects.values, [true, false])
        let next = owners.acquire()
        XCTAssertEqual(effects.values, [true, false, true])
        owners.release(next)
        XCTAssertEqual(effects.values, [true, false, true, false])
    }

    func testConcurrentOwnershipTransitionsStayBalanced() {
        let effects = AudioSessionEffects()
        let owners = CallAudioSessionOwnership(
            activate: { effects.record(true) },
            deactivate: { effects.record(false) }
        )
        DispatchQueue.concurrentPerform(iterations: 50) { _ in
            let lease = owners.acquire()
            owners.release(lease)
        }
        let events = effects.values
        XCTAssertFalse(events.isEmpty)
        XCTAssertEqual(events.count % 2, 0)
        for index in events.indices {
            XCTAssertEqual(events[index], index % 2 == 0)
        }
    }
}

private final class AudioSessionEffects: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []
    var values: [Bool] {
        lock.withLock { recorded }
    }

    func record(_ active: Bool) {
        lock.withLock { recorded.append(active) }
    }
}
