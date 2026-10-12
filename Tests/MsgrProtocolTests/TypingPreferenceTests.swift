import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// A preference the test flips while the sender holds the reader, as the shell's `PrivacyPreferencesCache` does when
/// the Privacy screen saves.
private final class PreferenceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: PrivacyPreferences

    init(_ preferences: PrivacyPreferences) {
        current = preferences
    }

    var value: PrivacyPreferences {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

/// AC2 (MSGR-4.8-IOS): with Typing indicators off, composer changes make `MessageSender` submit no typing content;
/// turned on (on the SAME sender, so the preference is read per send, not captured at init), the first keystroke
/// submits a
/// `started` envelope within 1 s.
final class TypingPreferenceTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTypingOffSubmitsNothingAndOnSubmitsAStartedEnvelopeWithinOneSecond() async throws {
        let root = try XCTUnwrap(directory)
        var off = PrivacyPreferences.defaults
        off.typingIndicators = false
        let box = PreferenceBox(off)
        let alice = try MessagingFixture.party("alice", in: root, preferences: { box.value })
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)

        // Off: every keystroke the throttle turns into an action is refused before it reaches the server.
        var throttle = TypingThrottle()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for offset in [0.0, 0.4, 0.8, 11, 11.5] {
            guard let action = throttle.composerChanged(at: start.addingTimeInterval(offset)) else { continue }
            let submitted = try await alice.sender.sendTyping(action, to: bob.aci)
            XCTAssertFalse(submitted, "a typing indicator was submitted with Typing indicators off")
        }
        XCTAssertTrue(alice.server.requests.isEmpty, "typing content reached the server with the preference off")

        // On: the first keystroke of a fresh composer session submits exactly one started envelope, within 1 s.
        box.value = .defaults
        var fresh = TypingThrottle()
        let clock = ContinuousClock()
        let keystroke = clock.now
        let action = try XCTUnwrap(fresh.composerChanged(at: Date()))
        XCTAssertEqual(action, .started)
        let submitted = try await alice.sender.sendTyping(action, to: bob.aci)
        let elapsed = keystroke.duration(to: clock.now)

        XCTAssertTrue(submitted)
        XCTAssertLessThan(elapsed, .seconds(1), "the started envelope took \(elapsed)")
        let batches = try alice.batches(to: bob.aci)
        XCTAssertEqual(batches.count, 1, "exactly one typing submission")
        let outcome = try await bob.processor.process(MessagingFixture.envelope(XCTUnwrap(batches.first), from: alice))
        XCTAssertEqual(outcome, .applied(.typingApplied), "the envelope did not decrypt to a typing document")
        XCTAssertEqual(
            try ProtocolFixture.rows(bob.database, "SELECT count(*) FROM conversation_typing", []),
            1,
            "the decrypted typing document was not `started`"
        )
    }
}
