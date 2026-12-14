#if DEBUG
    import Foundation
    import GRDB
    @testable import MsgrAppShell
    @testable import MsgrProtocol
    import MsgrSecurity
    @testable import MsgrStorage
    import XCTest

    /// MSGR-32.4-IOS: the DEBUG-only in-process "phone" behind `-msgr-ui-test-account-state vector` is the published
    /// vector, applied through the production decoder / routing / `MessageStore.apply`, and the argument is honoured
    /// only
    /// in a UI-test launch of the initial-sync stub — so the focused UI run exercises the same path the app ships.
    final class UITestAccountStateTests: XCTestCase {
        private func vector(_ name: String) throws -> String {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/linked-account-state-vectors.json")
            let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let rows = try XCTUnwrap(file["vectors"] as? [[String: String]])
            return try XCTUnwrap(rows.first { $0["name"] == name }?["json"])
        }

        private func openDatabase() throws -> MsgrDatabase {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("UITestAccountState-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
            return try MsgrDatabase.open(
                at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
            )
        }

        func testTheCompiledInDocumentsAreThePublishedVectorsBytes() throws {
            XCTAssertEqual(AccountStateUITestRelay.sentText, try vector("sentSync text (MSGR-7.3-IOS, unchanged)"))
            XCTAssertEqual(AccountStateUITestRelay.sentEdit, try vector("sentSync edit"))
            XCTAssertEqual(UITestAccountState.peerAci, "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f")
        }

        func testTheStubIsHonouredOnlyInAUITestLaunchOfTheInitialSyncStub() {
            let keychain = [UITestLaunchMode.argument, "registered"]
            let sync = [UITestInitialSync.argument, "hold"]
            let account = [UITestAccountState.argument, "vector"]
            XCTAssertTrue(UITestAccountState.isRequested(keychain + sync + account))
            XCTAssertFalse(UITestAccountState.isRequested(keychain + account), "a primary phone got the stub")
            XCTAssertFalse(UITestAccountState.isRequested(sync + account), "a launch that is no UI-test launch got it")
            XCTAssertFalse(UITestAccountState.isRequested(keychain + sync))
            XCTAssertFalse(UITestAccountState.isRequested(keychain + sync + [UITestAccountState.argument, "other"]))
        }

        func testTheRelayAppliesTheVectorsTextThenItsEditThroughTheProductionStore() throws {
            let database = try openDatabase()
            let messages = MessageStore(database: database)
            let own = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"

            XCTAssertTrue(AccountStateUITestRelay.apply(
                AccountStateUITestRelay.sentText,
                messages: messages,
                ownAci: own
            ))
            let sent = try database.queue.read { db in
                try Row.fetchOne(
                    db,
                    sql: "SELECT direction, status, body FROM messages WHERE timestamp = 1800000000001"
                )
            }
            XCTAssertEqual(sent?["direction"] as String?, "outgoing")
            XCTAssertEqual(sent?["body"] as String?, "hi")

            XCTAssertTrue(AccountStateUITestRelay.apply(
                AccountStateUITestRelay.sentEdit,
                messages: messages,
                ownAci: own
            ))
            let edited = try database.queue.read { db in
                try Row.fetchOne(db, sql: "SELECT body, edited_at FROM messages WHERE timestamp = 1800000000001")
            }
            XCTAssertEqual(edited?["body"] as String?, "fixed")
            XCTAssertNotNil(edited?["edited_at"] as Int64?)
        }

        func testTheRelayRefusesWhatTheProductionRoutingWouldNotApply() throws {
            let messages = try MessageStore(database: openDatabase())
            let own = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"

            XCTAssertFalse(AccountStateUITestRelay.apply("not json", messages: messages, ownAci: own))
            XCTAssertFalse(AccountStateUITestRelay.apply(#"{"v":1,"kind":"nothing"}"#, messages: messages, ownAci: own))
        }

        func testTheRecordingSenderReportsOnlyTheKindOfWhatItWouldHaveSent() async {
            let box = KindBox()
            let sender = UITestAccountState.RecordingSender(record: { box.add($0) }, aci: "aci")
            let privacy = SyncedPrivacy(
                readReceipts: false, typingIndicators: true, linkPreviews: false, defaultTimerSeconds: 3600
            )

            let outcome = await sender.syncAccountState(.privacySync(timestamp: 1, privacy: privacy))

            XCTAssertEqual(outcome, .sent)
            XCTAssertEqual(box.kinds, ["privacySync"])
        }
    }

    private final class KindBox: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []

        var kinds: [String] {
            lock.withLock { all }
        }

        func add(_ kind: String) {
            lock.withLock { all.append(kind) }
        }
    }
#endif
