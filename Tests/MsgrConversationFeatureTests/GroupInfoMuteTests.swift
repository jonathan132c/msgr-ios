import Foundation
@testable import MsgrConversationFeature
import MsgrDesign
import MsgrSecurity
import MsgrStorage
import XCTest

extension GroupInfoMute {
    /// A seam the tests of the screen's other behaviour never read: never muted, accepts every write.
    static let unused = GroupInfoMute(isMuted: { false }, setMuted: { _ in })
}

/// MSGR-32.5-IOS AC2: Mute in the group inspector stores the group as muted and the tile reads "Muted". Over the SHARED
/// `GroupInfoModel` built by the production `ConversationModel.makeGroupInfoModel()` on a real encrypted temp database
/// seeded with the Tenants Union group: the write goes through `ConversationMessaging.setMuted` with the negation of
/// the STORED flag, and the label follows the store (the observed snapshot), never a local toggle. Every wait is on the
/// model's own observed change, bounded.
@MainActor
final class GroupInfoMuteTests: XCTestCase {
    private var directory: URL?
    private var messages: MessageStore?
    private var conversation: ConversationModel?
    private let messaging = RecordingMessaging()
    private let id = GroupInfoFixture.conversationID

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GroupInfoMuteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        try GroupInfoFixture.seed(
            groups: GroupStore(database: database),
            conversations: ConversationStore(database: database),
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let messages = MessageStore(database: database)
        self.messages = messages
        let conversation = ConversationModel(
            conversationID: id, makeStore: { messages }, messaging: messaging, groups: FixtureGroupManaging()
        )
        self.conversation = conversation
        conversation.start()
        await waitUntil("the group conversation loads") { conversation.phase == .ready }
    }

    override func tearDown() async throws {
        conversation?.stop()
        conversation = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func mutedCalls() -> [RecordingMessaging.Call] {
        messaging.calls.filter {
            if case .setMuted = $0 {
                return true
            }
            return false
        }
    }

    /// Clause 2a: the group is muted — the seam call carries the negation of the stored flag, and the STORE holds it.
    func testMuteStoresTheGroupAsMutedAndTheTileReadsMuted() async throws {
        let info = try XCTUnwrap(conversation).makeGroupInfoModel()
        XCTAssertFalse(info.isMuted)
        XCTAssertEqual(info.muteLabel, "Mute")

        await info.toggleMute().value
        XCTAssertEqual(mutedCalls(), [.setMuted(conversationID: id, muted: true)])
        // Not a local toggle: until the store changes, the tile still reads what is stored.
        XCTAssertEqual(info.muteLabel, "Mute", "the tile followed the tap, not the store")

        // The live messaging writes the store (LiveConversationMessaging.setMuted); the double's role is played here.
        let messages = try XCTUnwrap(messages)
        try messages.setMuted(true, conversationID: id)
        XCTAssertTrue(try messages.isMuted(conversationID: id))

        // Clause 2b: the observed snapshot arrives and the button reads "Muted" on the accent fade.
        await waitUntil("the tile reads Muted") { info.muteLabel == "Muted" }
        XCTAssertTrue(info.isMuted)
        XCTAssertEqual(ConversationInspectorStyle.muteFill(isMuted: info.isMuted), .fade(MsgrColor.accentFade))
        XCTAssertEqual(ConversationInspectorStyle.muteInk(isMuted: info.isMuted), MsgrColor.onAccent)
    }

    /// A second toggle writes the negation again ("Muted" -> unmute) and the tile goes back to "Mute" on the neutral
    /// fade.
    func testAMutedGroupUnmutesOnTheNextTap() async throws {
        let messages = try XCTUnwrap(messages)
        let info = try XCTUnwrap(conversation).makeGroupInfoModel()
        try messages.setMuted(true, conversationID: id)
        await waitUntil("the tile reads Muted") { info.muteLabel == "Muted" }

        await info.toggleMute().value
        XCTAssertEqual(mutedCalls(), [.setMuted(conversationID: id, muted: false)])

        try messages.setMuted(false, conversationID: id)
        await waitUntil("the tile reads Mute again") { info.muteLabel == "Mute" }
        XCTAssertEqual(ConversationInspectorStyle.muteFill(isMuted: info.isMuted), .fade(MsgrColor.neutralFade))
    }

    /// Failure boundary: a write that throws says so and leaves the label as it was.
    func testAMuteThatCannotBeSavedKeepsMuteAndSaysSo() async throws {
        let info = try XCTUnwrap(conversation).makeGroupInfoModel()
        messaging.failNextSetMuted()

        await info.toggleMute().value
        XCTAssertTrue(info.muteFailed)
        XCTAssertEqual(info.muteLabel, "Mute")
        XCTAssertFalse(info.isMuted)

        await info.toggleMute().value
        XCTAssertFalse(info.muteFailed, "a later write did not clear the failure")
    }
}
