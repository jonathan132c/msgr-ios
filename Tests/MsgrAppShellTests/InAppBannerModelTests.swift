import Foundation
@testable import MsgrAppShell
import MsgrStorage
import XCTest

@MainActor
final class InAppBannerModelTests: XCTestCase {
    private func ready(_ clock: InAppBannerClock = .continuous) -> InAppBannerModel {
        let model = InAppBannerModel(clock: clock)
        model.updateContext(InAppBannerContext(active: true, tabsVisible: true, requiresAuthentication: false))
        return model
    }

    private func receive(
        _ model: InAppBannerModel, id: String = UUID().uuidString, conversation: String = "mara",
        title: String = "Mara Okafor", text: String = "Coffee?", previews: Bool = true,
        muted: Bool = false, group: Bool = false, mention: Bool = false, extensionNotified: Bool = false
    ) async {
        let message = InAppBannerMessage(
            messageID: id, conversationID: conversation, title: title, preview: text,
            isMuted: muted, isGroup: group, mentionsSelf: mention, extensionNotified: extensionNotified
        )
        model.receive(messageID: id, lookup: { (message, previews) }, revalidate: { model.context })
        await model.settled()
    }

    func testGroupsByIDUsesLatestRouteAndReplacesAcrossConversations() async {
        let model = ready()
        // Local message ids are UUIDs; NotificationRoute refuses anything else, so the route assertion needs them.
        let first = UUID().uuidString, second = UUID().uuidString, third = UUID().uuidString
        await receive(model, id: first)
        await receive(model, id: second, text: "Bring the draft")
        XCTAssertEqual(model.current?.body, "2 new messages · Bring the draft")
        XCTAssertEqual(model.current?.messageID, second)
        await receive(model, id: second, text: "duplicate")
        XCTAssertEqual(model.current?.count, 2)
        // Identical names must not merge different conversations.
        await receive(model, id: third, conversation: "other")
        XCTAssertEqual(model.current?.count, 1)
        XCTAssertEqual(model.current?.conversationID, "other")
        let route = NotificationRoute()
        model.open(using: route)
        XCTAssertEqual(route.pendingMessageID, third.lowercased())
        XCTAssertNil(model.current)
    }

    func testPreviewsOffCannotLeakIntoCopyOrAnnouncementWhenGrouped() async {
        let model = ready()
        await receive(model, text: "secret", previews: false)
        XCTAssertEqual(model.current?.body, "New message")
        await receive(model, text: "another secret", previews: false)
        XCTAssertEqual(model.current?.body, "2 new messages")
        XCTAssertEqual(model.current?.title, "Mara Okafor")
        XCTAssertFalse(model.current?.announcement.contains("secret") ?? true)
    }

    func testMutedDirectAndMutedGroupExceptOwnMentionAreSuppressed() async {
        let model = ready()
        await receive(model, muted: true)
        XCTAssertNil(model.current)
        await receive(model, muted: true, group: true)
        XCTAssertNil(model.current)
        await receive(model, previews: false, muted: true, group: true, mention: true)
        XCTAssertEqual(model.current?.body, "New message")
    }

    func testVisibleConversationSuppressesButAnotherConversationDoesNot() async {
        let model = ready()
        var context = model.context
        context.visibleConversationID = "mara"
        model.updateContext(context)
        await receive(model)
        XCTAssertNil(model.current)
        context.visibleConversationID = "dad"
        model.updateContext(context)
        await receive(model)
        XCTAssertNotNil(model.current)
        context.visibleConversationID = "mara"
        model.updateContext(context)
        XCTAssertNil(model.current)
    }

    func testSceneLockCallAndLeavingTabsClearWithoutReplay() async {
        let mutations: [(inout InAppBannerContext) -> Void] = [
            { $0.active = false }, { $0.requiresAuthentication = true },
            { $0.callShowing = true }, { $0.tabsVisible = false },
        ]
        for mutate in mutations {
            let model = ready()
            await receive(model)
            let initial = model.context
            var suppressed = initial
            mutate(&suppressed)
            model.updateContext(suppressed)
            XCTAssertNil(model.current)
            await receive(model)
            model.updateContext(initial)
            XCTAssertNil(model.current)
        }
    }

    func testExtensionNotifiedAndMissingMetadataFailClosed() async {
        let model = ready()
        await receive(model, extensionNotified: true)
        XCTAssertNil(model.current)
        model.receive(messageID: "gone", lookup: { (nil, true) }, revalidate: { model.context })
        await model.settled()
        XCTAssertNil(model.current)
    }

    func testExpiryAtFourSecondsAndUpdateRestartsLifetime() async {
        let clock = InAppBannerTestClock()
        let model = ready(clock.clock)
        await receive(model)
        let originalExpiration = model.pendingExpiration
        clock.advance(.milliseconds(3999))
        XCTAssertNotNil(model.current)
        await receive(model, text: "Updated")
        clock.advance(.milliseconds(1))
        await originalExpiration?.value
        XCTAssertNotNil(model.current, "the obsolete deadline expired the updated banner")
        clock.advance(.milliseconds(3998))
        XCTAssertNotNil(model.current)
        clock.advance(.milliseconds(1))
        await model.settleExpiredTimer()
        XCTAssertNil(model.current, "the timer must expire without an explicit dismiss")
    }

    /// The timer line's `@Sendable` TimelineView content reads this snapshot (the secure bar host renders it off the
    /// main thread). This pins the snapshot's arithmetic off the main actor: it follows the clock while running and
    /// freezes while held. The off-main render itself has no unit-level reproduction; the device proof covers it.
    func testProgressSnapshotFollowsTheClockOffTheMainActor() async {
        let clock = InAppBannerTestClock()
        let model = ready(clock.clock)
        await receive(model)
        let timing = model.progressTiming
        clock.advance(.seconds(1))
        let running = await Task.detached { timing.value }.value
        XCTAssertEqual(running, 0.75, accuracy: 0.001)
        model.setHeld(true)
        let held = model.progressTiming
        clock.advance(.seconds(2))
        let frozen = await Task.detached { held.value }.value
        XCTAssertTrue(held.held)
        XCTAssertEqual(frozen, 0.75, accuracy: 0.001, "a held snapshot must not follow the clock")
    }

    func testHeldTouchFreezesRemainingLifetimeAndResumesOnReleaseOrCancellation() async {
        let clock = InAppBannerTestClock()
        let model = ready(clock.clock)
        await receive(model)
        clock.advance(.seconds(1))
        model.setHeld(true)
        XCTAssertEqual(model.progress, 0.75, accuracy: 0.001)
        clock.advance(.seconds(8))
        XCTAssertNotNil(model.current)
        XCTAssertEqual(model.progress, 0.75, accuracy: 0.001)
        model.setHeld(false)
        clock.advance(.milliseconds(2999))
        XCTAssertNotNil(model.current)
        clock.advance(.milliseconds(1))
        await model.settleExpiredTimer()
        XCTAssertNil(model.current)
    }

    func testObsoleteTimerCannotRemoveReplacement() async {
        let clock = InAppBannerTestClock()
        let model = ready(clock.clock)
        await receive(model)
        let originalExpiration = model.pendingExpiration
        clock.advance(.seconds(2))
        await receive(model, conversation: "dad", title: "Dad")
        clock.advance(.seconds(2))
        await originalExpiration?.value
        XCTAssertEqual(model.current?.title, "Dad")
        clock.advance(.seconds(2))
        await model.settleExpiredTimer()
        XCTAssertNil(model.current)
    }

    func testContextChangesDuringLookupCannotResurrectBanner() async {
        let model = ready()
        let entered = expectation(description: "metadata lookup entered")
        let gate = BannerLookupGate()
        let message = InAppBannerMessage(messageID: "one", conversationID: "mara", title: "Mara", preview: "secret")
        model.receive(messageID: "one", lookup: {
            entered.fulfill()
            await gate.wait()
            return (message, true)
        }, revalidate: { model.context })
        await fulfillment(of: [entered], timeout: 2)
        var context = model.context
        context.requiresAuthentication = true
        model.updateContext(context)
        context.requiresAuthentication = false
        model.updateContext(context)
        await gate.release()
        await model.settled()
        XCTAssertNil(model.current, "unlock must not replay a lookup that crossed the lock")
    }

    func testOrderedLookupsCannotLetOlderMetadataReplaceNewerMessage() async {
        let model = ready()
        let entered = expectation(description: "first metadata lookup entered")
        let gate = BannerLookupGate()
        let first = InAppBannerMessage(messageID: "one", conversationID: "mara", title: "Mara", preview: "first")
        let second = InAppBannerMessage(messageID: "two", conversationID: "mara", title: "Mara", preview: "second")
        model.receive(messageID: "one", lookup: {
            entered.fulfill()
            await gate.wait()
            return (first, true)
        }, revalidate: { model.context })
        await fulfillment(of: [entered], timeout: 2)
        // Queued behind the blocked first lookup; receive returns at once and never waits for it.
        model.receive(messageID: "two", lookup: { (second, true) }, revalidate: { model.context })
        XCTAssertNil(model.current)
        await gate.release()
        await model.settled()
        XCTAssertEqual(model.current?.body, "2 new messages · second")
    }
}

private actor BannerLookupGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
