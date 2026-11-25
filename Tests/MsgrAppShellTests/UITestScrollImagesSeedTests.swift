#if DEBUG
    import Foundation
    @testable import MsgrAppShell
    import MsgrConversationFeature
    import MsgrProtocol
    import MsgrSecurity
    @testable import MsgrStorage
    import XCTest

    /// MSGR-4.29-IOS: `-msgr-ui-test-scroll images` seeds STORED photos — sealed into the launch's encrypted
    /// attachment store and marked stored, so the screen really decrypts and swaps them in after the open (a pending
    /// placeholder never sizes in and would prove nothing) — among the newest history rows.
    final class UITestScrollImagesSeedTests: XCTestCase {
        func testImagesIsAScrollMode() {
            XCTAssertEqual(UITestConversationMessaging.mode(arguments: ["-msgr-ui-test-scroll", "images"]), "images")
        }

        func testThePhotosAreStoredDecryptableAndAmongTheNewestRows() throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let database = try MsgrDatabase.open(
                at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
            )
            defer { try? database.close() }
            let messages = MessageStore(database: database)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            try ConversationFixture.seed(
                conversations: ConversationStore(database: database), messages: messages, calendar: calendar
            )
            let store = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments"))
            let ids = try UITestConversationMessaging.seedScrollImages(
                messages: messages, attachmentStore: store, start: 1_000_000
            )
            XCTAssertEqual(ids.count, UITestConversationMessaging.scrollImageAfter.count)
            let newest = UITestConversationMessaging.historyCount - 1
            XCTAssertTrue(
                UITestConversationMessaging.scrollImageAfter.allSatisfy { $0 > newest - 8 && $0 < newest },
                "the photos sit among the newest rows, the newest message stays a text row"
            )
            for id in ids {
                let record = try messages.attachment(messageID: id, position: 0)
                XCTAssertEqual(record.state, .stored)
                XCTAssertEqual(try store.read(XCTUnwrap(record.localFile)), UITestFixtureMedia.photo())
            }
        }

        func testWithoutAnAttachmentStoreSeedingFailsLoudly() throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let database = try MsgrDatabase.open(
                at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
            )
            defer { try? database.close() }
            XCTAssertThrowsError(try UITestConversationMessaging.seedScrollImages(
                messages: MessageStore(database: database), attachmentStore: nil, start: 0
            ))
        }
    }
#endif
