import AppKit
import MsgrCore
import MsgrDesign
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// The sensitive screen the hosted composer published, signalled to the test as it arrives.
private final class PublishedComposerScreen: @unchecked Sendable {
    private let lock = NSLock()
    private var value: SensitiveScreen?
    let arrived = XCTestExpectation(description: "the composer published its sensitive-screen registration")

    var screen: SensitiveScreen? {
        lock.withLock { value }
    }

    func record(_ screen: SensitiveScreen?) {
        guard let screen else { return }
        let first = lock.withLock {
            defer { value = screen }
            return value == nil
        }
        if first {
            arrived.fulfill()
        }
    }
}

/// MSGR-11.174-IOS: the composer hosted in an AppKit window at the artboard's 390 x 844 registers as the sensitive
/// `.storyComposer` screen, so an unsent story's text and link are behind the secure container while Block
/// screenshots is on — on the iOS full-screen cover and the sheet alike, since the view registers itself.
@MainActor
final class StoryComposerRenderTests: XCTestCase {
    private static let size = CGSize(width: 390, height: 844)

    func testTheComposerRegistersAsTheSensitiveStoryComposerScreen() async {
        let model = StoryComposerModel(seams: StoryComposeSeams(post: { _ in }, groups: { [] })) {}
        let published = await host(StoryComposerView(model: model))
        XCTAssertEqual(published.screen, .storyComposer)
    }

    /// The New custom list sheet is its own controller, outside the composer's container, and lists contact names:
    /// its content registers as `.storyComposer` itself.
    func testTheNewCustomListSheetRegistersAsTheSensitiveStoryComposerScreen() async {
        let editor = StoryListEditorModel(seams: StoryComposeSeams(post: { _ in }, groups: { [] })) { _ in }
        let published = await host(StoryComposerView.listEditorSheet(editor, onCancel: {}))
        XCTAssertEqual(published.screen, .storyComposer)
    }

    /// Hosts `view` in an AppKit window at the artboard size and waits for its sensitive-screen registration.
    private func host(_ view: some View) async -> PublishedComposerScreen {
        let published = PublishedComposerScreen()
        let host = NSHostingView(
            rootView: view
                .environment(\.msgrBlockScreenshots, false)
                .onPreferenceChange(MsgrSensitiveScreenKey.self) { screen in published.record(screen) }
        )
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()

        await fulfillment(of: [published.arrived], timeout: 3)
        return published
    }
}
