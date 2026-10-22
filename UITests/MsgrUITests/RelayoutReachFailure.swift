import XCTest

/// Saves the original exhausted-reach context without another query; AX inspection runs only in teardown.
@MainActor
final class RelayoutReachFailure {
    private var pending: [String: Any]?

    func record(target: Int, drags: Int, layout: RelayoutLayout) {
        guard pending == nil else { return }
        pending = [
            "recordedAt": Date().timeIntervalSince1970,
            "target": target,
            "drags": drags,
            "originalSummary": layout.summary,
            "visibleMixed": layout.mixedIndices,
            "list": NSCoder.string(for: layout.list),
            "messageFrames": layout.messageFrames.map { NSCoder.string(for: $0) },
        ]
    }

    func captureAfterFailure(_ app: XCUIApplication) {
        guard var evidence = pending else { return }
        pending = nil
        evidence["readBeganAt"] = Date().timeIntervalSince1970
        do {
            let root = try app.snapshot()
            evidence["nodes"] = nodes(root)
        } catch {
            evidence["queryError"] = String(describing: error)
        }
        evidence["readEndedAt"] = Date().timeIntervalSince1970
        guard let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return }
        XCTContext.runActivity(named: "Exhausted reach: teardown AX evidence") { activity in
            let attachment = XCTAttachment(string: text)
            attachment.name = "Original reach failure and teardown hierarchy"
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }
    }

    /// One coherent snapshot, including offscreen and partially intersecting rows, in native child order.
    private func nodes(_ root: any XCUIElementSnapshot) -> [[String: Any]] {
        struct Entry {
            let node: any XCUIElementSnapshot
            let parent: Int
        }
        var pending = [Entry(node: root, parent: -1)]
        var rows: [[String: Any]] = []
        while let entry = pending.popLast() {
            let index = rows.count
            let node = entry.node
            rows.append([
                "index": index,
                "parentIndex": entry.parent,
                "type": node.elementType.rawValue,
                "identifier": node.identifier,
                "label": node.label,
                "value": node.value.map { String(describing: $0) as Any } ?? NSNull(),
                "frame": NSCoder.string(for: node.frame),
            ])
            pending.append(contentsOf: node.children.reversed().map { Entry(node: $0, parent: index) })
        }
        return rows
    }
}
