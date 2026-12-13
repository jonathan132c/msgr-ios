#if canImport(AppKit)
    import AppKit
    import Foundation
    import SwiftUI
    import XCTest

    /// MSGR-33.7-IOS: a production SwiftUI view drawn in an AppKit window and read back through the hosting view's
    /// in-process accessibility tree, so a test names the element it expects (an identifier and its label) and measures
    /// its frame, instead of comparing two renders' bytes.
    ///
    /// The host setup and the tree access deliberately repeat Tests/MsgrConversationFeatureTests/
    /// AddMembersRenderInspector.swift (`AddMembersRender`): the two live in separate SwiftPM test targets and no
    /// shared test-support target exists. A change to the AX request, the window or the poll belongs in both copies.
    @MainActor
    final class AvatarRender {
        /// How long an element may take to reach the tree after the host is laid out (the tree publishes no change
        /// signal of its own, so the condition itself is the signal).
        static let deadline: Duration = .seconds(5)

        let host: NSView
        private let window: NSWindow

        /// Hosts `view` in a borderless window of `size`, lays it out, draws it (failing the test if nothing drew) and
        /// asks SwiftUI for its accessibility tree the way an assistive client does.
        init(_ view: some View, size: CGSize = CGSize(width: 240, height: 240)) throws {
            // SwiftUI builds its accessibility tree only once an assistive client has asked for it
            // (AXEnhancedUserInterface through the informal setter, sent dynamically because its typed form is
            // deprecated). Without it the hosting view reports no children at all.
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                with: true as NSNumber,
                with: "AXEnhancedUserInterface"
            )
            let host = NSHostingView(rootView: view)
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            host.display()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "the view did not draw")
            host.cacheDisplay(in: host.bounds, to: bitmap)
            self.host = host
            self.window = window
        }

        func close() {
            window.close()
        }

        /// The element whose accessibility identifier is `identifier`, waiting (at most `deadline`) for it to reach the
        /// tree; nil when it never does.
        func waitFor(_ identifier: String) async -> AnyObject? {
            let end = ContinuousClock.now + Self.deadline
            while true {
                host.layoutSubtreeIfNeeded()
                if let found = element(identifier) {
                    return found
                }
                guard ContinuousClock.now < end else { return nil }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        /// The first element under the host whose accessibility identifier is `identifier`, breadth first, read now (no
        /// waiting): for absence checks made once a present element proved the tree is built.
        func element(_ identifier: String) -> AnyObject? {
            var queue: [AnyObject] = [host]
            var seen = Set<ObjectIdentifier>()
            while !queue.isEmpty {
                let node = queue.removeFirst()
                guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
                if node.accessibilityIdentifier?() == identifier {
                    return node
                }
                queue += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            }
            return nil
        }

        /// The element's accessibility label, or nil.
        static func label(of node: AnyObject) -> String? {
            node.accessibilityLabel?()
        }

        /// The element's frame in screen coordinates (AppKit's: the origin is the bottom-left, so `maxY` is the top
        /// edge), or nil.
        static func frame(of node: AnyObject) -> CGRect? {
            node.accessibilityFrame?()
        }
    }
#endif
