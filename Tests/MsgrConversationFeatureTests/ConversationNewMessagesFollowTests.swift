#if canImport(AppKit)
    import AppKit
#endif
import Foundation
@testable import MsgrConversationFeature
import SwiftUI
import XCTest

/// MSGR-11.108-IOS: exercise the production callback installation, including ownership after SwiftUI teardown.
@MainActor
final class ConversationNewMessagesFollowTests: XCTestCase {
    func testTheReachedBottomCallbackClearsTheCurrentCount() {
        let state = CountedNewMessagesBinding()
        let callback = ConversationNewMessagesFollowCallbacks.reachedBottom(state.binding)

        // Arrivals after installation must be read from the binding, rather than an installation-time snapshot.
        state.value.arrived(2, isAtBottom: false)
        callback()
        XCTAssertEqual(state.value.count, 0)
        XCTAssertEqual(state.writes, 1)

        state.value.arrived(3, isAtBottom: false)
        callback()
        XCTAssertEqual(state.value.count, 0)
        XCTAssertEqual(state.writes, 2)
    }

    func testTheReachedBottomCallbackDoesNotWriteAnAlreadyClearState() {
        let state = CountedNewMessagesBinding()
        let callback = ConversationNewMessagesFollowCallbacks.reachedBottom(state.binding)

        callback()
        XCTAssertEqual(state.value.count, 0)
        XCTAssertEqual(state.writes, 0, "returning to the bottom with no pill must not invalidate the list")

        state.value.arrived(1, isAtBottom: false)
        callback()
        XCTAssertEqual(state.writes, 1)
        callback()
        XCTAssertEqual(state.value.count, 0)
        XCTAssertEqual(state.writes, 1, "the guard must read the current count after a previous clear too")
    }

    #if canImport(AppKit)
        func testTheInstalledReachedBottomCallbackDoesNotRetainItsCoordinator() {
            let reference = WeakScrollCoordinator()
            let installation = autoreleasepool { () -> XCTWaiter.Result in
                let coordinator = ConversationScrollCoordinator()
                reference.coordinator = coordinator
                let host = NSHostingView(rootView: AnyView(
                    ScrollViewReader { proxy in
                        ScrollView {
                            Color.clear.frame(height: 1).id(ConversationScrollCoordinator.bottomID)
                        }
                        .conversationNewMessagesFollow(rows: [], request: 0, coordinator: coordinator, proxy: proxy)
                    }
                ))
                let window = NSWindow(
                    contentRect: CGRect(x: 0, y: 0, width: 390, height: 844),
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                window.isReleasedWhenClosed = false
                defer {
                    // Remove all fixture ownership and cancel the view's follow tasks without clearing its callback.
                    host.rootView = AnyView(EmptyView())
                    window.contentView = nil
                    window.close()
                }
                window.contentView = host
                window.orderFront(nil)
                host.layoutSubtreeIfNeeded()
                host.display()

                let installed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    MainActor.assumeIsolated { reference.coordinator?.onReachedBottom != nil }
                }, object: nil)
                installed.expectationDescription = "the production onAppear installed onReachedBottom"
                // The synchronous waiter evaluates these actor-isolated predicates on the main run loop.
                return XCTWaiter.wait(for: [installed], timeout: 10)
            }
            XCTAssertEqual(installation, .completed, "the production callback was not installed")
            guard installation == .completed else { return }

            let released = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                MainActor.assumeIsolated { reference.coordinator == nil }
            }, object: nil)
            released.expectationDescription = "the coordinator was released after its host was removed"
            XCTAssertEqual(
                XCTWaiter.wait(for: [released], timeout: 10),
                .completed,
                "the installed reached-bottom callback retained its coordinator after host teardown"
            )
        }
    #endif
}

@MainActor
private final class CountedNewMessagesBinding {
    var value = ConversationPresenter.NewMessages()
    var writes = 0

    var binding: Binding<ConversationPresenter.NewMessages> {
        Binding(
            get: { self.value },
            set: {
                self.value = $0
                self.writes += 1
            }
        )
    }
}

#if canImport(AppKit)
    @MainActor
    private final class WeakScrollCoordinator {
        weak var coordinator: ConversationScrollCoordinator?
    }
#endif
