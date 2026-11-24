#if canImport(AppKit)
    import AppKit
    import MsgrDesign
    @testable import MsgrStoriesFeature
    import SwiftUI
    import XCTest

    /// MSGR-11.176-IOS: the New custom list editor drawn in an AppKit window at the artboard's 390 x 844 and read back
    /// through the hosting view's in-process accessibility tree (AddMembersRenderInspector's technique; the two live in
    /// separate test targets with no shared support target, so a change to the AX request or the poll belongs in both):
    /// a failed people read shows its error and Retry, never "No one to add yet", and a failed save is drawn in the
    /// fixed band under the header — measured on screen, above the List name card — however long the People list is.
    @MainActor
    final class StoryListEditorRenderTests: XCTestCase {
        private static let screen = CGSize(width: 390, height: 844)
        /// How long an element may take to reach the tree once the host is laid out (the tree publishes no change
        /// signal of its own, so the condition itself is the signal).
        private static let deadline: Duration = .seconds(5)
        /// Forty 48 pt rows: far taller than the 844 pt screen.
        /// Nonisolated so the `@Sendable` listPeople seam can return it.
        private nonisolated static let manyPeople = (0 ..< 40).map {
            StoryListPerson(id: "h-\($0)", name: "Person \($0)")
        }

        func testAFailedPeopleReadShowsTheErrorAndRetryNotTheEmptyState() async throws {
            let seams = StoryComposeSeams(post: { _ in }, listPeople: { throw StoryPostFailure.unavailable })
            let editor = StoryListEditorModel(seams: seams) { _ in }
            await editor.load()

            let hosted = try Hosted(editor)
            defer { hosted.close() }

            let error = await hosted.waitFor("story-list-editor-people-error")
            XCTAssertNotNil(error, "the failed read is said")
            let retry = await hosted.waitFor("story-list-editor-people-retry")
            XCTAssertNotNil(retry, "with a way to read again")
            XCTAssertNil(hosted.element("story-list-editor-empty"), "never \"No one to add yet\"")
        }

        func testASaveFailureIsDrawnOnScreenUnderTheHeaderAboveALongPeopleList() async throws {
            let seams = StoryComposeSeams(post: { _ in }, listPeople: { Self.manyPeople })
            let editor = StoryListEditorModel(seams: seams) { _ in }
            await editor.load()
            editor.name = "Close friends"
            editor.toggle("h-0")
            await editor.save()
            XCTAssertTrue(editor.saveFailed, "the default createList seam refuses")

            let hosted = try Hosted(editor)
            defer { hosted.close() }

            let nameNode = await hosted.waitFor("story-list-editor-name")
            let name = try XCTUnwrap(nameNode.flatMap(Hosted.frame(of:)), "the List name field is on screen")
            let errorNode = await hosted.waitFor("story-list-editor-error")
            let error = try XCTUnwrap(errorNode.flatMap(Hosted.frame(of:)), "the save failure is in the tree")
            XCTAssertTrue(
                hosted.windowFrame.contains(error),
                "the save failure \(error) is inside the screen \(hosted.windowFrame), not below the last person"
            )
            // AppKit screen coordinates grow upward: above the name card = a larger minY.
            XCTAssertGreaterThanOrEqual(error.minY, name.maxY, "it sits between the header and the List name card")
        }

        /// The failure line is inserted, so VoiceOver would not read it by itself; the editor announces it like the
        /// composer's postFailed (StoryComposerView). An announcement cannot be captured under `swift test` or
        /// XCUITest, so the wiring is pinned in the source.
        func testASaveFailureIsAnnounced() throws {
            let source = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/MsgrStoriesFeature/StoryListEditorView.swift")
            let text = try String(contentsOf: source, encoding: .utf8)
            XCTAssertTrue(text.contains(".onChange(of: model.saveFailed)"))
            let announcement = "AccessibilityNotification.Announcement(StoryComposerPresenter.listSaveFailed)"
            XCTAssertTrue(text.contains(announcement))
        }

        /// One production `StoryListEditorView` in a window, its accessibility tree requested.
        @MainActor
        private final class Hosted {
            let host: NSView
            private let window: NSWindow

            var windowFrame: CGRect {
                window.frame
            }

            init(_ model: StoryListEditorModel) throws {
                // SwiftUI builds its accessibility tree only once an assistive client asked for it (see
                // AddMembersRenderInspector).
                _ = NSApplication.shared.perform(
                    NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                    with: true as NSNumber,
                    with: "AXEnhancedUserInterface"
                )
                let host = NSHostingView(
                    rootView: StoryListEditorView(model: model, onCancel: {})
                        .environment(\.msgrBlockScreenshots, false)
                )
                let window = NSWindow(
                    contentRect: CGRect(origin: .zero, size: StoryListEditorRenderTests.screen),
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                window.isReleasedWhenClosed = false
                window.contentView = host
                window.orderFrontRegardless()
                host.layoutSubtreeIfNeeded()
                host.display()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "nothing drew")
                host.cacheDisplay(in: host.bounds, to: bitmap)
                self.host = host
                self.window = window
            }

            func close() {
                window.close()
            }

            /// The element `identifier`, waiting at most `deadline` for it to reach the tree; nil when it never does.
            func waitFor(_ identifier: String) async -> AnyObject? {
                let end = ContinuousClock.now + StoryListEditorRenderTests.deadline
                while true {
                    host.layoutSubtreeIfNeeded()
                    if let found = element(identifier) {
                        return found
                    }
                    guard ContinuousClock.now < end else { return nil }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }

            /// The first element whose identifier is `identifier`, breadth first, read now.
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

            /// The element's on-screen frame (AppKit screen coordinates), read by dynamic dispatch like the tree.
            static func frame(of node: AnyObject) -> CGRect? {
                node.accessibilityFrame?()
            }
        }
    }
#endif
