import XCTest

@MainActor
final class RelayoutSettlingTests: XCTestCase {
    private final class Clock {
        var time: TimeInterval = 0
        func now() -> TimeInterval {
            time
        }
    }

    private let list = CGRect(x: 0, y: 100, width: 393, height: 600)

    private func layout(_ frames: [CGRect], indices: [Int] = [40]) -> RelayoutLayout {
        RelayoutLayout(list: list, messageFrames: frames, mixedIndices: indices, stabilityFrames: [.zero])
    }

    func testRepeatedEmptySnapshotsCannotEstablishSettling() {
        let clock = Clock()
        let empty = layout([], indices: [])
        let result = RelayoutSettling.wait(timeout: 1, now: clock.now) {
            clock.time += 0.1
            return empty
        }
        XCTAssertNil(result.settled)
        XCTAssertNotNil(result.firstEmpty)
        XCTAssertGreaterThanOrEqual(clock.time, 1)
    }

    func testStableRenderedSnapshotsReturnTheExactQualifyingSnapshot() {
        let clock = Clock()
        var reads = 0
        let result = RelayoutSettling.wait(now: clock.now) {
            reads += 1
            clock.time += 0.1
            return self.layout([self.list], indices: [40, 40])
        }
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(result.settled?.mixedIndices, [40, 40], "duplicate evidence must survive settling")
        XCTAssertEqual(result.settled?.duplicates, [40])
        XCTAssertNil(result.firstEmpty)
    }

    func testEmptyThenStableRenderingRetainsFirstEmptyAndResetsStability() {
        let clock = Clock()
        var reads = 0
        let result = RelayoutSettling.wait(now: clock.now) {
            reads += 1
            clock.time += 0.1
            return self.layout(reads == 2 ? [] : [self.list], indices: reads == 2 ? [] : [40])
        }
        XCTAssertEqual(reads, 5)
        XCTAssertEqual(result.settled?.mixedIndices, [40])
        XCTAssertEqual(result.firstEmpty?.elapsed, 0.2)
    }

    func testMissingAndInsufficientCoverageExpireWithBoundedHistory() {
        let clock = Clock()
        var reads = 0
        let result = RelayoutSettling.wait(timeout: UIWait.standard, now: clock.now) {
            reads += 1
            clock.time += 0.1
            return reads.isMultiple(of: 2) ? nil : self.layout([CGRect(x: 0, y: 100, width: 393, height: 20)])
        }
        XCTAssertNil(result.settled)
        XCTAssertEqual(result.history.count, 20)
        XCTAssertGreaterThanOrEqual(clock.time, 5)
    }

    func testReadCompletingAfterDeadlineCannotSucceed() {
        let clock = Clock()
        var reads = 0
        let result = RelayoutSettling.wait(timeout: 1, now: clock.now) {
            reads += 1
            clock.time += reads == 3 ? 2 : 0.1
            return self.layout([self.list])
        }
        XCTAssertEqual(reads, 3)
        XCTAssertNil(result.settled)
    }

    func testAnOversizedPartiallyVisibleBubbleProvidesRenderedCoverage() {
        let clock = Clock()
        let oversized = CGRect(x: 0, y: -200, width: 393, height: 1200).intersection(list)
        let result = RelayoutSettling.wait(now: clock.now) {
            clock.time += 0.1
            return self.layout([oversized])
        }
        XCTAssertNotNil(result.settled)
    }

    func testComposerGeometryChangesResetStability() {
        let clock = Clock()
        var reads = 0
        let result = RelayoutSettling.wait(now: clock.now) {
            reads += 1
            clock.time += 0.1
            var sample = self.layout([self.list])
            sample.stabilityFrames = [CGRect(x: 0, y: reads < 3 ? 400 : 700, width: 393, height: 44)]
            return sample
        }
        XCTAssertEqual(reads, 5)
        XCTAssertNotNil(result.settled)
    }

    func testZeroWidthListOrZeroAreaFrameCannotQualifyAsDrawn() {
        for zeroWidthList in [true, false] {
            let clock = Clock()
            let result = RelayoutSettling.wait(timeout: 1, now: clock.now) {
                clock.time += 0.1
                var sample = self.layout([CGRect(x: 0, y: 100, width: 0, height: 600)])
                if zeroWidthList {
                    sample.list.size.width = 0
                }
                return sample
            }
            XCTAssertNil(result.settled)
        }
    }
}
