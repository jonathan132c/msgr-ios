import Foundation
@testable import MsgrConversationFeature
import MsgrStorage
import XCTest

/// MSGR-21.2-IOS: the typing fade before a received bubble and the dropping of ended entrances, over the same
/// fixture as `ConversationModelMotionTests` (moved out of its class body for the length limit).
extension ConversationModelMotionTests {
    // MARK: Typing fade

    func testAReceiveThatEndsTheTypingFadesTheTypingRowFirst() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        try messages.apply(
            .typing(started: true),
            guid: "motion-typing-\(UUID().uuidString)",
            sourceAci: ConversationFixture.peerAci,
            sourceDeviceId: 1,
            receivedAt: nowMilliseconds
        )
        await waitUntil("the typing row appears") { model.typingText != nil }
        let typing = try XCTUnwrap(model.typingText)
        let before = model.rows.count

        // The live receive path: one transaction stores the text and clears the typing state.
        try messages.apply(
            .text(timestamp: nowMilliseconds, body: "After typing", quote: nil),
            guid: "motion-receive-\(UUID().uuidString)",
            sourceAci: ConversationFixture.peerAci,
            sourceDeviceId: 1,
            receivedAt: nowMilliseconds
        )
        await waitUntil("the received row arrives") { model.rows.count == before + 1 }
        XCTAssertNil(model.typingText)
        XCTAssertEqual(model.typingFade, TypingFade(text: typing, start: clock.now))
        let id = try XCTUnwrap(model.rows.last?.id)
        let entrance = try XCTUnwrap(model.rowEntrances[id])
        XCTAssertEqual(entrance.kind, .receive)
        XCTAssertEqual(
            entrance.start.timeIntervalSince(clock.now),
            MessageMotion.typingFadeDuration,
            accuracy: 1e-6,
            "the bubble does not start after the typing fade"
        )
        let fadeEnd = try XCTUnwrap(model.typingFade?.end)
        XCTAssertEqual(model.nextMotionEnd, fadeEnd, "cleanup must wake at the fade end, not the bubble end")
        clock.advance(seconds: 0.141)
        model.settleMotion()
        XCTAssertNil(model.typingFade, "the invisible typing row must leave layout when its fade ends")
        XCTAssertNotNil(model.rowEntrances[id], "the bubble entrance starts after the fade")
        clock.advance(seconds: 0.359)
        model.settleMotion()
        XCTAssertTrue(model.rowEntrances.isEmpty, "typing plus receive exceeded 500 ms of motion time")
    }

    func testAPeersTypingStopRemovesTheRowAtOnce() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        for started in [true, false] {
            try messages.apply(
                .typing(started: started),
                guid: "motion-typing-\(UUID().uuidString)",
                sourceAci: ConversationFixture.peerAci,
                sourceDeviceId: 1,
                receivedAt: nowMilliseconds
            )
            await waitUntil("the typing row follows the event") { (model.typingText != nil) == started }
        }
        XCTAssertNil(model.typingFade, "a stop without a message faded the row")
    }

    // MARK: Settling

    func testReducedMotionDropsTheTimelineAfter150Milliseconds() async throws {
        let model = try await started()
        model.reduceMotionChanged(system: true)
        try receive("reduced-receive")
        await waitUntil("the reduced-motion row arrives") { model.rows.last?.id == "reduced-receive" }
        let start = clock.now
        XCTAssertEqual(model.nextMotionEnd, start.addingTimeInterval(0.15))
        clock.advance(seconds: 0.151)
        model.settleMotion()
        XCTAssertTrue(model.rowEntrances.isEmpty, "a completed reduced fade kept its TimelineView")
    }

    func testEachStaggeredEntranceIsDroppedAtItsOwnEnd() async throws {
        let model = try await started()
        let start = clock.now
        model.rowEntrances = [
            "first": MessageEntrance(kind: .receive, start: start),
            "second": MessageEntrance(kind: .receive, start: start.addingTimeInterval(0.07)),
        ]
        XCTAssertEqual(model.nextMotionEnd, start.addingTimeInterval(0.34))
        clock.advance(seconds: 0.341)
        model.settleMotion()
        XCTAssertNil(model.rowEntrances["first"], "a resting row kept its TimelineView during the next entrance")
        XCTAssertNotNil(model.rowEntrances["second"])
        XCTAssertEqual(model.nextMotionEnd, start.addingTimeInterval(0.07).addingTimeInterval(0.34))
        clock.advance(seconds: 0.07)
        model.settleMotion()
        XCTAssertTrue(model.rowEntrances.isEmpty)
    }

    func testAnEndedEntranceIsDroppedSoTheRowHasNoTimeline() async throws {
        let model = try await started()
        try receive("motion-settle")
        await waitUntil("the received row arrives") { model.rows.last?.id == "motion-settle" }
        XCTAssertNotNil(model.rowEntrances["motion-settle"])

        clock.advance(seconds: 0.2)
        model.settleMotion()
        XCTAssertNotNil(model.rowEntrances["motion-settle"], "a running entrance was dropped")

        clock.advance(seconds: MessageMotion.receiveDuration)
        model.settleMotion()
        XCTAssertEqual(model.rowEntrances, [:], "an ended entrance kept its timeline")
    }

    func testStoppingForgetsEveryEntrance() async throws {
        let model = try await started()
        try receive("motion-stop")
        await waitUntil("the received row arrives") { model.rows.last?.id == "motion-stop" }
        model.stop()
        XCTAssertEqual(model.rowEntrances, [:])
        try receive("motion-while-away")
        model.start()
        await waitUntil("the restarted observation delivers the row received while away") {
            model.rows.last?.id == "motion-while-away"
        }
        XCTAssertEqual(model.rowEntrances, [:], "returning to the conversation animated it")
    }
}
