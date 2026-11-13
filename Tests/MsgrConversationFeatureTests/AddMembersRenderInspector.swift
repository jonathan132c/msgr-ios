#if canImport(AppKit)
    import AppKit
    import Foundation
    @testable import MsgrConversationFeature
    import MsgrDesign
    import SwiftUI
    import XCTest

    /// MSGR-6.8-IOS: one production `AddMembersView` drawn in an AppKit window, read back through the hosting view's
    /// in-process accessibility tree (FolderChipActionTests' technique), so a render test names the element it expects
    /// — a chip, a button label, an error line — and its exact copy, instead of comparing two renders' bytes (which an
    /// unrelated styling change keeps unequal while the element itself is missing).
    ///
    /// The host setup and the tree polling deliberately repeat Tests/MsgrChatsFeatureTests/FolderChipActionTests.swift
    /// (`hostChatList()`, `waitForElement(_:in:)`): the two live in separate SwiftPM test targets and no shared
    /// test-support target exists. A change to the AX request, the window or the poll belongs in both copies.
    @MainActor
    final class AddMembersRender {
        static let screen = CGSize(width: 390, height: 844)
        /// How long an element may take to reach the tree after the host is laid out (the tree publishes no change
        /// signal of its own, so the condition itself is the signal).
        static let deadline: Duration = .seconds(5)

        let host: NSView
        private let window: NSWindow

        /// Hosts `AddMembersView(model:onBack:)` exactly as the screen does, lays it out, draws it (failing the test
        /// if nothing drew), and asks SwiftUI for its accessibility tree the way an assistive client does.
        init(_ model: AddMembersModel) throws {
            // SwiftUI builds its accessibility tree only once an assistive client has asked for it; this is the
            // request such a client makes (AXEnhancedUserInterface through the informal setter, sent dynamically
            // because its typed form is deprecated). Without it the hosting view reports no children at all.
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                with: true as NSNumber,
                with: "AXEnhancedUserInterface"
            )
            let host = NSHostingView(
                rootView: AddMembersView(model: model, onBack: {}).environment(\.msgrBlockScreenshots, false)
            )
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: Self.screen),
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

        /// The element whose accessibility identifier is `identifier`, waiting (at most `deadline`) for it to reach
        /// the tree; nil when it never does.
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

        /// The first element under the host whose accessibility identifier is `identifier`, breadth first, read
        /// now (no waiting): for absence checks made once a present element proved the tree is built.
        func element(_ identifier: String) -> AnyObject? {
            var queue: [AnyObject] = [host]
            var seen = Set<ObjectIdentifier>()
            while !queue.isEmpty {
                let node = queue.removeFirst()
                guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
                if Self.identifier(of: node) == identifier {
                    return node
                }
                queue += Self.children(of: node)
            }
            return nil
        }

        /// The copy the element `identifier` reads (waiting for it as `waitFor` does): its accessibility label, else
        /// its string value, else its title — what VoiceOver speaks for a Text, a Button's title or a custom label.
        func text(_ identifier: String) async -> String? {
            guard let node = await waitFor(identifier) else { return nil }
            return Self.text(of: node)
        }

        // MARK: - Tree access

        /// SwiftUI's own tree nodes answer the NSAccessibility methods without declaring the Swift protocol, so the
        /// tree is read through Objective-C dynamic dispatch.
        private static func identifier(of node: AnyObject) -> String? {
            node.accessibilityIdentifier?()
        }

        private static func children(of node: AnyObject) -> [AnyObject] {
            (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
        }

        private static func text(of node: AnyObject) -> String? {
            for candidate in [label(of: node), stringValue(of: node), title(of: node)] {
                if let candidate, !candidate.isEmpty {
                    return candidate
                }
            }
            return nil
        }

        private static func label(of node: AnyObject) -> String? {
            guard let label = node.accessibilityLabel?() else { return nil }
            return label
        }

        private static func title(of node: AnyObject) -> String? {
            guard let title = node.accessibilityTitle?() else { return nil }
            return title
        }

        /// `accessibilityValue` is declared with three return types across AppKit's protocols, so it is sent by
        /// selector and kept only when it is a string.
        private static func stringValue(of node: AnyObject) -> String? {
            let selector = NSSelectorFromString("accessibilityValue")
            guard let object = node as? NSObject, object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue() as? String
        }
    }
#endif
