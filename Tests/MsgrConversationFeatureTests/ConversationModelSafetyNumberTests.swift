import Foundation
import LibSignalClient
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-2.7-IOS: `ConversationModel`'s safety-number behaviour over a real encrypted temp database seeded with the
/// Conversation artboard, where Mara's identity key changes through the real `MsgrSignalProtocolStore`, a recording
/// messaging fake and a recording safety-number seam. Every wait is on the model's own observed change or the fake's
/// recorded call, bounded.
@MainActor
final class ConversationModelSafetyNumberTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private var database: MsgrDatabase?
    private var messages: MessageStore?
    private var model: ConversationModel?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationModelSafetyNumberTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        self.database = database
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: Self.calendar
        )
        self.messages = messages
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func waitForCalls(_ description: String, _ condition: @escaping ([RecordingMessaging.Call]) -> Bool) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 1)
    }

    /// Mara's identity store, as the receive path writes it.
    private func identities() throws -> MsgrSignalProtocolStore {
        try MsgrSignalProtocolStore(database: XCTUnwrap(database), keychain: InMemoryKeychain())
    }

    private func maraAddress() throws -> ProtocolAddress {
        try ProtocolAddress(name: ConversationFixture.peerAci, deviceId: 1)
    }

    /// Records Mara's key changing (a first key, then a different one), off the main actor like the receive path.
    private func changeMarasKey() throws {
        let store = try identities()
        let address = try maraAddress()
        DispatchQueue.global().async {
            _ = try? store.saveIdentity(IdentityKeyPair.generate().identityKey, for: address, context: NullContext())
            _ = try? store.saveIdentity(IdentityKeyPair.generate().identityKey, for: address, context: NullContext())
        }
    }

    private func safetyNumber(verified: Bool = false) throws -> SafetyNumber {
        try SafetyNumber(
            digits: XCTUnwrap(SafetyNumberDigits(String(repeating: "12345", count: 12))),
            scannable: Data([1, 2, 3]),
            isVerified: verified
        )
    }

    private func makeModel(safetyNumbers: any SafetyNumberVerifying) throws -> ConversationModel {
        let messages = try XCTUnwrap(messages)
        let clock = clock
        let model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            safetyNumbers: safetyNumbers,
            now: { clock.now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: sleeper.sleeper
        )
        self.model = model
        return model
    }

    /// AC3: a changed key shows the notice, blocks Send (the draft is kept, nothing reaches messaging) until Accept,
    /// which goes through the seam; the observed snapshot then unblocks, and the contact is still unverified.
    func testAChangedSafetyNumberBlocksSendingUntilAcceptedThroughTheSeam() async throws {
        let store = try identities()
        let peer = ConversationFixture.peerAci
        let safetyNumbers = try RecordingSafetyNumbers(number: safetyNumber()) {
            try store.acceptIdentityChange(forName: peer)
        }
        let model = try makeModel(safetyNumbers: safetyNumbers)
        model.start()
        await waitUntil("the seeded conversation loads") { model.phase == .ready && model.rows.count == 4 }
        XCTAssertFalse(model.isSendBlocked)

        try changeMarasKey()
        await waitUntil("the change blocks sending") { model.isSendBlocked }
        let notice = try XCTUnwrap(model.rows.first { $0.isSafetyNumberChange })
        XCTAssertEqual(notice.kind, .system)
        XCTAssertEqual(notice.text, "Your safety number with Mara Okafor has changed")
        XCTAssertEqual(model.safetyNumberChangedText, "Your safety number with Mara Okafor has changed")
        XCTAssertFalse(model.header.isVerified)

        model.draft = "Are you there?"
        model.send()
        XCTAssertEqual(model.draft, "Are you there?", "a blocked send keeps the draft")
        model.resetSecureSession()
        await waitForCalls("a later call") {
            $0.contains(.resetSecureSession(conversationID: ConversationFixture.conversationID))
        }
        XCTAssertFalse(
            messaging.calls.contains {
                if case .text = $0 {
                    true
                } else {
                    false
                }
            },
            "a blocked send reached messaging"
        )

        model.acceptSafetyNumber()

        await waitUntil("Accept unblocks sending") { !model.isSendBlocked }
        XCTAssertEqual(safetyNumbers.calls, [.accept(conversationID: ConversationFixture.conversationID)])
        XCTAssertFalse(model.header.isVerified, "accepting is not verifying")
        model.send()
        await waitForCalls("the kept draft is sent") { $0.contains(.text(body: "Are you there?", quoteMessageID: nil)) }
    }

    /// MSGR-11.21-IOS: an accept whose write throws keeps the banner and says so (`acceptFailed`); a retry that
    /// succeeds clears the failure and unblocks sending.
    func testAFailedAcceptKeepsTheBannerAndSaysSo() async throws {
        let store = try identities()
        let peer = ConversationFixture.peerAci
        let writes = AcceptOutcome()
        let safetyNumbers = try RecordingSafetyNumbers(number: safetyNumber()) {
            guard writes.succeeds else { throw MsgrStorageError.writeFailed }
            try store.acceptIdentityChange(forName: peer)
        }
        let model = try makeModel(safetyNumbers: safetyNumbers)
        model.start()
        await waitUntil("the seeded conversation loads") { model.phase == .ready && model.rows.count == 4 }
        try changeMarasKey()
        await waitUntil("the change blocks sending") { model.isSendBlocked }
        XCTAssertFalse(model.acceptFailed)

        model.acceptSafetyNumber()

        await waitUntil("the failure shows") { model.acceptFailed }
        XCTAssertTrue(model.isSendBlocked, "a failed accept leaves sending blocked")

        writes.succeeds = true
        model.acceptSafetyNumber()
        XCTAssertFalse(model.acceptFailed, "a retry clears the failure")

        await waitUntil("the retry unblocks sending") { !model.isSendBlocked }
        XCTAssertFalse(model.acceptFailed)
        XCTAssertEqual(safetyNumbers.calls, [.accept(conversationID: ConversationFixture.conversationID)])
    }

    /// AC4: the header's badge follows the stored verified flag, live.
    func testTheHeaderBadgeFollowsTheVerifiedFlag() async throws {
        let model = try makeModel(safetyNumbers: RecordingSafetyNumbers(number: safetyNumber()))
        let store = try identities()
        _ = try store.saveIdentity(IdentityKeyPair.generate().identityKey, for: maraAddress(), context: NullContext())
        model.start()
        await waitUntil("the seeded conversation loads") { model.phase == .ready && model.rows.count == 4 }
        XCTAssertFalse(model.header.isVerified, "trust on first use draws no badge")

        try store.setVerified(true, forName: ConversationFixture.peerAci)

        await waitUntil("the badge appears") { model.header.isVerified }
    }

    func testTheVerifyScreenModelUsesTheHeaderNameAndTheSameSeam() async throws {
        let safetyNumbers = try RecordingSafetyNumbers(number: safetyNumber(verified: true))
        let model = try makeModel(safetyNumbers: safetyNumbers)
        model.start()
        await waitUntil("the seeded conversation loads") { model.phase == .ready }

        let verify = model.makeSafetyNumberModel()
        await verify.load()

        XCTAssertEqual(verify.conversationID, ConversationFixture.conversationID)
        XCTAssertEqual(verify.name, "Mara Okafor")
        XCTAssertTrue(verify.isVerified)
        XCTAssertEqual(safetyNumbers.calls, [.load])
    }
}

/// Whether the fake accept's write succeeds; flipped by the test between attempts, read on the seam's task.
private final class AcceptOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var succeeds: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
