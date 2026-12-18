import AppKit
import Foundation

/// The hosted chat list's accessibility tree, read the way an assistive client reads it (FolderChipActionTests,
/// ChatRowScreenshotDotAccessibilityTests). SwiftUI's own tree nodes answer the NSAccessibility methods without
/// declaring the Swift protocol, so the tree is read through Objective-C dynamic dispatch. The one definition of the
/// tree walk and of the bounded poll for this test target.
@MainActor
enum HostedAccessibilityTree {
    static func identifier(of node: AnyObject) -> String? {
        node.accessibilityIdentifier?()
    }

    static func label(of node: AnyObject) -> String {
        node.accessibilityLabel?() ?? ""
    }

    static func children(of node: AnyObject) -> [AnyObject] {
        (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
    }

    /// Every node under `host`, breadth first.
    static func nodes(in host: NSView) -> [AnyObject] {
        var queue: [AnyObject] = [host]
        var seen = Set<ObjectIdentifier>()
        var all: [AnyObject] = []
        while !queue.isEmpty {
            let node = queue.removeFirst()
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            all.append(node)
            queue += children(of: node)
        }
        return all
    }

    /// The first element under `host` whose accessibility identifier is `identifier`, breadth first.
    static func element(_ identifier: String, in host: NSView) -> AnyObject? {
        nodes(in: host).first { self.identifier(of: $0) == identifier }
    }

    /// Waits (at most 3 s) for the `identifier` element to appear in `host`'s tree and satisfy `condition`, re-laying
    /// the host out and re-reading the tree each time the main run loop has turned. The tree publishes no change
    /// signal of its own, so the condition itself is the signal: returns as soon as it holds, `false` at the deadline.
    static func waitForElement(
        _ identifier: String, in host: NSView, where condition: (AnyObject) -> Bool = { _ in true }
    ) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if let node = element(identifier, in: host), condition(node) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}
