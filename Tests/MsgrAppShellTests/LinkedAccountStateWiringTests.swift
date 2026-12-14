import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrProtocol
import MsgrRegistration
@testable import MsgrStorage
import XCTest

/// MSGR-32.4-IOS (REG-3): the SIGNAL, not just the gate — the production `AppEnvironment` wiring starts a linked
/// device's account-state publisher only after the importer's real sequence (the completion marker, then the process
/// feed's `.completed`), never before, and starts the phone's at once. A feed that is never wired would leave a linked
/// iPad's Delete for me, folders and privacy changes queued forever with every gate test green.
@MainActor
final class LinkedAccountStateWiringTests: XCTestCase {
    /// How long a send that must NOT happen is given to show up (a named negative window: the green path waits it out).
    private static let quietWindow: TimeInterval = 0.5

    private func linked(_ fixture: ShellFixture) -> DeviceCredential {
        DeviceCredential(aci: fixture.credential.aci, deviceId: 2, password: "pw")
    }

    private func completeInitialSync(_ fixture: ShellFixture, feed: InitialStateProgressFeed) throws {
        let settings = LinkedStateImportData.Settings(
            readReceipts: true, typingIndicators: true, linkPreviews: true, defaultTimerSeconds: 0,
            numberVisibility: .everyone, findByNumber: .everyone, username: nil
        )
        // The importer's own order: the marker is written first, `.completed` is announced after.
        try LinkedStateImportStore(database: fixture.database).importInitialState(
            LinkedStateImportData(contacts: [], groups: [], conversations: [], settings: settings),
            snapshotId: "snap", timestamp: 1
        )
        feed.publish(.completed)
    }

    func testNothingIsPublishedBeforeTheInitialStateMarkerAndTheQueuedFolderGoesAfterIt() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let feed = InitialStateProgressFeed()
        let relay = RecordingAccountSync()
        let (publisher, start) = AppEnvironment.startAccountStatePublisher(
            sender: relay, database: fixture.database, credential: linked(fixture), progress: feed
        )
        let conversations = ConversationStore(database: fixture.database)
        // The first look stamps the empty state; a folder made before completion is the change that must wait.
        await publisher.publishPending()
        _ = try conversations.createFolder(name: "Before completion")
        feed.publish(.receiving(received: 1, total: 2))
        feed.publish(.rejected)

        let early = expectation(description: "a send before initial sync completed")
        early.isInverted = true
        let watcher = Task {
            while !Task.isCancelled {
                if !relay.kinds.isEmpty {
                    early.fulfill()
                    return
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        await fulfillment(of: [early], timeout: Self.quietWindow)
        watcher.cancel()
        XCTAssertEqual(relay.kinds, [], "a linked device published before its initial sync completed")
        let before = await publisher.isStarted
        XCTAssertFalse(before)

        try completeInitialSync(fixture, feed: feed)
        await start.value

        let started = await publisher.isStarted
        XCTAssertTrue(started, "the completion never reached the publisher")
        await awaitPolled("the queued folder was sent after completion") { relay.kinds.contains("folderSync") }
        XCTAssertEqual(relay.kinds.filter { $0 == "folderSync" }.count, 1)
        await publisher.stopAndWait()
    }

    func testADeliveryStackBuiltAfterTheMarkerStartsWithoutWaiting() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        try completeInitialSync(fixture, feed: InitialStateProgressFeed())
        let (publisher, start) = AppEnvironment.startAccountStatePublisher(
            sender: RecordingAccountSync(), database: fixture.database, credential: linked(fixture),
            progress: InitialStateProgressFeed()
        )

        await start.value

        let started = await publisher.isStarted
        XCTAssertTrue(started)
        await publisher.stopAndWait()
    }

    func testThePhoneStartsAtOnce() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let (publisher, start) = AppEnvironment.startAccountStatePublisher(
            sender: RecordingAccountSync(), database: fixture.database, credential: fixture.credential,
            progress: InitialStateProgressFeed()
        )

        await start.value

        let started = await publisher.isStarted
        XCTAssertTrue(started)
        await publisher.stopAndWait()
    }

    func testTheProductionDeliveryPartsWaitOnTheProcessFeedAndStopWithTheStack() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        let hooks = DeliveryModel.Hooks(afterDrain: {}, onNewText: { _ in }, onReplaced: {}, onAttachmentAcked: {})

        let parts = try environment.makeDeliveryParts(
            hooks: hooks, client: fixture.server.client, credential: linked(fixture)
        )
        let publisher = try XCTUnwrap(parts.accountState)
        let start = try XCTUnwrap(parts.accountStateStart, "the delivery stack kept no handle on its start gate")
        try completeInitialSync(fixture, feed: environment.initialStateProgress)
        await start.value

        let started = await publisher.isStarted
        XCTAssertTrue(started, "the production feed never started the publisher")
        await parts.stopAccountState()
        let stopped = await publisher.isStarted
        XCTAssertFalse(stopped, "teardown left the publisher observing a retired database")
    }
}
