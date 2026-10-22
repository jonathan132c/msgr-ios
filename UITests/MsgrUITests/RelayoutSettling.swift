import Foundation

/// One deadline and one snapshot sequence for relayout assertions; empty geometry cannot establish settling.
enum RelayoutSettling {
    struct Sample {
        let elapsed: TimeInterval
        let layout: RelayoutLayout?

        var summary: String {
            "t=\(elapsed): \(layout?.summary ?? "snapshot unavailable")"
        }
    }

    struct Result {
        let settled: RelayoutLayout?
        let last: RelayoutLayout?
        let firstEmpty: Sample?
        let history: [Sample]
    }

    static func wait(
        timeout: TimeInterval = 15,
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        snapshot: () -> RelayoutLayout?
    ) -> Result {
        let started = now()
        let deadline = started + timeout
        var history: [Sample] = []
        var firstEmpty: Sample?
        var previous: Key?
        var agreeing = 0
        var last: RelayoutLayout?
        while now() < deadline {
            let layout = snapshot()
            let readAt = now()
            let sample = Sample(elapsed: readAt - started, layout: layout)
            history.append(sample)
            if history.count > 20 {
                history.removeFirst()
            }
            if let layout, layout.messageFrames.isEmpty, firstEmpty == nil {
                firstEmpty = sample
            }
            last = layout
            guard readAt < deadline else { break }
            guard let layout, layout.list.width > 0, layout.list.height > 0,
                  layout.messageFrames.contains(where: { $0.width > 0 && $0.height > 0 }),
                  layout.largestUncoveredGap < layout.list.height * ConversationRelayoutScreen.blankFraction
            else {
                agreeing = 0
                previous = nil
                continue
            }
            let key = Key(layout)
            agreeing = previous == key ? agreeing + 1 : 1
            previous = key
            if agreeing >= 3 {
                return Result(settled: layout, last: layout, firstEmpty: firstEmpty, history: history)
            }
        }
        return Result(settled: nil, last: last, firstEmpty: firstEmpty, history: history)
    }

    private struct Key: Equatable {
        let geometry: [CGFloat]
        let indices: [Int]

        init(_ layout: RelayoutLayout) {
            let frames = layout.messageFrames.sorted {
                [$0.minY, $0.minX, $0.width, $0.height].lexicographicallyPrecedes(
                    [$1.minY, $1.minX, $1.width, $1.height]
                )
            }
            let rects = [layout.list] + layout.stabilityFrames + frames
            geometry = rects.flatMap { [$0.minX, $0.minY, $0.width, $0.height] }
                .map { ($0 * 2).rounded() / 2 }
            indices = layout.mixedIndices.sorted()
        }
    }
}
