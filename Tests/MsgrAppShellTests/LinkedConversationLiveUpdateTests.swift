#if DEBUG
    import Foundation
    @testable import MsgrAppShell
    @testable import MsgrProtocol
    import MsgrSecurity
    @testable import MsgrStorage
    import XCTest

    /// MSGR-32.4-IOS AC1 (the iPad's live view): a sent-message change the phone synced appears in the iPad
    /// conversation
    /// as sent BY ME, and a later edit changes that SAME message, on the live `ConversationSnapshot` stream the open
    /// conversation screen observes — no reload, no reopen. The documents are the published vector's, applied through
    /// the
    /// production decoder / routing / `MessageStore.apply`.
    @MainActor
    final class LinkedConversationLiveUpdateTests: XCTestCase {
        private final class Snapshots: @unchecked Sendable {
            private let lock = NSLock()
            private var all: [ConversationSnapshot] = []

            var latest: ConversationSnapshot? {
                lock.withLock { all.last }
            }

            func add(_ snapshot: ConversationSnapshot) {
                lock.withLock { all.append(snapshot) }
            }
        }

        func testASentTextAndItsEditArriveOnTheLiveStreamAsOneOutgoingMessage() async throws {
            let fixture = try ShellFixture()
            defer { fixture.remove() }
            let messages = MessageStore(database: fixture.database)
            let own = fixture.credential.aci
            let conversationID = try ConversationStore(database: fixture.database)
                .openOrCreateDirectConversation(aci: UITestAccountState.peerAci)
            let snapshots = Snapshots()
            let stream = messages.conversation(conversationID)
            let observation = Task {
                do {
                    for try await snapshot in stream {
                        snapshots.add(snapshot)
                    }
                } catch {
                    // The stream's own failure ends the observation; the waits below then time out and say so.
                }
            }
            defer { observation.cancel() }
            await awaitPolled("the open conversation's first snapshot") { snapshots.latest != nil }

            XCTAssertTrue(AccountStateUITestRelay.apply(
                AccountStateUITestRelay.sentText,
                messages: messages,
                ownAci: own
            ))
            await awaitPolled("the phone's sent message on the live stream") {
                snapshots.latest?.messages.contains { $0.body == "hi" } ?? false
            }
            let sent = try XCTUnwrap(snapshots.latest?.messages.first { $0.body == "hi" })
            XCTAssertEqual(sent.direction, .outgoing, "the phone's message appeared as received, not as sent by me")
            XCTAssertEqual(sent.status, .sent)
            XCTAssertNil(sent.editedAt)

            XCTAssertTrue(AccountStateUITestRelay.apply(
                AccountStateUITestRelay.sentEdit,
                messages: messages,
                ownAci: own
            ))
            await awaitPolled("the edit on the live stream") {
                snapshots.latest?.messages.contains { $0.body == "fixed" } ?? false
            }
            let edited = try XCTUnwrap(snapshots.latest?.messages.first { $0.body == "fixed" })
            XCTAssertEqual(edited.id, sent.id, "the edit made a second message instead of changing the first")
            XCTAssertNotNil(edited.editedAt)
            XCTAssertEqual(snapshots.latest?.messages.filter { $0.direction == .outgoing }.count, 1)
        }
    }
#endif
