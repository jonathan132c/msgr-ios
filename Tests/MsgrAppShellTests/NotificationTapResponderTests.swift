import Foundation
@testable import MsgrAppShell
import MsgrNotificationService
import UserNotifications
import XCTest

/// MSGR-4.25-IOS AC3: the app delegate's notification-tap callback — `userNotificationCenter(_:didReceive:
/// withCompletionHandler:)`, which `MsgrAppDelegate` inherits unchanged from the UIKit-free `NotificationTapDelegate`,
/// invoked through the delegate protocol — completes UIKit's handler on the MAIN thread even when invoked from a
/// background queue, after handing the tap to `NotificationRoute.shared`; the other cases pin its body
/// (`NotificationTapResponder.respond`). The former `nonisolated async` callback
/// completed on a cooperative thread, which UIKit's state-restoration assertion aborts on.
final class NotificationTapResponderTests: XCTestCase {
    override func setUp() async throws {
        await MainActor.run { NotificationRoute.shared.clear() }
    }

    override func tearDown() async throws {
        await MainActor.run { NotificationRoute.shared.clear() }
    }

    /// AC3's proof: the PRODUCTION delegate callback — the
    /// `userNotificationCenter(_:didReceive:withCompletionHandler:)` `MsgrAppDelegate` inherits from
    /// `NotificationTapDelegate` — invoked off the main thread through the `UNUserNotificationCenterDelegate`
    /// requirement (the Objective-C selector iOS calls). The call compiles against the pre-fix
    /// `nonisolated func userNotificationCenter(_:didReceive:) async` too (Swift imports both from the same selector),
    /// and there it is red: the async witness's thunk completes on a cooperative thread (docs/manual-tests.md,
    /// MSGR-4.25-IOS "Red on the pre-fix callback").
    @MainActor
    func testTheDelegateCallbackInvokedOffTheMainThreadCompletesOnTheMainThreadAfterRoutingTheTap() async throws {
        let messageID = UUID().uuidString.lowercased()
        let response = try XCTUnwrap(
            NotificationResponseFixture.response(userInfo: NotificationPayload.userInfo(messageID: messageID)),
            "the response fixture could not be built on this SDK"
        )
        let center = try XCTUnwrap(Self.unusedCenter(), "no notification center instance could be made")
        let call = DelegateCall(delegate: NotificationTapDelegate(), center: center, response: response)
        let completed = expectation(description: "the delegate's completion handler ran")
        let onMain = ThreadFlag()
        let routedBeforeCompletion = ThreadFlag()
        let callerWasMain = ThreadFlag()

        DispatchQueue.global().async {
            callerWasMain.set(Thread.isMainThread)
            call.delegate.userNotificationCenter?(call.center, didReceive: call.response) {
                let isMain = Thread.isMainThread
                onMain.set(isMain)
                if isMain {
                    routedBeforeCompletion.set(MainActor.assumeIsolated {
                        NotificationRoute.shared.pendingMessageID == messageID
                    })
                }
                completed.fulfill()
            }
        }
        await fulfillment(of: [completed], timeout: 10)

        XCTAssertEqual(callerWasMain.value, false, "the delegate was not invoked off the main thread")
        XCTAssertEqual(onMain.value, true, "the delegate's completion handler ran off the main thread")
        XCTAssertEqual(routedBeforeCompletion.value, true, "the tap was not routed before the completion ran")
        XCTAssertEqual(NotificationRoute.shared.pendingMessageID, messageID)
    }

    /// A `UNUserNotificationCenter` to pass as the callback's (unused) first argument. `current()` needs an app bundle,
    /// which `swift test` has not, and the class has no public initialiser, so this is an allocated, never-initialised
    /// instance that is deliberately never released (nothing reads it; the callback ignores its center).
    private static func unusedCenter() -> UNUserNotificationCenter? {
        let allocated = (UNUserNotificationCenter.self as AnyObject).perform(NSSelectorFromString("alloc"))
        return allocated?.takeUnretainedValue() as? UNUserNotificationCenter
    }

    func testABackgroundInvocationCompletesOnTheMainThreadAfterRoutingTheTap() async throws {
        let messageID = UUID().uuidString.lowercased()
        let response = try XCTUnwrap(
            NotificationResponseFixture.response(userInfo: NotificationPayload.userInfo(messageID: messageID)),
            "the response fixture could not be built on this SDK"
        )
        let box = ResponseBox(response: response)
        let completed = expectation(description: "the completion handler ran")
        let onMain = ThreadFlag()
        let routedBeforeCompletion = ThreadFlag()

        DispatchQueue.global().async {
            NotificationTapResponder.respond(to: box.response) {
                let isMain = Thread.isMainThread
                onMain.set(isMain)
                if isMain {
                    routedBeforeCompletion.set(MainActor.assumeIsolated {
                        NotificationRoute.shared.pendingMessageID == messageID
                    })
                }
                completed.fulfill()
            }
        }
        await fulfillment(of: [completed], timeout: 10)

        XCTAssertEqual(onMain.value, true, "the completion handler ran off the main thread")
        XCTAssertEqual(routedBeforeCompletion.value, true, "the tap was not routed before the completion ran")
        let pending = await MainActor.run { NotificationRoute.shared.pendingMessageID }
        XCTAssertEqual(pending, messageID)
    }

    func testAMainThreadInvocationCompletesSynchronously() async throws {
        let messageID = UUID().uuidString.lowercased()
        let response = try XCTUnwrap(
            NotificationResponseFixture.response(userInfo: NotificationPayload.userInfo(messageID: messageID))
        )
        let box = ResponseBox(response: response)
        let completedInline = await MainActor.run {
            let ran = ThreadFlag()
            NotificationTapResponder.respond(to: box.response) { ran.set(Thread.isMainThread) }
            return ran.value
        }
        XCTAssertEqual(completedInline, true, "UIKit's main-thread call did not complete before returning")
        let pending = await MainActor.run { NotificationRoute.shared.pendingMessageID }
        XCTAssertEqual(pending, messageID)
    }

    func testAnotherActionCompletesOnTheMainThreadButRoutesNothing() async throws {
        let response = try XCTUnwrap(
            NotificationResponseFixture.response(
                userInfo: NotificationPayload.userInfo(messageID: UUID().uuidString.lowercased()),
                actionIdentifier: UNNotificationDismissActionIdentifier
            )
        )
        let box = ResponseBox(response: response)
        let completed = expectation(description: "the completion handler ran")
        let onMain = ThreadFlag()

        DispatchQueue.global().async {
            NotificationTapResponder.respond(to: box.response) {
                onMain.set(Thread.isMainThread)
                completed.fulfill()
            }
        }
        await fulfillment(of: [completed], timeout: 10)

        XCTAssertEqual(onMain.value, true)
        let route = await MainActor.run {
            (NotificationRoute.shared.pendingMessageID, NotificationRoute.shared.pendingInboxRequest)
        }
        XCTAssertNil(route.0)
        XCTAssertNil(route.1)
    }

    func testTheGenericAlertRoutesToTheInbox() async throws {
        let response = try XCTUnwrap(
            NotificationResponseFixture.response(userInfo: [
                NotificationPayload.remoteAlertMarker: true,
                "aps": ["alert": ["body": NotificationPayload.genericBody]],
            ])
        )
        let box = ResponseBox(response: response)
        let completed = expectation(description: "the completion handler ran")
        DispatchQueue.global().async {
            NotificationTapResponder.respond(to: box.response) { completed.fulfill() }
        }
        await fulfillment(of: [completed], timeout: 10)

        let route = await MainActor.run {
            (NotificationRoute.shared.pendingMessageID, NotificationRoute.shared.pendingInboxRequest)
        }
        XCTAssertNil(route.0)
        XCTAssertNotNil(route.1)
    }

    func testTheResponseFixtureCarriesThePayloadAndAction() throws {
        let messageID = UUID().uuidString.lowercased()
        let response = try XCTUnwrap(
            NotificationResponseFixture.response(userInfo: NotificationPayload.userInfo(messageID: messageID)),
            "the response fixture could not be built on this SDK"
        )
        XCTAssertEqual(response.actionIdentifier, UNNotificationDefaultActionIdentifier)
        XCTAssertEqual(
            response.notification.request.content.userInfo[NotificationPayload.localMessageIDKey] as? String,
            messageID
        )
    }
}

/// Carries the (non-Sendable) response into the background closure; it is only read there.
private struct ResponseBox: @unchecked Sendable {
    let response: UNNotificationResponse
}

/// The delegate (as the system sees it), the center and the response, carried into the background closure.
private struct DelegateCall: @unchecked Sendable {
    let delegate: any UNUserNotificationCenterDelegate
    let center: UNUserNotificationCenter
    let response: UNNotificationResponse
}

/// A value written in a completion handler and read by the test afterwards.
private final class ThreadFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool?

    var value: Bool? {
        lock.withLock { stored }
    }

    func set(_ value: Bool) {
        lock.withLock { stored = value }
    }
}
