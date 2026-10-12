import Foundation
@testable import MsgrAppShell
import XCTest

/// MSGR-11.16-IOS: the new-message notification's title is looked up off the main actor (the lookup is a synchronous
/// database read that can wait behind an envelope's write), and is "Unknown" when the conversation is untitled.
final class DeliveryModelNotificationTests: XCTestCase {
    @MainActor
    func testTitleLookupRunsOffTheMainActorWhileItStaysResponsive() async {
        let entered = expectation(description: "the lookup entered a background worker")
        let release = DispatchSemaphore(value: 0)
        let lookup = Task { @MainActor in
            await DeliveryModel.notificationTitle(messageID: "m-1") { id in
                XCTAssertFalse(Thread.isMainThread, "the database read must not block the main thread")
                XCTAssertEqual(id, "m-1")
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success, "the main actor must release the lookup")
                return "  Alice  "
            }
        }

        await fulfillment(of: [entered], timeout: 2)
        // The main actor is free while the lookup is blocked: this code runs on it.
        XCTAssertTrue(Thread.isMainThread)
        release.signal()

        let title = await lookup.value
        XCTAssertEqual(title, "Alice", "the title is trimmed")
    }

    func testAnUntitledOrMissingConversationReadsUnknown() async {
        let missing = await DeliveryModel.notificationTitle(messageID: "gone") { _ in nil }
        let blank = await DeliveryModel.notificationTitle(messageID: "blank") { _ in " \n " }

        XCTAssertEqual(missing, "Unknown")
        XCTAssertEqual(blank, "Unknown")
    }
}
