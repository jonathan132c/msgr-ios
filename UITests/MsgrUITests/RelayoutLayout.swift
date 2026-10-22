import CoreGraphics
import Foundation

struct RelayoutLayout {
    var list: CGRect
    /// Every bubble / system line frame that intersects the list, clipped to it.
    var messageFrames: [CGRect]
    /// The mixed-history indices whose body or system line intersects the list, in snapshot order (duplicates kept).
    var mixedIndices: [Int]
    /// Composer, header, keyboard and window geometry from this same accessibility snapshot.
    var stabilityFrames: [CGRect] = []

    var visibleMixed: Set<Int> {
        Set(mixedIndices)
    }

    /// Indices laid out more than once in this one layout.
    var duplicates: [Int] {
        var seen = Set<Int>()
        return mixedIndices.filter { !seen.insert($0).inserted }
    }

    /// The tallest stretch of the list (top edge, gaps between messages, bottom edge) that no message covers. A blank
    /// viewport makes it the whole list height.
    var largestUncoveredGap: CGFloat {
        let spans = messageFrames.map { $0.intersection(list) }.filter { $0.width > 0 && $0.height > 0 }
            .map { ($0.minY, $0.maxY) }.sorted { $0.0 < $1.0 }
        var cursor = list.minY
        var largest: CGFloat = 0
        for (top, bottom) in spans {
            largest = max(largest, top - cursor)
            cursor = max(cursor, bottom)
        }
        return max(largest, list.maxY - cursor)
    }

    var summary: String {
        let sorted = visibleMixed.sorted()
        let range = sorted.first.map { "\($0)…\(sorted.last ?? $0)" } ?? "none"
        return "list \(list.integral) messages \(messageFrames.count) mixed \(range) "
            + "gap \(Int(largestUncoveredGap)) duplicates \(duplicates)"
    }
}
